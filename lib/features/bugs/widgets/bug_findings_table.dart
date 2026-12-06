// SPEC-117 T3 · Screen 3: the findings of a scan (R11, R13) and what to do
// with several at once (R14, R18–R20).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database.dart' show Workspace;
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../sessions/widgets/session_style.dart';
import '../bug_contract.dart';
import '../bug_debt.dart' show bugDebtFormProvider;
import 'bug_issues_dialog.dart';
import 'bug_screen_providers.dart';
import 'bug_style.dart';

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

/// The state filter of the table (R11).
enum BugStateFilter {
  fresh('Novos'),
  withIssue('Com issue'),
  dismissed('Descartados');

  const BugStateFilter(this.label);
  final String label;

  bool matches(BugFinding f) => switch (this) {
    BugStateFilter.fresh =>
      f.state == BugFindingState.open ||
          f.state == BugFindingState.notFoundAgain,
    BugStateFilter.withIssue =>
      f.issue != null && f.state != BugFindingState.dismissed,
    BugStateFilter.dismissed => f.state == BugFindingState.dismissed,
  };
}

/// Worst first, then the most confident.
List<BugFinding> sortBugFindings(Iterable<BugFinding> all) =>
    all.toList()..sort((a, b) {
      final s = a.severity.rank.compareTo(b.severity.rank);
      if (s != 0) return s;
      return b.confidence.level.compareTo(a.confidence.level);
    });

/// The table of findings of [scanId], with its filters and selection bar.
/// [onOpen] opens the detail of the finding at [index] of [ids] (the
/// visible order).
class BugFindingsView extends ConsumerStatefulWidget {
  const BugFindingsView({
    super.key,
    required this.workspace,
    required this.scanId,
    required this.onOpen,
    required this.onNewScan,
  });

  final Workspace workspace;
  final int scanId;
  final void Function(List<int> ids, int index) onOpen;
  final VoidCallback onNewScan;

  @override
  ConsumerState<BugFindingsView> createState() => _BugFindingsViewState();
}

class _BugFindingsViewState extends ConsumerState<BugFindingsView> {
  BugSeverity? _severity;
  BugStateFilter? _state;
  final _selected = <int>{};
  final _dismissKey = GlobalKey(debugLabel: 'bug-selection-dismiss');
  var _busy = false;

  List<BugFinding> _visible(List<BugFinding> all) => sortBugFindings(
    all.where(
      (f) =>
          (_state == null
              ? f.state != BugFindingState.dismissed
              : _state!.matches(f)) &&
          (_severity == null || f.severity == _severity),
    ),
  );

  Future<void> _act(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createIssues(List<BugFinding> chosen) => _act(() async {
    final created = await showBugIssuesDialog(
      context,
      workspace: widget.workspace,
      findings: chosen,
    );
    if (created == null || !mounted) return;
    setState(_selected.clear);
  });

  Future<void> _toSpec(List<BugFinding> chosen) => _act(() async {
    final spec = await runBugAction(
      context,
      () => ref.read(bugActionsProvider).toSpec(widget.workspace, chosen),
      failure: 'Não deu para criar a spec',
    );
    if (spec == null || !mounted) return;
    setState(_selected.clear);
    bugToast(
      context,
      '$spec criada com ${chosen.length} '
      '${chosen.length == 1 ? 'requisito' : 'requisitos'}.',
    );
  });

  /// R18: one prefilled debt form per finding; cancelling one stops.
  Future<void> _toDebt(List<BugFinding> chosen) => _act(() async {
    final codes = <String>[];
    for (final f in chosen) {
      if (!mounted) return;
      final code = await runBugAction(
        context,
        () => ref.read(bugDebtFormProvider)(context, ref, widget.workspace, f),
        failure: 'Não deu para registrar o débito',
      );
      if (code == null) break;
      codes.add(code);
    }
    if (!mounted || codes.isEmpty) return;
    setState(_selected.clear);
    bugToast(
      context,
      '${codes.join(', ')} ${codes.length == 1 ? 'registrado' : 'registrados'}.',
    );
  });

  Future<void> _dismiss(List<BugFinding> chosen) async {
    final anchor = _dismissKey.currentContext;
    if (anchor == null) return;
    final why = await askBugDismissReason(anchor);
    if (why == null || !mounted) return;
    await _act(() async {
      for (final f in chosen) {
        final ok = await runBugAction(context, () async {
          await ref.read(bugActionsProvider).dismiss(widget.workspace, f, why);
          return true;
        }, failure: 'Não deu para descartar');
        if (ok == null || !mounted) return;
      }
      if (!mounted) return;
      setState(_selected.clear);
      bugToast(
        context,
        chosen.length == 1
            ? 'Descartado: não volta nas próximas varreduras.'
            : '${chosen.length} descartados: não voltam nas próximas '
                  'varreduras.',
      );
    });
  }

  Future<void> _undismiss(BugFinding f) => _act(() async {
    await runBugAction(context, () async {
      await ref.read(bugActionsProvider).undismiss(widget.workspace, f);
      return true;
    }, failure: 'Não deu para desfazer o descarte');
  });

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(bugFindingsProvider(widget.scanId)).value;
    final scan = ref.watch(bugScanProvider(widget.scanId)).value;
    if (all == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final byId = {for (final f in all) f.id: f};
    _selected.removeWhere(
      (id) => byId[id] == null || byId[id]!.state == BugFindingState.dismissed,
    );
    final active = all.where((f) => f.state != BugFindingState.dismissed);
    final stateBase = _state == null
        ? active.toList()
        : all.where(_state!.matches).toList();
    final visible = _visible(all);
    final chosen = [
      for (final f in sortBugFindings(all))
        if (_selected.contains(f.id)) f,
    ];

    return Column(
      key: const ValueKey('bug-findings'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(scan, active.length),
        if (scan != null) ..._stateNote(scan),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            BugToggleChip(
              key: const ValueKey('bug-filter-all'),
              label: 'Todos',
              count: stateBase.length,
              check: false,
              on: _severity == null,
              onTap: () => setState(() => _severity = null),
            ),
            for (final s in BugSeverity.values)
              BugToggleChip(
                key: ValueKey('bug-filter-${s.key}'),
                label: s.label[0].toUpperCase() + s.label.substring(1),
                count: stateBase.where((f) => f.severity == s).length,
                check: false,
                on: _severity == s,
                onTap: () =>
                    setState(() => _severity = _severity == s ? null : s),
              ),
            const SizedBox(width: 12),
            for (final s in BugStateFilter.values)
              BugToggleChip(
                key: ValueKey('bug-filter-${s.name}'),
                label: s.label,
                count: all.where(s.matches).length,
                check: false,
                on: _state == s,
                onTap: () => setState(() {
                  _state = _state == s ? null : s;
                  _selected.clear();
                }),
              ),
          ],
        ),
        const SizedBox(height: 10),
        BugBox(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              _headerRow(visible),
              if (visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text(
                    all.isEmpty
                        ? 'Nenhum achado nesta varredura.'
                        : 'Nenhum achado neste filtro.',
                    key: const ValueKey('bug-findings-empty'),
                    style: _muted,
                  ),
                ),
              for (final (i, f) in visible.indexed)
                _FindingRow(
                  finding: f,
                  workspaceId: widget.workspace.id,
                  selected: _selected.contains(f.id),
                  last: i == visible.length - 1,
                  onSelect: f.state == BugFindingState.dismissed || f.id == null
                      ? null
                      : (on) => setState(
                          () => on
                              ? _selected.add(f.id!)
                              : _selected.remove(f.id),
                        ),
                  onOpen: () => widget.onOpen([
                    for (final v in visible)
                      if (v.id != null) v.id!,
                  ], i),
                  onUndismiss: _busy ? null : () => _undismiss(f),
                ),
            ],
          ),
        ),
        if (chosen.isNotEmpty) ...[
          const SizedBox(height: 12),
          _selectionBar(chosen),
        ],
      ],
    );
  }

  Widget _header(BugScan? scan, int count) {
    final meta = scan == null
        ? ''
        : [
            bugWhenRelative(scan.finishedAt ?? scan.startedAt, DateTime.now()),
            scan.request.depth.label.toLowerCase(),
            if (scan.request.scheduled) 'agendada',
            if (scan.finishedAt != null)
              bugDuration(scan.finishedAt!.difference(scan.startedAt)),
            bugTokens(scan.tokens),
          ].join(' · ');
    final scope = scan?.request.scope;
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '$count ${count == 1 ? 'achado' : 'achados'} '),
              if (scope != null)
                if (scope.kind == BugScopeKind.folder) ...[
                  const TextSpan(text: 'em '),
                  TextSpan(
                    text: scope.value,
                    style: const TextStyle(fontFamily: AppFonts.mono),
                  ),
                ] else
                  TextSpan(text: '· ${scope.label}'),
            ],
          ),
          key: const ValueKey('bug-findings-title'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        Text(meta, key: const ValueKey('bug-findings-meta'), style: _muted),
        SmallButton(
          key: const ValueKey('bug-new-scan'),
          label: 'Nova varredura',
          height: 28,
          onTap: widget.onNewScan,
        ),
      ],
    );
  }

  List<Widget> _stateNote(BugScan scan) {
    final text = switch (scan.state) {
      BugScanState.capped =>
        'Parou no teto de tokens. As suspeitas que não deu para conferir '
            'ficaram marcadas como não conferidas.',
      BugScanState.stopped =>
        'Parada antes do fim. Ficou o que já tinha sido conferido.',
      BugScanState.interrupted =>
        'Interrompida: o app fechou no meio. Ficou o que já tinha sido '
            'conferido.',
      BugScanState.failed =>
        'A varredura falhou${scan.error == null ? '' : ': ${scan.error}'}.',
      _ => null,
    };
    if (text == null) return const [];
    final unverified = scan.id == null
        ? const <BugSuspicion>[]
        : ref.watch(bugUnverifiedProvider(scan.id!)).value ?? const [];
    return [
      const SizedBox(height: 8),
      Text(
        text,
        key: const ValueKey('bug-scan-state-note'),
        style: TextStyle(
          fontSize: 12,
          color: scan.state == BugScanState.failed
              ? AppColors.red
              : AppColors.amberLight,
        ),
      ),
      // R8 · E2E da T6: the scan stopped at the cap with 13 unverified
      // suspicions and the screen showed none of them.
      if (unverified.isNotEmpty) ...[
        const SizedBox(height: 10),
        BugBox(
          key: const ValueKey('bug-unverified'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Não conferidas · ${unverified.length}',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'O agente apontou, mas a conferência não chegou nelas. Rode '
                'de novo (a rápida é mais barata) para virar achado.',
                style: _muted,
              ),
              const SizedBox(height: 8),
              for (final s in unverified)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.title,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        '${s.file.split('/').last}:${s.line} · '
                        '${s.focus.label}',
                        style: const TextStyle(
                          fontFamily: AppFonts.mono,
                          fontSize: 11,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _headerRow(List<BugFinding> visible) {
    final selectable = [
      for (final f in visible)
        if (f.state != BugFindingState.dismissed && f.id != null) f.id!,
    ];
    final all = selectable.isNotEmpty && selectable.every(_selected.contains);
    const head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: .6,
      color: AppColors.textSecondary,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: Checkbox(
              key: const ValueKey('bug-select-all'),
              value: all,
              activeColor: AppColors.amber,
              checkColor: AppColors.onAmber,
              onChanged: selectable.isEmpty
                  ? null
                  : (v) => setState(() {
                      if (v ?? false) {
                        _selected.addAll(selectable);
                      } else {
                        _selected.removeAll(selectable);
                      }
                    }),
            ),
          ),
          const SizedBox(width: 10),
          const SizedBox(
            width: _sevWidth,
            child: Text('GRAVIDADE', style: head),
          ),
          const SizedBox(width: 10),
          const Expanded(child: Text('ACHADO', style: head)),
          const SizedBox(width: 10),
          const SizedBox(
            width: _confWidth,
            child: Text('CONFIANÇA', style: head),
          ),
          const SizedBox(width: 10),
          const SizedBox(
            width: _issueWidth,
            child: Text('ISSUE', style: head),
          ),
        ],
      ),
    );
  }

  Widget _selectionBar(List<BugFinding> chosen) {
    final n = chosen.length;
    final proved = chosen.every((f) => f.proof?.proves ?? false);
    final hint = proved
        ? (n == 1
              ? 'provado por teste'
              : n == 2
              ? 'os dois provados por teste'
              : n == 3
              ? 'os três provados por teste'
              : 'todos provados por teste')
        : null;
    return Container(
      key: const ValueKey('bug-selection-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1D1910),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SessionColors.approvalBorder),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 8,
        spacing: 12,
        children: [
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '$n ${n == 1 ? 'selecionado' : 'selecionados'}',
                key: const ValueKey('bug-selection-count'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (hint != null)
                Text(
                  hint,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AmberButton(
                key: const ValueKey('bug-selection-issues'),
                label: 'Criar $n ${n == 1 ? 'issue' : 'issues'}',
                height: 32,
                fontSize: 12.5,
                onTap: _busy ? null : () => _createIssues(chosen),
              ),
              SmallButton(
                key: const ValueKey('bug-selection-spec'),
                label: 'Virar uma spec',
                height: 32,
                fontSize: 12.5,
                onTap: _busy ? null : () => _toSpec(chosen),
              ),
              SmallButton(
                key: const ValueKey('bug-selection-debt'),
                label: 'Virar débito',
                height: 32,
                fontSize: 12.5,
                onTap: _busy ? null : () => _toDebt(chosen),
              ),
              SmallButton(
                key: _dismissKey,
                label: 'Descartar',
                height: 32,
                fontSize: 12.5,
                onTap: _busy ? null : () => _dismiss(chosen),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

const _sevWidth = 74.0;
const _confWidth = 92.0;
const _issueWidth = 128.0;

class _FindingRow extends ConsumerWidget {
  const _FindingRow({
    required this.finding,
    required this.workspaceId,
    required this.selected,
    required this.last,
    required this.onSelect,
    required this.onOpen,
    required this.onUndismiss,
  });

  final BugFinding finding;
  final int workspaceId;
  final bool selected;
  final bool last;
  final ValueChanged<bool>? onSelect;
  final VoidCallback onOpen;
  final VoidCallback? onUndismiss;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = finding;
    final dim =
        f.confidence == BugConfidence.low ||
        f.state == BugFindingState.dismissed;
    final content = Row(
      children: [
        SizedBox(
          width: _sevWidth,
          child: Align(
            alignment: Alignment.centerLeft,
            child: BugSeverityChip(f.severity),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    f.title,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (f.proof?.proves ?? false)
                    BugProvedChip(key: ValueKey('bug-proved-${f.id}')),
                  if (f.state == BugFindingState.notFoundAgain)
                    BugTag(
                      'não encontrado de novo',
                      key: ValueKey('bug-not-found-${f.id}'),
                      color: AppColors.amberLight,
                    ),
                  if (f.state == BugFindingState.resolved)
                    BugTag(
                      'resolvido',
                      key: ValueKey('bug-resolved-${f.id}'),
                      color: AppColors.teal,
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                '${bugFileLine(f)} · ${bugFocusShort(f.focus)}'
                '${f.state == BugFindingState.dismissed && f.dismissReason != null ? ' · descartado: ${f.dismissReason!.label.toLowerCase()}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: bugMono.copyWith(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(width: _confWidth, child: BugConfidenceBars(f.confidence)),
        const SizedBox(width: 10),
        SizedBox(
          width: _issueWidth,
          child: Align(alignment: Alignment.centerLeft, child: _issueCell(ref)),
        ),
      ],
    );
    return Material(
      color: selected ? const Color(0xFF1D1910) : Colors.transparent,
      child: InkWell(
        key: ValueKey('bug-finding-${f.id}'),
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            border: last
                ? null
                : const Border(bottom: BorderSide(color: Color(0xFF1E232C))),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 20,
                child: Checkbox(
                  key: ValueKey('bug-select-${f.id}'),
                  value: selected,
                  activeColor: AppColors.amber,
                  checkColor: AppColors.onAmber,
                  onChanged: onSelect == null
                      ? null
                      : (v) => onSelect!(v ?? false),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Opacity(
                  key: dim ? ValueKey('bug-dimmed-${f.id}') : null,
                  opacity: dim ? .55 : 1,
                  child: content,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _issueCell(WidgetRef ref) {
    final f = finding;
    if (f.state == BugFindingState.dismissed) {
      return BugLink(
        'Desfazer descarte',
        key: ValueKey('bug-undismiss-${f.id}'),
        onTap: onUndismiss,
        size: 11.5,
      );
    }
    if (f.state == BugFindingState.fixing) {
      return BugLink(
        'correção em andamento',
        key: ValueKey('bug-fixing-${f.id}'),
        onTap: f.sessionId == null
            ? null
            : () => openBugSession(ref, f.sessionId!),
        size: 11.5,
      );
    }
    if (f.issue != null) {
      return BugIssueBadge(finding: f, workspaceId: workspaceId);
    }
    return const Text('—', style: TextStyle(color: AppColors.textMuted));
  }
}

/// The side summary of the findings (R11).
class BugFindingsSide extends ConsumerWidget {
  const BugFindingsSide({super.key, required this.scanId});

  final int scanId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(bugFindingsProvider(scanId)).value ?? const [];
    final scan = ref.watch(bugScanProvider(scanId)).value;
    final active = all.where((f) => f.state != BugFindingState.dismissed);
    final byFocus = <BugFocus, int>{};
    for (final f in active) {
      byFocus[f.focus] = (byFocus[f.focus] ?? 0) + 1;
    }
    final refuted = scan?.refuted ?? 0;
    final withIssue = all
        .where((f) => f.issue != null && f.state != BugFindingState.dismissed)
        .toList();
    const title = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600);
    return Column(
      key: const ValueKey('bug-findings-side'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const BugLabel('Resumo'),
        const SizedBox(height: 10),
        BugBox(
          child: Column(
            key: const ValueKey('bug-summary-focus'),
            children: [
              if (byFocus.isEmpty) const Text('Nenhum achado.', style: _muted),
              for (final f in BugFocus.values)
                if (byFocus[f] case final n?)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            f.label,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFFC9CED8),
                            ),
                          ),
                        ),
                        Text(
                          '$n',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$refuted ${refuted == 1 ? 'suspeita derrubada' : 'suspeitas derrubadas'}',
                key: const ValueKey('bug-refuted-count'),
                style: title,
              ),
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      // The quick depth has no refuting pass (R4).
                      text: scan?.request.depth == BugScanDepth.quick
                          ? 'A profundidade rápida não confere as '
                                'suspeitas: todas viraram achado. '
                          : refuted == 0
                          ? 'A conferência não derrubou nenhuma suspeita. '
                          : 'A conferência mostrou que não eram bugs (o '
                                'chamador já trata, o caso não acontece). ',
                    ),
                    if (refuted > 0)
                      WidgetSpan(
                        alignment: PlaceholderAlignment.baseline,
                        baseline: TextBaseline.alphabetic,
                        child: BugLink(
                          'Ver por quê',
                          key: const ValueKey('bug-refuted-why'),
                          onTap: () => showBugRefutedDialog(context, scanId),
                        ),
                      ),
                  ],
                ),
                style: _muted,
              ),
            ],
          ),
        ),
        if (withIssue.isNotEmpty) ...[
          const SizedBox(height: 10),
          BugBox(
            key: const ValueKey('bug-summary-issues'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Já tinha issue', style: title),
                const SizedBox(height: 6),
                for (final f in withIssue)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '"${f.title}" bate com a #${f.issue}. O app achou pelo '
                      'marcador e não sugere outra.',
                      style: _muted,
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        const BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Gravidade × confiança', style: title),
              SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Gravidade',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextSpan(text: ' é o estrago se acontecer. '),
                    TextSpan(
                      text: 'Confiança',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextSpan(
                      text:
                          ' é a chance de ser bug de verdade. Baixa confiança '
                          'aparece apagada e nunca entra em agendada.',
                    ),
                  ],
                ),
                style: _muted,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// "Ver por quê" (R6): the suspicions the refuting pass knocked down.
Future<void> showBugRefutedDialog(BuildContext context, int scanId) =>
    showAppDialog<void>(
      context: context,
      builder: (_) => _RefutedDialog(scanId: scanId),
    );

class _RefutedDialog extends ConsumerWidget {
  const _RefutedDialog({required this.scanId});

  final int scanId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(bugRefutedProvider(scanId));
    return Center(
      child: Material(
        key: const ValueKey('bug-refuted-dialog'),
        color: AppColors.panelSolid,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: AppColors.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 640,
            maxHeight: MediaQuery.sizeOf(context).height * .8,
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Suspeitas derrubadas',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                const Text(
                  'O conferente tentou derrubar cada suspeita. Estas caíram, '
                  'com o motivo.',
                  style: _muted,
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: switch (list) {
                    AsyncData(:final value) when value.isEmpty => const Text(
                      'Nenhuma.',
                      style: _muted,
                    ),
                    AsyncData(:final value) => ListView(
                      shrinkWrap: true,
                      children: [
                        for (final (i, s) in value.indexed)
                          Container(
                            key: ValueKey('bug-refuted-$i'),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: AppColors.border),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.title,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    decoration: TextDecoration.lineThrough,
                                    decorationColor: AppColors.textMuted,
                                  ),
                                ),
                                Text(
                                  '${s.file}:${s.line} · ${s.focus.label}',
                                  style: bugMono.copyWith(
                                    fontSize: 11,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Por quê: ${s.refutedBecause ?? '—'}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    AsyncError(:final error) => Text(
                      'Não deu para ler: $error',
                      style: const TextStyle(color: AppColors.red),
                    ),
                    _ => const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  },
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: SmallButton(
                    key: const ValueKey('bug-refuted-close'),
                    label: 'Fechar',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
