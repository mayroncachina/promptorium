// SPEC-117 T3 · Screen 4: the detail of a finding (R10, R12) and its
// actions (R14, R17, R18, R20).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/text/line_diff.dart' show DiffOp, DiffRow;
import '../../../core/text/unified_diff.dart' show unifiedDiffRows;
import '../../../data/db/app_database.dart' show Workspace;
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/diff_view.dart';
import '../../sessions/widgets/session_style.dart';
import '../bug_contract.dart';
import '../bug_debt.dart' show bugDebtFormProvider;
import 'bug_issues_dialog.dart';
import 'bug_screen_providers.dart';
import 'bug_style.dart';

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

/// Rows of the suggested fix: the hunks of a unified diff, or the `+`/`-`
/// lines when the agent left out the `@@` headers.
List<DiffRow> bugFixRows(String diff) {
  final rows = unifiedDiffRows(diff);
  if (rows.isNotEmpty) return rows;
  return [
    for (final l in diff.split('\n'))
      if (!l.startsWith('---') && !l.startsWith('+++') && l.isNotEmpty)
        (
          op: l.startsWith('+')
              ? DiffOp.add
              : l.startsWith('-')
              ? DiffOp.del
              : DiffOp.same,
          text: l.startsWith('+') || l.startsWith('-') || l.startsWith(' ')
              ? l.substring(1)
              : l,
          line: null,
        ),
  ];
}

/// The detail of the finding [ids]`[index]` of [scanId].
class BugFindingDetail extends ConsumerStatefulWidget {
  const BugFindingDetail({
    super.key,
    required this.workspace,
    required this.scanId,
    required this.ids,
    required this.index,
    required this.onBack,
    required this.onIndex,
  });

  final Workspace workspace;
  final int scanId;
  final List<int> ids;
  final int index;
  final VoidCallback onBack;
  final ValueChanged<int> onIndex;

  @override
  ConsumerState<BugFindingDetail> createState() => _BugFindingDetailState();
}

class _BugFindingDetailState extends ConsumerState<BugFindingDetail> {
  var _busy = false;
  final _dismissKey = GlobalKey(debugLabel: 'bug-detail-dismiss');

  Future<void> _act(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createIssue(BugFinding f) => _act(() async {
    await showBugIssuesDialog(
      context,
      workspace: widget.workspace,
      findings: [f],
    );
  });

  Future<void> _fixNow(BugFinding f) => _act(() async {
    final id = await runBugAction(
      context,
      () => ref.read(bugActionsProvider).fixNow(widget.workspace, f),
      failure: 'Não deu para abrir a sessão',
    );
    if (id == null || !mounted) return;
    bugToast(
      context,
      'Sessão aberta numa worktree nova, com a correção e o teste.',
      action: SnackBarAction(
        label: 'Abrir sessão',
        onPressed: () => openBugSession(ref, id),
      ),
    );
  });

  /// R18: the debt form of the SPEC-112, already filled; nothing is
  /// written before the person saves it.
  Future<void> _toDebt(BugFinding f) => _act(() async {
    final code = await runBugAction(
      context,
      () => ref.read(bugDebtFormProvider)(context, ref, widget.workspace, f),
      failure: 'Não deu para registrar o débito',
    );
    if (code != null && mounted) bugToast(context, '$code registrado.');
  });

  Future<void> _dismiss(BugFinding f) async {
    final anchor = _dismissKey.currentContext;
    if (anchor == null) return;
    final why = await askBugDismissReason(anchor);
    if (why == null || !mounted) return;
    await _act(() async {
      final ok = await runBugAction(context, () async {
        await ref.read(bugActionsProvider).dismiss(widget.workspace, f, why);
        return true;
      }, failure: 'Não deu para descartar');
      if (ok != null && mounted) {
        bugToast(context, 'Descartado: não volta nas próximas varreduras.');
      }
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
    final id = widget.index < widget.ids.length
        ? widget.ids[widget.index]
        : null;
    final f = all?.where((x) => x.id == id).firstOrNull;
    if (f == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _nav(),
          const SizedBox(height: 20),
          Text(
            all == null ? 'Carregando…' : 'Achado não encontrado.',
            style: _muted,
          ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 920;
        final main = _main(f);
        final side = _side(f);
        if (!wide) {
          return SingleChildScrollView(
            key: const ValueKey('bug-detail'),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [main, const SizedBox(height: 20), side],
            ),
          );
        }
        return Row(
          key: const ValueKey('bug-detail'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                child: main,
              ),
            ),
            Container(
              width: 386,
              decoration: const BoxDecoration(
                border: Border(left: BorderSide(color: AppColors.border)),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                child: side,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _nav() => Row(
    children: [
      SmallButton(
        key: const ValueKey('bug-detail-back'),
        label: '‹ Achados',
        height: 26,
        fontSize: 12,
        onTap: widget.onBack,
      ),
      const SizedBox(width: 10),
      Text(
        '${widget.index + 1} de ${widget.ids.length}',
        key: const ValueKey('bug-detail-position'),
        style: _muted,
      ),
      const SizedBox(width: 6),
      IconButton(
        key: const ValueKey('bug-detail-prev'),
        tooltip: 'Achado anterior',
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: widget.index > 0
            ? () => widget.onIndex(widget.index - 1)
            : null,
        icon: const Icon(Icons.chevron_left),
      ),
      IconButton(
        key: const ValueKey('bug-detail-next'),
        tooltip: 'Próximo achado',
        visualDensity: VisualDensity.compact,
        iconSize: 18,
        onPressed: widget.index + 1 < widget.ids.length
            ? () => widget.onIndex(widget.index + 1)
            : null,
        icon: const Icon(Icons.chevron_right),
      ),
    ],
  );

  Widget _main(BugFinding f) {
    final steps = f.howToReproduce;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _nav(),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            BugSeverityChip(f.severity),
            Text(
              f.title,
              key: const ValueKey('bug-detail-title'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            BugConfidenceBars(f.confidence),
            BugTag(f.focus.label),
            Text(
              bugFileLine(f, full: true),
              key: const ValueKey('bug-detail-file'),
              style: bugMono.copyWith(
                fontSize: 12,
                color: const Color(0xFFC9CED8),
              ),
            ),
            if (f.proof?.proves ?? false) const BugProvedChip(today: true),
            ..._stateBadges(f),
          ],
        ),
        const SizedBox(height: 14),
        BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(
                      text: 'O que acontece. ',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextSpan(text: f.whatHappens),
                  ],
                ),
                key: const ValueKey('bug-detail-what'),
                style: const TextStyle(fontSize: 13, height: 1.5),
              ),
              if (steps.isNotEmpty) ...[
                const SizedBox(height: 8),
                if (steps.length == 1)
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(
                          text: 'Como reproduzir. ',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        TextSpan(text: steps.single),
                      ],
                    ),
                    key: const ValueKey('bug-detail-repro'),
                    style: const TextStyle(fontSize: 13, height: 1.5),
                  )
                else
                  Column(
                    key: const ValueKey('bug-detail-repro'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Como reproduzir.',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      for (final (i, s) in steps.indexed)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '${i + 1}. $s',
                            style: const TextStyle(fontSize: 13, height: 1.4),
                          ),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        BugSnippet(finding: f),
        if (f.verification case final v? when v.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            v.startsWith('O conferente')
                ? v
                : 'O conferente tentou derrubar: $v',
            key: const ValueKey('bug-detail-verification'),
            style: _muted,
          ),
        ],
      ],
    );
  }

  List<Widget> _stateBadges(BugFinding f) => [
    if (f.issue != null)
      BugIssueBadge(finding: f, workspaceId: widget.workspace.id),
    if (f.state == BugFindingState.fixing)
      BugLink(
        'correção em andamento · abrir a sessão',
        key: const ValueKey('bug-detail-fixing'),
        onTap: f.sessionId == null
            ? null
            : () => openBugSession(ref, f.sessionId!),
      ),
    if (f.state == BugFindingState.notFoundAgain)
      const BugTag('não encontrado de novo', color: AppColors.amberLight),
    if (f.state == BugFindingState.resolved)
      const BugTag('resolvido', color: AppColors.teal),
    if (f.state == BugFindingState.dismissed)
      BugTag(
        'descartado${f.dismissReason == null ? '' : ': ${f.dismissReason!.label.toLowerCase()}'}',
        key: const ValueKey('bug-detail-dismissed'),
      ),
  ];

  Widget _side(BugFinding f) {
    final proof = f.proof;
    final dismissed = f.state == BugFindingState.dismissed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const BugLabel('Correção sugerida'),
        const SizedBox(height: 8),
        if (f.suggestedFix case final fix? when fix.trim().isNotEmpty)
          Container(
            key: const ValueKey('bug-detail-fix'),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: DiffView(rows: bugFixRows(fix), maxLines: 60),
          )
        else
          const Text('O agente não sugeriu uma correção.', style: _muted),
        const SizedBox(height: 16),
        const BugLabel('Teste que prova'),
        const SizedBox(height: 8),
        if (proof == null)
          const Text(
            'Sem teste. Só os achados altos e críticos são provados, e só '
            'quando o projeto tem comando de teste.',
            style: _muted,
          )
        else
          BugBox(
            key: const ValueKey('bug-detail-proof'),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  proof.testPath,
                  style: bugMono.copyWith(fontSize: 12, color: AppColors.text),
                ),
                const SizedBox(height: 8),
                _proofLine(
                  proof.failsBefore,
                  proof.failsBefore ? 'falha hoje' : 'não falha hoje',
                  proof.failsBefore ? bugProofFailureLine(proof.output) : null,
                  failMark: true,
                ),
                const SizedBox(height: 4),
                _proofLine(
                  proof.passesAfter,
                  proof.passesAfter
                      ? 'passa com a correção'
                      : 'não passa com a correção',
                  null,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Escrito numa worktree descartável. Vai junto se você '
                  'pedir.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        if (f.issue == null && !dismissed)
          AmberButton(
            key: const ValueKey('bug-detail-issue'),
            label: 'Criar issue',
            height: 34,
            fontSize: 13,
            expand: true,
            onTap: _busy ? null : () => _createIssue(f),
          ),
        if (f.issue == null && !dismissed) const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: SmallButton(
                key: const ValueKey('bug-detail-fix-now'),
                label: 'Corrigir agora',
                height: 32,
                expand: true,
                onTap: _busy || dismissed || f.state == BugFindingState.fixing
                    ? null
                    : () => _fixNow(f),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SmallButton(
                key: const ValueKey('bug-detail-debt'),
                label: 'Virar débito',
                height: 32,
                expand: true,
                onTap: _busy || dismissed ? null : () => _toDebt(f),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (dismissed)
          SmallButton(
            key: const ValueKey('bug-detail-undismiss'),
            label: 'Desfazer descarte',
            height: 32,
            expand: true,
            onTap: _busy ? null : () => _undismiss(f),
          )
        else
          SmallButton(
            key: _dismissKey,
            label: 'Descartar ▾',
            height: 32,
            expand: true,
            onTap: _busy ? null : () => _dismiss(f),
          ),
        const SizedBox(height: 10),
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(
                text:
                    '"Corrigir agora" abre uma sessão numa worktree nova com a '
                    'correção e o teste. Descartar pergunta o motivo (falso '
                    'positivo, não vale a pena, já sabia) e guarda em ',
              ),
              TextSpan(
                text: '.promptorium/bugs-descartados.yml',
                style: bugMono.copyWith(fontSize: 11),
              ),
              const TextSpan(text: '.'),
            ],
          ),
          style: const TextStyle(
            fontSize: 11.5,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _proofLine(
    bool ok,
    String text,
    String? output, {
    bool failMark = false,
  }) {
    // "falha hoje" is the good news of a proof: marked ✗ in red, like a
    // failing test; "passa" is ✓ in teal.
    final mark = failMark ? (ok ? '✗' : '–') : (ok ? '✓' : '✗');
    final color = failMark
        ? (ok ? AppColors.red : AppColors.textMuted)
        : (ok ? AppColors.teal : AppColors.red);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(mark, style: TextStyle(fontSize: 12, color: color)),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: text),
                if (output != null && output.trim().isNotEmpty)
                  TextSpan(
                    text: ': ${output.trim()}',
                    style: bugMono.copyWith(fontSize: 11),
                  ),
              ],
            ),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }
}

/// The line of the run before the fix that says why the test failed, for
/// "falha hoje: …". [BugProof.output] holds both runs ("Antes da correção
/// (falhou):" then "Depois da correção (passou):"); only the first counts,
/// and an error or assertion line beats the runner's summary.
String? bugProofFailureLine(String? output) {
  if (output == null || output.trim().isEmpty) return null;
  final before = <String>[];
  var inBefore = false;
  for (final raw in output.split('\n')) {
    final l = raw.trim();
    if (l.startsWith('Antes da correção')) {
      inBefore = true;
      continue;
    }
    if (inBefore &&
        (l.startsWith('Depois da correção') ||
            l.startsWith('A correção sugerida') ||
            l.startsWith('Sem correção'))) {
      break;
    }
    if (inBefore) before.add(l);
  }
  final pool = [
    for (final l in inBefore ? before : output.split('\n').map((l) => l.trim()))
      if (l.isNotEmpty && l != '…' && !RegExp(r'^[-=_]{3,}$').hasMatch(l)) l,
  ];
  if (pool.isEmpty) return null;
  final error = RegExp(
    r'(\w(Error|Exception)\b|^Expected|^E\s|assert|^Failed|^FAIL\b)',
  );
  final failed = RegExp(r'(FAIL|fail|✗)');
  final pick = pool.lastWhere(
    (l) => error.hasMatch(l) && !l.startsWith('File '),
    orElse: () => pool.lastWhere(failed.hasMatch, orElse: () => pool.last),
  );
  return pick.length > 120 ? '${pick.substring(0, 120)}…' : pick;
}

/// The code around a finding with line numbers; the lines of the bug are
/// highlighted (bug.css `.ln.hit`).
class BugSnippet extends StatelessWidget {
  const BugSnippet({super.key, required this.finding});

  final BugFinding finding;

  @override
  Widget build(BuildContext context) {
    final f = finding;
    var text = f.snippet;
    if (text.endsWith('\n')) text = text.substring(0, text.length - 1);
    final lines = text.split('\n');
    final width = '${f.snippetStart + lines.length}'.length * 8.0 + 18;
    return Container(
      key: const ValueKey('bug-snippet'),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: box.maxWidth),
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, l) in lines.indexed)
                    _line(f.snippetStart + i, l, width),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(int n, String text, double numberWidth) {
    final hit = n >= finding.startLine && n <= finding.endLine;
    return Container(
      key: ValueKey(hit ? 'bug-snippet-hit-$n' : 'bug-snippet-line-$n'),
      padding: const EdgeInsets.only(right: 12),
      decoration: hit
          ? const BoxDecoration(
              color: Color(0xFF3A1A17),
              border: Border(left: BorderSide(color: AppColors.red, width: 3)),
            )
          : const BoxDecoration(
              border: Border(
                left: BorderSide(color: Colors.transparent, width: 3),
              ),
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: numberWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                '$n',
                style: bugMono.copyWith(
                  fontSize: 12,
                  height: 1.55,
                  color: const Color(0xFF626C7C),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            text,
            softWrap: false,
            style: bugMono.copyWith(
              fontSize: 12,
              height: 1.55,
              color: hit ? const Color(0xFFFFD3CD) : AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}
