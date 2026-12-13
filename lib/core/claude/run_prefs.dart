import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import 'claude_args.dart';

/// Kinds of `claude -p` run with their own default model and effort
/// (Configurações → Consumo).
enum RunKind {
  /// Sessions (Nova sessão, Executar com agente, Continuar como sessão).
  session('Sessões', 'Executam tarefas: editam, rodam comandos, abrem PR.'),

  /// Prompt conversations (Perguntar, Planejar, Editar, Refinar).
  conversation('Conversas do Prompt', 'Perguntas, planos e refinar specs.'),

  /// Read-only structured runs: Projeto, Gerar tarefas, Nova skill.
  planner('Planner', 'Planejamento do Projeto, Gerar tarefas e Nova skill.'),

  /// The approach critique of the decision gates (SPEC-115 R4).
  critique(
    'Crítica de abordagem',
    'Selos e análise das opções nos gates de decisão.',
  ),

  /// The bug finder of Projeto › Bugs (SPEC-117 R5, P8).
  bugFinder('Bug finder', 'Varredura de bugs em Projeto › Bugs.'),

  /// The conferente of the CHECKED actions (SPEC-126 R5).
  checker(
    'Conferente de comandos',
    'Lê as ações CHECKED antes de rodar (Permissões).',
  ),

  /// The judge of the comparison (SPEC-124 R13, D7).
  judge('Juiz da comparação', 'Parecer cego sobre os dois lados do Comparar.');

  const RunKind(this.label, this.hint);

  final String label;
  final String hint;
}

/// Effort value meaning "do not pass `--effort`" (CLI default).
const defaultEffort = 'default';

/// Choices of the effort selectors: [defaultEffort] + `--effort` levels.
const effortChoices = [defaultEffort, ...ClaudeOptions.effortLevels];

/// `low` → `low`; [defaultEffort] → `padrão do CLI`.
String effortLabel(String effort) =>
    effort == defaultEffort || effort.isEmpty ? 'padrão do CLI' : effort;

/// `--effort` value of [effort] (null = CLI default).
String? effortArg(String? effort) =>
    effort == null || effort.isEmpty || effort == defaultEffort ? null : effort;

/// Choices of the auto-compact selector (`--autocompact`; the CLI accepts
/// `auto` or 100k–1M).
const autocompactChoices = ['100k', '150k', '200k', '300k', '500k', 'auto'];

/// Consumption preferences, stored in `app_settings` (`claude.*` keys).
///
/// Defaults favour cost: Sonnet with medium effort for sessions and
/// conversations, the CLI's model (Opus) with medium effort for the planner,
/// and compaction at 200k tokens (with a 1M window the CLI would only compact
/// near the end, and every call re-reads the whole context).
@immutable
class RunPrefs {
  const RunPrefs(this._settings);

  final Map<String, String> _settings;

  static const defaultModels = {
    RunKind.session: 'sonnet',
    RunKind.conversation: 'sonnet',
    RunKind.planner: 'inherit',
    // SPEC-115 R4: Sonnet with low effort.
    RunKind.critique: 'sonnet',
    // SPEC-117 P8: finding bugs asks for the strongest model.
    RunKind.bugFinder: 'opus',
    // SPEC-126 R5, D1: Haiku with low effort, to keep each check cheap.
    RunKind.checker: 'haiku',
    // SPEC-124 D7: Sonnet with medium effort.
    RunKind.judge: 'sonnet',
  };
  static const defaultEfforts = {
    RunKind.session: 'medium',
    RunKind.conversation: 'medium',
    RunKind.planner: 'medium',
    RunKind.critique: 'low',
    RunKind.bugFinder: 'high',
    RunKind.checker: 'low',
    RunKind.judge: 'medium',
  };
  static const defaultAutocompact = '200k';

  /// Model alias (`inherit` = the CLI's default model).
  String model(RunKind k) =>
      _settings[AppSettingKeys.runModel(k.name)] ?? defaultModels[k]!;

  /// One of [effortChoices].
  String effort(RunKind k) =>
      _settings[AppSettingKeys.runEffort(k.name)] ?? defaultEfforts[k]!;

  /// A spec with at most this many steps runs in a single session (Quadro).
  int get singleSessionMaxSteps =>
      int.tryParse(_settings[AppSettingKeys.singleSessionSteps] ?? '') ??
      defaultSingleSessionSteps;
  static const defaultSingleSessionSteps = 3;

  /// After the gate, the next step goes to the same session while its
  /// context is below this many tokens (0 = off; SPEC-017 R4).
  int get continueContextTokens =>
      (int.tryParse(_settings[AppSettingKeys.continueContextTokens] ?? '') ??
          defaultContinueContextK) *
      1000;
  static const defaultContinueContextK = 60;

  /// One of [autocompactChoices].
  String get autocompact =>
      _settings[AppSettingKeys.autocompact] ?? defaultAutocompact;

  /// Codex threshold (SPEC-107 P1): its own preference, starting at the
  /// agent's default; changing it never touches Claude's, and vice versa.
  String get codexAutocompact =>
      _settings[AppSettingKeys.codexAutocompact] ?? defaultCodexAutocompact;
  static const defaultCodexAutocompact = 'auto';

  /// The threshold preference of [provider] (null = it has none).
  String? autocompactOf(String provider) => switch (provider) {
    'claude' => autocompact,
    'codex' => codexAutocompact,
    _ => null,
  };

  /// `app_settings` key of [provider]'s threshold.
  static String autocompactKey(String provider) => provider == 'codex'
      ? AppSettingKeys.codexAutocompact
      : AppSettingKeys.autocompact;

  /// Default of [provider]'s threshold.
  static String defaultAutocompactOf(String provider) =>
      provider == 'codex' ? defaultCodexAutocompact : defaultAutocompact;

  /// Minutes without activity before an idle session's process is closed
  /// (0 = never).
  int get idleMinutes {
    final v = int.tryParse(_settings[AppSettingKeys.idleMinutes] ?? '');
    return v == null || v < 0 ? defaultIdleMinutes : v;
  }

  static const defaultIdleMinutes = 15;

  /// Choices of the idle selector (minutes; 0 = never).
  static const idleChoices = [5, 15, 30, 60, 0];

  /// `--model` value for [k] (null = CLI default).
  String? modelArg(RunKind k) {
    final m = model(k);
    return m.isEmpty || m == 'inherit' ? null : m;
  }
}

final runPrefsProvider = Provider<RunPrefs>(
  (ref) => RunPrefs(ref.watch(appSettingsProvider)),
);
