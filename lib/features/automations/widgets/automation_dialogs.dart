// SPEC-120 T5 · Os diálogos da aba: "Nova regra" com os modelos prontos
// (R13) e "Converter em regras" para os automáticos antigos (D7, D10, D14).
import 'package:flutter/material.dart';

import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../bugs/widgets/bug_style.dart' show BugSegmented;
import '../../sessions/widgets/session_style.dart'
    show AmberButton, SmallButton;
import '../automation_rule.dart';
import '../automation_migration.dart';
import '../automation_templates.dart';
import 'automation_style.dart';

/// What "Nova regra" chose: a template, or the blank rule.
class AutomationTemplateChoice {
  const AutomationTemplateChoice(this.template);

  /// Null = "Começar em branco".
  final AutomationTemplate? template;
}

Future<AutomationTemplateChoice?> showAutomationTemplatesDialog(
  BuildContext context, {
  String? selected,
}) => showAppDialog<AutomationTemplateChoice>(
  context: context,
  barrierColor: AppColors.scrim,
  builder: (_) => AutomationTemplatesDialog(selected: selected),
);

class AutomationTemplatesDialog extends StatefulWidget {
  const AutomationTemplatesDialog({super.key, this.selected});

  final String? selected;

  @override
  State<AutomationTemplatesDialog> createState() =>
      _AutomationTemplatesDialogState();
}

class _AutomationTemplatesDialogState extends State<AutomationTemplatesDialog> {
  late String _selected = widget.selected ?? automationTemplates.first.id;

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    return Dialog(
      key: const ValueKey('automation-templates'),
      backgroundColor: AppColors.panelSolid,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 940),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Text(
                    'Nova regra',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'comece de um modelo e ajuste no editor',
                      style: muted,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Fechar',
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final cols = box.maxWidth < 700 ? 2 : 3;
                      final w = (box.maxWidth - 12 * (cols - 1)) / cols;
                      return Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          for (final t in automationTemplates)
                            SizedBox(
                              width: w,
                              child: _TemplateCard(
                                template: t,
                                selected: t.id == _selected,
                                onTap: () => setState(() => _selected = t.id),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Divider(height: 1, color: AppColors.border),
              const SizedBox(height: 14),
              Row(
                children: [
                  SmallButton(
                    key: const ValueKey('automation-templates-blank'),
                    label: 'Começar em branco',
                    onTap: () =>
                        Navigator.of(context)
                            .pop(const AutomationTemplateChoice(null)),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Ações que mexem no PR começam em Perguntar. Nenhuma '
                      'regra faz merge, fecha issue ou apaga branch.',
                      style: muted,
                    ),
                  ),
                  SmallButton(
                    label: 'Cancelar',
                    height: 34,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  AmberButton(
                    key: const ValueKey('automation-templates-use'),
                    label: 'Usar modelo',
                    height: 34,
                    onTap: () => Navigator.of(context).pop(
                      AutomationTemplateChoice(
                        automationTemplateById(_selected),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({
    required this.template,
    required this.selected,
    required this.onTap,
  });

  final AutomationTemplate template;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final r = template.rule;
    return InkWell(
      key: ValueKey('automation-template-${template.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(minHeight: 128),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF201A10) : AppColors.panel,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? AppColors.amber : AppColors.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    r.name,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (r.action.usesTokens)
                  AutomationModeTag(r.mode)
                else
                  const AutomationTag(
                    'sem tokens',
                    color: AppColors.textSecondary,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            AutomationSentence(r, showCap: r.action.usesTokens),
            const SizedBox(height: 8),
            Text(
              template.note,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --- converter -------------------------------------------------------------------------

/// As written in config.yml: `bugs.agendar: apos-merge`.
String automationLegacyKey(LegacyAutomation l) => switch (l.kind) {
  LegacyAutomationKind.bugSchedule =>
    '${l.kind.key}: ${l.rule.event == AutomationEvent.merge ? 'apos-merge' : 'semanal'}',
  LegacyAutomationKind.ciFix => '${l.kind.key}: automatico',
};

/// The line under a converted rule.
String automationLegacyNote(LegacyAutomation l) => switch (l.kind) {
  LegacyAutomationKind.bugSchedule =>
    'A caixa “${l.rule.event == AutomationEvent.merge ? 'Depois do merge' : 'Toda semana'}” '
        'do Rodar sozinho, na aba Bugs, liga esta regra.'
        '${l.existing ? ' A regra já existe: só a chave antiga sai.' : ''}',
  LegacyAutomationKind.ciFix =>
    'Continua com o limite da SPEC-073: uma correção por commit vermelho, e '
        'para se a correção também ficar vermelha.',
};

/// "Converter em regras": the mode of the CI rule, or null ("Agora não").
Future<AutomationMode?> showAutomationConvertDialog(
  BuildContext context,
  List<LegacyAutomation> items,
) => showAppDialog<AutomationMode>(
  context: context,
  barrierColor: AppColors.scrim,
  builder: (_) => AutomationConvertDialog(items: items),
);

class AutomationConvertDialog extends StatefulWidget {
  const AutomationConvertDialog({super.key, required this.items});

  final List<LegacyAutomation> items;

  @override
  State<AutomationConvertDialog> createState() =>
      _AutomationConvertDialogState();
}

class _AutomationConvertDialogState extends State<AutomationConvertDialog> {
  // D14: the converted CI rule keeps what the person had.
  var _ciMode = AutomationMode.automatic;

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final n = widget.items.length;
    final hasCi = widget.items.any((i) => i.kind == LegacyAutomationKind.ciFix);
    return Dialog(
      key: const ValueKey('automation-convert'),
      backgroundColor: AppColors.panelSolid,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  const Text(
                    'Converter em regras',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '.promptorium/config.yml tem '
                      '${n == 1 ? '1 automático' : '$n automáticos'} no '
                      'formato antigo',
                      style: muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final i in widget.items) ...[
                            _LegacyCard(
                              item: i,
                              ciMode: _ciMode,
                              onCiMode: (m) => setState(() => _ciMode = m),
                            ),
                            const SizedBox(height: 10),
                          ],
                          AutomationBanner(
                            color: AppColors.teal,
                            child: Text(
                              'Até você converter, '
                              '${n == 1 ? 'ele segue' : 'os dois seguem'} '
                              'funcionando como hoje. Depois, “Pausar '
                              'automáticos” segura '
                              '${n == 1 ? 'a regra' : 'as duas'}, inclusive o '
                              'bug finder agendado.',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 2,
                      child: _Diff(items: widget.items, ciMode: _ciMode),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Divider(height: 1, color: AppColors.border),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'As chaves antigas saem do arquivo e as regras entram '
                      'em automacoes:, ligadas nesta máquina.',
                      style: muted,
                    ),
                  ),
                  SmallButton(
                    key: const ValueKey('automation-convert-later'),
                    label: 'Agora não',
                    height: 34,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  AmberButton(
                    key: const ValueKey('automation-convert-go'),
                    label: n == 1 ? 'Converter' : 'Converter as $n',
                    height: 34,
                    onTap: () =>
                        Navigator.of(context)
                            .pop(hasCi ? _ciMode : AutomationMode.automatic),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LegacyCard extends StatelessWidget {
  const _LegacyCard({
    required this.item,
    required this.ciMode,
    required this.onCiMode,
  });

  final LegacyAutomation item;
  final AutomationMode ciMode;
  final ValueChanged<AutomationMode> onCiMode;

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);
    final ci = item.kind == LegacyAutomationKind.ciFix;
    final rule = ci ? item.rule.copyWith(mode: ciMode) : item.rule;
    return AutomationBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AutomationBlock(
                automationLegacyKey(item),
                kind: AutomationBlockKind.condition,
              ),
              const SizedBox(width: 8),
              const Text('→', style: muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  rule.name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!ci) AutomationModeTag(rule.mode),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              AutomationSentence(rule, showCap: false),
              Text(
                'até ${automationTokens(rule.tokenCap)} · '
                '${automationTokens(rule.dailyCap)} por dia',
                style: muted,
              ),
            ],
          ),
          if (ci) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Modo', style: muted),
                BugSegmented<AutomationMode>(
                  keyPrefix: 'automation-convert-mode',
                  keyOf: (m) => m.key,
                  values: AutomationMode.values,
                  selected: ciMode,
                  label: (m) => m.label,
                  onChanged: onCiMode,
                ),
                const SizedBox(width: 10),
                const Text('mantém o que você tinha', style: muted),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Regras novas que mexem no PR começam em Perguntar; só a '
              'convertida continua automática.',
              style: muted,
            ),
          ],
          const SizedBox(height: 6),
          Text(automationLegacyNote(item), style: muted),
        ],
      ),
    );
  }
}

class _Diff extends StatelessWidget {
  const _Diff({required this.items, required this.ciMode});

  final List<LegacyAutomation> items;
  final AutomationMode ciMode;

  @override
  Widget build(BuildContext context) {
    final lines = <(String, int)>[];
    for (final i in items) {
      final (section, key) = switch (i.kind) {
        LegacyAutomationKind.bugSchedule => (
          'bugs:',
          automationLegacyKey(i).split('.').last,
        ),
        LegacyAutomationKind.ciFix => (
          'review:',
          automationLegacyKey(i).split('.').last,
        ),
      };
      lines
        ..add((section, 0))
        ..add(('-  $key', -1));
    }
    lines.add(('+automacoes:', 1));
    for (final i in items) {
      final rule = i.kind == LegacyAutomationKind.ciFix
          ? i.rule.copyWith(mode: ciMode)
          : i.rule;
      for (final l in rule.toYamlLines()) {
        lines.add(('+$l', 1));
      }
    }
    return Container(
      key: const ValueKey('automation-convert-diff'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (text, kind) in lines)
              Container(
                color: switch (kind) {
                  -1 => const Color(0xFF2A1715),
                  1 => const Color(0xFF12241F),
                  _ => null,
                },
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 1.5,
                ),
                child: Text(
                  text,
                  style: TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 12,
                    color: switch (kind) {
                      -1 => const Color(0xFFFFB4AB),
                      1 => const Color(0xFFA6E9D8),
                      _ => AppColors.text,
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
