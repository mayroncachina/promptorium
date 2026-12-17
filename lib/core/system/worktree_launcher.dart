import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../process/platform_process.dart';

/// Starts a detached process (tests replace it).
typedef DetachedStarter = Future<void> Function(
  String exe,
  List<String> args,
  String cwd,
);

Future<void> _startDetached(String exe, List<String> args, String cwd) async {
  if (Platform.isWindows) {
    // `code` is `code.cmd` on Windows: a batch file needs `cmd.exe`
    // (SPEC-129).
    final found = findExecutable(exe) ?? exe;
    final low = found.toLowerCase();
    if (low.endsWith('.cmd') || low.endsWith('.bat')) {
      await Process.start(
        'cmd.exe',
        ['/d', '/c', found, ...args],
        workingDirectory: cwd,
        mode: ProcessStartMode.detached,
      );
      return;
    }
    exe = found;
  }
  await Process.start(
    exe,
    args,
    workingDirectory: cwd,
    mode: ProcessStartMode.detached,
  );
}

/// Opens a worktree in the system terminal or in the editor, without
/// touching the project root (SPEC-032 R9).
class WorktreeLauncher {
  WorktreeLauncher({DetachedStarter? start, this.which = _which})
    : _start = start ?? _startDetached;

  final DetachedStarter _start;

  /// Whether an executable is on the PATH.
  final Future<bool> Function(String exe) which;

  static Future<bool> _which(String exe) async {
    if (Platform.isWindows) return findExecutable(exe) != null;
    try {
      return (await Process.run('which', [exe])).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  /// Terminals tried in order.
  static const terminals = [
    'x-terminal-emulator',
    'gnome-terminal',
    'konsole',
    'xterm',
  ];

  /// Opens a terminal in [path]; with [command], runs it there and keeps the
  /// shell open afterwards. Returns the terminal used, or null (none found).
  Future<String?> terminal(String path, [String? command]) async {
    if (Platform.isWindows) return _windowsTerminal(path, command);
    for (final t in terminals) {
      if (!await which(t)) continue;
      final shell = command == null
          ? null
          : ['bash', '-lc', '$command; exec bash'];
      final args = shell == null
          ? <String>[]
          : switch (t) {
              'gnome-terminal' => ['--', ...shell],
              _ => ['-e', ...shell],
            };
      try {
        await _start(t, args, path);
        return t;
      } on ProcessException catch (e) {
        debugPrint('$t: $e');
      }
    }
    return null;
  }

  /// Windows (SPEC-129 R3): Windows Terminal (`wt.exe -d <pasta>`) when
  /// installed, else a new PowerShell window. With [command], it runs in
  /// the shell of the commands ([platformShell]) and the window stays.
  Future<String?> _windowsTerminal(String path, String? command) async {
    final sh = platformShell();
    final inner = command == null
        ? const <String>[]
        : sh.label == 'cmd'
        ? ['cmd.exe', '/k', command]
        : [sh.executable, '-lc', '$command; exec bash'];
    try {
      if (await which('wt')) {
        await _start('wt', ['-d', path, ...inner], path);
        return 'wt';
      }
      await _start('cmd.exe', [
        '/c',
        'start',
        '',
        if (inner.isEmpty) ...['powershell.exe', '-NoExit'] else ...inner,
      ], path);
      return 'powershell';
    } on ProcessException catch (e) {
      debugPrint('terminal: $e');
      return null;
    }
  }

  /// Opens [path] in [editor] (default `code`), or in the file manager
  /// (`xdg-open`) when the editor is not installed. Returns what was used.
  /// [cwd] is where it starts, needed when [path] is a file.
  Future<String> editor(String path, {String? editor, String? cwd}) async {
    final parts = (editor?.trim().isNotEmpty ?? false)
        ? editor!.trim().split(RegExp(r'\s+'))
        : ['code'];
    if (await which(parts.first)) {
      await _start(parts.first, [...parts.skip(1), path], cwd ?? path);
      return parts.first;
    }
    await _start(systemOpener, openArgs(path), cwd ?? path);
    return systemOpener;
  }
}

final worktreeLauncherProvider = Provider<WorktreeLauncher>(
  (ref) => WorktreeLauncher(),
);
