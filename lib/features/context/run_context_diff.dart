import 'package:flutter/foundation.dart';

import '../../core/git/git_service.dart';
import '../../data/repos/run_contexts_repo.dart';
import 'run_context.dart';
import 'run_context_collector.dart';

/// What happened to an item between two records (SPEC-121 R12).
enum RunContextChangeKind {
  /// Only in the later record ("nova").
  added,

  /// Only in the earlier one ("saiu").
  removed,

  /// In both, with a different hash or metadata.
  changed,
}

/// One field that differs in a [RunContextChangeKind.changed] item.
@immutable
class RunContextFieldChange {
  const RunContextFieldChange(this.field, this.before, this.after);

  /// `hash`, `linhas`, `tamanho`, `valor`, `caminho` or the attr key.
  final String field;
  final String? before;
  final String? after;

  @override
  bool operator ==(Object other) =>
      other is RunContextFieldChange &&
      other.field == field &&
      other.before == before &&
      other.after == after;

  @override
  int get hashCode => Object.hash(field, before, after);

  @override
  String toString() => '$field: $before → $after';
}

/// An item that differs between two records, with before and after.
@immutable
class RunContextChange {
  const RunContextChange({
    required this.kind,
    this.before,
    this.after,
    this.fields = const [],
  }) : assert(before != null || after != null);

  final RunContextChangeKind kind;
  final RunContextItem? before;
  final RunContextItem? after;

  /// What differs, for [RunContextChangeKind.changed].
  final List<RunContextFieldChange> fields;

  RunContextItem get item => (after ?? before)!;
  RunContextGroup get group => item.group;
  String get key => item.key;
  String get label => item.label;

  /// The file content changed (hash), so "Ver diff" applies (R13).
  bool get contentChanged => fields.any((f) => f.field == _Fields.hash);

  /// Can offer "Ver diff": a file of the record whose content changed, or
  /// that came or went (the other side is empty).
  bool get canShowFileDiff =>
      item.path != null &&
      (contentChanged || kind != RunContextChangeKind.changed);

  /// "AGENTS.md: a3f9… → 71c2…, 212 → 180 linhas" / "flutter-dev: saiu".
  String get text {
    switch (kind) {
      case RunContextChangeKind.added:
        final v = item.summary;
        return '$label: ${v == null ? 'nova' : 'nova ($v)'}';
      case RunContextChangeKind.removed:
        return '$label: saiu';
      case RunContextChangeKind.changed:
        return '$label: ${fields.map(_fieldText).join(', ')}';
    }
  }

  /// "AGENTS.md" / "modelo (sonnet → opus)": the piece of the R14 line.
  String get shortText {
    if (group == RunContextGroup.execution &&
        kind == RunContextChangeKind.changed) {
      final v = fields.where((f) => f.field == _Fields.value).firstOrNull;
      if (v != null) return '$label (${v.before ?? '—'} → ${v.after ?? '—'})';
    }
    if (group == RunContextGroup.skills) {
      final on = fields
          .where((f) => f.field == RunContextAttrs.enabled)
          .firstOrNull;
      if (on != null) {
        return '$label ${on.after == 'nao' ? 'desligada' : 'ligada'}';
      }
      if (kind == RunContextChangeKind.removed) return '$label saiu';
      if (kind == RunContextChangeKind.added) return '$label entrou';
    }
    return label;
  }

  @override
  String toString() => text;
}

String _short(String? h) =>
    h == null ? '—' : (h.length <= 4 ? h : '${h.substring(0, 4)}…');

String _fieldText(RunContextFieldChange f) => switch (f.field) {
  _Fields.hash => '${_short(f.before)} → ${_short(f.after)}',
  _Fields.lines => '${f.before ?? '—'} → ${f.after ?? '—'} linhas',
  _Fields.size => '${f.before ?? '—'} → ${f.after ?? '—'} bytes',
  _Fields.value => '${f.before ?? '—'} → ${f.after ?? '—'}',
  RunContextAttrs.enabled => f.after == 'nao' ? 'desligada' : 'ligada',
  _ => '${f.field} ${f.before ?? '—'} → ${f.after ?? '—'}',
};

abstract final class _Fields {
  static const hash = 'hash';
  static const lines = 'linhas';
  static const size = 'tamanho';
  static const value = 'valor';
  static const path = 'caminho';
}

/// Attrs that change without the context changing: the HEAD moves with every
/// commit of the step; the spec's content is covered by its hash.
const _ignoredAttrs = {RunContextAttrs.head};

/// The difference between two records: only what changed, by group (R12).
@immutable
class RunContextDiff {
  const RunContextDiff({required this.changes, required this.unchanged});

  /// In group order, then by key.
  final List<RunContextChange> changes;

  /// Items equal on both sides ("Sem mudança: …", with "Mostrar tudo").
  final List<RunContextItem> unchanged;

  bool get isEmpty => changes.isEmpty;

  Map<RunContextGroup, List<RunContextChange>> get byGroup {
    final out = <RunContextGroup, List<RunContextChange>>{};
    for (final c in changes) {
      (out[c.group] ??= []).add(c);
    }
    return out;
  }

  /// Groups with nothing changed ("Sem mudança: Spec, Memória, MCP").
  List<RunContextGroup> get unchangedGroups {
    final changed = {for (final c in changes) c.group};
    final present = {for (final i in unchanged) i.group};
    return [
      for (final g in RunContextGroup.values)
        if (present.contains(g) && !changed.contains(g)) g,
    ];
  }

  /// One line for the re-run dialog (R14): "AGENTS.md, modelo (sonnet →
  /// opus)". Null when nothing changed: the line is not shown.
  String? summaryLine({int max = 4}) {
    if (changes.isEmpty) return null;
    var list = changes;
    // The requested model already says it; the effective one would repeat.
    final model = list.any(
      (c) => c.group == RunContextGroup.execution && c.key == RunExecKeys.model,
    );
    if (model) {
      list = [
        for (final c in list)
          if (!(c.group == RunContextGroup.execution &&
              c.key == RunExecKeys.effectiveModel))
            c,
      ];
    }
    final parts = <String>[];
    for (final c in list) {
      final t = c.shortText;
      if (!parts.contains(t)) parts.add(t);
    }
    if (parts.length <= max) return parts.join(', ');
    return '${parts.take(max).join(', ')} e mais ${parts.length - max}';
  }
}

/// Compares two records item by item (R12). The time of the run, the order
/// of the items and the evidence (planned / loaded) are not differences of
/// context; the HEAD of the spec neither (its content has its own hash).
RunContextDiff diffRunContexts(RunContext before, RunContext after) {
  String id(RunContextItem i) => '${i.group.key}/${i.key}';
  final a = {for (final i in before.items) id(i): i};
  final b = {for (final i in after.items) id(i): i};
  final changes = <RunContextChange>[];
  final unchanged = <RunContextItem>[];
  for (final MapEntry(key: k, value: x) in a.entries) {
    final y = b[k];
    if (y == null) {
      changes.add(
        RunContextChange(kind: RunContextChangeKind.removed, before: x),
      );
      continue;
    }
    final fields = _fieldChanges(x, y);
    if (fields.isEmpty) {
      unchanged.add(y);
    } else {
      changes.add(
        RunContextChange(
          kind: RunContextChangeKind.changed,
          before: x,
          after: y,
          fields: fields,
        ),
      );
    }
  }
  for (final MapEntry(key: k, value: y) in b.entries) {
    if (!a.containsKey(k)) {
      changes.add(RunContextChange(kind: RunContextChangeKind.added, after: y));
    }
  }
  int order(RunContextItem x, RunContextItem y) {
    final g = x.group.index.compareTo(y.group.index);
    return g != 0 ? g : x.key.compareTo(y.key);
  }

  changes.sort((x, y) => order(x.item, y.item));
  unchanged.sort(order);
  return RunContextDiff(
    changes: List.unmodifiable(changes),
    unchanged: List.unmodifiable(unchanged),
  );
}

List<RunContextFieldChange> _fieldChanges(RunContextItem x, RunContextItem y) {
  final out = <RunContextFieldChange>[];
  final hx = x.sha256 ?? x.blob;
  final hy = y.sha256 ?? y.blob;
  if (hx != hy) out.add(RunContextFieldChange(_Fields.hash, hx, hy));
  if (x.lines != y.lines) {
    out.add(RunContextFieldChange(_Fields.lines, '${x.lines}', '${y.lines}'));
  } else if (x.size != y.size && x.lines == null) {
    out.add(RunContextFieldChange(_Fields.size, '${x.size}', '${y.size}'));
  }
  // The summary of a file is derived from its size; only settings carry a
  // value of their own (the model, the effort).
  if (x.group == RunContextGroup.execution && x.summary != y.summary) {
    out.add(RunContextFieldChange(_Fields.value, x.summary, y.summary));
  }
  if (x.path != y.path && hx == hy) {
    out.add(RunContextFieldChange(_Fields.path, x.path, y.path));
  }
  final keys = {...x.attrs.keys, ...y.attrs.keys}.toList()..sort();
  for (final k in keys) {
    if (_ignoredAttrs.contains(k)) continue;
    if (x.attrs[k] != y.attrs[k]) {
      out.add(RunContextFieldChange(k, x.attrs[k], y.attrs[k]));
    }
  }
  return out;
}

// ---- "Ver diff" (R13) ----

/// Result of [runContextFileDiff].
sealed class RunContextFileDiff {
  const RunContextFileDiff();
}

/// The `git diff` of the two blobs (empty text = same content).
class RunContextFileDiffText extends RunContextFileDiff {
  const RunContextFileDiffText(this.text);
  final String text;
}

/// No diff to show: only the hash was recorded, with why.
class RunContextFileDiffHashOnly extends RunContextFileDiff {
  const RunContextFileDiffHashOnly(this.reason);
  final String reason;
}

/// Why "Ver diff" cannot show the text.
abstract final class RunContextDiffReasons {
  static const noBlob =
      'O arquivo não estava commitado nessa execução: só o hash ficou '
      'registrado.';
  static const missingBlob =
      'A versão registrada não está mais no repositório: só o hash ficou '
      'registrado.';
}

/// `git diff <blob-antes> <blob-depois>` of a file of two records (R13).
///
/// A side absent (the file came or went) shows the whole file. A
/// side present without a blob (dirty or not versioned), or with a blob git
/// no longer has, gives [RunContextFileDiffHashOnly].
Future<RunContextFileDiff> runContextFileDiff(
  GitService git, {
  RunContextItem? before,
  RunContextItem? after,
}) async {
  final sides = [before, after];
  for (final s in sides) {
    if (s != null && (s.blob == null || s.blob!.isEmpty)) {
      return const RunContextFileDiffHashOnly(RunContextDiffReasons.noBlob);
    }
  }
  for (final s in sides) {
    if (s == null) continue;
    try {
      await git.git(['cat-file', '-e', '${s.blob}^{blob}']);
    } on GitException {
      return const RunContextFileDiffHashOnly(
        RunContextDiffReasons.missingBlob,
      );
    }
  }
  final path = (after ?? before)?.path ?? 'arquivo';
  try {
    if (before != null && after != null) {
      return RunContextFileDiffText(
        await git.git(['diff', '--no-color', before.blob!, after.blob!]),
      );
    }
    // One side only: show the whole file as added or removed.
    final blob = (before ?? after)!.blob!;
    final body = await git.git(['cat-file', '-p', blob]);
    final sign = before == null ? '+' : '-';
    final lines = body.endsWith('\n')
        ? body.substring(0, body.length - 1).split('\n')
        : body.split('\n');
    final b = StringBuffer()
      ..writeln('--- ${before == null ? '/dev/null' : 'a/$path'}')
      ..writeln('+++ ${after == null ? '/dev/null' : 'b/$path'}')
      ..writeln(
        before == null
            ? '@@ -0,0 +1,${lines.length} @@'
            : '@@ -1,${lines.length} +0,0 @@',
      );
    for (final l in lines) {
      b.writeln('$sign$l');
    }
    return RunContextFileDiffText(b.toString());
  } on GitException {
    // A blob vanished between the check and the diff.
    return const RunContextFileDiffHashOnly(RunContextDiffReasons.missingBlob);
  }
}

// ---- Before running (R12, R14) ----

/// Builds the [RunContextInput] a step would use now. The runner provides it
/// (SPEC-121 T2); null = the step cannot be described now.
typedef RunContextInputFor = Future<RunContextInput?> Function(
  int specId,
  String step,
);

/// Collects the context of now; injectable for the tests.
typedef RunContextCollect = Future<RunContext> Function(RunContextInput input);

/// What changed since the last attempt of a step that had a record (R14).
@immutable
class RunContextSinceLast {
  const RunContextSinceLast({
    required this.last,
    required this.now,
    required this.diff,
  });

  /// The last attempt's record (id = `run_contexts.id`).
  final SavedRunContext last;

  /// The context the step would run with now (not saved).
  final RunContext now;
  final RunContextDiff diff;

  /// The line of the dialog; null = nothing changed (no line).
  String? get line => diff.summaryLine();
}

/// Compares the context a step would run with now to its last attempt's
/// record (R12 "antes de rodar", R14). Null when the step has no record yet
/// or [inputFor] cannot describe it. Never throws: a failure to collect
/// returns null, the dialog just shows no line.
Future<RunContextSinceLast?> runContextSinceLast({
  required RunContextsRepo repo,
  required int specId,
  required String step,
  required RunContextInputFor inputFor,
  RunContextCollect collect = collectRunContext,
}) async {
  try {
    final records = await repo.byStep(specId, step);
    if (records.isEmpty) return null;
    final lastId = records.keys.reduce((a, b) => a > b ? a : b);
    final last = records[lastId]!;
    final input = await inputFor(specId, step);
    if (input == null) return null;
    final now = await collect(input);
    return RunContextSinceLast(
      last: last,
      now: now,
      diff: diffRunContexts(last.context, now),
    );
  } catch (e, st) {
    debugPrint('runContextSinceLast: $e\n$st');
    return null;
  }
}
