// SPEC-117 T3 · Projeto › Bugs (R1): the new scan, the running scan or the
// findings of the last one, and the history underneath.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database.dart' show Workspace;
import '../../../ui/theme/tokens.dart';
import '../bug_contract.dart';
import '../bug_issue_watcher.dart' show bugIssueCheckProvider;
import 'bug_finding_detail.dart';
import 'bug_findings_table.dart';
import 'bug_scan_form.dart';
import 'bug_scan_progress.dart';
import 'bug_screen_providers.dart';
import 'bug_style.dart';
import '../../automations/automation_actions.dart' show AutomationLinks;
import '../../automations/automations_backend.dart'
    show automationOriginsProvider;
import '../../automations/widgets/automation_style.dart'
    show AutomationByRuleTag;

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

/// The side panel goes under the main column below this width.
const bugsSplitBreakpoint = 1000.0;

class BugsTab extends ConsumerStatefulWidget {
  const BugsTab({super.key, required this.workspace});

  final Workspace workspace;

  @override
  ConsumerState<BugsTab> createState() => _BugsTabState();
}

class _BugsTabState extends ConsumerState<BugsTab> {
  /// "Nova varredura" was asked for.
  var _form = false;

  /// The scan whose findings show (null = the latest).
  int? _scanId;

  /// The scan this screen started (or found running).
  int? _runningId;

  /// The detail open: the visible ids and the position.
  List<int>? _detailIds;
  var _detailIndex = 0;

  Workspace get _ws => widget.workspace;

  void _started(int id) {
    setState(() {
      _runningId = id;
      _form = false;
      _scanId = id;
    });
    ref.invalidate(bugScansProvider(_ws.id));
  }

  void _finished() {
    setState(() {
      _scanId = _runningId ?? _scanId;
      _runningId = null;
      _form = false;
    });
    ref.invalidate(bugScansProvider(_ws.id));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeAsked());
  }

  /// SPEC-120 R15: a scan asked from outside ("Produziu" in the history of
  /// the rules).
  void _takeAsked() {
    if (!mounted) return;
    final id = ref.read(bugsOpenScanProvider.notifier).consume();
    if (id == null) return;
    setState(() {
      _detailIds = null;
      _form = false;
      _scanId = id;
    });
    ref.invalidate(bugScansProvider(_ws.id));
    ref.invalidate(automationOriginsProvider(_ws.id));
  }

  void _openScan(BugScan scan) => setState(() {
    _detailIds = null;
    _form = false;
    if (!scan.state.finished && scan.id != null) {
      _runningId = scan.id;
    }
    _scanId = scan.id;
  });

  @override
  Widget build(BuildContext context) {
    final api = tryReadBug(ref, bugScanApiProvider);
    final store = tryReadBug(ref, bugStoreProvider);
    if (api == null || store == null) {
      return const Center(
        key: ValueKey('bugs-unavailable'),
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'O bug finder ainda não está disponível nesta versão.',
            style: _muted,
          ),
        ),
      );
    }
    // R16: opening the tab checks the issues of the findings (the badge
    // and resolved / dismissed), as the Quadro does for the specs.
    ref.watch(bugIssueCheckProvider(_ws.id));
    ref.listen(bugsOpenScanProvider, (_, asked) {
      if (asked != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _takeAsked());
      }
    });
    // SPEC-120 R16: the scans a rule started say so.
    final origins =
        ref.watch(automationOriginsProvider(_ws.id)).value ??
        const <String, String>{};
    String? byRule(int? id) =>
        id == null ? null : origins[AutomationLinks.bugScan(id)];
    final running = _runningId ?? api.runningScan(_ws);
    final scans = ref.watch(bugScansProvider(_ws.id));
    final history = scans.value ?? const <BugScan>[];
    _takeFocus(history);

    final Widget body;
    if (_detailIds case final ids? when _scanId != null) {
      body = BugFindingDetail(
        key: ValueKey('bug-detail-$_scanId'),
        workspace: _ws,
        scanId: _scanId!,
        ids: ids,
        index: _detailIndex,
        onBack: () => setState(() => _detailIds = null),
        onIndex: (i) => setState(() => _detailIndex = i),
      );
    } else if (running != null && !_form) {
      _runningId ??= running;
      body = _split(
        main: [
          if (byRule(running) case final rule?) _byRuleLine(rule),
          BugScanProgressView(
            key: ValueKey('bug-progress-$running'),
            scanId: running,
            onFinished: _finished,
          ),
        ],
        side: BugProgressSide(scanId: running),
      );
    } else if (_form || (scans.hasValue && history.isEmpty) || scans.hasError) {
      body = _split(
        main: [
          BugScanForm(workspace: _ws, onStarted: _started),
          if (scans.hasError) ...[
            const SizedBox(height: 12),
            Text(
              'Não deu para ler o histórico: ${scans.error}',
              style: const TextStyle(fontSize: 12, color: AppColors.red),
            ),
          ],
          ..._history(history, current: null, byRule: byRule),
        ],
        side: BugFormSide(workspace: _ws),
      );
    } else if (!scans.hasValue) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else {
      final id = _scanId ?? history.first.id!;
      body = _split(
        main: [
          if (byRule(id) case final rule?) _byRuleLine(rule),
          BugFindingsView(
            key: ValueKey('bug-findings-$id'),
            workspace: _ws,
            scanId: id,
            onOpen: (ids, i) => setState(() {
              _scanId = id;
              _detailIds = ids;
              _detailIndex = i;
            }),
            onNewScan: () => setState(() => _form = true),
          ),
          ..._history(history, current: id, byRule: byRule),
        ],
        side: BugFindingsSide(scanId: id),
      );
    }
    return KeyedSubtree(key: const ValueKey('bugs-tab'), child: body);
  }

  /// SPEC-123: the box asked for a finding. Opens its detail in the newest
  /// finished scan that has it.
  void _takeFocus(List<BugScan> history) {
    final focus = ref.watch(bugFocusProvider);
    if (focus == null || focus.workspaceId != _ws.id) return;
    for (final scan in history) {
      final id = scan.id;
      if (id == null || !scan.state.finished) continue;
      final findings = ref.watch(bugFindingsProvider(id)).value;
      if (findings == null) return;
      final i = findings.indexWhere(
        (f) => f.fingerprint == focus.fingerprint && f.id != null,
      );
      if (i < 0) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(bugFocusProvider.notifier).clear();
        setState(() {
          _form = false;
          _scanId = id;
          _detailIds = [for (final f in findings) ?f.id];
          _detailIndex = _detailIds!.indexOf(findings[i].id!);
        });
      });
      return;
    }
    // Every scan read and none has it (gone meanwhile): forget it.
    if (history.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(bugFocusProvider.notifier).clear();
      });
    }
  }

  Widget _split({required List<Widget> main, required Widget side}) =>
      LayoutBuilder(
        builder: (context, box) {
          const pad = EdgeInsets.fromLTRB(24, 16, 24, 24);
          if (box.maxWidth < bugsSplitBreakpoint) {
            return SingleChildScrollView(
              padding: pad,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [...main, const SizedBox(height: 24), side],
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: pad,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: main,
                  ),
                ),
              ),
              Container(
                width: 326,
                decoration: const BoxDecoration(
                  border: Border(left: BorderSide(color: AppColors.border)),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: side,
                ),
              ),
            ],
          );
        },
      );

  /// SPEC-120 R16: "por regra · Bugs depois do merge" above the scan.
  Widget _byRuleLine(String rule) => Padding(
    key: const ValueKey('bug-scan-by-rule'),
    padding: const EdgeInsets.only(bottom: 10),
    child: Align(
      alignment: Alignment.centerLeft,
      child: AutomationByRuleTag(rule),
    ),
  );

  List<Widget> _history(
    List<BugScan> scans, {
    required int? current,
    required String? Function(int?) byRule,
  }) {
    final others = [
      for (final s in scans)
        if (s.id != current) s,
    ];
    if (others.isEmpty) return const [];
    return [
      const SizedBox(height: 22),
      const BugLabel('Varreduras anteriores'),
      const SizedBox(height: 8),
      BugBox(
        padding: EdgeInsets.zero,
        child: Column(
          key: const ValueKey('bug-history'),
          children: [
            for (final (i, s) in others.indexed)
              _HistoryRow(
                scan: s,
                byRule: byRule(s.id),
                last: i == others.length - 1,
                onTap: () => _openScan(s),
              ),
          ],
        ),
      ),
    ];
  }
}

/// "3 viraram issue · 1 corrigido · 2 descartados · 5 em aberto".
String bugScanBreakdown(List<BugFinding> findings) {
  var issue = 0, fixed = 0, dismissed = 0, open = 0;
  for (final f in findings) {
    switch (f.state) {
      case BugFindingState.withIssue:
        issue++;
      case BugFindingState.resolved:
        if (f.issue != null) issue++;
        fixed++;
      case BugFindingState.dismissed:
        dismissed++;
      case BugFindingState.open ||
          BugFindingState.notFoundAgain ||
          BugFindingState.fixing:
        if (f.issue != null) {
          issue++;
        } else {
          open++;
        }
    }
  }
  return [
    if (issue > 0) '$issue ${issue == 1 ? 'virou issue' : 'viraram issue'}',
    if (fixed > 0) '$fixed ${fixed == 1 ? 'corrigido' : 'corrigidos'}',
    if (dismissed > 0)
      '$dismissed ${dismissed == 1 ? 'descartado' : 'descartados'}',
    if (open > 0) '$open em aberto',
  ].join(' · ');
}

class _HistoryRow extends ConsumerWidget {
  const _HistoryRow({
    required this.scan,
    required this.last,
    required this.onTap,
    this.byRule,
  });

  final BugScan scan;

  /// The rule that started it (SPEC-120 R16).
  final String? byRule;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = scan;
    final findings = s.id == null
        ? null
        : ref.watch(bugFindingsProvider(s.id!)).value;
    final state = switch (s.state) {
      BugScanState.running => 'rodando',
      BugScanState.stopped => 'parada',
      BugScanState.interrupted => 'interrompida',
      BugScanState.capped => 'parou no teto',
      BugScanState.failed => 'falhou',
      BugScanState.done => null,
    };
    final meta = [
      s.request.depth.label.toLowerCase(),
      if (s.request.scheduled && byRule == null) 'agendada',
      ?state,
    ].join(' · ');
    return InkWell(
      key: ValueKey('bug-history-${s.id}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          border: last
              ? null
              : const Border(bottom: BorderSide(color: Color(0xFF1E232C))),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 96,
              child: Text(bugWhen(s.startedAt), style: bugMono),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 4,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: s.request.scope.label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    TextSpan(
                      text: ' · $meta',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            if (byRule case final rule?) ...[
              const SizedBox(width: 8),
              Flexible(
                flex: 3,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: AutomationByRuleTag(
                      rule,
                      key: ValueKey('bug-history-by-rule-${s.id}'),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 12),
            SizedBox(
              width: 86,
              child: Text(
                '${s.findings} ${s.findings == 1 ? 'achado' : 'achados'}',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 4,
              child: Text(
                findings == null ? '' : bugScanBreakdown(findings),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
