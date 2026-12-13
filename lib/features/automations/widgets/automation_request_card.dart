// SPEC-120 T5 · O pedido do modo perguntar (R5, R16): "CI falhou na
// SPEC-031 · Corrigir CI?", com "Ignorar" e "Corrigir", que expira em 24 h.
// Full in Atividades › Precisa de você; compact in the bell and in the side
// of the Automações tab.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../sessions/widgets/session_style.dart'
    show AmberButton, SmallButton;
import '../automation_occurrence.dart';
import '../automation_rule.dart';
import '../automation_store.dart';
import '../automations_backend.dart';
import 'automation_style.dart';

/// The title of a request: what happened and the question.
String automationRequestTitle(AutomationRequest r) =>
    '${r.summary} · ${automationCapitalize(r.action.label)}?';

/// What the action does, said before it runs (R6: nothing destructive).
String automationActionEffect(AutomationAction a) => switch (a) {
  AutomationAction.fixCi =>
    'O log vai para a sessão da spec, como no Corrigir CI de sempre. Um '
        'commit de correção, no máximo.',
  AutomationAction.rerunCi =>
    'Roda de novo só os jobs que falharam. Nenhum commit.',
  AutomationAction.bugFinder =>
    'Uma varredura do bug finder no escopo do evento. Só lê; o que achar '
        'aparece na aba Bugs.',
  AutomationAction.critique =>
    'A crítica de abordagem das Decisões da spec. Só lê.',
  AutomationAction.review =>
    'O revisor automático da spec roda de novo. Só lê.',
  AutomationAction.notify => 'Só um aviso no sino, sem agente.',
};

/// `PR #219 · SPEC-031`, `a3f9c12..7be0d44`, `tag v0.31.1`.
String automationTargetLabel(AutomationTarget t) => [
  if (t.prNumber != null) 'PR #${t.prNumber}',
  if (t.issueNumber != null) 'issue #${t.issueNumber}',
  ?t.specCode,
  if (t.tag != null) 'tag ${t.tag}',
  if (t.kind == AutomationTargetKind.commits) ?t.range,
].join(' · ');

/// "Rodar" / "Ignorar" on [request] of [workspace], with what to say when
/// it could not run.
Future<void> answerAutomationRequest(
  BuildContext context,
  WidgetRef ref,
  Workspace workspace,
  AutomationRequest request, {
  required bool run,
}) async {
  final backend = ref.read(automationsBackendProvider);
  String? said;
  if (run) {
    said = await backend.approve(workspace, request.id);
  } else {
    await backend.ignore(workspace, request.id);
  }
  ref
    ..invalidate(automationsViewProvider(workspace))
    ..invalidate(automationAllViewsProvider);
  if (said != null && context.mounted) {
    ScaffoldMessenger.maybeOf(context)
        ?.showAppToast(SnackBar(content: Text(said)));
  }
}

/// Opens the request where it lives: its workspace becomes the active one
/// and Projeto › Automações shows its rules (R16, the bell).
void openAutomationRequest(WidgetRef ref, Workspace workspace) {
  unawaited(ref.read(workspaceActionsProvider).select(workspace.id));
  ref.read(automationsRequestProvider.notifier).open(AutomationsPage.rules);
  ref.read(navigationProvider.notifier).go(AppSection.project);
}

class AutomationRequestCard extends ConsumerWidget {
  const AutomationRequestCard({
    super.key,
    required this.workspace,
    required this.request,
    this.compact = false,
    this.tokenCap,
    this.quotaUsed,
    this.now,
    this.onOpen,
  });

  final Workspace workspace;
  final AutomationRequest request;

  /// "Abrir" (the bell): what to do after [openAutomationRequest] switched
  /// to the request's workspace (close the dialog). Null = no button.
  final VoidCallback? onOpen;

  /// The bell and the side of the tab.
  final bool compact;

  /// The rule's cap per run, when known (the estimate line).
  final int? tokenCap;
  final double? quotaUsed;
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = request;
    final at = now ?? DateTime.now();
    final local = r.createdAt.toLocal();
    final hm =
        '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    final buttons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onOpen != null) ...[
          SmallButton(
            key: ValueKey('automation-request-open-${r.id}'),
            label: 'Abrir',
            height: compact ? 26 : 32,
            onTap: () {
              openAutomationRequest(ref, workspace);
              onOpen!();
            },
          ),
          const SizedBox(width: 8),
        ],
        SmallButton(
          key: ValueKey('automation-request-ignore-${r.id}'),
          label: 'Ignorar',
          height: compact ? 26 : 32,
          onTap: () =>
              answerAutomationRequest(context, ref, workspace, r, run: false),
        ),
        const SizedBox(width: 8),
        AmberButton(
          key: ValueKey('automation-request-run-${r.id}'),
          label: automationRunVerb(r.action),
          height: compact ? 26 : 32,
          onTap: () =>
              answerAutomationRequest(context, ref, workspace, r, run: true),
        ),
      ],
    );
    final estimate = [
      if (r.estimate > 0)
        '≈ ${automationTokens(r.estimate)} tokens'
      else if (!r.action.usesTokens)
        'sem tokens',
      if (tokenCap != null && r.action.usesTokens)
        'teto ${automationTokens(tokenCap!)}',
      if (quotaUsed != null) 'janela de 5 h em ${(quotaUsed! * 100).round()}%',
    ].join(' · ');

    if (compact) {
      return Column(
        key: ValueKey('automation-request-${r.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            automationRequestTitle(r),
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          Text(
            [
              if (onOpen != null) workspace.name,
              'Regra ${r.ruleName}',
              if (r.events > 1) '${r.events} eventos',
              if (estimate.isNotEmpty) estimate,
              automationExpiresIn(r.expiresAt, at),
            ].join(' · '),
            style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
          ),
          const SizedBox(height: 8),
          buttons,
        ],
      );
    }

    Widget row(String label, String value, {bool mono = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: mono ? AppFonts.mono : null,
              ),
            ),
          ),
        ],
      ),
    );
    final target = automationTargetLabel(r.target);
    return Container(
      key: ValueKey('automation-request-${r.id}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF201A10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF5C4520)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF7A5A20)),
                ),
                child: const Icon(
                  Icons.help_outline,
                  size: 14,
                  color: AppColors.amber,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  automationRequestTitle(r),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                hm,
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              AutomationByRuleTag(r.ruleName),
              const AutomationTag('Perguntar', color: AppColors.amber),
              AutomationTag(
                automationExpiresIn(r.expiresAt, at),
                color: AppColors.textSecondary,
                filled: false,
              ),
              if (r.origin == AutomationRunOrigin.recovered)
                const AutomationTag('recuperada', color: AppColors.lilac),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                row(
                  r.events > 1 ? 'Eventos · ${r.events}' : 'Evento',
                  r.summaries.isEmpty ? r.summary : r.summaries.join('\n'),
                ),
                if (target.isNotEmpty) ...[
                  const Divider(height: 1, color: AppColors.border),
                  row('Alvo', target, mono: true),
                ],
                const Divider(height: 1, color: AppColors.border),
                row('O que acontece', automationActionEffect(r.action)),
                if (estimate.isNotEmpty) ...[
                  const Divider(height: 1, color: AppColors.border),
                  row('Estimativa', estimate),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          buttons,
        ],
      ),
    );
  }
}
