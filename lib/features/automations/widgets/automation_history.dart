// SPEC-120 T5 · O histórico (R15): cada execução com a regra, o evento, a
// origem, o modo, o resultado, os tokens e o que a ação produziu.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart' show SmallButton;
import '../automation_actions.dart' show AutomationLinks;
import '../automation_rule.dart';
import '../automation_store.dart';
import '../automations_backend.dart';
import 'automation_links_nav.dart';
import 'automation_style.dart';

/// R15: the history shows the last 7 days.
const automationHistoryWindow = Duration(days: 7);

final automationRunsProvider = FutureProvider.autoDispose
    .family<List<AutomationRunRecord>, Workspace>((ref, ws) {
      final backend = ref.watch(automationsBackendProvider);
      final sub = backend.changes.listen((id) {
        if (id == ws.id) ref.invalidateSelf();
      });
      ref.onDispose(sub.cancel);
      return backend.runs(ws);
    });

/// Whether a run newer than [held] of the same rule spent: [runs] newest
/// first, as the log gives them.
bool automationHeldRanLater(
  AutomationRunRecord held,
  List<AutomationRunRecord> runs,
) {
  if (held.result != AutomationRunResult.held) return false;
  for (final r in runs) {
    if (identical(r, held) || r.id == held.id) return false;
    if (r.ruleId == held.ruleId &&
        r.result.spends &&
        r.startedAt.isAfter(held.startedAt)) {
      return true;
    }
  }
  return false;
}

/// The result with its why: `rodou · 1 alto`, `em espera · teto do dia`.
/// A why that already starts with the result (`parou no teto de 30000
/// tokens…`) is not repeated.
String automationResultText(AutomationRunRecord r) {
  final why = r.detail ?? '';
  if (why.isEmpty) return r.result.label;
  if (why.startsWith(r.result.label)) return why;
  return '${r.result.label} · $why';
}

/// What the action produced (R15), as the column says it. [ranLater]: a
/// newer run of the same rule already took the events of a hold, so it no
/// longer "roda depois" (N6 of the re-E2E).
String automationProducedText(
  AutomationRunRecord r,
  DateTime now, {
  bool ranLater = false,
}) {
  if (r.result == AutomationRunResult.lost) return 'não rodou';
  if (r.result == AutomationRunResult.held) {
    return ranLater ? 'rodou depois' : 'roda depois';
  }
  final code = r.target?.specCode;
  return switch (AutomationLinks.parse(r.link)?.$1) {
    'bugs:varredura' =>
      'Varredura de ${automationWhen(r.startedAt, now).split(' ').first}',
    'critica' => code == null ? 'Crítica' : 'Crítica da $code',
    'revisao' => code == null ? 'Revisão' : 'Revisão da $code',
    'ci' => 'Correção do CI',
    _ =>
      r.action == AutomationAction.notify && r.result == AutomationRunResult.ran
          ? 'Aviso no sino'
          : '—',
  };
}

class AutomationHistoryView extends ConsumerStatefulWidget {
  const AutomationHistoryView({
    super.key,
    required this.workspace,
    required this.onBack,
    this.now,
  });

  final Workspace workspace;
  final VoidCallback onBack;
  final DateTime? now;

  @override
  ConsumerState<AutomationHistoryView> createState() =>
      _AutomationHistoryViewState();
}

class _AutomationHistoryViewState extends ConsumerState<AutomationHistoryView> {
  String? _rule;
  AutomationRunResult? _result;

  @override
  Widget build(BuildContext context) {
    final now = widget.now ?? DateTime.now();
    final since = now.subtract(automationHistoryWindow);
    final all = [
      for (final r
          in ref.watch(automationRunsProvider(widget.workspace)).value ??
              const <AutomationRunRecord>[])
        if (!r.startedAt.isBefore(since) ||
            r.result == AutomationRunResult.lost)
          r,
    ];
    final ofRule = [
      for (final r in all)
        if (_rule == null || r.ruleId == _rule) r,
    ];
    final shown = [
      for (final r in ofRule)
        if (_result == null || r.result == _result) r,
    ];
    final tokens = all.fold(0, (a, r) => a + r.tokens);
    final rules = <String, String>{for (final r in all) r.ruleId: r.ruleName};
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

    return SingleChildScrollView(
      key: const ValueKey('automation-history'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              InkWell(
                onTap: widget.onBack,
                child: const Text('Automações ›', style: muted),
              ),
              const SizedBox(width: 6),
              const Text(
                'Histórico',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'últimos 7 dias · ${all.length} '
                  '${all.length == 1 ? 'execução' : 'execuções'} · '
                  '${automationTokens(tokens)} tokens',
                  style: muted,
                ),
              ),
              SmallButton(
                key: const ValueKey('automation-history-back'),
                label: 'Voltar às regras',
                onTap: widget.onBack,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              PopupMenuButton<String?>(
                key: const ValueKey('automation-history-rule'),
                tooltip: 'Regra',
                color: AppColors.panelSolid,
                onSelected: (v) => setState(() => _rule = v),
                itemBuilder: (_) => [
                  const PopupMenuItem<String?>(
                    value: null,
                    child: Text('Todas as regras'),
                  ),
                  for (final e in rules.entries)
                    PopupMenuItem<String?>(value: e.key, child: Text(e.value)),
                ],
                child: Container(
                  height: 28,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceRaised,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.borderHover),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _rule == null
                            ? 'Todas as regras'
                            : rules[_rule] ?? _rule!,
                        style: const TextStyle(fontSize: 12),
                      ),
                      const Icon(Icons.expand_more, size: 16),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final res in AutomationRunResult.values)
                      if (ofRule.where((r) => r.result == res).length
                          case final n when n > 0)
                        _ResultChip(
                          result: res,
                          count: n,
                          on: _result == res,
                          onTap: () => setState(
                            () => _result = _result == res ? null : res,
                          ),
                        ),
                  ],
                ),
              ),
              const Text('Origem: ', style: muted),
              for (final o in AutomationRunOrigin.values) ...[
                const SizedBox(width: 4),
                AutomationOriginTag(o),
              ],
            ],
          ),
          const SizedBox(height: 10),
          AutomationBox(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                const _HistoryRow.header(),
                if (shown.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'Nenhuma execução nos últimos 7 dias.',
                      key: ValueKey('automation-history-empty'),
                      style: muted,
                    ),
                  ),
                for (final r in shown)
                  _HistoryRow(
                    record: r,
                    now: now,
                    ranLater: automationHeldRanLater(r, all),
                    onOpen: automationLinkOpens(r.link)
                        ? () => openAutomationLink(ref, r.link)
                        : null,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            'Cada execução guarda a regra, o evento, a origem, o modo, o '
            'resultado, os tokens e o link para o que a ação produziu.',
            style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
          ),
        ],
      ),
    );
  }
}

class _ResultChip extends StatelessWidget {
  const _ResultChip({
    required this.result,
    required this.count,
    required this.on,
    required this.onTap,
  });

  final AutomationRunResult result;
  final int count;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    key: ValueKey('automation-history-result-${result.key}'),
    onTap: onTap,
    borderRadius: BorderRadius.circular(6),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: on ? AppColors.amberTint : AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: on ? const Color(0xFF7A5A20) : AppColors.borderHover,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            result == AutomationRunResult.lost
                ? Icons.circle_outlined
                : Icons.circle,
            size: 8,
            color: automationResultColor(result),
          ),
          const SizedBox(width: 5),
          Text(
            '${result.label} $count',
            style: const TextStyle(fontSize: 11.5),
          ),
        ],
      ),
    ),
  );
}

/// The "Produziu" cell: a link when it opens somewhere (R15).
class _Produced extends StatelessWidget {
  const _Produced({super.key, required this.text, this.onOpen});

  final String text;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        color: text == '—' ? AppColors.textMuted : AppColors.teal,
        decoration: onOpen == null ? null : TextDecoration.underline,
        decorationColor: AppColors.teal.withValues(alpha: .5),
      ),
    );
    if (onOpen == null) return label;
    return Align(
      alignment: Alignment.centerLeft,
      child: Tooltip(
        message: 'Abrir $text',
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onOpen,
          child: label,
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required AutomationRunRecord this.record,
    this.now,
    this.onOpen,
    this.ranLater = false,
  }) : header = false;

  const _HistoryRow.header()
    : record = null,
      now = null,
      onOpen = null,
      ranLater = false,
      header = true;

  /// See [automationHeldRanLater].
  final bool ranLater;

  final AutomationRunRecord? record;
  final DateTime? now;
  final bool header;

  /// "Produziu" opens what the run produced (the scan, the spec, the
  /// session); null when it points nowhere.
  final VoidCallback? onOpen;

  static const _widths = [96.0, null, null, 90.0, 100.0, null, 70.0, null];
  static const _flex = [0, 3, 3, 0, 0, 3, 0, 2];

  @override
  Widget build(BuildContext context) {
    const head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: .6,
      color: AppColors.textSecondary,
    );
    final r = record;
    final lost = r?.result == AutomationRunResult.lost;
    final dim = lost ? AppColors.textSecondary : AppColors.text;
    final cells = header
        ? const <Widget>[
            Text('QUANDO', style: head),
            Text('REGRA', style: head),
            Text('EVENTO', style: head),
            Text('ORIGEM', style: head),
            Text('MODO', style: head),
            Text('RESULTADO', style: head),
            Text('TOKENS', style: head),
            Text('PRODUZIU', style: head),
          ]
        : <Widget>[
            Text(
              lost
                  ? 'até ${automationWhen(r!.startedAt, now!).split(' ').first}'
                  : automationWhen(r!.startedAt, now!),
              style: TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 12,
                color: dim,
              ),
            ),
            Text(
              r.ruleName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: dim),
            ),
            Text(
              automationRunEventsLine(r),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: dim),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: AutomationOriginTag(r.origin),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: AutomationModeTag(r.mode),
            ),
            Row(
              children: [
                Icon(
                  lost ? Icons.circle_outlined : Icons.circle,
                  size: 8,
                  color: automationResultColor(r.result),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    automationResultText(r),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: r.result == AutomationRunResult.held
                          ? AppColors.lilac
                          : dim,
                    ),
                  ),
                ),
              ],
            ),
            Text(
              r.tokens == 0 && !r.result.spends
                  ? '—'
                  : automationTokens(r.tokens),
              style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
            ),
            _Produced(
              key: ValueKey('automation-run-open-${r.id}'),
              text: automationProducedText(r, now!, ranLater: ranLater),
              onOpen: onOpen,
            ),
          ];
    return Container(
      key: r == null ? null : ValueKey('automation-run-${r.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1E232C))),
      ),
      child: Row(
        children: [
          for (final (i, c) in cells.indexed) ...[
            if (i > 0) const SizedBox(width: 10),
            if (_widths[i] case final w?)
              SizedBox(width: w, child: c)
            else
              Expanded(flex: _flex[i], child: c),
          ],
        ],
      ),
    );
  }
}

/// The events of a run in the history (M4): the engine's summary of a group
/// already starts with "N eventos" (a recovered run); the count goes in
/// front only when it does not.
String automationRunEventsLine(AutomationRunRecord r) {
  if (r.events <= 1) return r.summary;
  final count = '${r.events} eventos';
  if (r.summary.startsWith(count)) return r.summary;
  return r.summary.isEmpty ? count : '$count · ${r.summary}';
}
