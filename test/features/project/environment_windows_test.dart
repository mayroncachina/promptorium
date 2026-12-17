import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/process/platform_process.dart';
import 'package:promptorium/features/project/environment_check.dart';

import 'environment_check_test.dart' show FakeProbe;

void main() {
  group('Ambiente no Windows (SPEC-132)', () {
    test('R1: Git Bash is ok, cmd warns with the Git command', () {
      final bash = shellItem((
        executable: r'C:\Program Files\Git\bin\bash.exe',
        args: const ['-c'],
        label: 'Git Bash',
      ), windows: true);
      expect(bash.state, EnvState.ok);
      expect(bash.line, contains(r'Git\bin\bash.exe'));
      final cmd = shellItem((
        executable: 'cmd.exe',
        args: const ['/d', '/s', '/c'],
        label: 'cmd',
      ), windows: true);
      expect(cmd.state, EnvState.warning);
      expect(cmd.blocks, isFalse);
      expect(cmd.command, 'winget install Git.Git');
      final linux = shellItem((
        executable: 'bash',
        args: const ['-c'],
        label: 'bash',
      ), windows: false);
      expect((linux.state, linux.line), (EnvState.ok, 'bash'));
    });

    test('R2: no Python is a warning with the install command', () async {
      final none = await checkPython(
        available: () async => false,
        windows: true,
      );
      expect(none.state, EnvState.warning);
      expect(none.blocks, isFalse);
      expect(none.command, 'winget install Python.Python.3.12');
      final ok = await checkPython(
        available: () async => true,
        found: () => 'C:/Python312/python.exe',
      );
      expect(ok.line, 'C:/Python312/python.exe encontrado');
    });

    test('R3: install commands by system', () {
      expect(installCommand('gh', windows: true), 'winget install GitHub.cli');
      expect(installCommand('gh', windows: false), 'sudo apt install gh');
      expect(installCommand('git', windows: false), 'sudo apt install git');
    });

    test('R4: where Claude Code came from', () {
      expect(
        claudeOrigin(r'C:\Users\a\.local\bin\claude.exe'),
        'instalador nativo',
      );
      expect(
        claudeOrigin(
          r'C:\Users\a\AppData\Local\Microsoft\WinGet\Links\claude.exe',
        ),
        'winget',
      );
      expect(claudeOrigin(r'C:\Users\a\AppData\Roaming\npm\claude.cmd'), 'npm');
      expect(claudeOrigin('/home/a/.local/bin/claude'), 'instalador nativo');
      expect(claudeOrigin('/usr/bin/claude'), isNull);
    });

    test('R5: no "Colar imagens" item on Windows', () async {
      final c = EnvironmentChecker(FakeProbe(), windows: true);
      addTearDown(c.dispose);
      c.checkAll(
        const EnvInput(parent: '/tmp', name: 'x', hosting: Hosting.local),
      );
      expect(c.items.map((i) => i.kind), isNot(contains(EnvKind.clipboard)));
      expect(
        c.items.map((i) => i.kind),
        containsAll([EnvKind.shell, EnvKind.python]),
      );
    });

    test('R6: long path note only on Windows', () {
      final long = 'D:\\${'a' * 210}';
      expect(longPathNote(long, windows: true), contains('260'));
      expect(longPathNote(long, windows: false), isNull);
      expect(longPathNote(r'D:\workspace\loja', windows: true), isNull);
    });
  });
}
