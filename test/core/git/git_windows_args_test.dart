import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/features/sessions/edit_diff.dart';

void main() {
  group('gitPlatformArgs (SPEC-135)', () {
    test('Linux: nothing added', () {
      expect(gitPlatformArgs(['status'], windows: false), isEmpty);
    });

    test('Windows: longpaths and quotepath on every call', () {
      expect(gitPlatformArgs(['worktree', 'add', 'x'], windows: true), [
        '-c',
        'core.longpaths=true',
        '-c',
        'core.quotepath=false',
      ]);
    });

    test('Windows: byte-exact restore commands get autocrlf=false (R8a)', () {
      for (final args in [
        ['read-tree', '-u', '--reset', 'x'],
        ['--literal-pathspecs', 'restore', '--source=x'],
        ['-c', 'a=b', 'stash', 'apply', 'x'],
        ['reset', '-q', '--hard', 'x'],
      ]) {
        expect(
          gitPlatformArgs(args, windows: true),
          containsAllInOrder(['core.autocrlf=false', 'core.safecrlf=false']),
          reason: '$args',
        );
      }
      expect(
        gitPlatformArgs(['commit', '-m', 'x'], windows: true),
        isNot(contains('core.autocrlf=false')),
      );
      expect(
        gitPlatformArgs(['add', '-A'], windows: true, scratchIndex: true),
        contains('core.autocrlf=false'),
      );
    });
  });

  test('an edit with \\n applies to a CRLF file and keeps CRLF (R7b)', () {
    final after = applyEditTo('Edit', {
      'old_string': 'a\nb',
      'new_string': 'a\nB',
    }, 'x\r\na\r\nb\r\n');
    expect(after, 'x\r\na\r\nB\r\n');
  });
}
