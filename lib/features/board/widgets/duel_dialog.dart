import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/git/diff_parser.dart';
import '../../../data/providers.dart';
import '../../../core/claude/run_prefs.dart' show defaultEffort;
import '../../../ui/providers/provider_logos.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../review/review_logic.dart';
import '../../review/review_service.dart' show ReviewDraft;
import '../../review/widgets/review_all_files.dart';
import '../../sessions/widgets/session_style.dart';
import '../../prompt/compare/compare_run.dart' show compareModelLabel;
import '../../prompt/compare/compare_weight.dart'
    show compareDuration, compareTokens;
import '../../judge/judge_models.dart';
import '../../judge/judge_provider.dart' show sameProviderWarning;
import '../../judge/judge_service.dart' show JudgeService;
import '../duel_attempt.dart';
import '../duel_judge.dart';
import '../spec_runner.dart';
import '../step_gate.dart';
import 'duel_judge_panel.dart';
import 'gate_report_view.dart';

/// Open best-of-N attempts of the workspace's specs (Quadro).
final openDuelsProvider = StreamProvider.family<List<SpecDuel>, int>(
  (ref, workspaceId) => ref.watch(specDuelsRepoProvider).watchOpen(workspaceId),
);

/// Diff of one attempt against the spec's HEAD when the duel started.
final _attemptDiffProvider = FutureProvider.autoDispose
    .family<List<DiffFile>, (String, String)>(
      (ref, key) async => DiffParser.parse(
        await ref.watch(duelAttemptDiffProvider(key).future),
      ),
    );

/// "Comparar A/B" (F15): the gate, the files and the diff of each attempt;
/// the chosen one goes into the spec's branch.
Future<void> showDuelDialog(BuildContext context, SpecDuel duel) =>
    showAppDialog<void>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (_) => _DuelDialog(duel: duel),
    );

class _DuelDialog extends ConsumerStatefulWidget {
  const _DuelDialog({required this.duel});

  final SpecDuel duel;

  @override
  ConsumerState<_DuelDialog> createState() => _DuelDialogState();
}

class _DuelDialogState extends ConsumerState<_DuelDialog> {
  String _shown = 'A';
  bool _busy = false;
  String? _error;

  /// "Ver parecer" (R10): the panel replaces the diff below.
  bool _panel = false;

  /// The live duel (the verdict arrives while the dialog is open, R11).
  SpecDuel get _duel =>
      ref.watch(duelByIdProvider(widget.duel.id)).value ?? widget.duel;

  Future<void> _ask() async {
    final v = await ref.read(duelJudgeProvider.notifier).ask(_duel.id);
    if (v != null && mounted) setState(() => _panel = true);
  }

  Future<void> _do(Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await job();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _side(String v, JudgeVerdict? verdict) {
    final d = _duel;
    final wt = v == 'A' ? d.worktreeA : d.worktreeB;
    final report = GateReport.decode(v == 'A' ? d.reportA : d.reportB);
    final files =
        ref.watch(_attemptDiffProvider((wt, d.baseSha))).value ??
        const <DiffFile>[];
    final (add, del) = files.fold((
      0,
      0,
    ), (a, f) => (a.$1 + fileStats(f).$1, a.$2 + fileStats(f).$2));
    final on = _shown == v;
    final session = v == 'A' ? d.sessionA : d.sessionB;
    final stats = session == null
        ? null
        : ref.watch(duelStatsProvider(session)).value;
    // R10, D9: the badge over the recommended attempt; the space is kept
    // on both sides so the buttons do not move.
    final badge = verdict != null && verdict.call != JudgeCall.tie;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (badge)
            SizedBox(
              height: 28,
              child: verdict.call.side == v
                  ? Align(
                      alignment: Alignment.topLeft,
                      child: DuelJudgeBadge(verdict: verdict),
                    )
                  : null,
            ),
          _card(v, d, wt, report, files, add, del, on, stats),
        ],
      ),
    );
  }

  Widget _card(
    String v,
    SpecDuel d,
    String wt,
    GateReport? report,
    List<DiffFile> files,
    int add,
    int del,
    bool on,
    DuelStats? stats,
  ) {
    return SizedBox(
      width: double.infinity,
      child: InkWell(
        key: ValueKey('duel-side-$v'),
        onTap: () => setState(() => _shown = v),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: on ? AppColors.amber : AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Tentativa $v',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // SPEC-108 R11: who did it, and with what.
                  if (stats != null) ...[
                    ProviderChip(stats.provider, dense: true),
                    Text(
                      [
                        compareModelLabel(stats.model, stats.provider),
                        if (stats.effort case final e?
                            when e.isNotEmpty && e != defaultEffort)
                          e,
                      ].join(' · '),
                      key: ValueKey('duel-model-$v'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${files.length} arquivo(s) · +$add −$del',
                key: ValueKey('duel-stats-$v'),
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
              // With the verdict's panel open the files are in the table's
              // diff row: the cards stay short.
              if (!_panel || duelVerdictOf(d) == null)
                for (final f in files.take(4))
                  Text(
                    '${f.path}  +${fileStats(f).$1} −${fileStats(f).$2}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: AppFonts.mono,
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
              if (files.length > 4 && (!_panel || duelVerdictOf(d) == null))
                Text(
                  'e mais ${files.length - 4}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
              const SizedBox(height: 6),
              if (stats != null) ...[
                Text(
                  [
                    if (stats.durationMs > 0)
                      'Tempo ${compareDuration(stats.durationMs)}',
                    'Tokens ${compareTokens(stats.tokensIn)} → '
                        '${compareTokens(stats.tokensOut - stats.reasoning)}',
                    if (stats.reasoning > 0)
                      'raciocínio ${compareTokens(stats.reasoning)}',
                  ].join(' · '),
                  key: ValueKey('duel-cost-$v'),
                  style: const TextStyle(fontSize: 12, color: AppColors.text),
                ),
                const SizedBox(height: 6),
              ],
              if (report != null && report.checks.isNotEmpty)
                GateChips(report: report, keyPrefix: 'duel-gate-$v')
              else
                const Text(
                  'sem verificação',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                ),
              const SizedBox(height: 8),
              AmberButton(
                key: ValueKey('duel-choose-$v'),
                label: 'Escolher $v',
                height: 28,
                // SPEC-075: the full width of its side, as the card is.
                expand: true,
                // D1: the verdict never chooses nor highlights a button.
                onTap: _busy || d.state != 'pronto'
                    ? null
                    : () => _do(
                        () => ref.read(specRunnerProvider).chooseDuel(d.id, v),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String? _sameProviderWarning(SpecDuel d, JudgeVerdict v) {
    final judge = v.provider;
    if (judge == null) return null;
    String? of(String? session) => session == null
        ? null
        : ref.watch(duelStatsProvider(session)).value?.provider;
    return sameProviderWarning([
      if (of(d.sessionA) == judge) 'A',
      if (of(d.sessionB) == judge) 'B',
    ]);
  }

  /// The judge's strips (R1, R2, R10, R14): above the diff or the panel.
  List<Widget> _judge(SpecDuel d, JudgeVerdict? verdict) {
    final judge = ref.watch(duelJudgeProvider);
    final running = judge.running[d.id];
    final error = judge.errors[d.id];
    final request = ref.watch(duelJudgeRequestProvider((d.id, d.state))).value;
    final input = request?.input;
    final estimate = request == null ? null : JudgeService.estimate(request);
    final waitingFor = d.state == 'pronto'
        ? null
        : d.reportA == null
        ? 'A'
        : 'B';
    final strips = <Widget>[
      if (verdict != null && running == null) ...[
        if (input != null &&
            duelSuggestionOf(input) == DuelSuggestion.gateSplit) ...[
          Container(
            key: const ValueKey('duel-judge-gate-split-note'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: SessionColors.delBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: SessionColors.stopBorder),
            ),
            child: const Text(
              '$duelGateSplitText. O parecer foi pedido mesmo assim.',
              style: TextStyle(fontSize: 12.5, color: AppColors.text),
            ),
          ),
          const SizedBox(height: 8),
        ],
        DuelJudgeVerdictStrip(
          verdict: verdict,
          panelShown: _panel,
          onTogglePanel: () => setState(() => _panel = !_panel),
          onAskAgain: d.state == 'pronto' ? _ask : null,
        ),
        // R13 (T4): the judge on the provider of a side.
        if (_sameProviderWarning(d, verdict) case final w?)
          Container(
            key: const ValueKey('duel-judge-same-provider'),
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: SessionColors.approvalBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: SessionColors.approvalBorder),
            ),
            child: Text(
              w,
              style: const TextStyle(fontSize: 12, color: AppColors.amberLight),
            ),
          ),
      ] else ...[
        DuelJudgeAskStrip(
          input: input,
          estimate: estimate,
          waitingFor: waitingFor,
          running: running,
          onAsk: _ask,
          onCancel: () => ref.read(duelJudgeProvider.notifier).cancel(d.id),
        ),
        // M6 do E2E: "Pedir de novo" keeps the verdict it replaces on screen
        // until the new one arrives.
        if (verdict != null && running != null) ...[
          const SizedBox(height: 8),
          KeyedSubtree(
            key: const ValueKey('duel-judge-previous'),
            child: DuelJudgeVerdictStrip(
              verdict: verdict,
              panelShown: _panel,
              onTogglePanel: () => setState(() => _panel = !_panel),
              onAskAgain: null,
            ),
          ),
        ],
      ],
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            error,
            key: const ValueKey('duel-judge-error'),
            style: const TextStyle(fontSize: 12, color: AppColors.red),
          ),
        ),
      const SizedBox(height: 12),
    ];
    return strips;
  }

  @override
  Widget build(BuildContext context) {
    final d = _duel;
    final verdict = duelVerdictOf(d);
    final wt = _shown == 'A' ? d.worktreeA : d.worktreeB;
    final providers = {
      for (final s in [d.sessionA, d.sessionB])
        if (s != null) ?ref.watch(duelStatsProvider(s)).value?.provider,
    };
    final cross = providers.length > 1;
    final files =
        ref.watch(_attemptDiffProvider((wt, d.baseSha))).value ??
        const <DiffFile>[];
    return Dialog(
      key: const ValueKey('duel-dialog'),
      backgroundColor: AppColors.panel,
      child: SizedBox(
        width: 980,
        // SPEC-124: room for the verdict's panel when the window allows.
        height: (MediaQuery.sizeOf(context).height - 60).clamp(560.0, 860.0),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Comparar A/B · ${d.steps}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'A etapa rodou duas vezes, em worktrees separados. A escolhida '
                'entra na branch da spec; a outra é apagada.',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              if (cross)
                const Text(
                  'Tokens de provedores diferentes servem de ordem de '
                  'grandeza.',
                  key: ValueKey('duel-tokenizers'),
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _side('A', verdict),
                  const SizedBox(width: 12),
                  _side('B', verdict),
                ],
              ),
              const SizedBox(height: 12),
              ..._judge(d, verdict),
              Expanded(
                child: verdict != null && _panel
                    ? DuelVerdictPanel(verdict: verdict)
                    : ReviewAllFiles(
                        key: ValueKey('duel-diff-$_shown'),
                        files: files,
                        draft: const ReviewDraft(),
                        readOnly: true,
                      ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(fontSize: 12, color: AppColors.red),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  SmallButton(
                    key: const ValueKey('duel-discard'),
                    label: 'Descartar as duas',
                    color: AppColors.red,
                    onTap: _busy
                        ? null
                        : () => _do(
                            () =>
                                ref.read(specRunnerProvider).discardDuel(d.id),
                          ),
                  ),
                  const Spacer(),
                  const Text(
                    'Nenhuma tentativa vem escolhida.',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Fechar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
