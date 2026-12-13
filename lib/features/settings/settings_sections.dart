import '../../core/secrets/secret_guard.dart' show SecretSettingKeys;
import '../../core/secrets/secret_rules.dart' show SecretRuleGroup;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/managed_hooks.dart';
import '../../core/permissions/permission_rules_store.dart'
    show PermissionSettings;
import '../../core/claude/run_prefs.dart';
import '../../core/update/update_check.dart';
import '../../data/providers.dart';
import '../../data/repos/permission_rules_repo.dart';
import '../board/orchestrator/orchestrator_rules.dart';
import '../judge/judge_material.dart'
    show judgeCeilingKey, judgeDefaultCeilingTokens;
import '../judge/judge_service.dart'
    show JudgeAuto, judgeAutoKey, judgeDoubleReadKey;
import '../notifications/agent_alerts.dart' show AlertSettingKeys;
import '../project/project_config.dart';
import '../sessions/restore/restore_service.dart' show RestoreSettingKeys;

/// Sections of Configurações (UX v2, U9; docs/mockups/v2/Configuracoes.dc.html):
/// the App group and the Workspace group, each entry with the words that
/// find it in the search box and whether it differs from the defaults.

enum SettingsGroup { app, workspace }

enum SettingsSection {
  consumption('Modelo e consumo', SettingsGroup.app, [
    'modelo',
    'esforço',
    'effort',
    'compactação',
    'autocompact',
    'opus',
    'sonnet',
    'haiku',
    'custo',
    'provedor',
    'codex',
    'planner',
    'tipo de execução',
  ]),
  orchestrator('Orquestrador', SettingsGroup.app, [
    'orquestrador',
    'automático',
    'regras',
    'tipo',
    'escalada',
    'escalar',
    'classificar',
    'opus',
    'sonnet',
    'haiku',
  ]),
  specRuns('Execução de specs', SettingsGroup.app, [
    'etapas',
    'sessão',
    'contexto',
    'tokens',
    'plugins',
    'mcp',
    'claude-mem',
    'consumo',
    'servidor',
    'promptorium',
    'limite',
  ]),
  sessions('Sessões', SettingsGroup.app, [
    'suspender',
    'inatividade',
    'idle',
    'memória',
    'retomar',
    'ponto',
    'pontos',
    'restauração',
    'desfazer',
    'turno',
  ]),
  resume('Retomar de onde parei', SettingsGroup.app, [
    'retomar',
    'fora',
    'visto',
    'diário',
    'voltar',
    'cartão',
  ]),

  /// SPEC-118 R10: the permission levels.
  permissions('Permissões', SettingsGroup.app, [
    'permissão',
    'permissões',
    'níveis',
    'auto',
    'ask',
    'human only',
    'aprovar',
    'aprovação',
    'sempre permitir',
    'perfil',
    'equilibrado',
    'livre',
    'provar',
    'regras',
    'bloquear',
  ]),
  notifications('Notificações', SettingsGroup.app, [
    'notificação',
    'notificações',
    'avisar',
    'aviso',
    'robô',
    'lembrete',
    'clique',
    'dbus',
  ]),
  secrets('Vigia de segredos', SettingsGroup.app, [
    'segredo',
    'segredos',
    'vigia',
    'chave',
    'token',
    '.env',
    'gitleaks',
    'commit',
    'ignorados',
  ]),
  appearance('Aparência', SettingsGroup.app, [
    'aparência',
    'vidro',
    'tema',
    'efeitos',
    'transparência',
    'desfoque',
    'desempenho',
    'tremor',
    'tremer',
    'movimento',
  ]),
  automations('Automações (hooks)', SettingsGroup.app, [
    'hook',
    'formatar',
    'bloquear',
    'comandos',
    'sessionend',
  ]),
  providers('Provedores', SettingsGroup.app, [
    'acp',
    'gemini',
    'codex',
    'agente',
    'prompt',
  ]),
  aiMemory('Memória (ai-memory)', SettingsGroup.app, [
    'ai-memory',
    'memória',
    'passagem',
    'handoff',
    'wiki',
    'hooks',
    'mcp',
    'codex',
  ]),
  backups('Banco e backups', SettingsGroup.app, [
    'banco',
    'backup',
    'restaurar',
    'sqlite',
  ]),
  updates('Atualizações', SettingsGroup.app, [
    'versão',
    'atualização',
    'release',
    'github',
  ]),
  project('Configuração do projeto', SettingsGroup.workspace, [
    'specs',
    'testes',
    'gate',
    'verificação',
    'lint',
    'build',
    'formatar',
    'executar',
    'editor',
    'worktree',
    'porta',
    'revisor',
    'branch',
    'agente',
    'subagentes',
    'bloquear',
    'config.yml',
  ]);

  const SettingsSection(this.label, this.group, this.keywords);

  final String label;
  final SettingsGroup group;
  final List<String> keywords;

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return label.toLowerCase().contains(q) ||
        keywords.any((k) => k.contains(q));
  }
}

/// Sections whose label or keywords contain [query] (all when empty).
List<SettingsSection> filterSections(String query) => [
  for (final s in SettingsSection.values)
    if (s.matches(query)) s,
];

/// Whether [section] holds any value different from the defaults
/// ("alterado" dot). [settings] = `app_settings`; [config] = the
/// workspace's config (null = no workspace).
bool sectionChanged(
  SettingsSection section,
  Map<String, String> settings,
  ProjectConfig? config,
) {
  // By value: picking the default chip stores the default (not a removal).
  final now = RunPrefs(settings);
  const defaults = RunPrefs({});
  return switch (section) {
    SettingsSection.consumption =>
      RunKind.values.any(
            (k) =>
                now.model(k) != defaults.model(k) ||
                now.effort(k) != defaults.effort(k),
          ) ||
          now.autocompact != defaults.autocompact,
    SettingsSection.orchestrator => !OrchestratorPrefs(settings).isDefault,
    SettingsSection.specRuns =>
      now.singleSessionMaxSteps != defaults.singleSessionMaxSteps ||
          now.continueContextTokens != defaults.continueContextTokens ||
          (settings[AppSettingKeys.disabledPlugins] ?? '[]') != '[]' ||
          (settings[AppSettingKeys.disabledMcpServers] ?? '[]') != '[]' ||
          settings[AppSettingKeys.mcpServer] == '0' ||
          settings.containsKey(AppSettingKeys.mcpCreationLimit),
    SettingsSection.sessions =>
      now.idleMinutes != defaults.idleMinutes ||
          [
            RestoreSettingKeys.enabled,
            RestoreSettingKeys.keepTurns,
            RestoreSettingKeys.maxDays,
            RestoreSettingKeys.maxFileMb,
          ].any(settings.containsKey),
    SettingsSection.permissions =>
      parsePermissionSettings(settings[PermissionSettingKeys.settings]) !=
          const PermissionSettings(),
    SettingsSection.resume => [
      AppSettingKeys.resumeOnOpen,
      AppSettingKeys.resumeAwayMinutes,
      AppSettingKeys.resumeHiddenKinds,
    ].any(settings.containsKey),
    SettingsSection.notifications => [
      AlertSettingKeys.agents,
      AlertSettingKeys.robot,
      AlertSettingKeys.reminder,
      AlertSettingKeys.sessions,
    ].any((k) => settings[k] == 'false'),
    SettingsSection.appearance =>
      settings[AppSettingKeys.glassEffects] == 'false' ||
          settings[AppSettingKeys.attentionShake] == 'false',
    SettingsSection.secrets =>
      [
            SecretSettingKeys.enabled,
            SecretSettingKeys.app,
            SecretSettingKeys.manual,
            for (final g in SecretRuleGroup.values) g.settingKey,
          ].any((k) => settings[k] == '0') ||
          settings[SecretSettingKeys.gitleaks] == '1',
    SettingsSection.automations => ManagedHook.values.any(
      (h) => h != ManagedHook.secrets && settings[h.settingKey] == '0',
    ),
    SettingsSection.providers =>
      (settings[AppSettingKeys.acpAgents] ?? '').trim().isNotEmpty ||
          judgeOptionsChanged(settings),
    SettingsSection.aiMemory => false,
    SettingsSection.backups => false,
    SettingsSection.updates => settings[UpdateChecker.enabledKey] == '0',
    SettingsSection.project => config != null && !config.isDefault,
  };
}

/// Whether an option of the judge (SPEC-124 R3, R12, D5), global or of a
/// workspace, is off its default. By value, like the other sections.
bool judgeOptionsChanged(Map<String, String> settings) {
  for (final MapEntry(:key, :value) in settings.entries) {
    if (key.startsWith(judgeAutoKey) &&
        JudgeAuto.fromKey(value) != JudgeAuto.off) {
      return true;
    }
    if (key.startsWith(judgeDoubleReadKey) && value == '1') return true;
    if (key.startsWith(judgeCeilingKey) &&
        int.tryParse(value) != judgeDefaultCeilingTokens) {
      return true;
    }
  }
  return false;
}

/// "A etapa só passa se: ✓ testes · ✓ lint · ✓ commit" from the saved
/// config (null = no gate: the marker alone finishes a step).
List<String>? gateEffect(ProjectConfig c) {
  if (!c.gateEnabled) return null;
  return [
    if (c.testCommand != null) 'testes (${c.testCommand})',
    if (c.lintCommand != null) 'lint (${c.lintCommand})',
    if (c.buildCommand != null) 'build (${c.buildCommand})',
    if (c.gate.requireCommit) 'commit da etapa',
    if (c.gate.requireCleanTree) 'árvore limpa',
  ];
}

/// Section shown; the Projeto screen can open the project one directly.
class SelectedSettingsSection extends Notifier<SettingsSection> {
  @override
  SettingsSection build() => SettingsSection.consumption;

  void select(SettingsSection s) => state = s;
}

final selectedSettingsSectionProvider =
    NotifierProvider<SelectedSettingsSection, SettingsSection>(
      SelectedSettingsSection.new,
    );

@immutable
class SettingsSearch {
  const SettingsSearch(this.query);

  final String query;
}
