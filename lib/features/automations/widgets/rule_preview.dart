// SPEC-120 T5 · A prévia dos últimos 7 dias (R14) e o trecho do config.yml.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../automation_preview.dart';
import '../automation_rule.dart';
import '../automations_backend.dart';
import 'automation_style.dart';

final automationPreviewProvider = FutureProvider.autoDispose
    .family<AutomationPreview, (Workspace, AutomationRule)>(
      (ref, key) =>
          ref.watch(automationsBackendProvider).preview(key.$1, key.$2),
    );

/// "Teria rodado 3 vezes" (R14).
String automationPreviewHeadline(AutomationPreview p) => switch (p.runs) {
  0 => 'Não teria rodado',
  1 => 'Teria rodado 1 vez',
  final n => 'Teria rodado $n vezes',
};

String _two(int n) => n.toString().padLeft(2, '0');

class RulePreviewPanel extends ConsumerWidget {
  const RulePreviewPanel({
    super.key,
    required this.workspace,
    required this.rule,
    this.showYaml = true,
  });

  final Workspace workspace;
  final AutomationRule rule;
  final bool showYaml;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The name and the id do not change what the rule would have done.
    final preview = ref.watch(
      automationPreviewProvider((
        workspace,
        rule.copyWith(id: 'previa', name: ''),
      )),
    );
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final git =
        rule.event == AutomationEvent.merge ||
        rule.event == AutomationEvent.newTag;
    return Column(
      key: const ValueKey('automation-preview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AutomationLabel('Prévia · últimos 7 dias'),
        const SizedBox(height: 10),
        switch (preview) {
          AsyncData(:final value) => _body(value, git, muted),
          AsyncError(:final error) => Text(
            'Sem prévia agora: $error',
            style: muted,
          ),
          _ => const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        },
        if (showYaml) ...[
          const SizedBox(height: 18),
          const AutomationLabel('No config.yml'),
          const SizedBox(height: 8),
          AutomationYamlBlock(['automacoes:', ...rule.toYamlLines()]),
        ],
      ],
    );
  }

  Widget _body(AutomationPreview p, bool git, TextStyle muted) {
    if (p.unavailable case final why?) {
      return Text(
        why,
        key: const ValueKey('automation-preview-none'),
        style: muted,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          automationPreviewHeadline(p),
          key: const ValueKey('automation-preview-headline'),
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          git
              ? 'Só olha o histórico do git. Nada roda na prévia.'
              : 'Nada roda na prévia.',
          style: muted,
        ),
        if (p.items.isNotEmpty) ...[
          const SizedBox(height: 12),
          AutomationBox(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final (i, item) in p.items.take(12).indexed)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      border: i == 0
                          ? null
                          : const Border(
                              top: BorderSide(color: AppColors.border),
                            ),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 52,
                          child: Text(
                            '${_two(item.at.toLocal().day)}/'
                            '${_two(item.at.toLocal().month)}',
                            style: const TextStyle(
                              fontFamily: AppFonts.mono,
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            item.summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: item.wouldRun
                                  ? AppColors.text
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Tooltip(
                          message: item.mismatch ?? '',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.circle,
                                size: 7,
                                color: item.wouldRun
                                    ? AppColors.teal
                                    : AppColors.textMuted,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                item.wouldRun ? 'rodaria' : 'fora do se',
                                style: const TextStyle(fontSize: 11.5),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
