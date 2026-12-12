// SPEC-123 T3 · The detail of the selected item (R8; canvas 1–4, 6): the
// band, the robot or icon, the reference and the title, what the source
// says, and the full actions, the same as the screen of origin (D2).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../data/repos/debt_links_repo.dart';
import '../../../ui/theme/tokens.dart';
import '../../board/step_gate.dart' show GateCheck;
import '../../board/widgets/duel_dialog.dart' show openDuelsProvider;
import '../../board/widgets/step_decision_parts.dart' show StepKbd;
import '../../bugs/bug_contract.dart' show BugFinding;
import '../../notifications/alert_target.dart' show openAlertTarget;
import '../../sessions/widgets/session_style.dart';
import '../../sessions/widgets/side_panel.dart' show ApprovalCard;
import '../need_actions.dart';
import '../needs_me.dart';
import 'needs_me_list.dart';

/// The middle column of the Início (D10).
class NeedDetail extends ConsumerWidget {
  const NeedDetail({super.key, required this.item, this.rowKey});

  final NeedItem item;

  /// The selected row (the anchor of the snooze menu).
  final GlobalKey? rowKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(needNowProvider);
    // openNeed reads the duels of the workspace: keep them loaded.
    if (item.kind == NeedKind.duel || item.kind == NeedKind.step) {
      ref.watch(openDuelsProvider(item.workspaceId));
    }
    final actions = NeedBoxActions(
      context,
      ref,
      anchor: () {
        final box = rowKey?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize) return null;
        return box.localToGlobal(Offset.zero) & box.size;
      },
    );
    final a = item.approval;
    return ListView(
      key: ValueKey('need-detail-${item.key}'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Row(
          children: [
            NeedBandChip(item.band),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${item.workspaceName} · ${needAge(item.since, now)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.textMuted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            NeedAvatar(kind: item.kind, seed: item.seed, band: item.band),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.ref,
                    style: const TextStyle(
                      fontFamily: AppFonts.mono,
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.title,
                    key: const ValueKey('need-detail-title'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.badges.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final b in item.badges)
                          NeedLabel(b.label, tone: b.tone),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          item.reason,
          style: const TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        ..._body(context, ref),
        const SizedBox(height: 14),
        if (a != null)
          // The card of the screen of origin, with its own Aprovar /
          // Recusar / Sempre permitir and the answers of a question.
          ApprovalCard(
            key: ValueKey('need-approval-card-${a.requestId}'),
            approval: a,
            onOpen: () => openAlertTarget(ref.read, item.target, pending: true),
            onApprove: ({required bool always, input}) => approveRequest(
              ref.read,
              a,
              conversationId: item.conversationId,
              always: always,
              input: input,
            ),
            onDeny: () =>
                denyRequest(ref.read, a, conversationId: item.conversationId),
          ),
        if (a != null) const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (a != null) ...[
              SmallButton(
                key: const ValueKey('need-detail-open'),
                label: 'Abrir na ${item.specCode ?? item.ref}',
                background: AppColors.panelSolid,
                onTap: () => actions.open(item),
              ),
            ] else if (item.kind == NeedKind.interrupted &&
                item.sessionId != null) ...[
              AmberButton(
                key: const ValueKey('need-detail-resume'),
                label: 'Retomar',
                onTap: () => resumeNeedSession(context, item.sessionId!),
              ),
              SmallButton(
                key: const ValueKey('need-detail-open'),
                label: needOpenLabel(item),
                background: AppColors.panelSolid,
                onTap: () => actions.open(item),
              ),
            ] else
              _PrimaryButton(
                key: const ValueKey('need-detail-open'),
                label: needOpenLabel(item),
                onTap: () => actions.open(item),
              ),
            if (item.band == NeedBand.agent)
              SmallButton(
                key: const ValueKey('need-detail-snooze'),
                label: 'Adiar 1 h',
                background: AppColors.panelSolid,
                onTap: () => actions.snooze(item, NeedSnoozeOption.hour),
              )
            else
              SmallButton(
                key: const ValueKey('need-detail-snooze'),
                label: 'Adiar',
                background: AppColors.panelSolid,
                trailing: const StepKbd('S'),
                onTap: () => actions.snooze(item),
              ),
            if (item.dismissible)
              SmallButton(
                key: const ValueKey('need-detail-dismiss'),
                label: item.kind == NeedKind.debtSuggestion
                    ? 'Recusar sugestão'
                    : 'Dispensar',
                background: AppColors.panelSolid,
                trailing: const StepKbd('D'),
                onTap: () => actions.dismiss(item),
              ),
          ],
        ),
        if (_note(item) case final note?) ...[
          const SizedBox(height: 12),
          Text(
            note,
            key: const ValueKey('need-detail-note'),
            style: const TextStyle(
              fontSize: 12,
              height: 1.45,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  /// What the source tells about the item.
  List<Widget> _body(BuildContext context, WidgetRef ref) {
    switch (item.kind) {
      case NeedKind.step || NeedKind.conflict when item.step?.gate != null:
        final gate = item.step!.gate!;
        final ok = [
          for (final c in gate.checks)
            if (c.ok) c.label,
        ];
        return [
          _Box(
            title: 'Relatório do gate',
            children: [
              for (final c in gate.failures) _check(c),
              if (ok.isNotEmpty)
                Row(
                  children: [
                    const NeedLabel('ok', tone: NeedBadgeTone.neutral),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ok.join(' · '),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
            ],
          ),
          if (item.boosted && item.kind == NeedKind.step) ...[
            const SizedBox(height: 10),
            _Box(
              key: const ValueKey('need-detail-critique'),
              border: SessionColors.approvalBorder,
              background: SessionColors.approvalBg,
              children: const [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    NeedLabel('crítica grave', tone: NeedBadgeTone.critical),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'A crítica de abordagem achou um problema grave numa '
                        'das opções. Leia no modal antes de escolher.',
                        style: TextStyle(fontSize: 12, color: AppColors.red),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ];
      case NeedKind.questions:
        final spec = item.spec;
        final ws = (ref.watch(workspacesProvider).value ?? const <Workspace>[])
            .where((w) => w.id == item.workspaceId)
            .firstOrNull;
        if (spec == null || ws == null) return const [];
        final q = ref
            .watch(
              needOpenQuestionsProvider((
                workspaceId: ws.id,
                root: ws.path,
                path: spec.path,
              )),
            )
            .value;
        if (q == null || q.questions.isEmpty) return const [];
        return [
          _Box(
            key: const ValueKey('need-detail-questions'),
            children: [
              for (final (i, question) in q.questions.indexed)
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${i + 1}. ',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      TextSpan(text: question.text),
                    ],
                  ),
                  style: const TextStyle(fontSize: 12.5, height: 1.4),
                ),
            ],
          ),
        ];
      case NeedKind.bug when item.finding != null:
        final BugFinding f = item.finding!;
        return [
          _Box(
            key: const ValueKey('need-detail-bug'),
            children: [
              Text(
                '${f.file}:${f.startLine}',
                style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
              ),
              Text(
                f.whatHappens,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ];
      case NeedKind.debtSuggestion when item.debtLink != null:
        final body = DebtLinksRepo.suggestionOf(item.debtLink!);
        final lines = [
          for (final e in body.entries)
            if (e.key != 'titulo' &&
                e.key != 'pergunta' &&
                '${e.value ?? ''}'.trim().isNotEmpty)
              '${e.value}'.trim(),
        ];
        if (lines.isEmpty) return const [];
        return [
          _Box(
            key: const ValueKey('need-detail-debt'),
            children: [
              for (final l in lines)
                Text(
                  l,
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
        ];
      default:
        return const [];
    }
  }

  Widget _check(GateCheck c) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const NeedLabel('falhou', tone: NeedBadgeTone.critical),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          [
            c.command ?? c.label,
            if (c.output.trim().isNotEmpty) c.output.trim().split('\n').last,
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12),
        ),
      ),
    ],
  );

  static String? _note(NeedItem item) => switch (item.kind) {
    NeedKind.step =>
      'A escolha é feita no modal de decisão da ${item.specCode ?? item.ref}, '
          'o mesmo do Quadro.',
    NeedKind.duel => 'A escolha acontece no diálogo Comparar A/B do Quadro.',
    NeedKind.approval =>
      'As mesmas ações do cartão de aprovação (A aprova, R recusa). Adiar '
          'vai até 1 hora: o agente está parado.',
    NeedKind.question =>
      'Responda no próprio cartão, como na sessão. Adiar vai até 1 hora: o '
          'agente está parado.',
    NeedKind.bug =>
      'Dispensar só tira da caixa: o achado continua novo na aba Bugs.',
    NeedKind.debtSuggestion =>
      'Dispensar é recusar a sugestão em Débitos e decisões.',
    NeedKind.questions =>
      'As respostas vão para a spec, no painel de perguntas da Specs.',
    _ => null,
  };
}

/// The amber button with `Enter`.
class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.amber,
    borderRadius: BorderRadius.circular(6),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onAmber,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const StepKbd('Enter', onAmber: true),
          ],
        ),
      ),
    ),
  );
}

class _Box extends StatelessWidget {
  const _Box({
    super.key,
    this.title,
    required this.children,
    this.border = AppColors.border,
    this.background = AppColors.panelSolid,
  });

  final String? title;
  final List<Widget> children;
  final Color border;
  final Color background;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) ...[
          Text(
            title!.toUpperCase(),
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              letterSpacing: .7,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (final (i, c) in children.indexed) ...[
          if (i > 0) const SizedBox(height: 6),
          c,
        ],
      ],
    ),
  );
}
