import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/app_instance.dart';

void main() {
  test(
    'a second launch asks the first to show itself (SPEC-136 R2, R3)',
    () async {
      final dir = await Directory.systemTemp.createTemp('instance-');
      addTearDown(() => dir.delete(recursive: true));
      final first = await AppInstance.tryAcquire(dir);
      expect(first, isNotNull);
      final got = <List<String>>[];
      first!.onShowRequest = got.add;
      final asked = await askFirstInstance(dir, [r'D:\ws\loja']);
      expect(asked.result, SecondInstance.shown);
      expect(asked.pid, pid);
      expect(got, [
        [r'D:\ws\loja'],
      ]);
      await first.release();
      expect(File('${dir.path}/${AppInstance.infoName}').existsSync(), isFalse);
    },
  );

  test('requests before the window is ready wait in line', () async {
    final dir = await Directory.systemTemp.createTemp('instance-');
    addTearDown(() => dir.delete(recursive: true));
    final first = (await AppInstance.tryAcquire(dir))!;
    await askFirstInstance(dir, const []);
    expect(first.takePending(), isEmpty);
    expect(first.takePending(), isNull);
    await first.release();
  });

  test('no answer when the info is stale (R4)', () async {
    final dir = await Directory.systemTemp.createTemp('instance-');
    addTearDown(() => dir.delete(recursive: true));
    await File('${dir.path}/${AppInstance.infoName}')
        .writeAsString('{"pid": 1, "port": 9, "token": "x"}');
    final asked = await askFirstInstance(
      dir,
      const [],
      timeout: const Duration(milliseconds: 300),
    );
    expect(asked.result, SecondInstance.noAnswer);
  });

  test('only "mostrar" with the right token is accepted (D2)', () {
    expect(
      AppInstance.parseRequest(
        '{"token":"t","cmd":"mostrar","args":["a"]}',
        't',
      ),
      ['a'],
    );
    expect(
      AppInstance.parseRequest('{"token":"x","cmd":"mostrar"}', 't'),
      isNull,
    );
    expect(
      AppInstance.parseRequest('{"token":"t","cmd":"apagar"}', 't'),
      isNull,
    );
    expect(AppInstance.parseRequest('lixo', 't'), isNull);
  });

  test('the lock is held by another process', () async {
    final dir = await Directory.systemTemp.createTemp('instance-');
    addTearDown(() => dir.delete(recursive: true));
    final first = (await AppInstance.tryAcquire(dir))!;
    // Another process trying the same byte range (fcntl on Linux is per
    // process, so the check needs a second one).
    final script = File('${dir.path}/probe.dart')
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main(List<String> a) async {
  final f = await File(a.first).open(mode: FileMode.append);
  try {
    await f.lock(FileLock.exclusive, 1 << 20, (1 << 20) + 1);
    stdout.write('livre');
  } on FileSystemException {
    stdout.write('travado');
  }
}
''');
    final r = await Process.run('dart', [
      script.path,
      '${dir.path}/${AppInstance.lockName}',
    ], runInShell: Platform.isWindows);
    expect('${r.stdout}', 'travado');
    await first.release();
  });
}
