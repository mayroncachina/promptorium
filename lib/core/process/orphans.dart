import 'dart:io';

import 'package:flutter/foundation.dart';

import 'platform_process.dart';

/// `/proc/<pid>/cmdline` (NUL-separated); null when the process is gone.
typedef CmdlineReader = String? Function(int pid);

String? readProcCmdline(int pid) {
  if (Platform.isWindows) return readWindowsCmdline(pid);
  try {
    final f = File('/proc/$pid/cmdline');
    return f.existsSync() ? f.readAsStringSync() : null;
  } catch (_) {
    return null;
  }
}

/// Windows (SPEC-128 R7): the command line of [pid] by
/// `Get-CimInstance Win32_Process` (`wmic` is gone from Windows 11), as
/// NUL-separated arguments like `/proc`. Null when it cannot be read: the
/// process is then never ended by mistake (D3).
String? readWindowsCmdline(int pid) {
  try {
    final r = Process.runSync('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      '(Get-CimInstance Win32_Process -Filter "ProcessId=$pid").CommandLine',
    ]);
    final line = '${r.stdout}'.trim();
    if (r.exitCode != 0 || line.isEmpty) return null;
    return splitWindowsCommandLine(line).join('\x00');
  } catch (_) {
    return null;
  }
}

/// The arguments of a Windows command line (the rules of
/// `CommandLineToArgvW`: spaces split, `"` groups, `\"` is a quote).
List<String> splitWindowsCommandLine(String line) {
  final out = <String>[];
  final cur = StringBuffer();
  var quoted = false;
  var any = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == '\\') {
      var n = 0;
      while (i < line.length && line[i] == '\\') {
        n++;
        i++;
      }
      if (i < line.length && line[i] == '"') {
        cur.write('\\' * (n ~/ 2));
        if (n.isOdd) {
          cur.write('"');
        } else {
          quoted = !quoted;
        }
        any = true;
      } else {
        cur.write('\\' * n);
        i--;
      }
    } else if (c == '"') {
      quoted = !quoted;
      any = true;
    } else if ((c == ' ' || c == '\t') && !quoted) {
      if (cur.isNotEmpty || any) out.add(cur.toString());
      cur.clear();
      any = false;
    } else {
      cur.write(c);
    }
  }
  if (cur.isNotEmpty || any) out.add(cur.toString());
  return out;
}

/// The program name of an argument: `C:\x\claude.exe` → `claude`,
/// `/usr/bin/codex` → `codex`.
String _program(String arg) {
  final base = arg.split(RegExp(r'[/\\]')).last.toLowerCase();
  return base.endsWith('.exe') ? base.substring(0, base.length - 4) : base;
}

/// Whether [cmdline] is the `claude` of session [sessionId] or a
/// `codex app-server` (SPEC-096 R15) — the PID may have been reused by
/// something else after a reboot. The App Server has no session id in its
/// command line; its PID is the one stored for the session.
bool isSessionProcess(String cmdline, String sessionId) {
  final args = cmdline.split('\x00');
  if (isCodexAppServer(cmdline)) return true;
  // `claude`, `claude.exe`, or `node …\@anthropic-ai\claude-code\cli.js`.
  return args.any(
        (a) =>
            a.endsWith('claude') ||
            _program(a) == 'claude' ||
            a.replaceAll('\\', '/').contains('/claude-code/'),
      ) &&
      args.contains(sessionId);
}

/// `codex app-server …` (directly or through `setsid`).
bool isCodexAppServer(String cmdline) {
  final args = cmdline.split('\x00');
  return args.any(
        (a) =>
            a == 'codex' ||
            a.endsWith('/codex') ||
            _program(a) == 'codex' ||
            _program(a) == 'codex.js',
      ) &&
      args.contains('app-server');
}

/// Ends (SIGTERM) the `claude` processes of [sessions] (id → pid) that are
/// still alive: left behind by a crash of the app. Returns the ids ended.
List<String> killOrphans(
  Map<String, int> sessions, {
  CmdlineReader read = readProcCmdline,
  bool Function(int pid)? kill,
}) {
  final ended = <String>[];
  for (final MapEntry(key: id, value: pid) in sessions.entries) {
    final cmd = read(pid);
    if (cmd == null || !isSessionProcess(cmd, id)) continue;
    try {
      if ((kill ?? _killWithGroup)(pid)) ended.add(id);
    } catch (e) {
      debugPrint('processo órfão $pid não encerrado — $e');
    }
  }
  return ended;
}

/// SIGTERM to the process and, when it led a group (the `codex
/// app-server`, SPEC-096 R15), to what it started.
bool _killWithGroup(int pid) {
  // Console programs ignore the polite taskkill on Windows: /F there.
  killProcessTreeSync(pid, force: Platform.isWindows);
  return Platform.isWindows || Process.killPid(pid);
}
