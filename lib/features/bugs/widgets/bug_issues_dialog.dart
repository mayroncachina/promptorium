// SPEC-117 T3 · Screen 5: "Criar N issues" (R14, R15).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database.dart' show Workspace;
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../issues/issue_availability.dart';
import '../../sessions/widgets/session_style.dart';
import '../bug_contract.dart';
import '../bug_issue.dart' show bugGroupedIssueTitle;
import 'bug_screen_providers.dart' show bugScanProvider;
import 'bug_style.dart';

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

/// Opens the dialog for [findings]; the issue per finding id when it
/// created (or linked, or commented), null when cancelled.
Future<Map<int, int>?> showBugIssuesDialog(
  BuildContext context, {
  required Workspace workspace,
  required List<BugFinding> findings,
}) => showAppDialog<Map<int, int>>(
  context: context,
  builder: (_) => BugIssuesDialog(workspace: workspace, findings: findings),
);

/// What to do with a finding that looks like an open issue (R15).
enum _Similar { comment, create }

class BugIssuesDialog extends ConsumerStatefulWidget {
  const BugIssuesDialog({
    super.key,
    required this.workspace,
    required this.findings,
  });

  final Workspace workspace;
  final List<BugFinding> findings;

  @override
  ConsumerState<BugIssuesDialog> createState() => _BugIssuesDialogState();
}

class _BugIssuesDialogState extends ConsumerState<BugIssuesDialog> {
  late final Set<int> _included = {
    for (final f in widget.findings)
      if (f.id != null) f.id!,
  };
  var _grouped = false;
  var _includeFix = true;
  var _includeProof = true;
  var _assign = false;
  var _busy = false;
  Map<int, ({int number, String title})> _similar = const {};
  final _choice = <int, _Similar>{};

  @override
  void initState() {
    super.initState();
    _loadSimilar();
  }

  Future<void> _loadSimilar() async {
    try {
      final m = await ref
          .read(bugActionsProvider)
          .similarIssues(widget.workspace, widget.findings);
      if (mounted) setState(() => _similar = m);
    } catch (_) {
      // No warning: the creation itself still links by the marker (R15).
    }
  }

  List<BugFinding> get _chosen => [
    for (final f in widget.findings)
      if (_included.contains(f.id)) f,
  ];

  bool _comments(BugFinding f) =>
      _similar.containsKey(f.id) && _choice[f.id] == _Similar.comment;

  int get _toCreate {
    final create = _chosen.where((f) => !_comments(f)).length;
    if (_grouped) return create == 0 ? 0 : 1;
    return create;
  }

  int get _toComment => _chosen.where(_comments).length;

  Future<void> _submit() async {
    final actions = ref.read(bugActionsProvider);
    final create = _chosen.where((f) => !_comments(f)).toList();
    final comment = _chosen.where(_comments).toList();
    setState(() => _busy = true);
    final out = <int, int>{};
    final ok = await runBugAction(context, () async {
      for (final f in comment) {
        out.addAll(
          await actions.createIssues(
            widget.workspace,
            BugIssueRequest(
              findings: [f],
              includeFix: _includeFix,
              includeProof: _includeProof,
              commentOn: _similar[f.id]!.number,
            ),
          ),
        );
      }
      if (create.isNotEmpty) {
        out.addAll(
          await actions.createIssues(
            widget.workspace,
            BugIssueRequest(
              findings: create,
              grouped: _grouped,
              includeFix: _includeFix,
              includeProof: _includeProof,
              assignToMe: _assign,
            ),
          ),
        );
      }
      return true;
    }, failure: 'Não deu para criar as issues');
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok == null) return;
    final created = _toCreate, commented = _toComment;
    final parts = [
      if (created > 0)
        '$created ${created == 1 ? 'issue criada' : 'issues criadas'}',
      if (commented > 0)
        '$commented ${commented == 1 ? 'comentário' : 'comentários'} em issue parecida',
    ];
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop(out);
    if (parts.isNotEmpty) {
      messenger?.showAppToast(SnackBar(content: Text('${parts.join(' e ')}.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final avail = ref.watch(issueAvailabilityProvider(widget.workspace.path));
    final a = avail.value;
    final n = _toCreate;
    final total = widget.findings.length;
    final buttonLabel = n == 0 && _toComment > 0
        ? 'Comentar'
        : 'Criar $n ${n == 1 ? 'issue' : 'issues'}';
    // The title says what the button does: "Uma issue com os 3" creates 1,
    // "Comentar na #N" takes one out (E2E da T6).
    final title = n == 0 && _toComment > 0
        ? 'Comentar na issue parecida'
        : buttonLabel;
    return Align(
      alignment: const Alignment(0, -0.3),
      child: Material(
        key: const ValueKey('bug-issues-dialog'),
        color: AppColors.panelSolid,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: AppColors.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 800,
            maxHeight: MediaQuery.sizeOf(context).height * .9,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (a != null && a.repo != null)
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(text: 'em '),
                            TextSpan(
                              text: a.repo,
                              style: const TextStyle(fontFamily: AppFonts.mono),
                            ),
                            TextSpan(text: ' · ${a.hostLabel}'),
                          ],
                        ),
                        key: const ValueKey('bug-issues-repo'),
                        style: _muted,
                      ),
                  ],
                ),
                if (a != null && !a.available) ...[
                  const SizedBox(height: 8),
                  Text(
                    a.reason ?? 'As issues não estão disponíveis.',
                    key: const ValueKey('bug-issues-unavailable'),
                    style: const TextStyle(fontSize: 12, color: AppColors.red),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox(width: 90, child: BugLabel('Agrupar')),
                    Flexible(
                      child: BugSegmented<bool>(
                        keyPrefix: 'bug-issues-group',
                        keyOf: (g) => g ? 'one' : 'each',
                        values: const [false, true],
                        selected: _grouped,
                        label: (g) => g
                            ? 'Uma issue com ${total == 1 ? 'o achado' : 'os $total'}'
                            : 'Uma issue por achado',
                        onChanged: (g) => setState(() => _grouped = g),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_grouped)
                          _groupedPreview()
                        else
                          for (final f in widget.findings) ...[
                            _preview(f),
                            const SizedBox(height: 10),
                          ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 18,
                  runSpacing: 6,
                  children: [
                    _check(
                      'bug-issues-fix',
                      'Incluir a correção sugerida',
                      _includeFix,
                      (v) => setState(() => _includeFix = v),
                    ),
                    _check(
                      'bug-issues-proof',
                      'Incluir o teste que prova',
                      _includeProof,
                      (v) => setState(() => _includeProof = v),
                    ),
                    _check(
                      'bug-issues-assign',
                      'Atribuir a mim',
                      _assign,
                      (v) => setState(() => _assign = v),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Labels de '),
                      TextSpan(text: 'issues.labels-bug', style: bugMono),
                      const TextSpan(text: ' no config.yml (padrão '),
                      TextSpan(text: 'bug', style: bugMono),
                      const TextSpan(
                        text:
                            '). Cada issue leva um marcador escondido: o '
                            'achado não vira issue duas vezes.',
                      ),
                    ],
                  ),
                  style: _muted,
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SmallButton(
                      key: const ValueKey('bug-issues-cancel'),
                      label: 'Cancelar',
                      height: 34,
                      onTap: _busy ? null : () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    AmberButton(
                      key: const ValueKey('bug-issues-create'),
                      label: buttonLabel,
                      height: 34,
                      fontSize: 13,
                      busy: _busy,
                      onTap: _chosen.isEmpty || (a != null && !a.available)
                          ? null
                          : _submit,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _check(
    String key,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) => InkWell(
    onTap: () => onChanged(!value),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 22,
          height: 22,
          child: Checkbox(
            key: ValueKey(key),
            value: value,
            activeColor: AppColors.amber,
            checkColor: AppColors.onAmber,
            onChanged: (v) => onChanged(v ?? false),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12.5)),
      ],
    ),
  );

  Widget _labels(BugSeverity s) => Wrap(
    spacing: 6,
    runSpacing: 4,
    children: [
      _pill(
        'bug',
        const Color(0xFFFFB4AB),
        const Color(0xFF3A1A17),
        const Color(0xFF8A3A31),
      ),
      BugSeverityChip(s, lowercase: true),
      _pill(
        'bug-finder',
        AppColors.lilac,
        const Color(0xFF251B38),
        const Color(0xFF4A3A6C),
      ),
    ],
  );

  Widget _pill(String text, Color fg, Color bg, Color border) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: border),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
    ),
  );

  Widget _card({required Widget child, Key? key}) => Container(
    key: key,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: AppColors.border),
    ),
    child: child,
  );

  Widget _preview(BugFinding f) {
    final on = _included.contains(f.id);
    final similar = _similar[f.id];
    return _card(
      key: ValueKey('bug-issue-preview-${f.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: Checkbox(
                  key: ValueKey('bug-issue-include-${f.id}'),
                  value: on,
                  activeColor: AppColors.amber,
                  checkColor: AppColors.onAmber,
                  onChanged: f.id == null
                      ? null
                      : (v) => setState(
                          () => (v ?? false)
                              ? _included.add(f.id!)
                              : _included.remove(f.id),
                        ),
                ),
              ),
              const SizedBox(width: 8),
              BugSeverityChip(f.severity),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '[bug] ${f.title}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 30),
            child: Row(
              children: [
                Expanded(child: _labels(f.severity)),
                const Text('sem milestone', style: _muted),
              ],
            ),
          ),
          if (similar != null) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: _similarBox(f, similar),
            ),
          ],
        ],
      ),
    );
  }

  Widget _similarBox(BugFinding f, ({int number, String title}) s) {
    final choice = _choice[f.id];
    return Container(
      key: ValueKey('bug-issue-similar-${f.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: SessionColors.approvalBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SessionColors.approvalBorder),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        runSpacing: 6,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '#${s.number}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.amber,
                  ),
                ),
                TextSpan(text: ' parece o mesmo bug: "${s.title}".'),
                if (choice == _Similar.comment)
                  TextSpan(
                    text: ' Vai comentar na #${s.number}.',
                    style: const TextStyle(color: AppColors.amberLight),
                  ),
                if (choice == _Similar.create)
                  const TextSpan(
                    text: ' Vai criar mesmo assim.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
              ],
            ),
            style: const TextStyle(fontSize: 12),
          ),
          Wrap(
            spacing: 6,
            children: [
              SmallButton(
                key: ValueKey('bug-issue-comment-${f.id}'),
                label: 'Comentar na #${s.number}',
                height: 26,
                fontSize: 11.5,
                border: choice == _Similar.comment
                    ? AppColors.amber
                    : AppColors.border,
                onTap: () => setState(() => _choice[f.id!] = _Similar.comment),
              ),
              SmallButton(
                key: ValueKey('bug-issue-create-anyway-${f.id}'),
                label: 'Criar mesmo assim',
                height: 26,
                fontSize: 11.5,
                border: choice == _Similar.create
                    ? AppColors.amber
                    : AppColors.border,
                onTap: () => setState(() => _choice[f.id!] = _Similar.create),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The scan of [findings] when they all come from one (the grouped title
  /// names its folder, like the issue that is created).
  BugScan? _scanOf(List<BugFinding> findings) {
    final ids = findings.map((f) => f.scanId).toSet();
    if (ids.length != 1) return null;
    return ref.watch(bugScanProvider(ids.single)).value;
  }

  Widget _groupedPreview() {
    final chosen = _chosen.where((f) => !_comments(f)).toList();
    final worst = chosen.isEmpty
        ? BugSeverity.low
        : chosen
              .map((f) => f.severity)
              .reduce((a, b) => a.rank <= b.rank ? a : b);
    final comments = _chosen.where(_comments).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _card(
          key: const ValueKey('bug-issue-preview-grouped'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  BugSeverityChip(worst),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      bugGroupedIssueTitle(chosen, scan: _scanOf(chosen)),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final f in widget.findings)
                Row(
                  children: [
                    SizedBox(
                      width: 22,
                      height: 22,
                      child: Checkbox(
                        key: ValueKey('bug-issue-include-${f.id}'),
                        value: _included.contains(f.id),
                        activeColor: AppColors.amber,
                        checkColor: AppColors.onAmber,
                        onChanged: f.id == null
                            ? null
                            : (v) => setState(
                                () => (v ?? false)
                                    ? _included.add(f.id!)
                                    : _included.remove(f.id),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${f.title} · ${bugFileLine(f)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: _labels(worst)),
                  const Text('sem milestone', style: _muted),
                ],
              ),
            ],
          ),
        ),
        for (final f in widget.findings)
          if (_similar[f.id] case final s?) ...[
            const SizedBox(height: 8),
            _similarBox(f, s),
          ],
        if (comments.isNotEmpty) const SizedBox(height: 4),
      ],
    );
  }
}
