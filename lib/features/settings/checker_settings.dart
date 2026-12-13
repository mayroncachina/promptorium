import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/run_prefs.dart';
import '../../core/codex/codex_probe.dart' show codexSandboxFixCommand;
import '../../core/permissions/command_checker_run.dart'
    show commandCheckerTimeout;
import '../../core/permissions/permission_log.dart' show formatCheckerTokens;
import '../../core/providers/provider_availability.dart';
import '../../core/providers/provider_preferences.dart';
import '../../core/providers/structured_run.dart';
import '../../data/providers.dart';
import '../../data/repos/permission_decisions_repo.dart';
import '../../ui/theme/tokens.dart';
import '../sessions/widgets/session_style.dart' show SmallButton;
import 'permissions_view.dart' show PermissionsPage, permissionsPageProvider;
import 'settings_sections.dart';

/// The row "Conferente de comandos" of Provedor por tipo (SPEC-126 R5,
/// canvas 3): model and effort beside the provider, the Codex sandbox
/// warning, and the panel with what the conferente receives and what it
/// did in the last 7 days.

/// Claude Code models offered in Configurações (aliases of the CLI).
const claudeModelChoices = [
  ('sonnet', 'Sonnet'),
  ('opus', 'Opus'),
  ('haiku', 'Haiku'),
  ('fable', 'Fable'),
  ('inherit', 'Padrão do CLI'),
];

/// The row of Provedor por tipo to bring into view (SPEC-126 E2E, B2):
/// "Trocar conferente" of Permissões opens Modelo e consumo on it.
class ProviderKindFocus extends Notifier<ProviderKind?> {
  @override
  ProviderKind? build() => null;

  void show(ProviderKind k) => state = k;

  void clear() => state = null;
}

final providerKindFocusProvider =
    NotifierProvider<ProviderKindFocus, ProviderKind?>(ProviderKindFocus.new);

/// Opens Configurações › Modelo e consumo on the row of the conferente.
void showCheckerRow(WidgetRef ref) {
  ref.read(providerKindFocusProvider.notifier).show(ProviderKind.checker);
  ref
      .read(selectedSettingsSectionProvider.notifier)
      .select(SettingsSection.consumption);
}

/// Brings [child] into view, marked for a moment, when
/// [providerKindFocusProvider] asks for [kind].
class ProviderKindFocusTarget extends ConsumerStatefulWidget {
  const ProviderKindFocusTarget({
    super.key,
    required this.kind,
    required this.child,
  });

  final ProviderKind kind;
  final Widget child;

  @override
  ConsumerState<ProviderKindFocusTarget> createState() =>
      _ProviderKindFocusTargetState();
}

class _ProviderKindFocusTargetState
    extends ConsumerState<ProviderKindFocusTarget> {
  Timer? _clear;
  bool _marked = false;

  @override
  void initState() {
    super.initState();
    if (ref.read(providerKindFocusProvider) == widget.kind) _bring();
  }

  void _bring() {
    _marked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 0.2,
        duration: const Duration(milliseconds: 250),
      );
    });
    _clear?.cancel();
    _clear = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() => _marked = false);
      ref.read(providerKindFocusProvider.notifier).clear();
    });
  }

  @override
  void dispose() {
    _clear?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(providerKindFocusProvider, (_, k) {
      if (k == widget.kind) setState(_bring);
    });
    return AnimatedContainer(
      key: ValueKey('kind-focus-${widget.kind.name}'),
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _marked ? AppColors.amber : Colors.transparent,
        ),
      ),
      child: widget.child,
    );
  }
}

/// Model and effort of the conferente for [provider] (canvas 3): the
/// Claude Code aliases or the Codex `model/list`, each provider with its
/// own keys (SPEC-100 R8).
class CheckerModelEffort extends ConsumerWidget {
  const CheckerModelEffort({super.key, required this.provider});

  final String provider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final prefs = RunPrefs(s);
    const k = RunKind.checker;
    final model = providerModelFrom(prefs, s, provider, k);
    final effort = providerEffortFrom(prefs, s, provider, k);
    final List<(String, String)> models;
    final List<(String, String)> efforts;
    final String modelKey, effortKey;
    if (provider == 'claude') {
      models = [
        for (final m in claudeModelChoices) m,
        if (!claudeModelChoices.any((m) => m.$1 == model)) (model, model),
      ];
      efforts = [
        for (final e in effortChoices)
          (e, e == defaultEffort ? 'padrão do CLI' : effortWord(e)),
      ];
      modelKey = AppSettingKeys.runModel(k.name);
      effortKey = AppSettingKeys.runEffort(k.name);
    } else {
      final cache = codexModelsCache(s);
      final known = cache?.byId(model)?.efforts ?? const <String>[];
      models = [
        ('inherit', 'padrão do Codex'),
        for (final m in cache?.models ?? const []) (m.id, m.id),
        if (model != 'inherit' && !(cache?.has(model) ?? false)) (model, model),
      ];
      efforts = [
        ('default', 'padrão do Codex'),
        for (final e in known) (e, effortWord(e)),
        if (effort != 'default' && !known.contains(effort))
          (effort, effortWord(effort)),
      ];
      modelKey = '$provider.model.${k.name}';
      effortKey = '$provider.effort.${k.name}';
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _MiniSelect(
          key: const ValueKey('kind-checker-model'),
          width: 150,
          value: model,
          items: models,
          onChanged: (v) => notifier.set(modelKey, v),
        ),
        const SizedBox(width: 8),
        _MiniSelect(
          key: const ValueKey('kind-checker-effort'),
          width: 120,
          value: effort,
          items: efforts,
          onChanged: (v) => notifier.set(effortKey, v),
        ),
      ],
    );
  }
}

/// `low` → `baixo` (the words of the canvas).
String effortWord(String e) => switch (e) {
  'low' => 'baixo',
  'medium' => 'médio',
  'high' => 'alto',
  'xhigh' => 'muito alto',
  'max' => 'máximo',
  'minimal' => 'mínimo',
  'none' => 'nenhum',
  _ => effortLabel(e),
};

class _MiniSelect extends StatelessWidget {
  const _MiniSelect({
    super.key,
    required this.width,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final double width;
  final String value;
  final List<(String, String)> items;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final id = key is ValueKey ? (key as ValueKey).value : '';
    return Container(
      width: width,
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: items.any((i) => i.$1 == value) ? value : items.first.$1,
          isDense: true,
          isExpanded: true,
          dropdownColor: AppColors.panelSolid,
          iconSize: 16,
          style: const TextStyle(fontSize: 12, color: AppColors.text),
          items: [
            for (final (v, l) in items)
              DropdownMenuItem(
                key: ValueKey('$id-$v'),
                value: v,
                child: Text(l, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

/// Why the Codex cannot be the conferente on this machine (SPEC-126 E2E,
/// M4): its sandbox does not run, so every check fails and becomes ASK.
/// The Codex's own message ends in a period ("…user namespaces."); it is
/// dropped so the sentence does not read "namespaces.):" (E2E, N2).
String codexCheckerSandboxText(String warning) {
  final why = warning.trim().replaceFirst(RegExp(r'[.;:\s]+$'), '');
  return 'O Codex está sem sandbox nesta máquina ($why): o conferente não '
      'roda e toda ação CHECKED vira ASK. Para liberar: '
      '$codexSandboxFixCommand';
}

/// The sandbox warning of the Codex already probed; null when it runs or
/// was not probed (opening Configurações never starts the probe).
String? codexSandboxWarning(WidgetRef ref) {
  final probe = providerAvailabilityProvider('codex');
  if (!ref.exists(probe)) return null;
  return ref.watch(probe).value?.sandboxWarning;
}

/// The conferente's checks in the last 7 days, read when the page opens.
final checkerWeekProvider = FutureProvider.autoDispose<CheckerWeek>((ref) {
  final since = DateTime.now().subtract(const Duration(days: 7));
  return ref.watch(permissionDecisionsRepoProvider).checksSince(since);
});

/// The panel under the row (canvas 3): what the conferente receives and
/// never receives, its limits, the last 7 days and the ways to Permissões.
class CheckerOverview extends ConsumerWidget {
  const CheckerOverview({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final week = ref.watch(checkerWeekProvider).value ?? const CheckerWeek();
    final secs = commandCheckerTimeout.inSeconds;
    final facts = [
      ('Recebe', 'ação, pasta, categoria, motivo, etapa'),
      ('Nunca recebe', 'mensagens da sessão, segredos'),
      ('Tempo limite', '$secs s'),
      ('Falhou ou demorou', 'vira ASK, com aviso no cartão'),
      ('Mesma ação na sessão', 'reaproveita o parecer'),
    ];
    const label = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);
    const value = TextStyle(fontSize: 11.5, color: AppColors.text);
    final box = BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.border),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        key: const ValueKey('kind-checker-overview'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: box,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, (k, v)) in facts.indexed) ...[
                    if (i > 0) const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(k, style: label),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            v,
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: value,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              key: const ValueKey('kind-checker-week'),
              padding: const EdgeInsets.all(12),
              decoration: box,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'ÚLTIMOS 7 DIAS',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        '${week.total}',
                        key: const ValueKey('kind-checker-week-total'),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        week.total == 1 ? 'conferência' : 'conferências',
                        style: label,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          week.tokens > 0
                              ? formatCheckerTokens(week.tokens)
                              : '0 tokens',
                          key: const ValueKey('kind-checker-week-tokens'),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontFamily: AppFonts.mono,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _Count('seguro', week.safe, AppColors.teal),
                      _Count('perigoso', week.dangerous, AppColors.red),
                      _Count(
                        'indisponível',
                        week.unavailable,
                        AppColors.textSecondary,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Cada sessão mostra as suas em Detalhes.',
                    style: label,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      SmallButton(
                        key: const ValueKey('kind-checker-log'),
                        label: 'Ver registro',
                        height: 26,
                        fontSize: 11.5,
                        onTap: () => _openPermissions(ref, PermissionsPage.log),
                      ),
                      SmallButton(
                        key: const ValueKey('kind-checker-permissions'),
                        label: 'Abrir Permissões',
                        height: 26,
                        fontSize: 11.5,
                        onTap: () =>
                            _openPermissions(ref, PermissionsPage.levels),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static void _openPermissions(WidgetRef ref, PermissionsPage page) {
    ref.read(permissionsPageProvider.notifier).go(page);
    ref
        .read(selectedSettingsSectionProvider.notifier)
        .select(SettingsSection.permissions);
  }
}

class _Count extends StatelessWidget {
  const _Count(this.label, this.n, this.color);

  final String label;
  final int n;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('kind-checker-week-$label'),
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: color.withValues(alpha: 0.6)),
    ),
    child: Text('$label · $n', style: TextStyle(fontSize: 11, color: color)),
  );
}
