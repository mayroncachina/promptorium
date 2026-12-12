import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart' show formatDuration;
import '../../settings/orchestrator_history.dart' show historyTokens;
import '../gate_policy.dart';
import 'gate_reaction_chip.dart';
import '../step_gate.dart';

/// The attempts of the gate policy of one step (SPEC-119 R11): the list
/// "Tentativas" of the step's trace and of the stopped step. SPEC-121 adds
/// its badge and "Comparar" through [StepAttemptsList.trailing].

/// The rows of the last execution of [step] among [runs] (a spec's
/// `step_runs`, oldest first): the attempts of the ladder (with a reaction)
/// and the row that closed them (passed, waived, failed), when there is one.
///
/// An execution ends at a row without a reaction that passed or went on
/// with a failure; a step running again starts a new one.
List<StepRun> lastStepExecution(Iterable<StepRun> runs, String step) {
  final executions = _executions(runs, step);
  final open = executions.last;
  if (open.any((r) => r.reaction != null)) return open;
  if (executions.length < 2) return open;
  return executions[executions.length - 2];
}

List<List<StepRun>> _executions(Iterable<StepRun> runs, String step) {
  final executions = <List<StepRun>>[[]];
  for (final r in runs) {
    if (r.step != step) continue;
    executions.last.add(r);
    if (r.reaction == null &&
        (r.result == StepRunResult.passed ||
            r.result == StepRunResult.waived)) {
      executions.add([]);
    }
  }
  return executions;
}

/// Every execution of [step] among [runs], oldest first, none empty
/// (SPEC-121: the list shows the earlier ones too, to compare).
List<List<StepRun>> stepExecutions(Iterable<StepRun> runs, String step) => [
  for (final e in _executions(runs, step))
    if (e.isNotEmpty) e,
];

/// The attempts of [step] of [specId] in its last execution (see
/// [lastStepExecution]).
final stepAttemptRunsProvider = StreamProvider.autoDispose
    .family<List<StepRun>, (int, String)>(
      (ref, key) => ref
          .watch(stepRunsRepoProvider)
          .watchBySpec(key.$1)
          .map((runs) => lastStepExecution(runs, key.$2)),
    );

/// The [GateAttempt]s of [rows] (for `gateTrailSummary`).
List<GateAttempt> gateAttemptsOf(Iterable<StepRun> rows) => [
  for (final r in rows)
    if (GateReaction.fromKey(r.reaction ?? '') case final reaction?)
      GateAttempt(
        reaction: reaction,
        key: r.gateCheck ?? GateKeys.fallback,
        fingerprint: r.fingerprint ?? '',
        tokens: r.attemptTokens ?? 0,
      ),
];

/// What came of the attempt [i] of [attempts], given the row that closed
/// the execution ([end], null = still open): `igual` (the next failure had
/// the same fingerprint), `outra falha`, `passou`, `seguiu`, `parou`,
/// `rodando`.
String attemptOutcome(List<StepRun> attempts, int i, StepRun? end) {
  final a = attempts[i];
  if (i + 1 < attempts.length) {
    final next = attempts[i + 1];
    return next.fingerprint != null && next.fingerprint == a.fingerprint
        ? 'igual'
        : 'outra falha';
  }
  if (a.endedAt == null) return 'rodando';
  return switch (end?.result) {
    StepRunResult.passed => 'passou',
    StepRunResult.waived => 'seguiu',
    StepRunResult.failed => 'parou',
    _ => 'aguardando',
  };
}

/// "Tentativas · N": number, reaction, failed check, model, tokens and
/// outcome of each attempt of one step's execution ([rows], from
/// [lastStepExecution]), after a row "0 · execução" (the step's first run,
/// which does not count for the cap, R7). Nothing when there was no
/// attempt.
class StepAttemptsList extends StatelessWidget {
  const StepAttemptsList({
    super.key,
    required this.rows,
    this.trailing,
    this.leading,
    this.showTotals = true,
    this.showInitial = false,
    this.showNote = true,
  });

  final List<StepRun> rows;

  /// Extra cell at the end of each row (SPEC-121: "contexto mudou"):
  /// [number] 0 is the step's first run, whose row is `rows.first`.
  final Widget? Function(StepRun row, int number)? trailing;

  /// Cell before the number of each row (SPEC-121: the box to compare).
  final Widget? Function(StepRun row, int number)? leading;

  /// The header with the count, the total tokens and the duration.
  final bool showTotals;

  /// An execution without attempts still shows its row "0 · execução"
  /// (passed of first, waived, failed) instead of nothing.
  final bool showInitial;

  /// "A execução inicial não conta para o teto…".
  final bool showNote;

  /// Below this width (the step trace beside the board) each attempt takes
  /// two lines instead of six columns cut to "…".
  static const compactWidth = 440.0;

  /// Minimum width of the tokens column of the wide table (SPEC-118 E2E):
  /// fits "148 mil" in the mono font, so the columns stay aligned.
  static const tokensWidth = 72.0;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, c) => _build(c.maxWidth < compactWidth));

  Widget _build(bool compact) {
    final attempts = [
      for (final r in rows)
        if (r.reaction != null) r,
    ];
    if (attempts.isEmpty && (!showInitial || rows.isEmpty)) {
      return const SizedBox.shrink();
    }
    final end = rows.lastOrNull?.reaction == null ? rows.last : null;
    final tokens = attempts.fold<int>(0, (n, r) => n + (r.attemptTokens ?? 0));
    final last = attempts.isEmpty
        ? null
        : attempts.lastWhere(
            (r) => r.endedAt != null,
            orElse: () => attempts.first,
          );
    final duration = last == null
        ? Duration.zero
        : (last.endedAt ?? DateTime.now()).difference(attempts.first.createdAt);
    const head = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
      color: AppColors.textMuted,
    );
    const cell = TextStyle(fontSize: 12, color: AppColors.text);
    const mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontSize: 12,
      color: AppColors.text,
    );
    Widget row(
      List<Widget> cells, {
      Key? key,
      Color? background,
      Widget? extra,
      Widget? lead,
    }) => Container(
      key: key,
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ?lead,
                    SizedBox(width: 22, child: cells[0]),
                    // The chip keeps its word on one line (E2E B1: it got
                    // the leftover of the row and broke letter by letter).
                    _OneLine(child: cells[1]),
                    const SizedBox(width: 8),
                    Expanded(child: cells[2]),
                  ],
                ),
                const SizedBox(height: 3),
                Padding(
                  padding: EdgeInsets.only(left: lead == null ? 22 : 50),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(child: cells[3]),
                            const Text(' · ', style: TextStyle(fontSize: 12)),
                            cells[4],
                            const Text(' · ', style: TextStyle(fontSize: 12)),
                            Flexible(child: cells[5]),
                          ],
                        ),
                      ),
                      ?extra,
                    ],
                  ),
                ),
              ],
            )
          : Row(
              children: [
                ?lead,
                SizedBox(width: 22, child: cells[0]),
                Expanded(
                  flex: 5,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _OneLine(child: cells[1]),
                  ),
                ),
                Expanded(flex: 4, child: cells[2]),
                Expanded(flex: 4, child: cells[3]),
                // SPEC-118 E2E: the tokens never shrink to "148 m…": a
                // column at least [tokensWidth] wide that grows with its
                // value (not flexible, so the others give way).
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: tokensWidth),
                  child: cells[4],
                ),
                const SizedBox(width: 8),
                Expanded(flex: 4, child: cells[5]),
                ?extra,
              ],
            ),
    );
    Text ellipsis(String text, TextStyle style) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    Color outcomeColor(String o) => switch (o) {
      'passou' => AppColors.teal,
      'seguiu' || 'aguardando' || 'rodando' => AppColors.amber,
      _ => AppColors.red,
    };
    final first = attempts.firstOrNull ?? rows.first;
    // Row 0 of an execution without attempts: how it ended.
    final initial = attempts.isNotEmpty
        ? 'reprovou'
        : switch (end?.result) {
            StepRunResult.passed => 'passou',
            StepRunResult.waived => 'seguiu',
            null => 'rodando',
            _ => 'reprovou',
          };
    final hasExtra = trailing != null;
    return Column(
      key: const ValueKey('step-attempts'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTotals)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Text('TENTATIVAS · ${attempts.length}', style: head),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'total ${historyTokens(tokens)} tokens · '
                    '${formatDuration(duration)}',
                    key: const ValueKey('step-attempts-total'),
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!compact) ...[
                row(
                  [
                    const Text('#', style: head),
                    const Text('REAÇÃO', style: head),
                    const Text('FALHOU', style: head),
                    const Text('MODELO', style: head),
                    const Text('TOKENS', style: head),
                    const Text('RESULTADO', style: head),
                  ],
                  lead: leading == null ? null : const SizedBox(width: 28),
                  extra: hasExtra
                      ? const SizedBox(
                          width: _extraWidth,
                          child: Text('CONTEXTO', style: head),
                        )
                      : null,
                ),
                const Divider(height: 1, color: AppColors.border),
              ],
              row(
                key: const ValueKey('step-attempt-0'),
                lead: _lead(first, 0),
                extra: _extra(first, 0, compact),
                background: initial == 'passou'
                    ? AppColors.teal.withValues(alpha: 0.05)
                    : null,
                [
                  ellipsis('0', mono),
                  ellipsis('execução', cell),
                  ellipsis(
                    attempts.isEmpty ? '—' : (first.gateCheck ?? '—'),
                    cell,
                  ),
                  ellipsis(first.model, mono),
                  ellipsis('—', mono),
                  ellipsis(
                    initial,
                    cell.copyWith(color: outcomeColor(initial)),
                  ),
                ],
              ),
              for (var i = 0; i < attempts.length; i++) ...[
                const Divider(height: 1, color: AppColors.border),
                () {
                  final a = attempts[i];
                  final reaction =
                      GateReaction.fromKey(a.reaction!) ?? GateReaction.fix;
                  final outcome = attemptOutcome(attempts, i, end);
                  final rerun = reaction == GateReaction.rerun;
                  // `escalar` keeps the model that failed; the one it went
                  // to runs the next row.
                  final to = reaction == GateReaction.escalate
                      ? (i + 1 < attempts.length
                            ? attempts[i + 1].model
                            : end?.model)
                      : null;
                  final model = to != null && to != a.model
                      ? '${a.model} → $to'
                      : a.model;
                  return row(
                    key: ValueKey('step-attempt-${i + 1}'),
                    background: outcome == 'passou'
                        ? AppColors.teal.withValues(alpha: 0.05)
                        : null,
                    lead: _lead(a, i + 1),
                    extra: _extra(a, i + 1, compact),
                    [
                      ellipsis('${i + 1}', mono),
                      GateReactionChip(reaction, fontSize: 11),
                      ellipsis(
                        i == 0 || attempts[i - 1].fingerprint != a.fingerprint
                            ? (a.gateCheck ?? '—')
                            : '${a.gateCheck ?? '—'} (igual)',
                        cell,
                      ),
                      ellipsis(
                        rerun ? 'sem agente' : model,
                        rerun
                            ? cell.copyWith(color: AppColors.textSecondary)
                            : mono,
                      ),
                      ellipsis(
                        rerun
                            ? '0'
                            : a.attemptTokens == null
                            ? '…'
                            : historyTokens(a.attemptTokens!),
                        mono,
                      ),
                      ellipsis(
                        outcome,
                        cell.copyWith(color: outcomeColor(outcome)),
                      ),
                    ],
                  );
                }(),
              ],
            ],
          ),
        ),
        if (showNote && attempts.isNotEmpty) ...[
          const SizedBox(height: 6),
          const Text(
            'A execução inicial não conta para o teto; só as tentativas.',
            style: TextStyle(fontSize: 11, color: AppColors.textMuted),
          ),
        ],
      ],
    );
  }

  static const _extraWidth = 190.0;

  Widget? _lead(StepRun row, int number) {
    if (leading == null) return null;
    return SizedBox(width: 28, child: leading!(row, number));
  }

  Widget? _extra(StepRun row, int number, bool compact) {
    if (trailing == null) return null;
    final w = trailing!(row, number);
    if (compact) {
      return w == null
          ? null
          : Padding(padding: const EdgeInsets.only(left: 6), child: w);
    }
    return SizedBox(
      width: _extraWidth,
      child: Align(alignment: Alignment.centerLeft, child: w),
    );
  }
}

/// [child] on one line: shrunk to fit when the cell is narrower than it,
/// never wrapped.
class _OneLine extends StatelessWidget {
  const _OneLine({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: child,
  );
}

/// The attempts of [step] of [specId], watched (empty when none).
class StepAttemptsSection extends ConsumerWidget {
  const StepAttemptsSection({
    super.key,
    required this.specId,
    required this.step,
    this.trailing,
  });

  final int specId;
  final String step;
  final Widget? Function(StepRun row, int number)? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows =
        ref.watch(stepAttemptRunsProvider((specId, step))).value ??
        const <StepRun>[];
    return StepAttemptsList(rows: rows, trailing: trailing);
  }
}

/// "Teto da etapa:" + "412 mil de 400 mil tokens nas tentativas…": why a
/// step stopped on [report] (SPEC-119 R13), as the bold start and the rest.
/// A report kept before the reason was ([GateReport.stop] null) says only
/// that the step waits.
(String, String) gateStopText(GateReport report) {
  final stop = report.stop;
  if (stop == null) return ('Aguarda você.', '');
  return (stop.title, stop.body);
}

/// The stopped step (SPEC-119 R13): why it stopped ([GateReport.stop]: the
/// ladder, the cap, the quota, the top of the model ladder, the person's
/// check), what the ladder tried before, as a sentence ("Rerodou 1×,
/// corrigiu 2×…"), and the list. Nothing when the step had no automatic
/// attempt and no kept reason.
class StoppedStepSummary extends ConsumerWidget {
  const StoppedStepSummary({
    super.key,
    required this.specId,
    required this.step,
    required this.report,
    this.showList = true,
  });

  final int specId;
  final String step;
  final GateReport report;

  /// The list below the sentence; the step trace of Specs has its own,
  /// with the context of each attempt (SPEC-121 R11).
  final bool showList;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows =
        ref.watch(stepAttemptRunsProvider((specId, step))).value ??
        const <StepRun>[];
    final attempts = gateAttemptsOf(rows);
    final failed = report.failures.firstOrNull;
    if (failed == null || (attempts.isEmpty && report.stop == null)) {
      return const SizedBox.shrink();
    }
    final same =
        attempts.isNotEmpty &&
        attempts.last.fingerprint == failureFingerprint(failed);
    final summary = attempts.isEmpty
        ? ''
        : gateTrailSummary(attempts, report, sameFailure: same);
    final (title, body) = gateStopText(report);
    final text = summary.isEmpty
        ? ''
        // The notes are Markdown; here the check name goes plain.
        : '${summary[0].toUpperCase()}${summary.substring(1)}.'.replaceAll(
            '`',
            '',
          );
    return Padding(
      key: ValueKey('stopped-step-$step'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.amberTint,
              border: Border.all(color: AppColors.amber.withValues(alpha: 0.5)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$step · $title ',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.amberLight,
                    ),
                  ),
                  if (body.isNotEmpty)
                    TextSpan(text: text.isEmpty ? body : '$body '),
                  TextSpan(text: text),
                ],
              ),
              key: ValueKey('stopped-step-summary-$step'),
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
          ),
          if (showList) ...[
            const SizedBox(height: 8),
            StepAttemptsList(rows: rows),
          ],
        ],
      ),
    );
  }
}
