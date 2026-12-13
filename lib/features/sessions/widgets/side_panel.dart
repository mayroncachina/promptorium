import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../notifications/alert_target.dart' show AlertSpotlight;

import '../../../core/codex/codex_provider.dart' show codexSessionSuggestion;
import '../../../core/permissions/action_category.dart'
    show permissionToolGroups;
import '../../../core/permissions/action_classifier.dart';
import '../../../core/permissions/command_checker.dart';
import '../../../core/permissions/command_checker_run.dart'
    show CommandCheckTotal, checkerUnavailableText, commandCheckTotalsProvider;
import '../../../core/permissions/permission_level.dart';
import '../../../core/permissions/permission_log.dart';
import '../../../core/permissions/levels_mode.dart';
import '../../../core/permissions/permission_rules_store.dart';
import '../../../core/providers/agent_event.dart' show PermissionRequest;
import '../../../core/secrets/secret_scanner.dart' show maskSecretsInText;
import '../../../data/providers.dart';
import '../../../ui/shell/footer_stats.dart' show formatTokens;
import '../../../ui/shell/navigation.dart';
import '../../../ui/providers/provider_logos.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../review/review_service.dart' show selectedReviewProvider;
import '../../settings/permissions_view.dart';
import '../../settings/settings_sections.dart';
import '../session_changes.dart';
import '../handoff/continue_link.dart';
import '../session_manager.dart';
import '../../../ui/widgets/diff_view.dart';
import '../edit_diff.dart';
import '../timeline.dart';
import 'agent_spec_approval.dart';
import 'question_card.dart';
import 'restore_points_section.dart';
import 'session_style.dart';

/// Right column: approvals of every session, details and changed files of the
/// selected one.
class SessionSidePanel extends ConsumerWidget {
  const SessionSidePanel({super.key, required this.session});

  final Session? session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final approvals = ref.watch(sessionManagerProvider).approvals;
    final s = session;
    return ColoredBox(
      color: AppColors.panel,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'APROVAÇÕES PENDENTES · ${approvals.length}',
            style: sectionTitleStyle,
          ),
          const SizedBox(height: 10),
          if (approvals.isEmpty)
            const Text(
              'Nada aguardando.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          for (final a in approvals) ...[
            ApprovalCard(approval: a),
            const SizedBox(height: 8),
          ],
          if (s != null) ...[
            const SizedBox(height: 18),
            const Text('DETALHES', style: sectionTitleStyle),
            const SizedBox(height: 10),
            _Details(session: s),
            const SizedBox(height: 18),
            const Text('ARQUIVOS ALTERADOS', style: sectionTitleStyle),
            const SizedBox(height: 10),
            _ChangedFiles(sessionId: s.id),
            // SPEC-084 R9.
            RestorePointsSection(session: s),
          ],
        ],
      ),
    );
  }
}

String approvalVerb(String tool) => switch (tool) {
  'Bash' => 'quer executar',
  'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit' => 'quer editar',
  'Read' || 'Glob' || 'Grep' => 'quer ler',
  'WebFetch' || 'WebSearch' => 'quer acessar',
  _ => 'quer usar $tool',
};

/// "Sempre permitir …" text for the first `permission_suggestion`.
String? alwaysAllowLabel(List<Map<String, dynamic>> suggestions) {
  if (suggestions.isEmpty) return null;
  final s = suggestions.first;
  // SPEC-096 R6: the Codex `acceptForSession`, valid until the process ends.
  if (s['type'] == codexSessionSuggestion['type']) {
    return 'Aprovar nesta conversa';
  }
  final where = switch (s['destination']) {
    'session' => ' nesta sessão',
    'localSettings' => ' neste projeto (local)',
    'projectSettings' => ' no projeto',
    'userSettings' => ' em todos os projetos',
    _ => '',
  };
  final rules = s['rules'];
  if (s['type'] == 'addRules' && rules is List && rules.isNotEmpty) {
    final names = [
      for (final r in rules)
        if (r is Map)
          r['ruleContent'] is String && (r['ruleContent'] as String).isNotEmpty
              ? '${r['toolName']}(${r['ruleContent']})'
              : '${r['toolName']}',
    ];
    // SPEC-126 E2E (B1): a rule may carry the command with its secret.
    return maskSecretsInText('Sempre permitir ${names.join(', ')}$where');
  }
  if (s['type'] == 'setMode' && s['mode'] is String) {
    return 'Mudar para o modo ${s['mode']}$where';
  }
  return 'Sempre permitir$where';
}

/// What the permission levels say about one request (SPEC-118 R11), only
/// for a session in the "Por níveis" mode: the decision and the pattern
/// of "Sempre permitir neste projeto" (null = not offered: HUMAN ONLY, or
/// parts that would need different rules).
class _LevelsView {
  const _LevelsView(
    this.projectPath,
    this.decision,
    this.pattern, {
    this.perms,
    this.where,
  });

  final String projectPath;
  final PermissionDecision decision;
  final String? pattern;

  /// The session of the card; null for a VIBE (SPEC-118 E2E, V1).
  final SessionPermissions? perms;

  /// Where the rule comes from when it is not a session (the VIBE's spec).
  final String? where;
}

/// "Rede que executa ou envia [ASK]" and "Nível do perfil Equilibrado.
/// Regra: curl … | sh." (screen 4).
class ApprovalLevelInfo extends StatelessWidget {
  const ApprovalLevelInfo({
    super.key,
    required this.decision,
    required this.settings,
  });

  final PermissionDecision decision;
  final PermissionSettings settings;

  @override
  Widget build(BuildContext context) {
    final p = decision.decisive;
    final factory = p.source == RuleSource.factory;
    final rule = factory || p.rule.isEmpty
        ? p.rule
        : '${p.rule[0].toUpperCase()}${p.rule.substring(1)}';
    final check = decision.check;
    // SPEC-126 R6, D2: with no verdict the CHECKED became ASK.
    final unavailable =
        decision.level == PermissionLevel.checked &&
        check?.verdict == CheckVerdict.unavailable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                p.category.label,
                key: const ValueKey('approval-category'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: AppColors.text),
              ),
            ),
            const SizedBox(width: 8),
            LevelBadge(decision.level, key: const ValueKey('approval-level')),
            if (unavailable) ...[
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '→',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              ),
              const LevelBadge(
                PermissionLevel.ask,
                key: ValueKey('approval-level-now'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            children: [
              if (factory)
                TextSpan(text: 'Nível do perfil ${settings.title}. Regra: '),
              TextSpan(
                text: rule,
                style: factory
                    ? const TextStyle(fontFamily: AppFonts.mono)
                    : null,
              ),
              const TextSpan(text: '.'),
            ],
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        if (decision.level == PermissionLevel.checked && check != null)
          if (check.verdict == CheckVerdict.dangerous) ...[
            const SizedBox(height: 8),
            CheckVerdictBox(check: check),
          ] else if (unavailable) ...[
            const SizedBox(height: 8),
            CheckerUnavailableBox(check: check),
          ],
      ],
    );
  }
}

/// "Parecer do conferente [perigoso]", the reason, what could go wrong and
/// what it cost (SPEC-126 R9, canvas 4). Never a secret: the conferente
/// only saw the masked command.
class CheckVerdictBox extends StatelessWidget {
  const CheckVerdictBox({super.key, required this.check, this.title});

  final CheckResult check;

  /// "Parecer do conferente" (the card) or "Parecer" (the record).
  final String? title;

  @override
  Widget build(BuildContext context) {
    final reason = check.reason;
    final risk = check.risk;
    final cost = check.cached
        ? 'parecer reaproveitado nesta sessão'
        : check.tokens > 0
        ? formatCheckerTokens(check.tokens)
        : null;
    return Container(
      key: const ValueKey('approval-verdict'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.lilac.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.lilac.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title ?? 'Parecer do conferente',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.lilac,
                  ),
                ),
              ),
              const VerdictChip(CheckVerdict.dangerous),
            ],
          ),
          if (reason != null && reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              reason,
              key: const ValueKey('approval-verdict-reason'),
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
          ],
          if (risk != null && risk.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'O que pode dar errado: ',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.text,
                    ),
                  ),
                  TextSpan(text: risk),
                ],
              ),
              key: const ValueKey('approval-verdict-risk'),
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (cost != null) ...[
            const SizedBox(height: 4),
            Text(
              cost,
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

/// "[Conferente]  9 conferidas · ~14 mil tokens" in Detalhes (SPEC-126
/// D6), beside Tokens acumulados; the caller hides it at 0.
class CheckerTotalRow extends StatelessWidget {
  const CheckerTotalRow({super.key, required this.total});

  final CommandCheckTotal total;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
          decoration: BoxDecoration(
            color: AppColors.lilac.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: AppColors.lilac.withValues(alpha: 0.5)),
          ),
          child: const Text(
            'Conferente',
            style: TextStyle(fontSize: 11, color: AppColors.lilac),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            checkerTotalText(total.count, total.tokens),
            key: const ValueKey('checker-total'),
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppColors.text),
          ),
        ),
      ],
    ),
  );
}

/// "perigoso" (red), "seguro" (teal) or "sem resposta".
class VerdictChip extends StatelessWidget {
  const VerdictChip(this.verdict, {super.key});

  final CheckVerdict verdict;

  @override
  Widget build(BuildContext context) {
    final (text, color) = switch (verdict) {
      CheckVerdict.dangerous => ('perigoso', AppColors.red),
      CheckVerdict.safe => ('seguro', AppColors.teal),
      CheckVerdict.unavailable => ('sem resposta', AppColors.textSecondary),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: color)),
    );
  }
}

/// "Conferente indisponível [tempo esgotado · 20 s]" and "Sem parecer.
/// Confira o comando você mesmo antes de aprovar." (SPEC-126 R6, R9,
/// canvas 5).
class CheckerUnavailableBox extends StatelessWidget {
  const CheckerUnavailableBox({super.key, required this.check});

  final CheckResult check;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('approval-checker-unavailable'),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: AppColors.borderHover),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A long chip ("Codex sem sandbox nesta máquina") goes to the next
        // line and wraps there; the title keeps its words (E2E, N1).
        Wrap(
          key: const ValueKey('approval-checker-head'),
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              checkerUnavailableText,
              key: ValueKey('approval-checker-title'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.borderHover),
              ),
              child: Text(
                checkerUnavailableChip(check.reason),
                key: const ValueKey('approval-checker-why'),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Sem parecer. Confira o comando você mesmo antes de aprovar.',
          style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        ),
      ],
    ),
  );
}

/// One pending approval. Answers go to [SessionManager] unless [onApprove] /
/// [onDeny] are given (Prompt conversations reuse the card inline).
class ApprovalCard extends ConsumerStatefulWidget {
  const ApprovalCard({
    super.key,
    required this.approval,
    this.onApprove,
    this.onDeny,
    this.onOpen,
    this.edit,
  });

  final PendingApproval approval;

  /// Diff and target of an edit (Prompt refine, SPEC-026 R1); null = from
  /// the request input alone.
  final EditInfo? edit;

  /// `always` = "Sempre permitir" (first permission suggestion).
  ///
  /// [input] = replacement tool input (answers of an `AskUserQuestion`).
  final Future<void> Function({
    required bool always,
    Map<String, dynamic>? input,
  })?
  onApprove;
  final Future<void> Function()? onDeny;

  /// Tap on the header (default: select the session).
  final VoidCallback? onOpen;

  @override
  ConsumerState<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends ConsumerState<ApprovalCard> {
  bool _busy = false;

  /// "Aprovar" / "Aprovar edição": the focus after a click on the
  /// notification (SPEC-086 R7).
  final _primary = FocusNode(debugLabel: 'approval-primary');

  /// The answers of a question: the focus goes to the first one.
  final _questions = FocusNode(
    debugLabel: 'approval-questions',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _primary.dispose();
    _questions.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(SessionManager m) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action(ref.read(sessionManagerProvider.notifier));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve({required bool always, Map<String, dynamic>? input}) {
    final custom = widget.onApprove;
    final a = widget.approval;
    if (custom == null) {
      return _run(
        (m) => m.approve(
          a.sessionId,
          a.requestId,
          always: always,
          updatedInput: input,
        ),
      );
    }
    return _guard(() => custom(always: always, input: input));
  }

  Future<void> _deny() {
    final custom = widget.onDeny;
    final a = widget.approval;
    if (custom == null) return _run((m) => m.deny(a.sessionId, a.requestId));
    return _guard(custom);
  }

  Future<void> _guard(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The levels of [a] when its session runs "Por níveis"; null otherwise
  /// (the card stays as in the other modes).
  _LevelsView? _levels(PendingApproval a) {
    if (a.levels == null &&
        !ref.watch(usesPermissionLevelsProvider(a.sessionId))) {
      return null;
    }
    final r = a.request;
    final shell =
        permissionToolGroups['shell']!.contains(r.toolName) ||
        r.input['command'] != null ||
        r.input['cmd'] != null;
    final perms = ref.watch(sessionPermissionsProvider(a.sessionId)).value;
    if (perms == null) {
      // SPEC-118 E2E (V1): a VIBE in "Por níveis" has no session row; its
      // card uses the level the conversation classified and its project.
      final d = a.levels;
      final project = a.levelsProject;
      if (d == null || project == null) return null;
      return _LevelsView(
        project,
        d,
        alwaysAllowPattern(d, shell: shell),
        where: a.levelsWhere,
      );
    }
    var d = perms.classifier.classifyTool(r.toolName, r.input);
    // SPEC-126 R3: the conferente's verdict travels with the pending level.
    if (a.levels?.check case final check?) d = d.withCheck(check);
    return _LevelsView(
      perms.projectPath,
      d,
      alwaysAllowPattern(d, shell: shell),
      perms: perms,
    );
  }

  /// "Sempre permitir neste projeto" (R11, D5): an AUTO rule of the app
  /// for the project and [lv]'s pattern, never handed to the provider;
  /// this request is approved once, and "Regra criada · Desfazer" shows.
  Future<void> _allowInProject(PendingApproval a, _LevelsView lv) async {
    final pattern = lv.pattern;
    if (pattern == null || _busy) return;
    final store = ref.read(permissionRulesStoreProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = ref.read(navigationProvider.notifier);
    final section = ref.read(selectedSettingsSectionProvider.notifier);
    final page = ref.read(permissionsPageProvider.notifier);
    var where = lv.where ?? 'sessão “${a.sessionTitle}”';
    final specId = lv.perms?.session.specId;
    if (specId != null) {
      final spec = await ref.read(specsRepoProvider).getById(specId);
      if (spec != null) where = spec.code;
    }
    final d = lv.decision;
    final rule = await store.addRule(
      AppPermissionRule(
        projectPath: lv.projectPath,
        pattern: pattern,
        createdAt: DateTime.now(),
        where: where,
        before: '${d.level.label} (${d.decisive.category.label})',
      ),
    );
    messenger?.showAppToast(
      SnackBar(
        key: const ValueKey('rule-created'),
        duration: const Duration(seconds: 8),
        width: 680,
        content: Row(
          children: [
            const Icon(Icons.check, size: 16, color: AppColors.teal),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: 'Regra criada · '),
                    TextSpan(
                      text: pattern,
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const TextSpan(text: ' é AUTO neste projeto'),
                  ],
                ),
                style: const TextStyle(
                  fontFamily: AppFonts.sans,
                  fontSize: 13,
                  color: AppColors.text,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 10),
            SmallButton(
              key: const ValueKey('rule-created-undo'),
              label: 'Desfazer',
              height: 26,
              color: AppColors.teal,
              border: SessionColors.runningToolBorder,
              onTap: () {
                messenger.hideCurrentSnackBar();
                if (rule.id != null) store.removeRule(rule.id!);
              },
            ),
            const SizedBox(width: 6),
            SmallButton(
              key: const ValueKey('rule-created-open'),
              label: 'Ver em Permissões',
              height: 26,
              onTap: () {
                messenger.hideCurrentSnackBar();
                section.select(SettingsSection.permissions);
                page.go(PermissionsPage.rules);
                nav.request(AppSection.settings);
              },
            ),
          ],
        ),
      ),
    );
    await _approve(always: false);
  }

  /// The level lines of the card and its "Sempre permitir neste projeto".
  List<Widget> _levelWidgets(PendingApproval a, _LevelsView lv) => [
    const SizedBox(height: 8),
    ApprovalLevelInfo(
      decision: lv.decision,
      settings:
          ref.watch(permissionSettingsProvider).value ??
          const PermissionSettings(),
    ),
  ];

  Widget? _alwaysInProject(PendingApproval a, _LevelsView lv) {
    final pattern = lv.pattern;
    // SPEC-126 D5: a dangerous verdict is approved only once.
    if (lv.decision.check?.verdict == CheckVerdict.dangerous) {
      return const Padding(
        padding: EdgeInsets.only(top: 6),
        child: Text(
          'Com parecer perigoso não há “Sempre permitir”: aprovar vale só '
          'desta vez.',
          key: ValueKey('approval-once-only'),
          style: TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
      );
    }
    if (pattern == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          SmallButton(
            key: ValueKey('always-${a.requestId}'),
            label: 'Sempre permitir neste projeto',
            height: 26,
            fontSize: 11.5,
            onTap: _busy ? null : () => _allowInProject(a, lv),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              maskSecretsInText(pattern),
              key: ValueKey('always-pattern-${a.requestId}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Edit of a file (SPEC-026 R1, R10, R11): title, tool, file and
  /// section, "+N −M" and the diff in a box that scrolls by itself.
  Widget _editCard(
    PendingApproval a,
    PermissionRequest r,
    String? always,
    _LevelsView? lv,
  ) {
    final info = widget.edit;
    final diff =
        info?.diff ??
        codexApprovalDiff(r.input) ??
        editDiffOf(r.toolName, r.input);
    final path = editFilePath(r.input) ?? toolTarget(r.toolName, r.input);
    final outside = info?.outside ?? false;
    final onSpec = info?.target != null && !outside;
    final file = outside ? path : path.split('/').last;
    const mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontSize: 12,
      color: AppColors.text,
    );
    return Container(
      key: ValueKey('approval-${a.requestId}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SessionColors.approvalBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SessionColors.approvalBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.onOpen == null) ...[
            InkWell(
              onTap: () => ref
                  .read(selectedSessionProvider.notifier)
                  .select(a.sessionId),
              child: Text(
                a.sessionTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: AppColors.amber),
              ),
            ),
            const SizedBox(height: 4),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  onSpec
                      ? 'Aprovar esta edição na spec?'
                      : 'Aprovar esta edição?',
                  key: ValueKey('approval-title-${a.requestId}'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
              ),
              if (diff != null)
                Semantics(
                  label:
                      '${diff.added} linhas adicionadas, '
                      '${diff.removed} removidas',
                  excludeSemantics: true,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '+${diff.added}',
                          style: const TextStyle(color: AppColors.teal),
                        ),
                        const TextSpan(text: ' '),
                        TextSpan(
                          text: '−${diff.removed}',
                          style: const TextStyle(color: AppColors.red),
                        ),
                      ],
                    ),
                    key: ValueKey('approval-stats-${a.requestId}'),
                    style: mono,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(r.toolName, style: mono.copyWith(color: AppColors.amber)),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  file,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mono.copyWith(color: AppColors.textSecondary),
                ),
              ),
              if (diff?.section != null) ...[
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    diff!.section!,
                    key: ValueKey('approval-section-${a.requestId}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: mono.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
              if (outside) ...[
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: SessionColors.approvalBorder),
                  ),
                  child: const Text(
                    'fora da spec',
                    style: TextStyle(fontSize: 11, color: AppColors.amber),
                  ),
                ),
              ],
            ],
          ),
          if (diff != null) ...[
            const SizedBox(height: 8),
            Container(
              key: ValueKey('approval-diff-${a.requestId}'),
              constraints: const BoxConstraints(maxHeight: 200),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.border),
              ),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (diff.unknownBefore)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(10, 2, 10, 4),
                        child: Text(
                          'Conteúdo anterior desconhecido',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    DiffView(rows: diff.rows, collapseSame: 3),
                  ],
                ),
              ),
            ),
          ],
          if (r.description != null && r.description!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              maskSecretsInText(r.description!),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (lv != null) ..._levelWidgets(a, lv),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SmallButton(
                key: ValueKey('deny-${a.requestId}'),
                label: 'Negar',
                height: 34,
                onTap: _busy ? null : _deny,
              ),
              const SizedBox(width: 8),
              AmberButton(
                key: ValueKey('approve-${a.requestId}'),
                focusNode: _primary,
                label: 'Aprovar edição',
                height: 34,
                onTap: _busy ? null : () => _approve(always: false),
              ),
            ],
          ),
          if (lv != null) ?_alwaysInProject(a, lv),
          if (always != null) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: InkWell(
                key: ValueKey('always-${a.requestId}'),
                onTap: _busy ? null : () => _approve(always: true),
                child: Text(
                  always,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                    decoration: TextDecoration.underline,
                    decorationColor: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.approval.request;
    final question = r.toolName == 'AskUserQuestion';
    final spec = agentSpecRequest(r) != null && !isEditTool(r.toolName);
    return AlertSpotlight(
      requestId: widget.approval.requestId,
      primary: question || spec ? null : _primary,
      within: question ? _questions : null,
      child: _card(),
    );
  }

  Widget _card() {
    final a = widget.approval;
    final r = a.request;
    final stats = editStats(r.toolName, r.input);
    final lv = _levels(a);
    // SPEC-118 R11: in "Por níveis" the provider's "Sempre permitir" gives
    // way to the app rule of the project.
    final always = lv == null
        ? alwaysAllowLabel(r.permissionSuggestions)
        : null;
    final questions = r.toolName == 'AskUserQuestion'
        ? parseAskQuestions(r.input)
        : null;
    if (questions != null) {
      return Container(
        key: ValueKey('approval-${a.requestId}'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: SessionColors.approvalBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: SessionColors.approvalBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap:
                  widget.onOpen ??
                  () => ref
                      .read(selectedSessionProvider.notifier)
                      .select(a.sessionId),
              child: Text(
                '${a.sessionTitle} · tem uma pergunta para você',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: AppColors.amber),
              ),
            ),
            const SizedBox(height: 8),
            Focus(
              focusNode: _questions,
              child: QuestionCard(
                questions: questions,
                busy: _busy,
                onDecline: _deny,
                onSubmit: (answers) => _approve(
                  always: false,
                  input: askAnswerInput(r.input, answers),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (isEditTool(r.toolName)) return _editCard(a, r, always, lv);
    // SPEC-052 R4: a spec the agent wants to create, with its preview.
    if (agentSpecRequest(r) case final spec?) {
      return AgentSpecApprovalCard(
        approval: a,
        request: spec,
        busy: _busy,
        canAlways: lv == null && r.permissionSuggestions.isNotEmpty,
        onApprove: ({required bool always}) => _approve(always: always),
        onDeny: _deny,
        onOpen:
            widget.onOpen ??
            () =>
                ref.read(selectedSessionProvider.notifier).select(a.sessionId),
      );
    }
    return Container(
      key: ValueKey('approval-${a.requestId}'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: SessionColors.approvalBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SessionColors.approvalBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap:
                widget.onOpen ??
                () => ref
                    .read(selectedSessionProvider.notifier)
                    .select(a.sessionId),
            child: Text(
              '${a.sessionTitle} · ${approvalVerb(r.toolName)}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.amber),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: toolTarget(r.toolName, r.input)),
                  if (stats != null)
                    TextSpan(
                      text: '  +${stats.$1}',
                      style: const TextStyle(color: AppColors.teal),
                    ),
                ],
              ),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 12,
                color: AppColors.text,
              ),
            ),
          ),
          if (r.description != null && r.description!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              maskSecretsInText(r.description!),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ],
          if (lv != null) ..._levelWidgets(a, lv),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SmallButton(
                  key: ValueKey('deny-${a.requestId}'),
                  label: 'Negar',
                  expand: true,
                  onTap: _busy ? null : _deny,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: AmberButton(
                  key: ValueKey('approve-${a.requestId}'),
                  focusNode: _primary,
                  label: 'Aprovar',
                  expand: true,
                  onTap: _busy ? null : () => _approve(always: false),
                ),
              ),
            ],
          ),
          if (lv != null) ?_alwaysInProject(a, lv),
          if (always != null) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: InkWell(
                key: ValueKey('always-${a.requestId}'),
                onTap: _busy ? null : () => _approve(always: true),
                child: Text(
                  always,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                    decoration: TextDecoration.underline,
                    decorationColor: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Spec of a session with its steps ("SPEC-001 Shell · R2"); sessions made
/// before the spec became the card show their task instead.
final _sessionSpecProvider = FutureProvider.family<String?, Session>((
  ref,
  session,
) async {
  if (session.specId != null) {
    final spec = await ref.read(specsRepoProvider).getById(session.specId!);
    if (spec == null) return null;
    final steps = (session.steps ?? '').replaceAll(',', ', ');
    return '${spec.code} ${spec.title}${steps.isEmpty ? '' : ' · $steps'}';
  }
  final taskId = session.taskId;
  if (taskId == null) return null;
  final task = await ref.read(tasksRepoProvider).getById(taskId);
  if (task == null) return null;
  final spec = task.specId == null
      ? null
      : await ref.read(specsRepoProvider).getById(task.specId!);
  return spec == null
      ? '${task.code} ${task.title}'
      : '${spec.code} ${spec.title} · ${task.code}';
});

class _Details extends ConsumerStatefulWidget {
  const _Details({required this.session});

  final Session session;

  @override
  ConsumerState<_Details> createState() => _DetailsState();
}

class _DetailsState extends ConsumerState<_Details> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(_Details old) {
    super.didUpdateWidget(old);
    _syncTimer();
  }

  /// Ticks the duration once per second while the session runs.
  void _syncTimer() {
    final live = widget.session.endedAt == null;
    if (live && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!live) {
      _tick?.cancel();
      _tick = null;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final spec = s.specId == null && s.taskId == null
        ? null
        : ref.watch(_sessionSpecProvider(s)).value;
    final dur = (s.endedAt ?? DateTime.now()).difference(s.startedAt);
    final shortId = s.id.length > 12
        ? '${s.id.substring(0, 4)}…${s.id.substring(s.id.length - 4)}'
        : s.id;
    const label = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    const value = TextStyle(fontSize: 12, color: AppColors.text);
    const mono = TextStyle(
      fontSize: 12,
      fontFamily: AppFonts.mono,
      color: AppColors.text,
    );
    Widget row(String k, Widget v) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(k, style: label)),
          const SizedBox(width: 8),
          Expanded(child: v),
        ],
      ),
    );
    // SPEC-096 R12, R16: the parent of a fork and the forks of this one.
    final all =
        ref.watch(sessionsProvider(s.workspaceId)).value ?? const <Session>[];
    final parent = s.parentSessionId == null
        ? null
        : all.where((x) => x.id == s.parentSessionId).firstOrNull;
    // SPEC-099 P5: a continuation is the same link with its own record.
    final links =
        ref.watch(continuationLinksProvider(s.workspaceId)).value ??
        const ContinuationLinks();
    final continuation = links.of(s.id);
    final forks = [
      for (final x in all)
        if (x.parentSessionId == s.id && !links.isContinuation(x.id)) x,
    ];
    final thread = s.externalId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // SPEC-096 R3: who runs it.
        if (hasProviderIdentity(s.provider))
          row(
            'Provedor',
            Align(
              alignment: Alignment.centerLeft,
              child: ProviderChip(s.provider, dense: true),
            ),
          ),
        if (s.provider == 'codex' && thread != null && thread.isNotEmpty)
          row(
            'Thread',
            Tooltip(
              message: thread,
              child: Text(
                thread.length > 14
                    ? '${thread.substring(0, 8)}…${thread.substring(thread.length - 4)}'
                    : thread,
                key: const ValueKey('session-thread'),
                style: mono,
              ),
            ),
          ),
        if (s.parentSessionId != null)
          row(
            continuation != null ? 'Continuada de' : 'Bifurcada de',
            InkWell(
              key: const ValueKey('session-parent'),
              onTap: parent == null
                  ? null
                  : () => ref
                        .read(selectedSessionProvider.notifier)
                        .select(parent.id),
              child: Text(
                parent == null ? 'sessão removida' : sessionTitle(parent),
                style: value.copyWith(color: AppColors.amber),
              ),
            ),
          ),
        if (continuation?.handoff case final h?)
          row(
            'Passagem',
            Tooltip(
              message: h.id,
              child: Text(
                h.shortId,
                key: const ValueKey('session-handoff-id'),
                style: mono,
              ),
            ),
          ),
        row('Spec', Text(spec ?? '—', style: value)),
        row('Duração', Text(formatDuration(dur), style: mono)),
        // SPEC-087 R11: the sum of every call, not the window's size (the
        // meter above the composer shows that).
        row(
          'Tokens acumulados',
          Tooltip(
            message:
                'Soma de todas as chamadas: entrada (com cache) ${s.tokensIn} '
                '· saída ${s.tokensOut}. O contexto atual fica no medidor.',
            child: Text(formatTokens(s.tokensIn + s.tokensOut), style: mono),
          ),
        ),
        // SPEC-126 D6: what the conferente read in this session.
        if (ref.watch(commandCheckTotalsProvider(s.id)) case final t
            when t.count > 0)
          CheckerTotalRow(total: t, key: const ValueKey('session-checker')),
        row(
          'Custo',
          Text(
            formatRunCost(s.provider, s.costUsd, unavailable: 'indisponível'),
            key: const ValueKey('session-cost'),
            style: mono,
          ),
        ),
        row(
          'Session ID',
          InkWell(
            key: const ValueKey('copy-session-id'),
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: s.id));
              if (context.mounted) {
                ScaffoldMessenger.maybeOf(context)?.showAppToast(
                  const SnackBar(content: Text('Session ID copiado')),
                );
              }
            },
            child: Tooltip(
              message: 'Copiar ${s.id}',
              child: Text(
                '$shortId ⧉',
                style: mono.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ),
        ),
        if (forks.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text('BIFURCAÇÕES', style: sectionTitleStyle),
          const SizedBox(height: 6),
          for (final f in forks)
            InkWell(
              key: ValueKey('session-fork-${f.id}'),
              onTap: () =>
                  ref.read(selectedSessionProvider.notifier).select(f.id),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(sessionTitle(f), style: value),
                    Text(
                      'bifurcada desta sessão · '
                      '${SessionLook.of(f.status, alive: false).label.toLowerCase()}',
                      style: label.copyWith(fontSize: 11),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _ChangedFiles extends ConsumerWidget {
  const _ChangedFiles({required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final changes = ref.watch(sessionChangesProvider(sessionId));
    const mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontSize: 12,
      color: AppColors.text,
    );
    final body = changes.when(
      loading: () => const Text('…', style: mono),
      error: (e, _) => Text('$e', style: mono.copyWith(color: AppColors.red)),
      data: (c) {
        if (c.error != null) {
          return Text(
            c.error!,
            style: mono.copyWith(color: AppColors.red, fontSize: 11),
          );
        }
        if (c.entries.isEmpty) {
          return const Text(
            'Nenhuma alteração.',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final e in c.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        e.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: mono,
                      ),
                    ),
                    ..._stats(c.numstat[e.path], e.isUntracked),
                  ],
                ),
              ),
          ],
        );
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        body,
        const SizedBox(height: 10),
        InkWell(
          onTap: () {
            // SPEC-099 P7: the Review follows the newest of the chain.
            final ws = ref.read(activeWorkspaceProvider);
            final links = ws == null
                ? null
                : ref.read(continuationLinksProvider(ws.id)).value;
            ref
                .read(selectedReviewProvider.notifier)
                .select(links?.newestOfChain(sessionId) ?? sessionId);
            ref.read(navigationProvider.notifier).go(AppSection.review);
          },
          child: const Text(
            'Abrir no Review',
            style: TextStyle(fontSize: 12, color: AppColors.blue),
          ),
        ),
      ],
    );
  }

  static List<Widget> _stats((int, int)? n, bool untracked) {
    const mono = TextStyle(fontFamily: AppFonts.mono, fontSize: 12);
    if (untracked) {
      return [
        const SizedBox(width: 8),
        Text('novo', style: mono.copyWith(color: AppColors.teal)),
      ];
    }
    if (n == null) return const [];
    if (n.$1 < 0) {
      return [
        const SizedBox(width: 8),
        Text('bin', style: mono.copyWith(color: AppColors.textSecondary)),
      ];
    }
    return [
      if (n.$1 > 0) ...[
        const SizedBox(width: 8),
        Text('+${n.$1}', style: mono.copyWith(color: AppColors.teal)),
      ],
      if (n.$2 > 0) ...[
        const SizedBox(width: 8),
        Text('−${n.$2}', style: mono.copyWith(color: AppColors.red)),
      ],
    ];
  }
}
