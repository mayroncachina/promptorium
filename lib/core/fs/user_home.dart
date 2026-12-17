import 'dart:io';

import 'package:path/path.dart' as p;

/// The user's home folder, the same on Linux and Windows (SPEC-127 R1).
///
/// Linux and macOS: `HOME`. Windows: `USERPROFILE`, then
/// `HOMEDRIVE` + `HOMEPATH`, then `HOME` — `HOME` is usually absent there
/// when the app is opened from Explorer, and the Claude Code CLI itself
/// uses `USERPROFILE` (`os.homedir()`), so `~/.claude` must resolve to the
/// same folder it does.
///
/// [env] and [windows] exist for tests; they default to the running
/// process. Returns null when nothing usable is set — never `''` or `/`.
String? homeDirOrNull({Map<String, String>? env, bool? windows}) {
  final e = env ?? Platform.environment;
  final win = windows ?? Platform.isWindows;
  String? ok(String? v) => (v == null || v.isEmpty || v == '/') ? null : v;
  if (!win) return ok(e['HOME']) ?? ok(e['USERPROFILE']);
  final drive = e['HOMEDRIVE'];
  final path = e['HOMEPATH'];
  final joined =
      (drive != null && drive.isNotEmpty && path != null && path.isNotEmpty)
      ? '$drive$path'
      : null;
  return ok(e['USERPROFILE']) ?? ok(joined) ?? ok(e['HOME']);
}

/// Like [homeDirOrNull], but throws a clear error instead of returning
/// null (SPEC-127 D2: the failure shows up here, not as a folder created
/// at the root of the disk).
String userHome({Map<String, String>? env, bool? windows}) {
  final h = homeDirOrNull(env: env, windows: windows);
  if (h == null) {
    throw StateError(
      'Pasta do usuário não encontrada: defina HOME (Linux) ou '
      'USERPROFILE (Windows).',
    );
  }
  return h;
}

/// Per-user cache folder for the app (SPEC-127 R6). Linux:
/// `$XDG_CACHE_HOME` or `~/.cache`; Windows: `%LOCALAPPDATA%`. Callers
/// append their own `promptorium/...` part, as before.
String userCacheDir({Map<String, String>? env, bool? windows}) {
  final e = env ?? Platform.environment;
  final win = windows ?? Platform.isWindows;
  if (win) {
    final local = e['LOCALAPPDATA'];
    if (local != null && local.isNotEmpty) return local;
  } else {
    final xdg = e['XDG_CACHE_HOME'];
    if (xdg != null && xdg.isNotEmpty) return xdg;
  }
  final home = homeDirOrNull(env: e, windows: win);
  final ctx = win ? p.windows : p.posix;
  return home == null
      ? ctx.join(Directory.systemTemp.path, '.cache')
      : ctx.join(home, win ? p.windows.join('AppData', 'Local') : '.cache');
}

/// Path context for local files: Windows rules on Windows, POSIX elsewhere.
p.Context localPath({bool? windows}) =>
    (windows ?? Platform.isWindows) ? p.windows : p.posix;

/// Whether two local paths name the same folder or file, ignoring `/` vs
/// `\`, trailing separators and (on Windows) letter case (SPEC-127 R4).
bool samePath(String a, String b, {bool? windows}) {
  final ctx = localPath(windows: windows);
  if (ctx.equals(ctx.normalize(a), ctx.normalize(b))) return true;
  final win = windows ?? Platform.isWindows;
  if (!win || !(a.contains('~') || b.contains('~'))) return false;
  return ctx.equals(longPath(a), longPath(b));
}

/// Whether [child] is inside [parent] (not equal to it), with the same
/// rules as [samePath].
bool pathWithin(String parent, String child, {bool? windows}) {
  final ctx = localPath(windows: windows);
  if (ctx.isWithin(ctx.normalize(parent), ctx.normalize(child))) return true;
  final win = windows ?? Platform.isWindows;
  if (!win || !(parent.contains('~') || child.contains('~'))) return false;
  return ctx.isWithin(longPath(parent), longPath(child));
}

/// Windows: [path] with its 8.3 short names (`C:\Users\RUNNER~1`, common in
/// `%TEMP%`) expanded to the long ones, the form git prints. The longest
/// existing prefix is resolved; the rest is kept. Elsewhere, or when nothing
/// exists, the normalized [path].
String longPath(String path) {
  final ctx = p.windows;
  var head = ctx.normalize(path);
  final tail = <String>[];
  while (true) {
    try {
      if (FileSystemEntity.typeSync(head) != FileSystemEntityType.notFound) {
        final real = Directory(head).resolveSymbolicLinksSync();
        return ctx.normalize(ctx.joinAll([real, ...tail.reversed]));
      }
    } on FileSystemException {
      // Not readable: try the parent.
    }
    final parent = ctx.dirname(head);
    if (parent == head) return ctx.normalize(path);
    tail.add(ctx.basename(head));
    head = parent;
  }
}

/// [child] relative to [parent] with `/` separators (for the git, the
/// database and the UI keys), or null when it is not inside [parent].
String? relativeWithin(String parent, String child, {bool? windows}) {
  final ctx = localPath(windows: windows);
  final par = ctx.normalize(parent);
  final ch = ctx.normalize(child);
  if (!ctx.isWithin(par, ch)) return null;
  return ctx.split(ctx.relative(ch, from: par)).join('/');
}

/// [path] relative to [root] with `/` (see [relativeWithin]); [path]
/// itself, unchanged, when it is not inside [root] or [root] is empty.
String relativeOrSelf(String? root, String path, {bool? windows}) {
  if (root == null || root.isEmpty || path.isEmpty) return path;
  return relativeWithin(root, path, windows: windows) ?? path;
}

/// A path the git (or another CLI) printed, with the separators of the
/// system: on Windows `C:/a/b` → `C:\a\b`; elsewhere unchanged, byte for
/// byte (SPEC-127 R5).
String nativePath(String path, {bool? windows}) =>
    (windows ?? Platform.isWindows) && path.isNotEmpty
    ? p.windows.normalize(path)
    : path;
