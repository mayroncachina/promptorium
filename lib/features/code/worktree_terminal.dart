import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/process/platform_process.dart';
import '../../core/fs/user_home.dart' show pathWithin, samePath;

import '../sessions/session_manager.dart' show worktreeEnvProvider;

import '../sessions/widgets/session_terminal.dart';

/// Shell of the user (`$SHELL`, else `/bin/bash`). Windows (SPEC-129
/// R2): `pwsh.exe` when installed, else `powershell.exe` (always there).
String userShell() {
  if (Platform.isWindows) {
    return findExecutable('pwsh') ??
        findExecutable('powershell') ??
        'powershell.exe';
  }
  final s = Platform.environment['SHELL'];
  return s != null && s.isNotEmpty ? s : '/bin/bash';
}

/// Whether the Code screen starts the worktree terminal by itself (widget
/// tests turn it off: no real PTY).
final codeTerminalAutoStartProvider = Provider<bool>((ref) => true);

/// One interactive shell per worktree (Código, Fase 10), kept alive while
/// switching screens / worktrees; killed when the app closes ([killAll],
/// called by `main`) or the container is disposed.
class WorktreeTerminals extends Notifier<Map<String, SessionTerminal>> {
  final Map<String, SessionTerminal> _all = {};

  @override
  Map<String, SessionTerminal> build() {
    ref.onDispose(killAll);
    return const {};
  }

  @override
  set state(Map<String, SessionTerminal> value) {
    _all
      ..clear()
      ..addAll(value);
    super.state = value;
  }

  bool isRunning(String path) => state[path]?.running ?? false;

  /// Starts `$SHELL` in [path] (no-op if one is running there).
  void open(String path) {
    final existing = state[path];
    if (existing != null && existing.running) return;
    final t = SessionTerminal(path);
    t.start(
      executable: userShell(),
      args: const [],
      cwd: path,
      // Full environment (PATH with flutter, etc.), not only flutter_pty's
      // short list.
      environment: {
        ...Platform.environment,
        ...?ref.read(worktreeEnvProvider)[path],
      },
      onExit: () {
        if (ref.mounted) state = {...state};
      },
    );
    state = {...state, path: t};
  }

  void close(String path) {
    state[path]?.kill();
    state = {...state}..remove(path);
  }

  /// Closes every terminal at or under [root] and waits (up to [wait]) for
  /// their processes to end: on Windows a shell whose current folder is in
  /// the project keeps it from going to the Recycle Bin (SPEC-133).
  Future<void> closeWithin(
    String root, {
    Duration wait = const Duration(seconds: 5),
  }) async {
    final paths = [
      for (final p in state.keys)
        if (samePath(p, root) || pathWithin(root, p)) p,
    ];
    if (paths.isEmpty) return;
    final ended = [
      for (final p in paths)
        if (state[p]?.pty case final pty? when state[p]!.running) pty.exitCode,
    ];
    for (final p in paths) {
      state[p]?.kill(sync: true);
    }
    state = {...state}..removeWhere((k, _) => paths.contains(k));
    await Future.wait(ended).timeout(wait, onTimeout: () => const []);
  }

  void killAll() {
    for (final t in _all.values) {
      t.kill(sync: true);
    }
  }
}

final worktreeTerminalsProvider =
    NotifierProvider<WorktreeTerminals, Map<String, SessionTerminal>>(
      WorktreeTerminals.new,
    );
