import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/fs/project_paths.dart';
import 'package:promptorium/core/fs/user_home.dart';
import 'package:promptorium/features/project/project_service.dart';

void main() {
  group('userHome (SPEC-127 R1)', () {
    test('Windows: USERPROFILE, then HOMEDRIVE+HOMEPATH, then HOME', () {
      expect(
        userHome(
          env: {r'USERPROFILE': r'C:\Users\Ana', 'HOME': '/c/Users/Ana'},
          windows: true,
        ),
        r'C:\Users\Ana',
      );
      expect(
        userHome(
          env: {'HOMEDRIVE': 'D:', 'HOMEPATH': r'\Users\Bia'},
          windows: true,
        ),
        r'D:\Users\Bia',
      );
      expect(userHome(env: {'HOME': r'E:\h'}, windows: true), r'E:\h');
    });

    test('Linux: HOME', () {
      expect(userHome(env: {'HOME': '/home/ana'}, windows: false), '/home/ana');
    });

    test('nothing set: error, never "" or "/"', () {
      expect(() => userHome(env: {}, windows: true), throwsStateError);
      expect(() => userHome(env: {'HOME': '/'}, windows: false),
          throwsStateError);
      expect(homeDirOrNull(env: {'HOME': ''}, windows: false), isNull);
    });

    test('cache folder: LOCALAPPDATA on Windows, XDG on Linux', () {
      expect(
        userCacheDir(env: {'LOCALAPPDATA': r'C:\L'}, windows: true),
        r'C:\L',
      );
      expect(
        userCacheDir(env: {'HOME': '/home/a'}, windows: false),
        '/home/a/.cache',
      );
      expect(
        userCacheDir(env: {'XDG_CACHE_HOME': '/x'}, windows: false),
        '/x',
      );
    });
  });

  group('path comparisons (SPEC-127 R4)', () {
    test('Windows: separators and letter case do not matter', () {
      expect(samePath(r'c:\R', 'C:/r/', windows: true), isTrue);
      expect(pathWithin('C:/r', r'C:\r\lib\a', windows: true), isTrue);
      expect(relativeWithin('C:/r', r'C:\r\lib\a.dart', windows: true),
          'lib/a.dart');
      expect(pathWithin('C:/r', r'C:\r2\a', windows: true), isFalse);
    });

    test('Linux: unchanged rules', () {
      expect(pathWithin('/r', '/r2/a', windows: false), isFalse);
      expect(pathWithin('/r', '/r/a', windows: false), isTrue);
      expect(samePath('/r/', '/r', windows: false), isTrue);
      expect(samePath('/R', '/r', windows: false), isFalse);
    });

    test('nativePath: Windows separators, Linux byte for byte', () {
      expect(nativePath('C:/a/b', windows: true), r'C:\a\b');
      expect(nativePath('/a/b', windows: false), '/a/b');
    });

    test('tildePath on Windows uses ~\\', () {
      expect(
        tildePath(r'C:\Users\Ana\workspace', home: r'C:\Users\Ana',
            windows: true),
        r'~\workspace',
      );
      expect(
        tildePath('C:/Users/Ana', home: r'C:\Users\Ana', windows: true),
        '~',
      );
      expect(tildePath('/home/a/x', home: '/home/a', windows: false), '~/x');
    });
  });

  group('project folder names (SPEC-127 R7a)', () {
    test('reserved names of Windows are refused on both systems', () {
      for (final n in ['nul', 'CON', 'com1.txt', 'lpt9', 'loja.']) {
        expect(isReservedFolderName(n), isTrue, reason: n);
      }
      for (final n in ['loja', 'console', 'com10', 'nul2']) {
        expect(isReservedFolderName(n), isFalse, reason: n);
      }
    });

    test('unsafe paths to trash on Windows', () {
      bool unsafe(String p) =>
          isUnsafeProjectPath(p, home: r'C:\Users\Ana', windows: true);
      expect(unsafe(r'C:\'), isTrue);
      expect(unsafe(r'C:\Users'), isTrue);
      expect(unsafe(r'C:\Users\Ana'), isTrue);
      expect(unsafe(r'\x\y'), isTrue);
      expect(unsafe('loja'), isTrue);
      expect(unsafe(r'C:\Users\Ana\workspace\loja'), isFalse);
      expect(unsafe(r'D:\workspace\loja'), isFalse);
    });
  });
}
