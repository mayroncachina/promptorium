import 'dart:io';

/// Deletes a test's temporary folder. On Windows a child process (git, a
/// fake CLI, the database) can still hold a handle for a moment after the
/// test, so it retries for up to 2 s and then leaves the folder in %TEMP%
/// rather than failing the test (SPEC-130 R3). Elsewhere it deletes once.
void deleteTempDir(Directory dir) {
  if (!Platform.isWindows) {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    return;
  }
  for (var i = 0; i < 10; i++) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      sleep(const Duration(milliseconds: 200));
    }
  }
  stderr.writeln('pasta temporária não apagada: ${dir.path}');
}
