import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/fs/trash.dart';

void main() {
  group('moveToTrash (SPEC-133)', () {
    late List<(String, List<String>, Map<String, String>?)> calls;
    TrashRun fake(int code, [String err = '']) =>
        (exe, args, {environment}) async {
          calls.add((exe, args, environment));
          return ProcessResult(1, code, '', err);
        };
    setUp(() => calls = []);

    test('Linux: gio trash -- <path>', () async {
      await moveToTrash('/home/u/loja', windows: false, run: fake(0));
      expect(calls.single.$1, 'gio');
      expect(calls.single.$2, ['trash', '--', '/home/u/loja']);
    });

    test('Windows: PowerShell with the path in the environment', () async {
      await moveToTrash(r'D:\workspace\loja', windows: true, run: fake(0));
      expect(calls.single.$1, 'powershell');
      expect(calls.single.$2.last, windowsTrashScript);
      expect(calls.single.$3, {'PROMPTORIUM_TRASH': r'D:\workspace\loja'});
    });

    test('Windows: no Recycle Bin there, nothing is deleted', () async {
      await expectLater(
        moveToTrash(r'\\nas\x', windows: true, run: fake(windowsNoTrashExit)),
        throwsA(
          isA<TrashException>()
              .having((e) => e.noTrash, 'noTrash', isTrue)
              .having((e) => e.message, 'message', contains('Lixeira')),
        ),
      );
    });

    test('a failure says why', () async {
      await expectLater(
        moveToTrash('/x/y', windows: false, run: fake(1, 'sem permissão')),
        throwsA(
          isA<TrashException>().having(
            (e) => e.message,
            'message',
            'Não foi possível mover para a lixeira: sem permissão',
          ),
        ),
      );
    });

    test('the script refuses UNC and non-fixed drives before deleting', () {
      final s = windowsTrashScript;
      expect(s.indexOf('exit 3'), lessThan(s.indexOf('DeleteDirectory')));
      expect(s, contains('DriveType]::Fixed'));
    });
  });
}
