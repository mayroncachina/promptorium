// SPEC-117 R2 · Os arquivos de um escopo do bug finder.
//
// Repositório e pasta saem do `git ls-files` (respeita o `.gitignore`);
// "desde" sai do `git diff --name-only <ref>...HEAD`; a spec, dos arquivos
// tocados pelos commits que citam o id dela (`git log --grep`). Depois sai o
// que casa com `bugs.ignorar` e o que não é texto.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/git/git_service.dart';
import '../../core/secrets/secret_rules.dart' show secretGlob;
import '../project/project_config.dart' show BugsConfig;
import 'bug_contract.dart';

/// Padrão de `bugs.ignorar` (R2): arquivos gerados e pastas de terceiros.
const defaultBugIgnore = BugsConfig.defaultIgnore;

/// Acima disto um arquivo não entra (provavelmente gerado ou dado).
const bugMaxFileBytes = 512 * 1024;

/// Um arquivo do escopo e as linhas dele.
typedef BugScopeFile = ({String path, int lines});

/// Os arquivos de um escopo (R2).
@immutable
class BugScopeFiles {
  const BugScopeFiles(this.files);

  final List<BugScopeFile> files;

  int get lines => files.fold(0, (a, f) => a + f.lines);
  List<String> get paths => [for (final f in files) f.path];
  bool get isEmpty => files.isEmpty;
}

/// Whether [path] (relative, `/`) matches one of [globs] of `bugs.ignorar`:
/// `pasta/` ignores the folder at any depth; a glob without `/` matches the
/// base name; the rest matches the whole path (`**` crosses folders).
bool bugIgnored(String path, List<String> globs) {
  final p = path.replaceAll('\\', '/');
  final segments = p.split('/');
  final base = segments.last;
  for (final raw in globs) {
    final g = raw.trim();
    if (g.isEmpty) continue;
    if (g.endsWith('/')) {
      final dir = g.substring(0, g.length - 1).replaceFirst(RegExp('^/'), '');
      if (dir.isEmpty) continue;
      if (dir.contains('/')) {
        if (p.startsWith('$dir/')) return true;
      } else if (segments.sublist(0, segments.length - 1).contains(dir)) {
        return true;
      }
      continue;
    }
    final m = secretGlob(g);
    if (RegExp(m.re).hasMatch(m.base ? base : p)) return true;
  }
  return false;
}

/// Lista os arquivos de [scope] em [repoRoot], sem os de [ignore] (R2).
Future<BugScopeFiles> resolveBugScope(
  String repoRoot,
  BugScope scope, {
  List<String> ignore = defaultBugIgnore,
  GitService? git,
}) async {
  final g = git ?? GitService(repoRoot);
  List<String> lines(String out) => const LineSplitter()
      .convert(out)
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  final List<String> names;
  switch (scope.kind) {
    case BugScopeKind.repository:
      names = lines(
        await g.git(['ls-files', '--cached', '--others', '--exclude-standard']),
      );
    case BugScopeKind.folder:
      final dir = _cleanFolder(scope.value ?? '');
      names = lines(
        await g.git([
          'ls-files',
          '--cached',
          '--others',
          '--exclude-standard',
          '--',
          dir.isEmpty ? '.' : dir,
        ]),
      );
    case BugScopeKind.since:
      final ref = scope.value ?? '';
      if (ref.isEmpty || ref.startsWith('-')) {
        throw GitException('referência inválida: "$ref"');
      }
      // `a..b` (the schedule after a merge, R21): exactly that range.
      names = lines(
        await g.git([
          'diff',
          '--name-only',
          ref.contains('..') ? ref : '$ref...HEAD',
        ]),
      );
    case BugScopeKind.spec:
      final id = scope.value ?? '';
      if (id.isEmpty || id.startsWith('-')) {
        throw GitException('spec inválida: "$id"');
      }
      names = lines(
        await g.git([
          'log',
          '--name-only',
          '--format=',
          '--fixed-strings',
          '--regexp-ignore-case',
          '--grep=$id',
        ]),
      );
  }
  final seen = <String>{};
  final out = <BugScopeFile>[];
  for (final n in names) {
    final path = n.replaceAll('\\', '/');
    if (!seen.add(path) || bugIgnored(path, ignore)) continue;
    final count = await _countLines(File('$repoRoot/$path'));
    if (count == null) continue;
    out.add((path: path, lines: count));
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return BugScopeFiles(out);
}

String _cleanFolder(String f) {
  var d = f.trim().replaceAll('\\', '/');
  while (d.startsWith('./')) {
    d = d.substring(2);
  }
  while (d.endsWith('/')) {
    d = d.substring(0, d.length - 1);
  }
  if (d.startsWith('/') || d.split('/').contains('..') || d.startsWith('-')) {
    throw GitException('pasta inválida: "$f"');
  }
  return d;
}

/// Lines of a text file; null when it is missing (deleted after the ref),
/// too big or binary.
Future<int?> _countLines(File f) async {
  try {
    final stat = await f.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    if (stat.size > bugMaxFileBytes) return null;
    final bytes = await f.readAsBytes();
    final head = bytes.length > 8000 ? bytes.sublist(0, 8000) : bytes;
    if (head.contains(0)) return null;
    if (bytes.isEmpty) return 0;
    var n = 0;
    for (final b in bytes) {
      if (b == 10) n++;
    }
    return bytes.last == 10 ? n : n + 1;
  } on FileSystemException {
    return null;
  }
}

/// Up to [max] lines around [start]–[end] of [repoRoot]/[file] (R10):
/// the snippet and its first line. Empty when the file cannot be read.
Future<({String text, int start})> readBugSnippet(
  String repoRoot,
  String file, {
  required int start,
  required int end,
  int max = 15,
}) async {
  try {
    final all = await File('$repoRoot/$file').readAsLines();
    if (all.isEmpty) return (text: '', start: 1);
    var s = start.clamp(1, all.length);
    var e = end.clamp(s, all.length);
    if (e - s + 1 > max) e = s + max - 1;
    final extra = max - (e - s + 1);
    var from = s - (extra / 2).ceil();
    var to = e + extra ~/ 2;
    if (from < 1) {
      to += 1 - from;
      from = 1;
    }
    if (to > all.length) {
      from -= to - all.length;
      to = all.length;
    }
    from = from.clamp(1, all.length);
    return (text: all.sublist(from - 1, to).join('\n'), start: from);
  } on FileSystemException {
    return (text: '', start: start < 1 ? 1 : start);
  } on FormatException {
    return (text: '', start: start < 1 ? 1 : start);
  }
}
