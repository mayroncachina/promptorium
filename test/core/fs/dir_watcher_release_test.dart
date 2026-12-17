import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:promptorium/core/fs/dir_watcher.dart';

/// SPEC-133: "Apagar projeto" first lets go of the project's folders, which
/// on Windows a watch handle keeps from moving to the Recycle Bin.
void main() {
  test('releaseWithin stops watching the folder and the ones under it, in '
      'every watcher, and leaves the others', () async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-release-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    String dir(String rel) =>
        (Directory(p.join(tmp.path, rel))..createSync(recursive: true)).path;
    final proj = dir('proj');
    final specs = dir('proj/specs');
    final other = dir('outro');
    final a = DirWatcher([proj, other], onChange: (_) {});
    final b = DirWatcher([specs], onChange: (_) {});
    addTearDown(a.close);
    addTearDown(b.close);

    await DirWatcher.releaseWithin(proj);

    expect(a.watching, {other});
    expect(b.watching, isEmpty);
  });
}
