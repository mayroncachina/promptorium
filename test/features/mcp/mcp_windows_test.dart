import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/mcp/mcp_cli.dart';

void main() {
  group('splitCommandLine on Windows (SPEC-138)', () {
    test('backslashes of a path stay', () {
      expect(
        splitCommandLine(r'C:\Users\me\srv.exe --x', windows: true),
        [r'C:\Users\me\srv.exe', '--x'],
      );
      expect(
        splitCommandLine(r'"C:\Program Files\x\srv.exe" -y', windows: true),
        [r'C:\Program Files\x\srv.exe', '-y'],
      );
    });

    test('\\" is still a quote', () {
      expect(splitCommandLine(r'a "b\"c"', windows: true), ['a', 'b"c']);
    });

    test('Linux keeps the escapes', () {
      expect(splitCommandLine(r'a\ b', windows: false), ['a b']);
    });
  });

  group('windowsMcpCommand', () {
    test('npx goes through cmd /c on Windows', () {
      expect(windowsMcpCommand('npx', ['-y', 'pkg'], windows: true), [
        'cmd',
        '/c',
        'npx',
        '-y',
        'pkg',
      ]);
      expect(
        windowsMcpCommand(r'C:\n\pnpm.cmd', ['x'], windows: true).take(2),
        ['cmd', '/c'],
      );
    });

    test('already cmd, an .exe, or Linux: unchanged', () {
      expect(windowsMcpCommand('cmd', ['/c', 'npx'], windows: true), [
        'cmd',
        '/c',
        'npx',
      ]);
      expect(windowsMcpCommand('srv.exe', [], windows: true), ['srv.exe']);
      expect(windowsMcpCommand('npx', ['-y'], windows: false), ['npx', '-y']);
    });
  });
}
