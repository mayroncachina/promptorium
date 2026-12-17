import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/process/orphans.dart';
import 'package:promptorium/core/process/platform_process.dart';

void main() {
  group('findExecutable (SPEC-128 R1)', () {
    test('Windows: PATH × PATHEXT, .cmd included', () {
      final files = {r'C:\npm\codex.cmd', r'C:\Git\cmd\git.exe'};
      String? find(String n) => findExecutable(
        n,
        environment: {'PATH': r'C:\Git\cmd;C:\npm', 'PATHEXT': '.EXE;.CMD'},
        windows: true,
        exists: files.contains,
      );
      expect(find('git'), r'C:\Git\cmd\git.exe');
      expect(find('codex'), r'C:\npm\codex.cmd');
      expect(find('claude'), isNull);
    });

    test('Linux: PATH with ":" and no extension', () {
      expect(
        findExecutable(
          'gh',
          environment: {'PATH': '/usr/bin:/opt/gh/bin'},
          windows: false,
          exists: (f) => f == '/opt/gh/bin/gh',
        ),
        '/opt/gh/bin/gh',
      );
    });
  });

  test('npm shim becomes node <script> (SPEC-128 R3)', () {
    const shim = r'''
@ECHO off
SETLOCAL
IF EXIST "%dp0%\node.exe" (
  SET "_prog=%dp0%\node.exe"
) ELSE (
  SET "_prog=node"
)
"%_prog%"  "%dp0%\node_modules\@openai\codex\bin\codex.js" %*
''';
    final files = {
      r'C:\npm\node_modules\@openai\codex\bin\codex.js',
      r'C:\nodejs\node.exe',
    };
    final cli = npmShimTarget(
      r'C:\npm\codex.cmd',
      read: (_) => shim,
      exists: files.contains,
      environment: {'PATH': r'C:\nodejs', 'PATHEXT': '.EXE'},
    );
    expect(cli?.executable, r'C:\nodejs\node.exe');
    expect(cli?.prefix, [r'C:\npm\node_modules\@openai\codex\bin\codex.js']);
    expect(npmShimTarget(r'C:\x\git.exe'), isNull);
  });

  group('platformShell (SPEC-128 R4)', () {
    test('Windows: Git Bash of the Git on the PATH, never System32 bash', () {
      final sh = platformShell(
        windows: true,
        environment: {
          'PATH': r'C:\Windows\System32;C:\Program Files\Git\cmd',
          'PATHEXT': '.EXE',
        },
        exists: {
          r'C:\Windows\System32\bash.exe',
          r'C:\Program Files\Git\cmd\git.exe',
          r'C:\Program Files\Git\bin\bash.exe',
        }.contains,
      );
      expect(sh.executable, r'C:\Program Files\Git\bin\bash.exe');
      expect(sh.args, ['-c']);
    });

    test('Windows without Git: cmd /d /s /c', () {
      final sh = platformShell(
        windows: true,
        environment: {'PATH': r'C:\Windows\System32', 'ComSpec': 'cmd.exe'},
        exists: (_) => false,
      );
      expect(sh.executable, 'cmd.exe');
      expect(sh.args, ['/d', '/s', '/c']);
    });

    test('Linux: bash -c, as before', () {
      final sh = platformShell(windows: false);
      expect(sh.executable, 'bash');
      expect(sh.args, ['-c']);
    });
  });

  test('quotePathForShell (SPEC-128 R4a)', () {
    const bash = (executable: 'bash', args: ['-c'], label: 'bash');
    const cmd = (executable: 'cmd', args: ['/c'], label: 'cmd');
    expect(
      quotePathForShell(r'C:\Users\Ana\a b.png', shell: bash, windows: true),
      "'C:/Users/Ana/a b.png'",
    );
    expect(quotePathForShell("/a/it's", shell: bash, windows: false),
        r"'/a/it'\''s'");
    expect(quotePathForShell(r'C:\a b', shell: cmd, windows: true),
        r'"C:\a b"');
  });

  group('orphans on Windows (SPEC-128 R7)', () {
    test('command line split like CommandLineToArgvW', () {
      expect(
        splitWindowsCommandLine(
          r'"C:\Program Files\claude.exe" --resume abc "x \"y\""',
        ),
        [r'C:\Program Files\claude.exe', '--resume', 'abc', 'x "y"'],
      );
    });

    test('claude.exe and node claude-code are session processes', () {
      String nul(List<String> a) => a.join('\x00');
      expect(
        isSessionProcess(nul([r'C:\x\claude.exe', '--resume', 's1']), 's1'),
        isTrue,
      );
      expect(
        isSessionProcess(
          nul([
            r'C:\nodejs\node.exe',
            r'C:\npm\node_modules\@anthropic-ai\claude-code\cli.js',
            's1',
          ]),
          's1',
        ),
        isTrue,
      );
      expect(
        isCodexAppServer(nul([r'C:\x\codex.exe', 'app-server'])),
        isTrue,
      );
      expect(isSessionProcess(nul([r'C:\x\notepad.exe', 's1']), 's1'),
          isFalse);
    });
  });

  test('Windows CLI candidates (SPEC-128 R2)', () {
    expect(
      windowsCliCandidates(
        'claude',
        windows: true,
        environment: {
          'USERPROFILE': r'C:\Users\Ana',
          'LOCALAPPDATA': r'C:\Users\Ana\AppData\Local',
          'APPDATA': r'C:\Users\Ana\AppData\Roaming',
        },
      ),
      [
        r'C:\Users\Ana\.local\bin\claude.exe',
        r'C:\Users\Ana\AppData\Local\Microsoft\WinGet\Links\claude.exe',
        r'C:\Users\Ana\AppData\Roaming\npm\claude.cmd',
      ],
    );
    expect(windowsCliCandidates('claude', windows: false), isEmpty);
  });
}
