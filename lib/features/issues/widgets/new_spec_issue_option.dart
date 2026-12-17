import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/git/gh_cli.dart' show cliRunnerProvider;
import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../project/project_config.dart';
import '../issue_availability.dart';
import '../issue_new_spec.dart';
import '../../../core/process/platform_process.dart';

/// SPEC-116 R5 · the issue line of the Nova spec footer.
///
/// - `perguntar`: the box "Criar issue no GitHub|GitLab", checked, with the
///   milestone and the labels; it remembers the project's last choice.
/// - `automatico`: only the summary line.
/// - `desligado`: nothing.
/// - Without host, CLI or login: no box; a discreet line with the reason and
///   "Fazer login" / "Como instalar" (R3).
class NewSpecIssueOption extends ConsumerWidget {
  const NewSpecIssueOption({
    super.key,
    required this.workspace,
    this.version,
    this.type,
  });

  final Workspace workspace;

  /// `versao:` and `tipo:` the spec will have (milestone and labels).
  final String? version;
  final String? type;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(projectConfigProvider(workspace.path)).value;
    if (config == null) return const SizedBox.shrink();
    final issues = config.issues;
    final mode = issues.createOnNewSpec;
    if (mode == IssueCreateMode.off) return const SizedBox.shrink();
    final a = ref.watch(issueAvailabilityProvider(workspace.path)).value;
    if (a == null) return const SizedBox.shrink();
    if (!a.available) {
      return _Unavailable(key: const ValueKey('new-spec-issue-off'), a: a);
    }
    final host = a.host?.label ?? 'GitHub';
    final plan = NewSpecIssuePlan.of(issues, version: version, type: type);
    final summary = _Summary(plan: plan);
    if (mode == IssueCreateMode.automatic) {
      return Row(
        key: const ValueKey('new-spec-issue-auto'),
        children: [
          const Icon(Icons.check, size: 15, color: AppColors.teal),
          const SizedBox(width: 6),
          Text(
            'A issue será criada no $host',
            style: const TextStyle(fontSize: 12.5, color: AppColors.text),
          ),
          const SizedBox(width: 10),
          Flexible(child: summary),
        ],
      );
    }
    ref.watch(appSettingsProvider);
    final checked = newSpecIssueChoice(
      ref.read(appSettingsProvider),
      workspace.id,
    );
    void set(bool v) => ref
        .read(appSettingsProvider.notifier)
        .set(newSpecIssueChoiceKey(workspace.id), v ? '1' : '0');
    return Column(
      key: const ValueKey('new-spec-issue-ask'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MergeSemantics(
          child: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: Checkbox(
                  key: const ValueKey('new-spec-issue-check'),
                  value: checked,
                  activeColor: AppColors.amber,
                  checkColor: AppColors.onAmber,
                  side: const BorderSide(color: AppColors.inputBorder),
                  onChanged: (v) => set(v ?? false),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => set(!checked),
                child: Text(
                  'Criar issue no $host',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(child: summary),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            text: checked
                ? 'A spec é gravada primeiro. A issue vem em seguida, em '
                      'segundo plano, e entra no frontmatter como '
                : 'Desmarcada, a spec nasce sem issue. "Criar issue" '
                      'continua no cabeçalho da spec.',
            children: [
              if (checked)
                const TextSpan(
                  text: 'issue: N',
                  style: TextStyle(fontFamily: AppFonts.mono),
                ),
              if (checked) const TextSpan(text: '.'),
            ],
          ),
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

/// "⚑ milestone 0.4.0 · enhancement · spec".
class _Summary extends StatelessWidget {
  const _Summary({required this.plan});

  final NewSpecIssuePlan plan;

  @override
  Widget build(BuildContext context) => Wrap(
    key: const ValueKey('new-spec-issue-summary'),
    spacing: 6,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (plan.milestone != null)
        // Text.rich wraps in a narrow footer (Criar em branco) instead of
        // overflowing.
        Text.rich(
          TextSpan(
            children: [
              const WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.flag_outlined,
                    size: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              const TextSpan(
                text: 'milestone ',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              TextSpan(
                text: plan.milestone!,
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: AppFonts.mono,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
        ),
      for (final l in plan.labels) IssueLabelChip(l),
    ],
  );
}

/// A label of the issue, in the colors of the canvas.
class IssueLabelChip extends StatelessWidget {
  const IssueLabelChip(this.name, {super.key, this.onRemove});

  final String name;

  /// The "×" of the Configuração editor.
  final VoidCallback? onRemove;

  static Color colorOf(String name) => switch (name.toLowerCase()) {
    'bug' || 'correcao' => AppColors.red,
    'enhancement' => AppColors.blue,
    _ => AppColors.lilac,
  };

  @override
  Widget build(BuildContext context) {
    final color = colorOf(name);
    return Container(
      padding: EdgeInsets.fromLTRB(9, 2, onRemove == null ? 9 : 5, 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: .45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 3),
            Semantics(
              button: true,
              label: 'Tirar a label $name',
              child: InkWell(
                key: ValueKey('issue-label-remove-$name'),
                onTap: onRemove,
                borderRadius: BorderRadius.circular(8),
                child: Icon(Icons.close, size: 12, color: color),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Issue não será criada: …" with "Fazer login" / "Como instalar".
class _Unavailable extends ConsumerWidget {
  const _Unavailable({super.key, required this.a});

  final IssueAvailability a;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cli = a.host?.cli ?? 'gh';
    final login = a.problem == IssueProblem.ghLoggedOut;
    Widget link(String k, String label, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(left: 8),
      child: InkWell(
        key: ValueKey(k),
        onTap: onTap,
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            color: AppColors.amber,
            decoration: TextDecoration.underline,
            decorationColor: AppColors.amber,
          ),
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 1),
          child: Icon(
            Icons.info_outline,
            size: 14,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Tooltip(
            message: a.reason ?? '',
            child: Text(
              'Issue não será criada: ${a.title.substring(0, 1).toLowerCase()}'
              '${a.title.substring(1)}.',
              key: const ValueKey('new-spec-issue-reason'),
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ),
        if (login)
          link('new-spec-issue-login', 'Fazer login', () {
            unawaited(
              Clipboard.setData(ClipboardData(text: '$cli auth login')),
            );
            ScaffoldMessenger.maybeOf(context)?.showAppToast(
              SnackBar(
                content: Text(
                  'Comando $cli auth login copiado. Rode no terminal e '
                  'clique em Conferir de novo.',
                ),
              ),
            );
          }),
        if (a.installUrl != null)
          link(
            'new-spec-issue-install',
            'Como instalar',
            () => unawaited(
              ref
                  .read(cliRunnerProvider)(systemOpener, openArgs(a.installUrl!))
                  .then((_) {}, onError: (Object _) {}),
            ),
          ),
        link(
          'new-spec-issue-recheck',
          'Conferir de novo',
          () => ref.invalidate(issueAvailabilityProvider),
        ),
      ],
    );
  }
}
