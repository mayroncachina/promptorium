// SPEC-120 T5 · Bugs › Rodar sozinho (D7, D15): duas caixas, "Depois do
// merge" e "Toda semana", cada uma ligando a sua regra-modelo. Marcar cria
// ou liga a regra em Automações; desmarcar a desliga nesta máquina.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart' show SmallButton;
import '../automation_migration.dart';
import '../automation_switches.dart' show AutomationsFileWatch;
import '../automation_templates.dart';
import 'automation_dialogs.dart' show automationLegacyKey;
import '../automations_backend.dart';
import 'automation_style.dart';

/// Opens Projeto › Automações (the bell, Atividades, the Bugs tab).
void openAutomationsTab(
  WidgetRef ref, [
  AutomationsPage page = AutomationsPage.rules,
]) {
  ref.read(automationsRequestProvider.notifier).open(page);
  ref.read(navigationProvider.notifier).go(AppSection.project);
}

class BugRunAloneBox extends ConsumerStatefulWidget {
  const BugRunAloneBox({super.key, required this.workspace, this.now});

  final Workspace workspace;
  final DateTime? now;

  @override
  ConsumerState<BugRunAloneBox> createState() => _BugRunAloneBoxState();
}

class _BugRunAloneBoxState extends ConsumerState<BugRunAloneBox> {
  var _busy = false;

  /// M1: a rule written by hand shows up here too.
  late AutomationsFileWatch _watch;

  void _onFileChanged() {
    if (mounted) ref.invalidate(automationsViewProvider(widget.workspace));
  }

  @override
  void initState() {
    super.initState();
    _watch = AutomationsFileWatch(widget.workspace.path, _onFileChanged);
  }

  @override
  void didUpdateWidget(BugRunAloneBox old) {
    super.didUpdateWidget(old);
    if (old.workspace.path != widget.workspace.path) {
      _watch.dispose();
      _watch = AutomationsFileWatch(widget.workspace.path, _onFileChanged);
    }
  }

  @override
  void dispose() {
    _watch.dispose();
    super.dispose();
  }

  Future<void> _toggle(
    AutomationsView view,
    AutomationTemplate t,
    bool on,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    final backend = ref.read(automationsBackendProvider);
    final existing = automationTemplateRule(
      t,
      view.statuses,
      (s) => s.entry.rule,
    )?.entry.rule;
    try {
      if (existing != null) {
        await backend.setEnabled(widget.workspace, existing, on);
      } else if (on) {
        await backend.save(widget.workspace, t.rule, enabledHere: true);
      }
    } finally {
      ref.invalidate(automationsViewProvider(widget.workspace));
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);
    final view = ref.watch(automationsViewProvider(widget.workspace)).value;
    final now = widget.now ?? DateTime.now();
    final legacy = view?.legacy
        .where((i) => i.kind == LegacyAutomationKind.bugSchedule)
        .firstOrNull;
    Widget box(AutomationTemplate t, String label) {
      // By the content too (M2): a rule created from the template in "Nova
      // regra", or by hand, under another id, is this box's.
      final status = view == null
          ? null
          : automationTemplateRule(t, view.statuses, (s) => s.entry.rule);
      final rule = status?.entry.rule ?? t.rule;
      final on = status?.enabledHere ?? false;
      final last = view?.lastRuns[status?.entry.id ?? t.id];
      return Container(
        key: ValueKey('bug-run-alone-${t.id}'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: on ? const Color(0xFF201A10) : AppColors.background,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: on ? const Color(0xFF5C4520) : AppColors.border,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: Checkbox(
                key: ValueKey('bug-run-alone-check-${t.id}'),
                value: on,
                onChanged: view == null || _busy
                    ? null
                    : (v) => _toggle(view, t, v ?? false),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      AutomationModeTag(rule.mode),
                    ],
                  ),
                  const SizedBox(height: 6),
                  AutomationSentence(rule, showCap: false),
                  const SizedBox(height: 6),
                  Text(
                    [
                      'Regra ${rule.name}',
                      if (last != null)
                        'última ${automationWhen(last.startedAt, now)}'
                      else if (status == null)
                        'ainda não está no projeto',
                    ].join(' · '),
                    style: muted,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('bug-run-alone'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Expanded(
                child: Text(
                  'Rodar sozinho',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
              Flexible(
                child: Text(
                  'cada caixa liga a sua regra',
                  textAlign: TextAlign.right,
                  style: muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          box(
            automationTemplateById(AutomationTemplates.bugsAfterMergeId)!,
            'Depois do merge',
          ),
          const SizedBox(height: 8),
          box(
            automationTemplateById(AutomationTemplates.bugsWeeklyId)!,
            'Toda semana',
          ),
          const SizedBox(height: 10),
          if (legacy != null) ...[
            Text(
              'O agendamento antigo (${automationLegacyKey(legacy)}) segue valendo até você '
              'converter em regra.',
              key: const ValueKey('bug-run-alone-legacy'),
              style: const TextStyle(fontSize: 11.5, color: AppColors.amber),
            ),
            const SizedBox(height: 8),
          ],
          const Text(
            'Marcar cria ou liga a regra em Automações; desmarcar a desliga. '
            'Profundidade, focos e teto você ajusta lá.',
            style: muted,
          ),
          const SizedBox(height: 6),
          const Text(
            'As duas podem ficar marcadas; se uma varredura já estiver '
            'rodando, a outra não começa.',
            style: muted,
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: SmallButton(
              key: const ValueKey('bug-run-alone-open'),
              label: legacy != null
                  ? 'Converter em Automações'
                  : 'Abrir em Automações',
              onTap: () => openAutomationsTab(ref),
            ),
          ),
        ],
      ),
    );
  }
}
