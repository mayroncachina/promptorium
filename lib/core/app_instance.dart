import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One copy of the app per data folder, on Linux and Windows with the same
/// code (SPEC-136).
///
/// The first copy holds an exclusive lock on `instance.lock` in the data
/// folder and listens on a port of `127.0.0.1`; `instance.json` beside it
/// has the pid, the port and a random token. A second copy that cannot
/// take the lock sends "mostrar" (with its arguments) to that port and
/// closes without opening a window — before the database, the startup
/// steps and above all the cleanup of orphan processes, which would end
/// the live `claude` sessions of the first copy as if they were orphans.
class AppInstance {
  AppInstance._(this._lock, this._server, this.token, this._info);

  final RandomAccessFile _lock;
  final ServerSocket _server;
  final File _info;

  /// Checked on every request (SPEC-136 D2).
  final String token;

  /// Called on each accepted request of a second copy, with its arguments.
  void Function(List<String> args)? onShowRequest;

  final _pending = <List<String>>[];

  /// The lock sits 1 MiB into the file: byte-range locks are per range on
  /// Windows (they block reads and writes of those bytes) and advisory on
  /// Linux (`fcntl`, per process), so nothing else touches that byte.
  static const _lockOffset = 1 << 20;

  static const lockName = 'instance.lock';
  static const infoName = 'instance.json';

  /// Takes the lock of [dataDir]. Null when another copy holds it (and
  /// then [SecondInstance] says what happened to the request).
  static Future<AppInstance?> tryAcquire(Directory dataDir) async {
    await dataDir.create(recursive: true);
    final lockFile = File('${dataDir.path}${Platform.pathSeparator}$lockName');
    final raf = await lockFile.open(mode: FileMode.append);
    try {
      await raf.lock(FileLock.exclusive, _lockOffset, _lockOffset + 1);
    } on FileSystemException {
      await raf.close();
      return null;
    }
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final rnd = Random.secure();
    final token = [
      for (var i = 0; i < 24; i++) rnd.nextInt(256).toRadixString(16),
    ].join();
    final info = File('${dataDir.path}${Platform.pathSeparator}$infoName');
    await info.writeAsString(
      jsonEncode({'pid': pid, 'port': server.port, 'token': token}),
      flush: true,
    );
    final instance = AppInstance._(raf, server, token, info);
    server.listen(instance._accept, onError: (Object _) {});
    return instance;
  }

  void _accept(Socket s) {
    // Only this machine (the bind is on 127.0.0.1 already).
    if (!s.remoteAddress.isLoopback) {
      s.destroy();
      return;
    }
    final lines = utf8.decoder
        .bind(s)
        .transform(const LineSplitter())
        .timeout(const Duration(seconds: 3));
    StreamSubscription<String>? sub;
    sub = lines.listen(
      (line) {
        sub?.cancel();
        final req = parseRequest(line, token);
        if (req == null) {
          s.destroy();
          return;
        }
        final cb = onShowRequest;
        if (cb == null) {
          _pending.add(req);
        } else {
          cb(req);
        }
        s
          ..write('ok\n')
          ..close();
      },
      onError: (Object _) => s.destroy(),
      cancelOnError: true,
    );
  }

  /// The requests that came before [onShowRequest] was set.
  List<String>? takePending() => _pending.isEmpty ? null : _pending.removeAt(0);

  /// The arguments of a valid request, or null (wrong token, other
  /// command, bad JSON). Only "mostrar" exists (D2).
  @visibleForTesting
  static List<String>? parseRequest(String line, String token) {
    try {
      final j = jsonDecode(line);
      if (j is! Map || j['token'] != token || j['cmd'] != 'mostrar') {
        return null;
      }
      final args = j['args'];
      return args is List ? [for (final a in args) '$a'] : const [];
    } catch (_) {
      return null;
    }
  }

  Future<void> release() async {
    await _server.close();
    try {
      await _info.delete();
    } catch (_) {}
    try {
      await _lock.unlock(_lockOffset, _lockOffset + 1);
    } catch (_) {}
    await _lock.close();
  }
}

/// What happened when a second copy asked the first to show itself.
enum SecondInstance {
  /// The first copy answered: this one just closes.
  shown,

  /// The first copy did not answer in time (frozen, or the info is stale).
  noAnswer,
}

/// Asks the copy that holds [dataDir] to show its window (SPEC-136 R2),
/// sending [args] (R3).
Future<({SecondInstance result, int? pid})> askFirstInstance(
  Directory dataDir,
  List<String> args, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  int? firstPid;
  try {
    final j = jsonDecode(
      await File(
        '${dataDir.path}${Platform.pathSeparator}${AppInstance.infoName}',
      ).readAsString(),
    );
    if (j is! Map) throw const FormatException();
    firstPid = j['pid'] as int?;
    final s = await Socket.connect(
      InternetAddress.loopbackIPv4,
      j['port'] as int,
      timeout: timeout,
    );
    s.write(
      '${jsonEncode({'token': j['token'], 'cmd': 'mostrar', 'args': args})}\n',
    );
    await s.flush();
    final answer = await utf8.decoder
        .bind(s)
        .join()
        .timeout(timeout, onTimeout: () => '');
    s.destroy();
    if (answer.trim() == 'ok') {
      return (result: SecondInstance.shown, pid: firstPid);
    }
  } catch (e) {
    debugPrint('outra cópia do Promptorium não respondeu — $e');
  }
  return (result: SecondInstance.noAnswer, pid: firstPid);
}

/// Requests of a second copy, as a counter the shell listens to (the
/// notice of R2).
class SecondLaunchNotice extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final secondLaunchNoticeProvider = NotifierProvider<SecondLaunchNotice, int>(
  SecondLaunchNotice.new,
);
