import 'dart:io';

import 'package:promptorium/core/process/platform_process.dart'
    show findExecutable, gitBashPath;

/// The same tests on Linux and Windows (SPEC-130): what differs between the
/// two systems for a test stays here, never in a copy of the test.

/// `chmod` on Linux. Windows has no POSIX modes and Git for Windows runs
/// hooks through its bash whatever the mode: nothing to do.
Future<void> chmod(String mode, String path, {bool recursive = false}) async {
  if (Platform.isWindows) return;
  await Process.run('chmod', [if (recursive) '-R', mode, path]);
}

/// [chmod], synchronous (tearDown, helpers outside async code).
void chmodSync(String mode, String path, {bool recursive = false}) {
  if (Platform.isWindows) return;
  Process.runSync('chmod', [if (recursive) '-R', mode, path]);
}

/// The `sh` of the tests: Git Bash on Windows.
String get shExecutable =>
    Platform.isWindows ? (gitBashPath() ?? 'bash') : 'sh';

/// Whether [name] is on the PATH (PATHEXT on Windows). Never runs it.
bool hasTool(String name) => findExecutable(name) != null;

/// A Python 3 that runs: `python3`, and on Windows also `python` and
/// `py -3` (the Microsoft Store stub answers no version). Null when the
/// machine has none: the tests of the hook script are skipped with
/// [noPython].
final List<String>? python3 = _python3();

const noPython = 'Python 3 ausente nesta máquina';

List<String>? _python3() {
  for (final cmd in [
    ['python3'],
    if (Platform.isWindows) ...[
      ['python'],
      ['py', '-3'],
    ],
  ]) {
    try {
      final r = Process.runSync(cmd.first, [...cmd.skip(1), '--version']);
      if (r.exitCode == 0 && '${r.stdout}${r.stderr}'.contains('Python 3')) {
        return cmd;
      }
    } on ProcessException {
      // not installed
    }
  }
  return null;
}

/// Reads [path] as text. On Windows a file the app is writing right now is
/// locked (errno 32): wait a little and read again, as the app would see it
/// once the write ends. On Linux it is a plain read.
String readTextSync(String path) {
  for (var i = 0;; i++) {
    try {
      return File(path).readAsStringSync();
    } on FileSystemException catch (e) {
      if (!Platform.isWindows || e.osError?.errorCode != 32 || i >= 50) {
        rethrow;
      }
      sleep(const Duration(milliseconds: 20));
    }
  }
}
