import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// The platform layer for processes (SPEC-128 D1): finding executables,
/// the shell of the project commands, starting a process in its own group
/// and ending a whole process tree. Linux keeps the exact behaviour it had
/// (`setsid`, `kill -- -pgid`, `bash -c`); Windows gets its equivalents.
/// Everything takes [windows] and an environment so tests can fake the
/// platform.

bool _win(bool? windows) => windows ?? Platform.isWindows;

/// Where [name] is on the PATH, or null (SPEC-128 R1). Pure Dart, no
/// `which`/`where` (the output of `where` comes in the console code page).
/// On Windows it tries the extensions of `PATHEXT` (`.exe`, `.cmd`,
/// `.bat`…) in order, and a [name] with a folder is checked as is.
String? findExecutable(
  String name, {
  Map<String, String>? environment,
  bool? windows,
  bool Function(String path)? exists,
}) {
  final env = environment ?? Platform.environment;
  final win = _win(windows);
  final ctx = win ? p.windows : p.posix;
  final isFile = exists ?? (String f) => File(f).existsSync();
  final exts = win
      ? (env['PATHEXT'] ?? env['Pathext'] ?? '.COM;.EXE;.BAT;.CMD')
            .split(';')
            .where((e) => e.isNotEmpty)
            .map((e) => e.toLowerCase())
            .toList()
      : const <String>[''];
  Iterable<String> variants(String base) sync* {
    if (!win) {
      yield base;
      return;
    }
    final hasExt = exts.contains(ctx.extension(base).toLowerCase());
    if (hasExt) yield base;
    for (final e in exts) {
      yield '$base$e';
    }
  }

  if (name.contains('/') || (win && name.contains(r'\'))) {
    for (final v in variants(name)) {
      if (isFile(v)) return v;
    }
    return null;
  }
  final path = env['PATH'] ?? env['Path'] ?? '';
  for (final dir in path.split(win ? ';' : ':')) {
    if (dir.isEmpty) continue;
    for (final v in variants(ctx.join(dir, name))) {
      if (isFile(v)) return v;
    }
  }
  return null;
}

/// How to start a CLI: [executable] plus [prefix] arguments that go before
/// the CLI's own.
typedef CliCommand = ({String executable, List<String> prefix});

/// On Windows, a CLI installed by npm is a `.cmd` shim. Started directly,
/// its arguments go through the rules of `cmd.exe` (`%VAR%` is expanded, a
/// line break ends the command, `^` disappears), which breaks long prompts
/// (SPEC-128 R3). This reads the shim and returns `node <script.js>`
/// instead; null when [path] is not such a shim.
CliCommand? npmShimTarget(
  String path, {
  String Function(String path)? read,
  bool Function(String path)? exists,
  Map<String, String>? environment,
}) {
  final lower = path.toLowerCase();
  if (!lower.endsWith('.cmd') && !lower.endsWith('.bat')) return null;
  final String text;
  try {
    text = (read ?? (f) => File(f).readAsStringSync())(path);
  } on Object {
    return null;
  }
  final m = RegExp(
    r'"%(?:~dp0|dp0%)\\?([^"%]+\.(?:js|cjs|mjs))"',
    caseSensitive: false,
  ).firstMatch(text);
  if (m == null) return null;
  final dir = p.windows.dirname(path);
  final script = p.windows.join(dir, m[1]!.replaceAll('/', r'\'));
  final isFile = exists ?? (String f) => File(f).existsSync();
  if (!isFile(script)) return null;
  final local = p.windows.join(dir, 'node.exe');
  final node = isFile(local)
      ? local
      : findExecutable(
          'node',
          environment: environment,
          windows: true,
          exists: exists,
        );
  if (node == null) return null;
  return (executable: node, prefix: [script]);
}

/// [executable] ready for `Process.start` without a shell: on Windows the
/// name is resolved on the PATH (with `PATHEXT`) and an npm `.cmd` becomes
/// `node <script>`; elsewhere it is returned as is.
CliCommand cliCommand(
  String executable, {
  Map<String, String>? environment,
  bool? windows,
}) {
  if (!_win(windows)) return (executable: executable, prefix: const []);
  // The PATH of the app does not change while it runs: resolve each name
  // once (git is started hundreds of times).
  if (environment == null && windows == null) {
    final hit = _cliCache[executable];
    if (hit != null) return hit;
    final r = _resolveCli(executable, null);
    // A name not found is not kept: it may be installed while the app runs.
    if (r.executable != executable) _cliCache[executable] = r;
    return r;
  }
  return _resolveCli(executable, environment);
}

final _cliCache = <String, CliCommand>{};

CliCommand _resolveCli(String executable, Map<String, String>? environment) {
  final found =
      findExecutable(executable, environment: environment, windows: true) ??
      executable;
  return npmShimTarget(found, environment: environment) ??
      (executable: found, prefix: const []);
}

/// The shell that runs the project commands (gates, `testes:`, scripts of
/// the worktree, the dev server) (SPEC-128 R4).
typedef PlatformShell = ({String executable, List<String> args, String label});

/// Linux: `bash -c`. Windows: the Git Bash of the installed Git (found from
/// `git.exe` on the PATH), else `cmd.exe /d /s /c`. Never the `bash` of the
/// PATH on Windows: with WSL it is `System32\bash.exe` and the command
/// would run inside the Linux of the WSL.
PlatformShell platformShell({
  Map<String, String>? environment,
  bool? windows,
  bool Function(String path)? exists,
}) {
  if (!_win(windows)) {
    return (executable: 'bash', args: const ['-c'], label: 'bash');
  }
  final bash = gitBashPath(environment: environment, exists: exists);
  if (bash != null) {
    return (executable: bash, args: const ['-c'], label: 'Git Bash');
  }
  final env = environment ?? Platform.environment;
  final comspec = env['ComSpec'] ?? env['COMSPEC'] ?? 'cmd.exe';
  return (executable: comspec, args: const ['/d', '/s', '/c'], label: 'cmd');
}

/// `<Git>\bin\bash.exe` of the Git for Windows whose `git.exe` is on the
/// PATH (`<Git>\cmd\git.exe`, `<Git>\bin\git.exe` or
/// `<Git>\mingw64\bin\git.exe`), or the default install folders.
String? gitBashPath({
  Map<String, String>? environment,
  bool Function(String path)? exists,
}) {
  final env = environment ?? Platform.environment;
  final isFile = exists ?? (String f) => File(f).existsSync();
  final roots = <String>[];
  final git = findExecutable(
    'git',
    environment: env,
    windows: true,
    exists: isFile,
  );
  if (git != null) {
    var dir = p.windows.dirname(git);
    for (var i = 0; i < 3; i++) {
      dir = p.windows.dirname(dir);
      roots.add(dir);
    }
  }
  for (final k in const ['ProgramFiles', 'ProgramW6432', 'LOCALAPPDATA']) {
    final base = env[k];
    if (base == null || base.isEmpty) continue;
    roots.add(
      k == 'LOCALAPPDATA'
          ? p.windows.join(base, 'Programs', 'Git')
          : p.windows.join(base, 'Git'),
    );
  }
  for (final r in roots) {
    final bash = p.windows.join(r, 'bin', 'bash.exe');
    if (isFile(bash)) return bash;
  }
  return null;
}

/// Starts [executable] leading its own process group where the system
/// has one (Linux: `setsid`), so [killProcessTree] reaches what it started.
/// Returns the process and whether it leads a group.
Future<(Process, bool)> startInOwnGroup(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
  bool? windows,
}) async {
  if (!_win(windows)) {
    try {
      final proc = await Process.start(
        'setsid',
        [executable, ...args],
        workingDirectory: workingDirectory,
        environment: environment,
        includeParentEnvironment: includeParentEnvironment,
      );
      return (proc, true);
    } on ProcessException {
      // No setsid: a plain start below.
    }
  }
  final proc = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
  );
  return (proc, _win(windows));
}

/// Ends [pid] and what it started (SPEC-128 R6). Linux: the signal to the
/// whole group (`kill -<sig> -- -<pid>`, the pid leads it); Windows:
/// `taskkill /PID <pid> /T`, with `/F` when [force]. Never throws.
Future<void> killProcessTree(
  int pid, {
  bool force = false,
  bool? windows,
}) async {
  try {
    if (_win(windows)) {
      await Process.run('taskkill', [
        '/PID',
        '$pid',
        '/T',
        if (force) '/F',
      ]);
    } else {
      await Process.run('kill', [
        force ? '-KILL' : '-TERM',
        '--',
        '-$pid',
      ]);
    }
  } on Object {
    // Already gone, or no tool to end it.
  }
}

/// Synchronous [killProcessTree] (for shutdown hooks).
void killProcessTreeSync(int pid, {bool force = false, bool? windows}) {
  try {
    if (_win(windows)) {
      Process.runSync('taskkill', ['/PID', '$pid', '/T', if (force) '/F']);
    } else {
      Process.runSync('kill', [
        '-s',
        force ? 'KILL' : 'TERM',
        '--',
        '-$pid',
      ]);
    }
  } on Object {
    // Already gone.
  }
}

/// Whether [dir] can be written: creates and deletes a probe file, on both
/// systems (SPEC-128 R7a; `test -w` does not exist on Windows).
Future<bool> isWritableDir(String dir) async {
  final probe = File(
    p.join(dir, '.promptorium-w-${DateTime.now().microsecondsSinceEpoch}'),
  );
  try {
    await probe.writeAsString('');
    await probe.delete();
    return true;
  } on FileSystemException {
    return false;
  }
}

/// `chmod <mode> <files>` outside Windows (SPEC-128 R8); on Windows the
/// files keep the ACL of the folder (the user's profile).
Future<ProcessResult?> chmodUnlessWindows(
  String mode,
  List<String> files, {
  bool? windows,
}) async {
  if (_win(windows) || files.isEmpty) return null;
  return Process.run('chmod', [mode, ...files]);
}

/// `Process.start` of a CLI through [cliCommand] (SPEC-128 R3): on Linux
/// exactly `Process.start(executable, args)`; on Windows an npm `.cmd`
/// starts as `node <script>`, so no argument goes through `cmd.exe`.
Future<Process> startCli(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
  bool includeParentEnvironment = true,
}) {
  final cli = cliCommand(executable, environment: environment);
  return Process.start(
    cli.executable,
    [...cli.prefix, ...args],
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: includeParentEnvironment,
  );
}

/// The command that installs [tool] on this system (SPEC-132 R3): `winget`
/// on Windows, `apt` on Linux. Tools: git, gh, glab, python. Null for an
/// unknown tool.
String? installCommand(String tool, {bool? windows}) => _win(windows)
    ? switch (tool) {
        'git' => 'winget install Git.Git',
        'gh' => 'winget install GitHub.cli',
        'glab' => 'winget install GLab.GLab',
        'python' => 'winget install Python.Python.3.12',
        _ => null,
      }
    : switch (tool) {
        'git' => 'sudo apt install git',
        'gh' => 'sudo apt install gh',
        'glab' => 'sudo apt install glab',
        'python' => 'sudo apt install python3',
        _ => null,
      };

/// Where Chrome and Edge are installed on Windows (SPEC-139 R1), in order:
/// Chrome per machine, per user, then Edge (it comes with Windows and
/// speaks the same DevTools protocol).
List<String> windowsBrowserCandidates(Map<String, String> env) {
  final ctx = p.windows;
  final pf = env['ProgramFiles'] ?? env['PROGRAMFILES'];
  final pf86 = env['ProgramFiles(x86)'] ?? env['PROGRAMFILES(X86)'];
  final local = env['LOCALAPPDATA'];
  return [
    for (final base in [pf, pf86, local])
      if (base != null && base.isNotEmpty)
        ctx.join(base, 'Google', 'Chrome', 'Application', 'chrome.exe'),
    for (final base in [pf86, pf])
      if (base != null && base.isNotEmpty)
        ctx.join(base, 'Microsoft', 'Edge', 'Application', 'msedge.exe'),
  ];
}

/// The path in `reg query "...\App Paths\<exe>" /ve` output (null = none).
String? parseRegDefault(String out) {
  for (final line in out.split(RegExp(r'\r?\n'))) {
    final m = RegExp(r'^\s*\(.*?\)\s+REG_(?:EXPAND_)?SZ\s+(.+?)\s*$')
        .firstMatch(line);
    if (m != null) return m.group(1)!.replaceAll('"', '');
  }
  return null;
}

/// Chrome or Edge on Windows: PATH, default folders, then the registry
/// (`App Paths`). Null when none is installed.
Future<String?> findWindowsBrowser({
  Map<String, String>? environment,
  bool Function(String path)? exists,
  Future<ProcessResult> Function(String exe, List<String> args)? run,
}) async {
  final env = environment ?? Platform.environment;
  final isFile = exists ?? (String f) => File(f).existsSync();
  for (final name in ['chrome', 'msedge']) {
    final hit = findExecutable(
      name,
      environment: env,
      windows: true,
      exists: isFile,
    );
    if (hit != null) return hit;
  }
  for (final c in windowsBrowserCandidates(env)) {
    if (isFile(c)) return c;
  }
  final runner = run ?? Process.run;
  for (final exe in ['chrome.exe', 'msedge.exe']) {
    for (final hive in ['HKCU', 'HKLM']) {
      try {
        final r = await runner('reg', [
          'query',
          '$hive\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\$exe',
          '/ve',
        ]);
        if (r.exitCode != 0) continue;
        final path = parseRegDefault('${r.stdout}');
        if (path != null && isFile(path)) return path;
      } catch (_) {
        // No `reg`: nothing else to try.
      }
    }
  }
  return null;
}

/// Whether nobody listens on [port] of the loopback (SPEC-139 R3): free on
/// 127.0.0.1 and on ::1 (Vite and Next listen only on ::1 on Windows).
/// Without IPv6, the IPv4 answer decides.
Future<bool> loopbackPortFree(int port) async {
  try {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await s.close();
  } catch (_) {
    return false;
  }
  try {
    final c = await Socket.connect(
      InternetAddress.loopbackIPv6,
      port,
      timeout: const Duration(milliseconds: 300),
    );
    c.destroy();
    return false;
  } catch (_) {
    // Refused, or no IPv6: nobody there.
    return true;
  }
}

/// What a PTY starts (SPEC-140 R1, R2): the whole environment of the app
/// plus [extra] (flutter_pty alone keeps only HOME, PATH and a few), and on
/// Windows the executable resolved by [cliCommand]; a `.cmd`/`.bat` that is
/// not an npm shim runs through `cmd.exe /d /c`.
typedef PtyCommand = ({
  String executable,
  List<String> args,
  Map<String, String> environment,
});

PtyCommand ptyCommand(
  String executable,
  List<String> args, {
  Map<String, String>? extra,
  Map<String, String>? base,
  bool? windows,
}) {
  final env = {...base ?? Platform.environment, ...?extra};
  if (!_win(windows)) {
    return (executable: executable, args: args, environment: env);
  }
  final cli = cliCommand(
    executable,
    environment: windows == null ? null : env,
    windows: windows,
  );
  final ext = p.windows.extension(cli.executable).toLowerCase();
  if (cli.prefix.isEmpty && (ext == '.cmd' || ext == '.bat')) {
    return (
      executable: env['ComSpec'] ?? env['COMSPEC'] ?? 'cmd.exe',
      args: ['/d', '/c', cli.executable, ...args],
      environment: env,
    );
  }
  return (
    executable: cli.executable,
    args: [...cli.prefix, ...args],
    environment: env,
  );
}

/// `Process.run` of a CLI through [cliCommand] (see [startCli]).
Future<ProcessResult> runCli(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
  Encoding? stdoutEncoding = systemEncoding,
  Encoding? stderrEncoding = systemEncoding,
}) {
  final cli = cliCommand(executable, environment: environment);
  return Process.run(
    cli.executable,
    [...cli.prefix, ...args],
    workingDirectory: workingDirectory,
    environment: environment,
    stdoutEncoding: stdoutEncoding,
    stderrEncoding: stderrEncoding,
  );
}

/// [path] quoted for a command of [platformShell] (SPEC-128 R4a): single
/// quotes for bash and Git Bash (on Windows with `/`, which both Git Bash
/// and the Windows programs accept); double quotes for `cmd`.
String quotePathForShell(String path, {PlatformShell? shell, bool? windows}) {
  final sh = shell ?? platformShell(windows: windows);
  if (sh.label == 'cmd') return '"$path"';
  final p = _win(windows) ? path.replaceAll(r'\', '/') : path;
  return "'${p.replaceAll("'", r"'\''")}'";
}

/// Where the Windows installers put [name] (SPEC-128 R2): the native
/// installer (`~\.local\bin\<name>.exe`), winget's links and npm's global
/// folder. Empty elsewhere.
List<String> windowsCliCandidates(
  String name, {
  Map<String, String>? environment,
  bool? windows,
}) {
  if (!_win(windows)) return const [];
  final env = environment ?? Platform.environment;
  String? at(String key, List<String> parts) {
    final base = env[key];
    return base == null || base.isEmpty ? null : p.windows.joinAll([base, ...parts]);
  }

  return [
    ?at('USERPROFILE', ['.local', 'bin', '$name.exe']),
    ?at('LOCALAPPDATA', ['Microsoft', 'WinGet', 'Links', '$name.exe']),
    ?at('APPDATA', ['npm', '$name.cmd']),
  ];
}

/// The program that opens a URL, a file or a folder with the system's
/// default app (SPEC-129 R1): `xdg-open` on Linux; on Windows
/// `rundll32 url.dll,FileProtocolHandler`, which takes URLs, files and
/// folders and goes through no shell (a `&` in a URL stays in it).
String get systemOpener => Platform.isWindows ? 'rundll32' : 'xdg-open';

/// The arguments of [systemOpener] for [target].
List<String> openArgs(String target) => Platform.isWindows
    ? ['url.dll,FileProtocolHandler', target]
    : [target];

/// Opens [target] with the system's default app; never throws.
Future<void> openExternal(String target) async {
  try {
    await Process.run(systemOpener, openArgs(target));
  } on Object catch (e) {
    stderr.writeln('$systemOpener $target: $e');
  }
}
