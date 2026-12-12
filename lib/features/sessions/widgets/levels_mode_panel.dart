import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/settings_sections.dart';
import '../../../core/claude/claude_args.dart';
import '../../../core/permissions/action_classifier.dart';
import '../../../core/permissions/levels_mode.dart' show permissionHome;
import '../../../core/permissions/permission_rules_store.dart';
import '../../../core/providers/capabilities.dart';
import '../../../core/providers/permission_policy.dart';
import '../../../data/providers.dart';
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../project/project_config.dart';

/// `app_settings`: the invitation "Usar como padrão" was answered (or shown
/// once) and never comes back (SPEC-118 R6, D3).
const levelsInviteKey = 'permissions.levelsInvite';

/// `app_settings`: '1' = new sessions in a worktree start in "Por níveis"
/// (the person accepted the invitation, D3).
const levelsDefaultKey = 'permissions.levelsDefault';

/// The modes that run only in a worktree: YOLO and "Por níveis".
bool worktreeOnlyMode(ClaudePermissionMode m) =>
    m == ClaudePermissionMode.skipPermissions ||
    m == ClaudePermissionMode.levels;

/// "Por níveis" as the first mode of a new run in a worktree, when the
/// person made it the default (D3); else null.
ClaudePermissionMode? levelsDefaultMode(
  Map<String, String> settings, {
  required bool worktree,
}) => worktree && settings[levelsDefaultKey] == '1'
    ? ClaudePermissionMode.levels
    : null;

/// The remembered mode [saved] of a dialog (SPEC-118 E2E, D3): "Por
/// níveis" comes back only when the person made it the default ("Usar como
/// padrão"); otherwise null, and the dialog falls back to the mode it had
/// before "Por níveis" existed. Choosing it by hand stays possible.
ClaudePermissionMode? rememberedMode(
  ClaudePermissionMode? saved,
  Map<String, String> settings,
) => saved == ClaudePermissionMode.levels && settings[levelsDefaultKey] != '1'
    ? null
    : saved;

/// "1 regra no projeto · 1 ignorada" (SPEC-118 E2E): the applied rules of
/// the project's `config.yml` and, when any, the ignored ones.
String projectRulesSummary(int applied, int ignored) {
  final base = '$applied ${applied == 1 ? 'regra' : 'regras'} no projeto';
  if (ignored == 0) return base;
  return '$base · $ignored ${ignored == 1 ? 'ignorada' : 'ignoradas'}';
}

/// The label of "Por níveis" in a mode choice, with "Só Claude Code" (or
/// "Só Codex") where the provider has no levels (SPEC-094 R11, R9).
String levelsOptionLabel(ProviderCapabilities caps) {
  const base = '$levelsModeName · novo — $levelsModeHint';
  if (caps.supports(ProviderCapability.permissionLevels)) return base;
  final only = caps.providerId == 'codex' ? 'Só Claude Code' : 'Só Codex';
  return '$base · $only';
}

/// Under the mode choice when "Por níveis" is chosen (screen 5): the
/// profile and the project's rules, "Abrir Permissões" and, the first time,
/// the invitation "Usar como padrão".
class LevelsModePanel extends ConsumerStatefulWidget {
  const LevelsModePanel({
    super.key,
    required this.projectPath,
    this.onOpenPermissions,
  });

  /// The project whose `config.yml` rules are counted.
  final String projectPath;

  /// "Abrir Permissões"; null = goes to Configurações.
  final VoidCallback? onOpenPermissions;

  @override
  ConsumerState<LevelsModePanel> createState() => _LevelsModePanelState();
}

class _LevelsModePanelState extends ConsumerState<LevelsModePanel> {
  /// The invitation is shown in this panel until answered, even though it
  /// is already recorded as shown (it never comes back, D3).
  late bool _invite =
      ref.read(appSettingsProvider.notifier).get(levelsInviteKey) == null;

  @override
  void initState() {
    super.initState();
    if (_invite) {
      // Once: closing the dialog without answering counts as seen.
      Future.microtask(() {
        if (!mounted) return;
        ref.read(appSettingsProvider.notifier).set(levelsInviteKey, 'visto');
      });
    }
  }

  Future<void> _answer(bool useAsDefault) async {
    final settings = ref.read(appSettingsProvider.notifier);
    await settings.set(levelsInviteKey, useAsDefault ? 'padrao' : 'agora-nao');
    if (useAsDefault) await settings.set(levelsDefaultKey, '1');
    if (mounted) setState(() => _invite = false);
  }

  void _open() {
    if (widget.onOpenPermissions != null) return widget.onOpenPermissions!();
    final container = ProviderScope.containerOf(context, listen: false);
    Navigator.of(context).maybePop();
    container
        .read(selectedSettingsSectionProvider.notifier)
        .select(SettingsSection.permissions);
    container.read(navigationProvider.notifier).go(AppSection.settings);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(permissionSettingsProvider).value;
    final config = ProjectConfig.loadSync(widget.projectPath);
    // SPEC-118 E2E: the rules the app applies and the ignored ones apart
    // (a rule that would loosen a level does not count as applied).
    final statuses = ActionClassifier(
      PermissionContext(
        sessionDir: widget.projectPath,
        home: permissionHome(),
        config: config,
        settings: settings ?? const PermissionSettings(),
        appRules:
            ref.watch(appPermissionRulesProvider(widget.projectPath)).value ??
            const [],
      ),
    ).projectRuleStatuses();
    final ignored = statuses.where((s) => !s.applied).length;
    const small = TextStyle(fontSize: 11, color: AppColors.textSecondary);
    return Padding(
      key: const ValueKey('levels-mode-panel'),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(
                    style: small,
                    children: [
                      const TextSpan(text: 'Perfil '),
                      TextSpan(
                        text: (settings ?? const PermissionSettings()).title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.text,
                        ),
                      ),
                      TextSpan(
                        text:
                            ' · ${projectRulesSummary(statuses.length - ignored, ignored)}',
                      ),
                    ],
                  ),
                  key: const ValueKey('levels-mode-summary'),
                ),
              ),
              OutlinedButton(
                key: const ValueKey('levels-open-permissions'),
                onPressed: _open,
                child: const Text(
                  'Abrir Permissões',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          if (_invite)
            Padding(
              key: const ValueKey('levels-invite'),
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text.rich(
                      TextSpan(
                        style: TextStyle(fontSize: 12),
                        children: [
                          TextSpan(text: 'Usar '),
                          TextSpan(
                            text: levelsModeName,
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          TextSpan(
                            text:
                                ' como padrão nas sessões novas em worktree? '
                                'Dá para mudar em cada sessão.',
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const ValueKey('levels-invite-no'),
                    onPressed: () => _answer(false),
                    child: const Text(
                      'Agora não',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    key: const ValueKey('levels-invite-yes'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.teal,
                      side: const BorderSide(color: AppColors.teal),
                    ),
                    onPressed: () => _answer(true),
                    child: const Text(
                      'Usar como padrão',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
