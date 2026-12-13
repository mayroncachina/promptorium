import 'package:flutter/material.dart';

import '../../../../core/providers/capabilities.dart' show isClaudeCode;
import '../../../../ui/providers/provider_logos.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../data/providers.dart' show appSettingsProvider;
import '../../../../ui/theme/tokens.dart';
import '../../../../ui/widgets/app_toast.dart';
import '../../../judge/judge_models.dart';
import '../../../judge/judge_service.dart';
import '../../../judge/judge_suggest.dart';
import '../../conversation_manager.dart' show ConversationException;
import '../../../../ui/widgets/markdown/app_markdown.dart';
import '../../../context/widgets/context_indicator.dart';
import '../../../sessions/session_manager.dart' show PendingApproval;
import '../../../sessions/timeline.dart' show TimelineItem;
import '../../../sessions/widgets/session_style.dart';
import '../../../sessions/widgets/side_panel.dart' show ApprovalCard;
import '../../../sessions/widgets/timeline_view.dart';
import '../compare_controller.dart';
import '../compare_judge.dart';
import '../compare_run.dart';
import '../compare_weight.dart';
import 'compare_bar.dart';
import 'compare_judge_strip.dart';
import 'compare_metrics.dart';
import 'judge_badge.dart';
import 'judge_panel.dart';

/// Below this width of the conversation area the columns become tabs
/// (R6, P7).
const compareColumnsMinWidth = 1100.0;

/// Height that the prompt and the columns (or tabs) need to show the
/// metrics in place and keep a useful answer (B3 do E2E da SPEC-124).
/// When the room above the judge's strip and the bar is shorter, the panel
/// goes compact: the prompt takes one line and the metrics leave for the
/// "Métricas" button, so the answer keeps its height with no scrolling.
double compareAreaMinHeight({required bool tabs}) => tabs ? 560 : 480;

/// Height of the columns (or tabs) in the compact panel: the card's header
/// and about 200 px of answer (ressalva do B3 no re-E2E da SPEC-124).
double compareCompactAreaHeight({required bool tabs}) => tabs ? 296 : 250;

/// What goes around the area in the panel: margins, the prompt, the
/// judge's strip and the bar to choose.
const compareChromeHeight = 300.0;

/// The header state of a side (R6): text and icon, never only the color
/// (R15).
({String text, String spoken, IconData icon, Color color}) compareStateOf(
  CompareSide s, {
  DateTime? now,
}) {
  final m = s.metrics;
  return switch (s.state) {
    CompareSideState.starting => (
      text: 'começando…',
      spoken: 'começando',
      icon: Icons.hourglass_empty,
      color: AppColors.textSecondary,
    ),
    CompareSideState.running => (
      text: 'rodando · ${compareElapsed(s, now: now)}',
      spoken: 'rodando',
      icon: Icons.autorenew,
      color: AppColors.teal,
    ),
    CompareSideState.done => (
      text: m == null ? 'pronta' : 'pronta · ${compareDuration(m.durationMs)}',
      spoken: m == null
          ? 'pronta'
          : 'pronta em ${compareDurationSpoken(m.durationMs)}',
      icon: Icons.check,
      color: AppColors.teal,
    ),
    CompareSideState.planReady => (
      text: 'plano pronto',
      spoken: 'com plano pronto',
      icon: Icons.assignment_turned_in_outlined,
      color: AppColors.amber,
    ),
    CompareSideState.stopped => (
      text: 'interrompida',
      spoken: 'interrompida',
      icon: Icons.pause_circle_outline,
      color: AppColors.textSecondary,
    ),
    CompareSideState.error => (
      text: 'parou: erro',
      spoken: 'parou com erro',
      icon: Icons.error_outline,
      color: AppColors.red,
    ),
  };
}

/// `Resposta B, Codex, gpt-6.2-sol, Perguntar, pronta em 24 segundos`
/// (R15; SPEC-108 R12).
String compareRegionLabel(CompareSide s) =>
    'Resposta ${s.letter}, ${compareProviderLabel(s.provider)}, '
    '${s.modelLabel}, ${s.mode.label}, ${compareStateOf(s).spoken}';

/// The comparison of a conversation waiting for a choice (R6–R14): the
/// prompt once, the two columns (or tabs) and the bar to choose.
class ComparePanel extends ConsumerWidget {
  const ComparePanel({
    super.key,
    required this.view,
    required this.root,
    required this.onChoose,
    required this.onDiscard,
  });

  final CompareView view;
  final String? root;
  final ValueChanged<String> onChoose;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final run = view.run;
    final ctl = ref.read(compareControllerProvider.notifier);
    final id = run.conversationId;
    // SPEC-124: the judge. It recommends; nothing is chosen for the person.
    ref.watch(appSettingsProvider);
    List<TimelineItem> itemsOf(String l) => view.liveOf(l).timeline.items;
    final readiness = compareJudgeReadiness(run);
    final ready = readiness.gate == CompareJudgeGate.ready;
    final hint = ready ? compareJudgeHint(run, itemsOf) : JudgeHint.none;
    // M6 do E2E: "Pedir de novo" keeps the verdict on screen until the new
    // one arrives (the controller replaces it only then).
    final verdict = run.verdict;
    final stripKind = compareJudgeStripKind(
      gate: readiness.gate,
      hint: hint,
      judging: view.judging != null,
      failed: view.judgeError != null,
      verdict: run.verdict,
    );
    JudgeEstimate? estimate;
    if (ready) {
      final options = ctl.judgeOptions(id);
      estimate = JudgeService.estimate(
        JudgeRequest(
          input: compareJudgeInput(run, itemsOf),
          cwd: '',
          ceilingTokens: options.ceilingTokens,
          doubleRead: options.doubleRead,
        ),
      );
    }
    Future<void> ask() async {
      try {
        await ctl.requestVerdict(id);
      } on ConversationException catch (e) {
        if (!context.mounted) return;
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showAppToast(SnackBar(content: Text(e.message)));
      }
    }

    void open() {
      final v = run.verdict;
      if (v == null) return;
      showCompareJudgePanel(context, run: run, verdict: v, onAskAgain: ask);
    }

    // D9: the badge goes over the recommended column; never on a tie.
    final badgeSide = verdict?.call.side;
    Widget column(CompareSide s, {bool metrics = true, bool badge = true}) =>
        _SideColumn(
          key: ValueKey('compare-column-${s.letter}'),
          run: run,
          side: s,
          live: view.liveOf(s.letter),
          root: root,
          onChoose: () => onChoose(s.letter),
          onStop: () => ctl.stop(id, s.letter),
          onResume: () => ctl.resume(id, s.letter),
          onApprove: (a, {required always, input}) => ctl.approve(
            id,
            s.letter,
            a.requestId,
            always: always,
            updatedInput: input,
          ),
          onDeny: (a) => ctl.deny(id, s.letter, a.requestId),
          metrics: metrics,
          // The tabs carry the badge in their header.
          badge: badge && badgeSide == s.letter ? verdict : null,
        );
    final h = run.at.toLocal();
    final time =
        '${h.hour.toString().padLeft(2, '0')}:${h.minute.toString().padLeft(2, '0')}';
    return LayoutBuilder(
      builder: (context, panel) {
        // B3: a short panel goes compact, so the answer keeps its height
        // with nothing to scroll around it.
        final compact =
            panel.maxHeight.isFinite &&
            panel.maxHeight <
                compareAreaMinHeight(
                      tabs: panel.maxWidth - 32 < compareColumnsMinWidth,
                    ) +
                    compareChromeHeight;
        return FocusTraversalGroup(
          // R15: "Pedir parecer" and "Ver parecer" come right before the
          // choice buttons in the Tab order.
          policy: OrderedTraversalPolicy(),
          child: Padding(
            key: ValueKey('compare-panel-$id'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, room) {
                      final tabs = room.maxWidth < compareColumnsMinWidth;
                      // Only a room too short even for the compact panel
                      // scrolls; the area keeps its height.
                      final areaHeight = compact
                          ? compareCompactAreaHeight(tabs: tabs)
                          : compareAreaMinHeight(tabs: tabs);
                      final scroll =
                          room.maxHeight.isFinite &&
                          room.maxHeight < areaHeight + (compact ? 48 : 0);
                      final prompt = Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            key: const ValueKey('compare-badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.amberTint,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: SessionColors.approvalBorder,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.view_column_outlined,
                                  size: 13,
                                  color: AppColors.amber,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  run.crossProvider
                                      ? 'Comparando · '
                                            '${compareProviderLabel(run.a.provider)} × '
                                            '${compareProviderLabel(run.b.provider)}'
                                      : 'Comparando',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.amber,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: SessionColors.selectedBg,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: SessionColors.selectedBorder,
                                ),
                              ),
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: run.prompt,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        color: AppColors.text,
                                      ),
                                    ),
                                    TextSpan(
                                      text: '   Você · $time',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                                key: const ValueKey('compare-prompt'),
                                maxLines: compact ? 1 : 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          if (compact) ...[
                            const SizedBox(width: 8),
                            SmallButton(
                              key: const ValueKey('compare-metrics-open'),
                              label: 'Métricas',
                              icon: Icons.insights_outlined,
                              height: 30,
                              semanticLabel: 'Ver as métricas dos dois lados',
                              onTap: () => _showCompareMetrics(context, view),
                            ),
                          ],
                        ],
                      );
                      final area = FocusTraversalOrder(
                        order: const NumericFocusOrder(2),
                        child: LayoutBuilder(
                          builder: (context, c) {
                            if (c.maxWidth >= compareColumnsMinWidth) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: column(run.a, metrics: !compact),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: column(run.b, metrics: !compact),
                                  ),
                                ],
                              );
                            }
                            return _Tabs(
                              run: run,
                              view: view,
                              column: column,
                              badgeSide: badgeSide,
                              verdict: verdict,
                              compact: compact,
                            );
                          },
                        ),
                      );
                      if (!scroll) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            prompt,
                            const SizedBox(height: 10),
                            Expanded(child: area),
                          ],
                        );
                      }
                      return Scrollbar(
                        child: SingleChildScrollView(
                          key: const ValueKey('compare-scroll'),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              prompt,
                              const SizedBox(height: 10),
                              SizedBox(height: areaHeight, child: area),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (stripKind != CompareJudgeStripKind.none) ...[
                  const SizedBox(height: 10),
                  CompareJudgeStrip(
                    kind: stripKind,
                    estimate: estimate,
                    reason: readiness.reason,
                    judging: view.judging,
                    error: view.judgeError,
                    verdict: run.verdict,
                    onAsk: ready ? ask : null,
                    onCancel: () => ctl.cancelVerdict(id),
                    onOpen: open,
                    compact: compact,
                  ),
                ],
                const SizedBox(height: 10),
                FocusTraversalOrder(
                  order: const NumericFocusOrder(3),
                  child: _ChooseBar(
                    run: run,
                    onStopBoth: () => ctl.stopBoth(id),
                    onDiscard: onDiscard,
                    compact: compact,
                    // R2: no suggestion, the button stays in the bar.
                    judge: ready && stripKind == CompareJudgeStripKind.none
                        ? JudgeAskButton(estimate: estimate, onTap: ask)
                        : null,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "Ver parecer" of the Prompt (R10): the side labels carry the provider,
/// the judge's blind order and the same-provider warning (R13).
Future<void> showCompareJudgePanel(
  BuildContext context, {
  required CompareRun run,
  required JudgeVerdict verdict,
  VoidCallback? onAskAgain,
}) {
  final at = (verdict.createdAt ?? run.at).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return showJudgePanel(
    context,
    verdict: verdict,
    sideLabels: {
      for (final s in run.sides)
        s.letter: '${s.letter} · ${compareProviderLabel(s.provider)}',
    },
    sideProviders: {for (final s in run.sides) s.letter: s.provider},
    subtitle:
        'parecer de ${two(at.day)}/${two(at.month)}, '
        '${two(at.hour)}:${two(at.minute)}',
    materialNote:
        'O juiz leu o seu prompt, '
        '${run.handoff != null ? 'o contexto de partida, ' : ''}'
        'as duas respostas${run.sides.any((s) => s.plan != null) ? ' e planos' : ''} '
        'e os arquivos lidos por cada lado, sem nome de provedor, modelo nem '
        'segredos.',
    footerHint: run.status == CompareStatus.open
        ? 'Escolha em “Continuar com esta”, na coluna.'
        : null,
    onAskAgain: run.status == CompareStatus.open ? onAskAgain : null,
  );
}

/// Narrow window (R6): tabs "A · Sonnet" / "B · Opus", the metrics of both
/// on top.
class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.run,
    required this.view,
    required this.column,
    this.badgeSide,
    this.verdict,
    this.compact = false,
  });

  final CompareRun run;
  final CompareView view;

  /// Short room (B3): no metrics on top, the badge goes in the tab.
  final bool compact;

  /// The side the judge recommends (SPEC-124 R10).
  final String? badgeSide;
  final JudgeVerdict? verdict;
  final Widget Function(CompareSide, {bool metrics, bool badge}) column;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(
        key: const ValueKey('compare-tabs'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final s in run.sides)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(left: 14, top: 4),
                          child: Row(
                            children: [
                              CompareLetter(s.letter, size: 16),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  run.crossProvider ? s.fullLabel : s.label,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                              if (badgeSide == s.letter && verdict != null) ...[
                                const SizedBox(width: 8),
                                JudgeBadge(
                                  key: ValueKey('judge-badge-${s.letter}'),
                                  verdict: verdict!,
                                ),
                              ],
                            ],
                          ),
                        ),
                        CompareMetricsView(
                          run: run,
                          side: s,
                          calls: view.liveOf(s.letter).calls,
                        ),
                        _SideContext(side: s, live: view.liveOf(s.letter)),
                      ],
                    ),
                  ),
              ],
            ),
          TabBar(
            labelColor: AppColors.amber,
            unselectedLabelColor: AppColors.textSecondary,
            indicatorColor: AppColors.amber,
            tabs: [
              for (final s in run.sides)
                Tab(
                  key: ValueKey('compare-tab-${s.letter}'),
                  height: compact ? 36 : null,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          run.crossProvider
                              ? '${s.letter} · '
                                    '${compareProviderLabel(s.provider)} · '
                                    '${s.modelLabel}'
                              : '${s.letter} · ${s.modelLabel}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (compact &&
                          badgeSide == s.letter &&
                          verdict != null) ...[
                        const SizedBox(width: 8),
                        JudgeBadge(
                          key: ValueKey('judge-badge-${s.letter}'),
                          verdict: verdict!,
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
          SizedBox(height: compact ? 4 : 8),
          Expanded(
            child: TabBarView(
              // The metrics are on top already (or behind "Métricas").
              children: [
                for (final s in run.sides)
                  column(s, metrics: false, badge: false),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SideColumn extends StatelessWidget {
  const _SideColumn({
    super.key,
    required this.run,
    required this.side,
    required this.live,
    required this.root,
    required this.onChoose,
    required this.onStop,
    required this.onResume,
    required this.onApprove,
    required this.onDeny,
    this.metrics = true,
    this.badge,
  });

  final CompareRun run;
  final CompareSide side;
  final CompareLive live;
  final bool metrics;

  /// The judge recommends this side (SPEC-124 R10): the badge sits on the
  /// column's top edge; the choice button does not move nor change.
  final JudgeVerdict? badge;
  final String? root;
  final VoidCallback onChoose;
  final VoidCallback onStop;
  final VoidCallback onResume;
  final Future<void> Function(
    PendingApproval a, {
    required bool always,
    Map<String, dynamic>? input,
  })
  onApprove;
  final Future<void> Function(PendingApproval a) onDeny;

  @override
  Widget build(BuildContext context) {
    final s = side;
    final plan = s.plan;
    final footer = live.approvals.isEmpty && (plan == null || plan.isEmpty)
        ? (s.error != null && s.state == CompareSideState.error
              ? Text(
                  s.error!,
                  style: const TextStyle(fontSize: 12, color: AppColors.red),
                )
              : null)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final a in live.approvals) ...[
                ApprovalCard(
                  key: ValueKey('compare-approval-${s.letter}-${a.requestId}'),
                  approval: a,
                  onOpen: () {},
                  onApprove: ({required always, input}) =>
                      onApprove(a, always: always, input: input),
                  onDeny: () => onDeny(a),
                ),
                const SizedBox(height: 8),
              ],
              // The Codex plan is its answer, already above (SPEC-108 R3).
              if (plan != null && plan.isNotEmpty)
                Container(
                  key: ValueKey('compare-plan-${s.letter}'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.amberTint,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: SessionColors.approvalBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Plano pronto · aprovar só depois de escolher este '
                        'lado',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.amber,
                        ),
                      ),
                      if (isClaudeCode(s.provider)) ...[
                        const SizedBox(height: 6),
                        AppMarkdown(data: plan),
                      ],
                    ],
                  ),
                ),
            ],
          );
    final region = Semantics(
      container: true,
      explicitChildNodes: true,
      label: compareRegionLabel(s),
      child: FocusTraversalGroup(
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppColors.panel,
            borderRadius: BorderRadius.circular(10),
            // R14c: the border of each side in the provider's color.
            border: Border.all(
              color: (providerIdentityColor(s.provider) ?? AppColors.border)
                  .withValues(alpha: 0.55),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                side: s,
                onChoose: onChoose,
                onStop: onStop,
                onResume: onResume,
              ),
              const Divider(height: 1),
              Expanded(
                child: ReadingCommands(
                  child: TimelineListView(
                    key: ValueKey('compare-timeline-${s.letter}'),
                    items: live.timeline.items,
                    root: root,
                    waitingTools: {
                      for (final a in live.approvals) ?a.request.toolUseId,
                    },
                    footer: footer,
                    assistantName: s.fullLabel,
                    emptyText: s.state.live
                        ? 'Começando…'
                        : 'Sem resposta deste lado.',
                  ),
                ),
              ),
              if (metrics) ...[
                const Divider(height: 1),
                // SPEC-087 R11: each side has its own window, reading, limit
                // and threshold; nothing is summed between the sides.
                _SideContext(side: s, live: live),
                CompareMetricsView(run: run, side: s, calls: live.calls),
              ],
            ],
          ),
        ),
      ),
    );
    final v = badge;
    if (v == null) return region;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: region),
        Positioned(
          top: -11,
          left: 12,
          child: JudgeBadge(
            key: ValueKey('judge-badge-${s.letter}'),
            verdict: v,
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.side,
    required this.onChoose,
    required this.onStop,
    required this.onResume,
  });

  final CompareSide side;
  final VoidCallback onChoose;
  final VoidCallback onStop;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final s = side;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
      child: Row(
        children: [
          CompareLetter(s.letter),
          const SizedBox(width: 8),
          // SPEC-108 R6: who answers on this side.
          ProviderChip(
            s.provider,
            key: ValueKey('compare-chip-${s.letter}'),
            dense: true,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: s.modelLabel,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.text,
                    ),
                  ),
                  TextSpan(
                    text: ' ${s.effortSuffix} · ${s.mode.label}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          CompareTicker(
            active: s.state == CompareSideState.running,
            builder: (_) {
              final st = compareStateOf(s);
              return Row(
                key: ValueKey('compare-state-${s.letter}'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(st.icon, size: 13, color: st.color),
                  const SizedBox(width: 4),
                  Text(
                    st.text,
                    style: TextStyle(fontSize: 12, color: st.color),
                  ),
                ],
              );
            },
          ),
          const SizedBox(width: 10),
          if (s.state.live)
            SmallButton(
              key: ValueKey('compare-stop-${s.letter}'),
              label: 'Parar',
              icon: Icons.stop_circle_outlined,
              color: AppColors.text,
              height: 28,
              semanticLabel: 'Parar o lado ${s.letter}',
              onTap: onStop,
            )
          else ...[
            if (s.state == CompareSideState.stopped ||
                s.state == CompareSideState.error) ...[
              SmallButton(
                key: ValueKey('compare-resume-${s.letter}'),
                label: 'Retomar',
                height: 28,
                semanticLabel: 'Retomar o lado ${s.letter}',
                onTap: onResume,
              ),
              const SizedBox(width: 6),
            ],
            if (s.state.choosable)
              Semantics(
                button: true,
                label: 'Continuar com a resposta ${s.letter}',
                excludeSemantics: true,
                child: AmberButton(
                  key: ValueKey('compare-choose-${s.letter}'),
                  label: 'Continuar com esta',
                  height: 28,
                  onTap: onChoose,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _ChooseBar extends StatelessWidget {
  const _ChooseBar({
    required this.run,
    required this.onStopBoth,
    required this.onDiscard,
    this.judge,
    this.compact = false,
  });

  final CompareRun run;
  final VoidCallback onStopBoth;
  final VoidCallback onDiscard;

  /// Short panel (B3): one line; the notes go to the tooltip of the ratio.
  final bool compact;

  /// "Pedir parecer" without a suggestion (SPEC-124 R2).
  final Widget? judge;

  @override
  Widget build(BuildContext context) {
    const text = TextStyle(fontSize: 13, color: AppColors.textSecondary);
    // SPEC-108 R7: between the sides, time and tokens; never US\$.
    final ratio = compareTimeTokens(run.a, run.b);
    return Container(
      key: const ValueKey('compare-choose-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.view_column_outlined,
            size: 15,
            color: AppColors.textSecondary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (ratio == null)
                  const Text(compareBlockedMessage, style: text)
                else
                  Tooltip(
                    message: compact && run.crossProvider
                        ? [
                            if (run.allDone) compareNoRatio,
                            compareTokenizersHint,
                          ].join('\n')
                        : '',
                    child: Text(
                      ratio,
                      key: const ValueKey('compare-time-tokens'),
                      style: text.copyWith(color: AppColors.text),
                    ),
                  ),
                if (!compact && run.crossProvider && run.allDone)
                  Text(
                    compareNoRatio,
                    key: const ValueKey('compare-no-ratio'),
                    style: text.copyWith(fontSize: 11),
                  ),
                if (!compact && run.crossProvider && ratio != null)
                  Text(
                    compareTokenizersHint,
                    key: const ValueKey('compare-tokenizers'),
                    style: text.copyWith(fontSize: 11),
                  ),
              ],
            ),
          ),
          if (judge != null) ...[judge!, const SizedBox(width: 8)],
          if (run.anyLive) ...[
            SmallButton(
              key: const ValueKey('compare-stop-both'),
              label: 'Parar os dois',
              icon: Icons.stop_circle_outlined,
              height: 30,
              onTap: onStopBoth,
            ),
            const SizedBox(width: 8),
          ],
          SmallButton(
            key: const ValueKey('compare-discard'),
            label: 'Descartar os dois',
            color: AppColors.red,
            border: SessionColors.stopBorder,
            height: 30,
            onTap: onDiscard,
          ),
        ],
      ),
    );
  }
}

/// "Descartar os dois" asks first (R12).
Future<bool> confirmDiscardCompare(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Descartar as duas respostas?'),
        content: const Text(
          'O que ainda roda para, os dois lados são apagados e a conversa '
          'volta ao ponto de antes, com o prompt de volta no composer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            key: const ValueKey('compare-discard-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Descartar os dois',
              style: TextStyle(color: AppColors.red),
            ),
          ),
        ],
      ),
    ) ??
    false;

/// "Métricas" of the compact panel (B3): the metrics and the meter of
/// each side, as they show in place when there is room.
Future<void> _showCompareMetrics(BuildContext context, CompareView view) {
  final run = view.run;
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('compare-metrics-dialog'),
      title: const Text('Métricas dos dois lados'),
      content: SizedBox(
        width: 720,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final s in run.sides) ...[
                Row(
                  children: [
                    CompareLetter(s.letter, size: 16),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        s.fullLabel,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                CompareMetricsView(
                  run: run,
                  side: s,
                  calls: view.liveOf(s.letter).calls,
                ),
                _SideContext(side: s, live: view.liveOf(s.letter)),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
      ],
    ),
  );
}

/// The meter of one side (SPEC-087 R11) and its subagents.
class _SideContext extends StatelessWidget {
  const _SideContext({required this.side, required this.live});

  final CompareSide side;
  final CompareLive live;

  @override
  Widget build(BuildContext context) {
    final snap = live.timeline.context.snapshot;
    return Padding(
      key: ValueKey('compare-context-${side.letter}'),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ContextIndicator(
            snapshot: snap,
            alive: side.state.live,
            dense: true,
            trailingLabel: 'contexto próprio',
            onOpen: () {},
          ),
          if (snap.subagents.isNotEmpty)
            SubagentContextNote(subagents: snap.subagents),
        ],
      ),
    );
  }
}
