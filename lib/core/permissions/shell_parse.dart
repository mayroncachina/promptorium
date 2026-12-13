/// The shell reading of the permission classifier (SPEC-118 R3): splits a
/// command line in parts and a part in words. The hook script has the
/// same functions in Python (`split_shell`, `shell_words`…), compared by
/// `test/core/permissions/permission_parity_test.dart`; change both.
library;

import 'package:flutter/foundation.dart';

/// A simple command of a command line; [piped] = it reads the output of
/// the previous one (`… | sh`).
@immutable
class ShellSegment {
  const ShellSegment(this.text, {this.piped = false});

  final String text;
  final bool piped;

  @override
  bool operator ==(Object other) =>
      other is ShellSegment && other.text == text && other.piped == piped;

  @override
  int get hashCode => Object.hash(text, piped);

  @override
  String toString() => piped ? '| $text' : text;
}

final _heredoc = RegExp(
  r"(?<!<)<<(?!<)-?[ \t]*(?:'([^'\n]*)'|"
  '"([^"\\n]*)"'
  r'|\\?([A-Za-z0-9_]+))',
);

/// [cmd] without the bodies of its here-documents (a commit message in
/// `$(cat <<'EOF' … EOF)` is text, not commands).
String stripHeredocs(String cmd) {
  final out = <String>[];
  final pending = <String>[];
  for (final line in cmd.split('\n')) {
    if (pending.isNotEmpty) {
      if (line.trim() == pending.first) pending.removeAt(0);
      continue;
    }
    out.add(line);
    for (final m in _heredoc.allMatches(line)) {
      pending.add(m.group(1) ?? m.group(2) ?? m.group(3)!);
    }
  }
  return out.join('\n');
}

/// Index of the `)` closing the `(` at [k] (quotes respected); the length
/// of [s] when it is not closed.
int _matching(String s, int k) {
  var depth = 0;
  String? q;
  var i = k;
  while (i < s.length) {
    final c = s[i];
    if (q != null) {
      if (c == r'\' && q == '"') {
        i += 2;
        continue;
      }
      if (c == q) q = null;
    } else if (c == r'\') {
      i += 2;
      continue;
    } else if (c == "'" || c == '"') {
      q = c;
    } else if (c == '(') {
      depth++;
    } else if (c == ')') {
      depth--;
      if (depth == 0) return i;
    }
    i++;
  }
  return s.length;
}

/// The simple commands of [cmd]: split at `&&`, `||`, `;`, `|`, `&`, new
/// lines and parentheses outside quotes; the commands inside `$( )` and
/// backticks come right after the one that holds them (which keeps a
/// `$(…)` in their place).
List<ShellSegment> splitShell(String cmd) => _split(stripHeredocs(cmd));

List<ShellSegment> _split(String s) {
  final out = <ShellSegment>[];
  var buf = '';
  var subs = <ShellSegment>[];
  var piped = false;
  String? q;
  var i = 0;
  final n = s.length;

  void flush(bool nextPiped) {
    final t = buf.trim();
    if (t.isNotEmpty) out.add(ShellSegment(t, piped: piped));
    out.addAll(subs);
    buf = '';
    subs = [];
    piped = nextPiped;
  }

  while (i < n) {
    final c = s[i];
    if (q == "'") {
      buf += c;
      if (c == "'") q = null;
      i++;
      continue;
    }
    if (c == r'\' && i + 1 < n) {
      buf += s.substring(i, i + 2);
      i += 2;
      continue;
    }
    if (c == r'$' && s.startsWith(r'$((', i)) {
      final j = _matching(s, i + 1);
      buf += s.substring(i, j < n ? j + 1 : n);
      i = j + 1;
      continue;
    }
    if (c == r'$' && i + 1 < n && s[i + 1] == '(') {
      final j = _matching(s, i + 1);
      subs.addAll(_split(s.substring(i + 2, j)));
      buf += r'$(…)';
      i = j + 1;
      continue;
    }
    if (c == '`') {
      var j = s.indexOf('`', i + 1);
      if (j < 0) j = n;
      subs.addAll(_split(s.substring(i + 1, j)));
      buf += '`…`';
      i = j + 1;
      continue;
    }
    if (q == '"') {
      buf += c;
      if (c == '"') q = null;
      i++;
      continue;
    }
    if (c == "'" || c == '"') {
      q = c;
      buf += c;
      i++;
      continue;
    }
    if (s.startsWith('&&', i) || s.startsWith('||', i)) {
      flush(false);
      i += 2;
      continue;
    }
    if (c == ';' || c == '\n' || c == '(' || c == ')') {
      flush(false);
      i++;
      continue;
    }
    if (c == '|') {
      flush(true);
      i++;
      continue;
    }
    if (c == '&') {
      if (buf.endsWith('>') || s.startsWith('>', i + 1)) {
        buf += c;
        i++;
        continue;
      }
      flush(false);
      i++;
      continue;
    }
    buf += c;
    i++;
  }
  flush(false);
  return out;
}

/// The words of a simple command, quotes removed.
List<String> shellWords(String s) {
  final words = <String>[];
  var cur = '';
  var has = false;
  String? q;
  var i = 0;
  final n = s.length;
  while (i < n) {
    final c = s[i];
    if (q == "'") {
      if (c == "'") {
        q = null;
      } else {
        cur += c;
      }
      i++;
      continue;
    }
    if (q == '"') {
      if (c == r'\' && i + 1 < n && r'"\$`'.contains(s[i + 1])) {
        cur += s[i + 1];
        i += 2;
        continue;
      }
      if (c == '"') {
        q = null;
      } else {
        cur += c;
      }
      i++;
      continue;
    }
    if (c == r'\' && i + 1 < n) {
      cur += s[i + 1];
      has = true;
      i += 2;
      continue;
    }
    if (c == "'" || c == '"') {
      q = c;
      has = true;
      i++;
      continue;
    }
    if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
      if (has) words.add(cur);
      cur = '';
      has = false;
      i++;
      continue;
    }
    cur += c;
    has = true;
    i++;
  }
  if (has) words.add(cur);
  return words;
}

final _assign = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=');

/// [words] without what does not change the command (`FOO=1`, `env`,
/// `time`, `nohup`, `timeout 10`), the program by its name
/// (`/usr/bin/git` → `git`) and the global options of `git` (`-C <dir>`,
/// `-c k=v`, `--no-pager`…). Returns the words and the `-C` folder.
(List<String>, String?) normalizeWords(List<String> words) {
  var w = [...words];
  while (w.length > 1) {
    if (_assign.hasMatch(w[0]) ||
        w[0] == 'env' ||
        w[0] == 'time' ||
        w[0] == 'nohup') {
      w = w.sublist(1);
      continue;
    }
    if (w[0] == 'timeout' && w.length > 2) {
      w = w.sublist(2);
      continue;
    }
    break;
  }
  if (w.isNotEmpty) {
    final base = w[0].substring(w[0].lastIndexOf('/') + 1);
    if (base.isNotEmpty) w[0] = base;
  }
  String? gitDir;
  if (w.isNotEmpty && w[0] == 'git') {
    var i = 1;
    while (i < w.length) {
      final a = w[i];
      if (a == '-C' && i + 1 < w.length) {
        gitDir = w[i + 1];
        i += 2;
      } else if (a == '-c' && i + 1 < w.length) {
        i += 2;
      } else if (const [
            '--no-pager',
            '-P',
            '--paginate',
            '-p',
            '--no-optional-locks',
            '--bare',
          ].contains(a) ||
          a.startsWith('--git-dir=') ||
          a.startsWith('--work-tree=') ||
          a.startsWith('--namespace=')) {
        i++;
      } else {
        break;
      }
    }
    w = ['git', ...w.sublist(i)];
  }
  return (w, gitDir);
}

/// The script of `sh -c '…'`, `bash -lc "…"`, `zsh -c …`; null otherwise.
String? shellScript(List<String> w) {
  if (w.isEmpty || !const ['sh', 'bash', 'zsh', 'dash'].contains(w[0])) {
    return null;
  }
  var i = 1;
  while (i < w.length && w[i].startsWith('-')) {
    if (!w[i].startsWith('--') && w[i].contains('c')) {
      return i + 1 < w.length ? w[i + 1] : null;
    }
    i++;
  }
  return null;
}

/// [p] as an absolute normalized path: `~` and `$HOME` are [home], a
/// relative path is under [cwd], `.` and `..` resolved.
String resolvePath(String p, String cwd, String home) {
  var s = p;
  if (s == '~' || s.startsWith('~/')) {
    s = home + s.substring(1);
  } else if (s == r'$HOME' || s.startsWith(r'$HOME/')) {
    s = home + s.substring(5);
  } else if (s == r'${HOME}' || s.startsWith(r'${HOME}/')) {
    s = home + s.substring(7);
  }
  if (!s.startsWith('/')) s = '$cwd/$s';
  final segs = <String>[];
  for (final part in s.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (segs.isNotEmpty) segs.removeLast();
      continue;
    }
    segs.add(part);
  }
  return '/${segs.join('/')}';
}

/// Whether [path] is [dir] or under it (both resolved).
bool isInside(String path, String dir) =>
    dir == '/' || path == dir || path.startsWith('$dir/');

final _redirect = RegExp(r'^[0-9&]*(>>|>\||>|<<<|<<-?|<)(.*)$');

/// The arguments of [w] (after the program) without the redirections,
/// the files written by `>`/`>>` and the files read by `<`.
(List<String>, List<String>, List<String>) splitRedirects(List<String> w) {
  final args = <String>[];
  final writes = <String>[];
  final reads = <String>[];
  var i = 1;
  while (i < w.length) {
    final t = w[i];
    final m = _redirect.firstMatch(t);
    if (m != null) {
      final op = m.group(1)!;
      var rest = m.group(2)!;
      if (rest.isEmpty && i + 1 < w.length) {
        rest = w[i + 1];
        i++;
      }
      if (op.startsWith('>') && rest.isNotEmpty && !rest.startsWith('&')) {
        writes.add(rest);
      } else if (op == '<' && rest.isNotEmpty) {
        reads.add(rest);
      }
      i++;
      continue;
    }
    args.add(t);
    i++;
  }
  return (args, writes, reads);
}

/// Python's `shlex.join` (the argv of a Codex `shell` call as a line).
String shlexJoin(List<String> args) => args.map(_shlexQuote).join(' ');

final _shlexSafe = RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$');

String _shlexQuote(String s) {
  if (s.isEmpty) return "''";
  if (_shlexSafe.hasMatch(s)) return s;
  return "'${s.replaceAll("'", "'\"'\"'")}'";
}

/// The command line of a shell tool call: a string (Claude, Codex `cmd`)
/// or an argv (Codex `shell`), where `bash -lc <script>` is the script.
/// Same as `shell_command` of the hook script.
String shellCommandOf(Map<String, dynamic> input) {
  final c = input['command'] ?? input['cmd'];
  if (c is List) {
    final args = [for (final a in c) '$a'];
    if (args.length >= 3) {
      final base = args[0].substring(args[0].lastIndexOf('/') + 1);
      if (const ['bash', 'sh', 'zsh'].contains(base) &&
          (args[1] == '-c' || args[1] == '-lc')) {
        return args[2];
      }
    }
    return shlexJoin(args);
  }
  return c == null ? '' : '$c';
}

/// `/usr/bin/zsh -lc 'rm -rf ~'` → `rm -rf ~`; anything else unchanged.
String unwrapShellCommand(String cmd) {
  final m = RegExp(r'^\S*\b(?:ba|z)?sh\s+-l?c\s+([\s\S]+)$')
      .firstMatch(cmd.trim());
  if (m == null) return cmd;
  final rest = m.group(1)!.trim();
  if (rest.length >= 2 && rest.startsWith("'") && rest.endsWith("'")) {
    return rest.substring(1, rest.length - 1).replaceAll("'\\''", "'");
  }
  if (rest.length >= 2 && rest.startsWith('"') && rest.endsWith('"')) {
    return rest
        .substring(1, rest.length - 1)
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\');
  }
  return rest;
}

/// The command a person reads (SPEC-126 E2E, M5): the line of
/// [shellCommandOf] without the login shell the Codex wraps it in
/// (`/usr/bin/zsh -lc '…'`).
String shownShellCommandOf(Map<String, dynamic> input) =>
    unwrapShellCommand(shellCommandOf(input));
