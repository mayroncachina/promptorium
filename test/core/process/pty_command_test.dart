import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/process/platform_process.dart';

void main() {
  group('ptyCommand (SPEC-140)', () {
    test('Linux: same executable and args, whole environment plus extra', () {
      final c = ptyCommand(
        'claude',
        ['--resume', 'id'],
        extra: {'A': '2'},
        base: {'A': '1', 'LANG': 'pt_BR.UTF-8', 'SSH_AUTH_SOCK': '/s'},
        windows: false,
      );
      expect(c.executable, 'claude');
      expect(c.args, ['--resume', 'id']);
      expect(c.environment, {
        'A': '2',
        'LANG': 'pt_BR.UTF-8',
        'SSH_AUTH_SOCK': '/s',
      });
    });

    test('Windows: a .cmd that is not an npm shim runs through cmd /d /c', () {
      final c = ptyCommand(
        r'C:\nao-existe\ferramenta.cmd',
        ['x y'],
        base: {'ComSpec': r'C:\Windows\System32\cmd.exe', 'PATH': ''},
        windows: true,
      );
      expect(c.executable, r'C:\Windows\System32\cmd.exe');
      expect(c.args, ['/d', '/c', r'C:\nao-existe\ferramenta.cmd', 'x y']);
    });

    test('Windows: an .exe keeps its args', () {
      final c = ptyCommand(
        r'C:\nao-existe\claude.exe',
        ['--resume', 'id'],
        base: {'PATH': ''},
        windows: true,
      );
      expect(c.executable, r'C:\nao-existe\claude.exe');
      expect(c.args, ['--resume', 'id']);
    });
  });
}
