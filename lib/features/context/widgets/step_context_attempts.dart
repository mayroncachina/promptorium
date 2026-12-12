import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../data/repos/run_contexts_repo.dart';
import '../../../ui/theme/tokens.dart';
import '../../board/widgets/step_attempts_list.dart';
import '../run_context_diff.dart';
import 'run_context_views.dart';

/// The Tentativas of a step with the context of each one (SPEC-121 R11):
/// every execution, newest first, each attempt with "contexto mudou" when
/// its record differs from the previous attempt's, "Comparar" with that
/// one, and a box to compare any two.

/// The `step_runs` of [specId], oldest first.
final specStepRunsProvider = StreamProvider.autoDispose
    .family<List<StepRun>, int>(
      (ref, specId) => ref.watch(stepRunsRepoProvider).watchBySpec(specId),
    );

/// The records of the attempts of a step, keyed by `step_runs.id`.
final stepRunContextsProvider = FutureProvider.autoDispose
    .family<Map<int, SavedRunContext>, (int, String)>((ref, key) async {
      // Read again whenever the step's runs change.
      await ref.watch(specStepRunsProvider(key.$1).future);
      return ref.read(runContextsRepoProvider).byStep(key.$1, key.$2);
    });

/// The record each attempt answered (the run before it), keyed by the
/// attempt's `step_runs.id`: run 0 of an execution keeps its own record,
/// even after the attempt's row is linked to the process that answered.
final stepOriginContextsProvider = FutureProvider.autoDispose
    .family<Map<int, SavedRunContext>, (int, String)>((ref, key) async {
      await ref.watch(specStepRunsProvider(key.$1).future);
      return ref.read(runContextsRepoProvider).originsByStep(key.$1, key.$2);
    });

/// One row of the list: an execution's run 0 or one of its attempts.
@immutable
class StepContextEntry {
  const StepContextEntry({
    required this.row,
    required this.number,
    required this.execution,
    this.record,
    this.previous,
  });

  final StepRun row;

  /// 0 = the execution's first run.
  final int number;

  /// Index of the execution, oldest = 0.
  final int execution;
  final SavedRunContext? record;

  /// The record of the entry before it that had one (null = first).
  final SavedRunContext? previous;

  String get id => '${row.id}-$number';

  /// The record differs from the previous one's in what Comparar shows
  /// (the same rule as [diffRunContexts]: not the HEAD, not the evidence).
  bool get changed =>
      record != null &&
      previous != null &&
      !diffRunContexts(previous!.context, record!.context).isEmpty;
}

/// The entries of [executions] (oldest first), with each record and the
/// previous one (R11). Run 0 of an execution with attempts takes the record
/// its first attempt answered ([origins]); the attempt takes its own.
List<StepContextEntry> stepContextEntries(
  List<List<StepRun>> executions,
  Map<int, SavedRunContext> records, {
  Map<int, SavedRunContext> origins = const {},
}) {
  final out = <StepContextEntry>[];
  SavedRunContext? previous;
  for (var e = 0; e < executions.length; e++) {
    final rows = executions[e];
    final attempts = [
      for (final r in rows)
        if (r.reaction != null) r,
    ];
    final runs = <(StepRun, int)>[
      (attempts.firstOrNull ?? rows.first, 0),
      for (var i = 0; i < attempts.length; i++) (attempts[i], i + 1),
    ];
    for (final (row, number) in runs) {
      final record = number == 0 && attempts.isNotEmpty
          ? origins[row.id]
          : records[row.id];
      out.add(
        StepContextEntry(
          row: row,
          number: number,
          execution: e,
          record: record,
          previous: previous,
        ),
      );
      if (record != null) previous = record;
    }
  }
  return out;
}

class StepContextAttempts extends ConsumerStatefulWidget {
  const StepContextAttempts({
    super.key,
    required this.specId,
    required this.step,
    this.now,
  });

  final int specId;
  final String step;

  /// For the tests ("hoje" / "ontem").
  final DateTime? now;

  @override
  ConsumerState<StepContextAttempts> createState() =>
      _StepContextAttemptsState();
}

class _StepContextAttemptsState extends ConsumerState<StepContextAttempts> {
  final _marked = <String>[];

  /// Of the last build: the executions and their entries, oldest first.
  var _executions = const <List<StepRun>>[];
  var _entries = const <StepContextEntry>[];

  @override
  Widget build(BuildContext context) {
    final runs =
        ref.watch(specStepRunsProvider(widget.specId)).value ??
        const <StepRun>[];
    final records =
        ref
            .watch(stepRunContextsProvider((widget.specId, widget.step)))
            .value ??
        const <int, SavedRunContext>{};
    final executions = stepExecutions(runs, widget.step);
    final anyAttempt = executions.any((e) => e.any((r) => r.reaction != null));
    if (executions.isEmpty || (!anyAttempt && records.isEmpty)) {
      return const SizedBox.shrink();
    }
    final origins =
        ref
            .watch(stepOriginContextsProvider((widget.specId, widget.step)))
            .value ??
        const <int, SavedRunContext>{};
    final entries = stepContextEntries(executions, records, origins: origins);
    _executions = executions;
    _entries = entries;
    final byId = {for (final e in entries) e.id: e};
    _marked.removeWhere((id) => byId[id]?.record == null);
    final attempts = entries.where((e) => e.number > 0).length;
    final marked = [for (final id in _marked) ?byId[id]];
    final latestChanged = entries.where((e) => e.changed).lastOrNull;

    const head = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
      color: AppColors.textMuted,
    );
    return Column(
      key: const ValueKey('step-context-attempts'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('TENTATIVAS · $attempts', style: head)),
            OutlinedButton(
              key: const ValueKey('step-context-compare-marked'),
              onPressed: marked.length == 2
                  ? () => _compare(marked[0], marked[1])
                  : null,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.teal,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text(
                'Comparar as 2 marcadas',
                style: TextStyle(fontSize: 11.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (var e = executions.length - 1; e >= 0; e--) ...[
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Text(
              '${_capital(runContextWhen(executions[e].first.createdAt, now: widget.now))}'
              ' · ${e == executions.length - 1 ? 'execução atual' : 'execução anterior'}',
              key: ValueKey('step-context-execution-$e'),
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          StepAttemptsList(
            rows: executions[e],
            showTotals: false,
            showInitial: true,
            showNote: false,
            leading: (row, number) => _box(byId['${row.id}-$number']),
            trailing: (row, number) => _cell(byId['${row.id}-$number']),
          ),
        ],
        const SizedBox(height: 6),
        const Text(
          'O selo compara cada tentativa com a anterior. "Comparar" na linha '
          'abre a diferença com a tentativa de antes; marque duas para '
          'escolher o par.',
          style: TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
        if (latestChanged != null) ...[
          const SizedBox(height: 8),
          _WhatChanged(entry: latestChanged, now: widget.now),
        ],
      ],
    );
  }

  Widget? _box(StepContextEntry? e) {
    if (e == null) return null;
    final on = _marked.contains(e.id);
    return Checkbox(
      key: ValueKey('step-context-mark-${e.id}'),
      value: on,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onChanged: e.record == null
          ? null
          : (v) => setState(() {
              if (v == true) {
                _marked.add(e.id);
                while (_marked.length > 2) {
                  _marked.removeAt(0);
                }
              } else {
                _marked.remove(e.id);
              }
            }),
    );
  }

  Widget? _cell(StepContextEntry? e) {
    if (e == null) return null;
    const muted = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);
    if (e.record == null) {
      return const Text('—', style: muted);
    }
    if (e.previous == null) {
      return Text(
        'primeiro registro',
        key: ValueKey('step-context-first-${e.id}'),
        style: muted,
      );
    }
    if (!e.changed) {
      return Text(
        'igual à anterior',
        key: ValueKey('step-context-same-${e.id}'),
        style: muted,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        RunContextChangedBadge(key: ValueKey('step-context-changed-${e.id}')),
        const SizedBox(width: 6),
        OutlinedButton(
          key: ValueKey('step-context-compare-${e.id}'),
          onPressed: () => _compareEntries(_previousOf(e), e),
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: const Text('Comparar', style: TextStyle(fontSize: 11.5)),
        ),
      ],
    );
  }

  String _title(StepContextEntry e) =>
      '${_capital(runContextWhen(e.row.createdAt, now: widget.now))} · '
      'tentativa ${e.number}';

  void _compare(StepContextEntry a, StepContextEntry b) {
    final older = a.row.createdAt.isAfter(b.row.createdAt) ? b : a;
    final newer = identical(older, a) ? b : a;
    _compareEntries(older, newer);
  }

  /// The entry whose record [e] is compared with (its [previous]).
  StepContextEntry? _previousOf(StepContextEntry e) {
    final i = _entries.indexWhere((x) => x.id == e.id);
    for (var j = i - 1; j >= 0; j--) {
      if (identical(_entries[j].record, e.previous)) return _entries[j];
    }
    return null;
  }

  /// "passou", "reprovou", "igual"…: how the run of [e] ended (the same
  /// words as the Tentativas list).
  String _outcomeOf(StepContextEntry e) {
    final rows = _executions[e.execution];
    final attempts = [
      for (final r in rows)
        if (r.reaction != null) r,
    ];
    final end = rows.lastOrNull?.reaction == null ? rows.last : null;
    if (e.number > 0) return attemptOutcome(attempts, e.number - 1, end);
    if (attempts.isNotEmpty) return 'reprovou';
    return switch (end?.result) {
      StepRunResult.passed => 'passou',
      StepRunResult.waived => 'seguiu',
      null => 'rodando',
      _ => 'reprovou',
    };
  }

  /// Comparar with the model (the record's) and the outcome of each side
  /// in its header (mockup spec-121/3-comparar); [before] null = the
  /// record of [after]'s previous entry, unnamed.
  void _compareEntries(StepContextEntry? before, StepContextEntry after) {
    final b = before?.record ?? after.previous!;
    final a = after.record!;
    RunContextSide side(StepContextEntry? e, SavedRunContext r) =>
        RunContextSide(
          context: r.context,
          title: e == null ? 'Tentativa anterior' : _title(e),
          hash: r.hash,
          outcome: e == null ? null : _outcomeOf(e),
        );
    showRunContextCompare(
      context,
      title: 'Comparar contexto · ${widget.step}',
      git: runContextGit(ref),
      openFile: runContextOpenFile(ref),
      before: side(before, b),
      after: side(after, a),
    );
  }
}

String _capital(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// "O que mudou na tentativa N de hoje": the changes of the latest entry
/// whose context changed, by group.
class _WhatChanged extends StatelessWidget {
  const _WhatChanged({required this.entry, this.now});

  final StepContextEntry entry;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final diff = diffRunContexts(
      entry.previous!.context,
      entry.record!.context,
    );
    final same = diff.unchangedGroups;
    return Container(
      key: const ValueKey('step-context-what-changed'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'O QUE MUDOU NA TENTATIVA ${entry.number} DE '
            '${runContextWhen(entry.row.createdAt, now: now).split(' ').first.toUpperCase()}',
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.6,
              color: AppColors.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          for (final MapEntry(key: g, value: changes) in diff.byGroup.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 90,
                    child: Text(
                      g.label,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      changes.map((c) => c.text).join(' · '),
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (same.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                children: [
                  const SizedBox(
                    width: 90,
                    child: Text(
                      'Iguais',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      same.map((g) => g.label).join(' · '),
                      textAlign: TextAlign.right,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
