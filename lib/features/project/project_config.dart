import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yaml/yaml.dart';

import '../../core/permissions/permission_level.dart';
import '../automations/automation_rule.dart';
import '../board/gate_policy.dart';
import '../bugs/bug_contract.dart'
    show BugFocus, BugSchedule, defaultBugTokenCap;
import '../specs/spec_file.dart';
import '../../core/fs/user_home.dart';

/// Configuration of a project, kept in the repository
/// (`.promptorium/config.yml`) so the whole team shares it:
///
/// ```yaml
/// specs: docs/specs          # where the spec files live (default: specs)
/// testes: pytest -q          # command the step sessions run
/// lint: ruff check           # extra check of the step gate
/// build: make build          # extra check of the step gate
/// formatar: ruff format {arquivo}  # after each edit (managed hook)
/// branch-base: main          # branch of the worktrees / merge target
/// agente: implementer        # default agent of the step sessions
/// subagentes:                # called on every spec (besides its own)
///   - agente: spec-reviewer
///     quando: fim-da-spec
/// verificacao:               # step gate (see `StepGate`)
///   tentativas: 1
///   timeout: 600
///   exigir-commit: true
///   exigir-arvore-limpa: true
///   contar-testes: sim       # fewer / more skipped tests fail the gate
///   quando-falhar:           # reaction ladder per check (SPEC-119)
///     testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]
///     lint: [corrigir 1, seguir]
///   teto-tokens-etapa: 400000  # automatic attempts of one step
///   cota-maxima: 90          # % of the 5 h window; 0 = ignore
/// bloquear-comandos:         # Bash commands refused by the managed hook
///   - "git push --force*"
/// permissoes:                # SPEC-118 R5: padrão → nível (só endurece)
///   "supabase db push*": HUMAN ONLY
///   "terraform apply*": HUMAN ONLY
/// worktree:
///   copiar: [.env]           # copied from the root into new worktrees
///   preparar: npm ci         # run once in a new worktree
///   porta-base: 4000         # PROMPTORIUM_PORT = porta-base + index
/// dev: npm run dev -- --port $PROMPTORIUM_PORT   # servidor (SPEC-051)
/// # ou a forma longa:
/// # dev:
/// #   comando: npm run dev -- --port $PROMPTORIUM_PORT
/// #   pronto: porta          # ou um texto do log ("ready in")
/// #   caminho: /login        # página aberta no preview
/// revisor:                   # automatic reviewer of a finished spec
///   ligado: true
///   modelo: haiku
///   orcamento: 0.30
///   rodadas: 2
///   provedor: execucao       # outro | claude | codex (SPEC-102 R1)
///   modelo-codex: gpt-6.1-terra  # optional (SPEC-102 R4)
/// autopilot:
///   paralelo: 3
///   orcamento-dia: 10
/// releases:                  # "Criar release" (SPEC-044 R6)
///   workflow: create-release.yml  # in .github/workflows/
///   input: version           # field of the version (default version)
/// git:
///   marcar-commits-de-agente: true  # trailer nos commits das sessões
/// debitos:                  # SPEC-112
///   arquivo: DEBITO_TECNICO.md
///   decisoes: DECISOES_PENDENTES.md
///   lembrar_na_execucao: true
/// review:
///   resolver-conflitos: automatico  # SPEC-043 R6 (padrão: manual)
///   corrigir-ci: automatico         # SPEC-073 R11 (padrão: manual)
/// automacoes:                # SPEC-120: "quando X, faça Y"
///   - id: bugs-apos-merge
///     nome: Bugs depois do merge
///     quando: merge-na-main
///     se: { caminhos: ["lib/**"] }
///     faca: bug-finder
///     com: { profundidade: rapida }
///     modo: automatico
///     teto-tokens: 60000
///     teto-dia: 200000
/// ```
///
/// Every key is optional; absent = the behaviour from before the key existed.
/// `verificacao:` of the config: how the step gate behaves.
@immutable
class VerificationConfig {
  const VerificationConfig({
    this.attempts = 1,
    this.timeoutSeconds = 600,
    this.requireCommit = true,
    this.requireCleanTree = true,
    this.countTests = true,
    this.onFailure = const GatePolicy(),
    this.stepTokenCap = defaultStepTokenCap,
    this.quotaMax = defaultQuotaMax,
  });

  static const defaultStepTokenCap = 400000;
  static const defaultQuotaMax = 90;

  /// Automatic resends to the agent before asking the user.
  final int attempts;

  /// Per command.
  final int timeoutSeconds;
  final bool requireCommit;
  final bool requireCleanTree;

  /// `contar-testes`: the gate compares the count of `testes:` with the
  /// spec's last approved gate (SPEC-023 R2, R5).
  final bool countTests;

  /// `quando-falhar:`: the reaction ladders (SPEC-119). Empty = today's
  /// `[corrigir <tentativas>, escalar, parar]` for every check (R4).
  final GatePolicy onFailure;

  /// `teto-tokens-etapa`: tokens the automatic attempts of one step may
  /// spend before it stops (R7). 0 = no cap.
  final int stepTokenCap;

  /// `cota-maxima`: % of the 5 h window above which no attempt calls the
  /// agent (R8). 0 = do not look.
  final int quotaMax;

  /// The ladder in force for a check key (see [GateKeys]).
  List<GateRung> ladderFor(String key) =>
      onFailure.ladderFor(key, attempts: attempts);

  GatePreset get preset => onFailure.presetOf(attempts: attempts);

  VerificationConfig copyWith({
    int? attempts,
    GatePolicy? onFailure,
    int? stepTokenCap,
    int? quotaMax,
  }) => VerificationConfig(
    attempts: attempts ?? this.attempts,
    timeoutSeconds: timeoutSeconds,
    requireCommit: requireCommit,
    requireCleanTree: requireCleanTree,
    countTests: countTests,
    onFailure: onFailure ?? this.onFailure,
    stepTokenCap: stepTokenCap ?? this.stepTokenCap,
    quotaMax: quotaMax ?? this.quotaMax,
  );

  bool get isDefault => this == const VerificationConfig();

  Duration get timeout => Duration(seconds: timeoutSeconds);

  @override
  bool operator ==(Object other) =>
      other is VerificationConfig &&
      other.attempts == attempts &&
      other.timeoutSeconds == timeoutSeconds &&
      other.requireCommit == requireCommit &&
      other.requireCleanTree == requireCleanTree &&
      other.countTests == countTests &&
      other.onFailure == onFailure &&
      other.stepTokenCap == stepTokenCap &&
      other.quotaMax == quotaMax;

  @override
  int get hashCode => Object.hash(
    attempts,
    timeoutSeconds,
    requireCommit,
    requireCleanTree,
    countTests,
    onFailure,
    stepTokenCap,
    quotaMax,
  );
}

/// `worktree:` of the config: what a new worktree needs to run.
@immutable
class WorktreeConfig {
  const WorktreeConfig({this.copy = const [], this.prepare, this.basePort});

  /// Files of the root copied into new worktrees (ignored ones only).
  final List<String> copy;

  /// Command run once in a new worktree (`npm ci`).
  final String? prepare;

  /// `PROMPTORIUM_PORT` = [basePort] + the worktree index.
  final int? basePort;

  bool get isDefault => copy.isEmpty && prepare == null && basePort == null;

  @override
  bool operator ==(Object other) =>
      other is WorktreeConfig &&
      listEquals(other.copy, copy) &&
      other.prepare == prepare &&
      other.basePort == basePort;

  @override
  int get hashCode => Object.hash(Object.hashAll(copy), prepare, basePort);
}

/// `dev:` of the config: the development server of a worktree (SPEC-051 R1).
@immutable
class DevServerConfig {
  const DevServerConfig({
    required this.command,
    this.readyText,
    this.path = '/',
  });

  /// Shell command run in the worktree (`npm run dev -- --port …`).
  final String command;

  /// `pronto:` — null = `porta` (the port answers HTTP); else a text that
  /// shows up in the log when the server is up.
  final String? readyText;

  /// `caminho:` — page opened by the preview (always starts with `/`).
  final String path;

  /// Short form (`dev: <comando>`) is enough.
  bool get isShort => readyText == null && path == '/';

  /// Reads both forms of R1; null when there is no command.
  static DevServerConfig? fromYaml(Object? v) {
    String? str(Object? x) {
      final s = x == null || x is Map || x is List ? '' : '$x'.trim();
      return s.isEmpty ? null : s;
    }

    if (v is Map) {
      final command = str(v['comando']);
      if (command == null) return null;
      final ready = str(v['pronto']);
      var path = str(v['caminho']) ?? '/';
      if (!path.startsWith('/')) path = '/$path';
      return DevServerConfig(
        command: command,
        readyText: ready == null || ready == 'porta' ? null : ready,
        path: path,
      );
    }
    final command = str(v);
    return command == null ? null : DevServerConfig(command: command);
  }

  @override
  bool operator ==(Object other) =>
      other is DevServerConfig &&
      other.command == command &&
      other.readyText == readyText &&
      other.path == path;

  @override
  int get hashCode => Object.hash(command, readyText, path);
}

/// `revisor:` of the config: automatic review of a finished spec.
@immutable
class ReviewerConfig {
  const ReviewerConfig({
    this.enabled = false,
    this.model = 'haiku',
    this.budgetUsd = 0.30,
    this.rounds = 2,
    this.provider = ReviewerProvider.execution,
    this.codexModel,
  });

  final bool enabled;

  /// Claude Code model (`modelo:`): never sent to another provider.
  final String model;

  /// US\$ per round (`orcamento:`): Claude Code only (SPEC-102 R6).
  final double budgetUsd;

  /// Correction rounds before handing the spec to the user.
  final int rounds;

  /// Who reviews (`provedor:`, SPEC-102 R1): `execucao` (default), `outro`,
  /// `claude` or `codex`.
  final String provider;

  /// Codex model (`modelo-codex:`, SPEC-102 R4, P4): null = the local
  /// preference.
  final String? codexModel;

  /// Whether `provedor:` was written explicitly (it beats the plan's rule
  /// in Automático, SPEC-102 R3).
  bool get explicitProvider => provider != ReviewerProvider.execution;

  bool get isDefault => this == const ReviewerConfig();

  @override
  bool operator ==(Object other) =>
      other is ReviewerConfig &&
      other.enabled == enabled &&
      other.model == model &&
      other.budgetUsd == budgetUsd &&
      other.rounds == rounds &&
      other.provider == provider &&
      other.codexModel == codexModel;

  @override
  int get hashCode =>
      Object.hash(enabled, model, budgetUsd, rounds, provider, codexModel);
}

/// Values of `revisor: provedor:` (SPEC-102 R1).
abstract final class ReviewerProvider {
  /// The provider that executed the spec (default, P2).
  static const execution = 'execucao';

  /// The provider that did not execute it: a second opinion.
  static const other = 'outro';
  static const claude = 'claude';
  static const codex = 'codex';

  static const values = [execution, other, claude, codex];

  /// The value of the config, or [execution] for an unknown one.
  static String parse(String? v) => values.contains(v?.trim().toLowerCase())
      ? v!.trim().toLowerCase()
      : execution;
}

/// `autopilot:` of the config: limits of the Quadro's Autopilot.
@immutable
class AutopilotConfig {
  const AutopilotConfig({this.parallel, this.dailyBudgetUsd});

  /// Specs running at the same time (null = no limit).
  final int? parallel;

  /// Sum of the spec sessions' cost of the day (null = no limit).
  final double? dailyBudgetUsd;

  bool get isDefault => parallel == null && dailyBudgetUsd == null;

  @override
  bool operator ==(Object other) =>
      other is AutopilotConfig &&
      other.parallel == parallel &&
      other.dailyBudgetUsd == dailyBudgetUsd;

  @override
  int get hashCode => Object.hash(parallel, dailyBudgetUsd);
}

/// `releases:` of the config: the workflow "Criar release" dispatches
/// (SPEC-044 R6).
@immutable
class ReleasesConfig {
  const ReleasesConfig({this.workflow, this.input});

  /// File in `.github/workflows/` (null = the app looks for one).
  final String? workflow;

  /// Input of the workflow that gets the version (null = `version`).
  final String? input;

  bool get isDefault => workflow == null && input == null;

  @override
  bool operator ==(Object other) =>
      other is ReleasesConfig &&
      other.workflow == workflow &&
      other.input == input;

  @override
  int get hashCode => Object.hash(workflow, input);
}

/// `git:` of the config (SPEC-048).
@immutable
class GitConfig {
  const GitConfig({this.markAgentCommits = false});

  /// `marcar-commits-de-agente`: the app's agent sessions append
  /// `Promptorium-Agente: <modelo> · <origem>` to their commits.
  final bool markAgentCommits;

  bool get isDefault => !markAgentCommits;

  @override
  bool operator ==(Object other) =>
      other is GitConfig && other.markAgentCommits == markAgentCommits;

  @override
  int get hashCode => markAgentCommits.hashCode;
}

/// `issues:` of the config (SPEC-074): what the app does with the GitHub
/// issues of the specs. Versioned with the repository: it is the project's
/// decision, the same for everyone (P1).
@immutable
class IssuesConfig {
  const IssuesConfig({
    this.closesInPr = true,
    this.commentProgress = false,
    this.checkClosed = true,
    this.createOnNewSpec = IssueCreateMode.ask,
    this.milestoneFromVersion = true,
    this.labels = defaultLabels,
    this.labelsByType = const {},
    this.screens = true,
    this.commitScreens = true,
    this.updateBody = false,
    this.cancelledLabels = defaultCancelledLabels,
    this.bugLabels = defaultBugLabels,
  });

  static const defaultLabels = ['enhancement'];
  static const defaultBugLabels = ['bug'];
  static const defaultCancelledLabels = ['wontfix', "won't fix", 'cancelada'];

  /// `closes-no-pr`: the PR of a linked spec carries `Closes #N` (R8); off,
  /// only `Issue: #N`.
  final bool closesInPr;

  /// `comentar-andamento`: one progress comment per spec on its issue
  /// (R10). Off by default: the comment is public.
  final bool commentProgress;

  /// `conferir-fechadas`: the state of the linked issues is checked (R9).
  final bool checkClosed;

  /// SPEC-116 R4 · `criar-ao-criar-spec`: automatico | perguntar | desligado.
  final IssueCreateMode createOnNewSpec;

  /// SPEC-116 R8 · `milestone-da-versao`: the issue goes to the milestone
  /// named after the spec's `versao:` (created when missing).
  final bool milestoneFromVersion;

  /// SPEC-116 R9 · `labels`: labels of every new issue.
  final List<String> labels;

  /// SPEC-116 R9 · `labels-por-tipo`: the spec's `tipo:` → labels used in
  /// place of [labels] (`correcao: [bug]`).
  final Map<String, List<String>> labelsByType;

  /// SPEC-116 R10 · `telas`: the issue carries the `## Telas` section.
  final bool screens;

  /// SPEC-116 R10 · `commitar-telas`: PNGs rendered from HTML are committed
  /// on the spec branch.
  final bool commitScreens;

  /// SPEC-116 R11 · `atualizar-corpo`: the body follows the spec (opt-in).
  final bool updateBody;

  /// SPEC-116 R19 · `labels-cancelada`: on GitLab, an issue closed without
  /// MR carrying one of these labels counts as cancelled.
  final List<String> cancelledLabels;

  /// SPEC-117 R14 · `labels-bug`: labels of an issue created from a finding
  /// of the bug finder (besides the severity and `bug-finder`).
  final List<String> bugLabels;

  /// The labels of a new issue for a spec of [tipo] (R9).
  List<String> labelsFor(String? tipo) {
    final t = tipo?.trim().toLowerCase();
    final byType = t == null ? null : labelsByType[t];
    return byType ?? labels;
  }

  bool get isDefault => this == const IssuesConfig();

  IssuesConfig copyWith({
    bool? closesInPr,
    bool? commentProgress,
    bool? checkClosed,
    IssueCreateMode? createOnNewSpec,
    bool? milestoneFromVersion,
    List<String>? labels,
    Map<String, List<String>>? labelsByType,
    bool? screens,
    bool? commitScreens,
    bool? updateBody,
    List<String>? cancelledLabels,
    List<String>? bugLabels,
  }) => IssuesConfig(
    closesInPr: closesInPr ?? this.closesInPr,
    commentProgress: commentProgress ?? this.commentProgress,
    checkClosed: checkClosed ?? this.checkClosed,
    createOnNewSpec: createOnNewSpec ?? this.createOnNewSpec,
    milestoneFromVersion: milestoneFromVersion ?? this.milestoneFromVersion,
    labels: labels ?? this.labels,
    labelsByType: labelsByType ?? this.labelsByType,
    screens: screens ?? this.screens,
    commitScreens: commitScreens ?? this.commitScreens,
    updateBody: updateBody ?? this.updateBody,
    cancelledLabels: cancelledLabels ?? this.cancelledLabels,
    bugLabels: bugLabels ?? this.bugLabels,
  );

  @override
  bool operator ==(Object other) =>
      other is IssuesConfig &&
      other.closesInPr == closesInPr &&
      other.commentProgress == commentProgress &&
      other.checkClosed == checkClosed &&
      other.createOnNewSpec == createOnNewSpec &&
      other.milestoneFromVersion == milestoneFromVersion &&
      listEquals(other.labels, labels) &&
      _mapEquals(other.labelsByType, labelsByType) &&
      other.screens == screens &&
      other.commitScreens == commitScreens &&
      other.updateBody == updateBody &&
      listEquals(other.cancelledLabels, cancelledLabels) &&
      listEquals(other.bugLabels, bugLabels);

  static bool _mapEquals(
    Map<String, List<String>> a,
    Map<String, List<String>> b,
  ) =>
      a.length == b.length &&
      a.entries.every((e) => listEquals(b[e.key], e.value));

  @override
  int get hashCode => Object.hash(
    closesInPr,
    commentProgress,
    checkClosed,
    createOnNewSpec,
    milestoneFromVersion,
    Object.hashAll(labels),
    Object.hashAll(labelsByType.keys),
    screens,
    commitScreens,
    updateBody,
    Object.hashAll(cancelledLabels),
    Object.hashAll(bugLabels),
  );
}

/// SPEC-116 R4 · when a new spec creates its issue.
enum IssueCreateMode {
  automatic('automatico', 'Automático'),
  ask('perguntar', 'Perguntar'),
  off('desligado', 'Desligado');

  const IssueCreateMode(this.key, this.label);

  /// Value in `config.yml`. Não renomear.
  final String key;
  final String label;

  static IssueCreateMode? fromKey(String? key) {
    final k = key?.trim().toLowerCase();
    for (final m in values) {
      if (m.key == k) return m;
    }
    return null;
  }
}

/// `vibe:` of the config (SPEC-069): the folder of the VIBEs and the size
/// past which a VIBE stops and asks (`teto`, R6, R8).
@immutable
class VibeConfig {
  const VibeConfig({
    this.dir = defaultDir,
    this.maxFiles = defaultMaxFiles,
    this.maxLines = defaultMaxLines,
    this.printsCommand,
  });

  static const defaultDir = 'docs/vibe';
  static const defaultMaxFiles = 15;
  static const defaultMaxLines = 400;

  /// Folder of the `VIBE-NNN-<slug>.md` files, relative to the workspace.
  final String dir;

  /// `teto`: changed files and lines (added + removed) against the base.
  final int maxFiles;
  final int maxLines;

  /// `prints`: the command that takes a print of the app (R6), run in the
  /// worktree at the base (antes) and in the VIBE's (depois); `{saida}` is
  /// the PNG to write. Null = the prints are put there by hand (or by the
  /// agent).
  final String? printsCommand;

  bool get isDefault =>
      printsCommand == null &&
      dir == defaultDir &&
      maxFiles == defaultMaxFiles &&
      maxLines == defaultMaxLines;

  @override
  bool operator ==(Object other) =>
      other is VibeConfig &&
      other.dir == dir &&
      other.maxFiles == maxFiles &&
      other.maxLines == maxLines &&
      other.printsCommand == printsCommand;

  @override
  int get hashCode => Object.hash(dir, maxFiles, maxLines, printsCommand);
}

/// `debitos:` of the config (SPEC-112 R1, R17): where the debts and the
/// pending decisions live and whether the step prompt reminds the agent of
/// the open debts of the spec's files.
@immutable
class DebtsConfig {
  const DebtsConfig({
    this.debtsPath = defaultDebtsPath,
    this.decisionsPath = defaultDecisionsPath,
    this.remindOnRun = true,
  });

  static const defaultDebtsPath = 'DEBITO_TECNICO.md';
  static const defaultDecisionsPath = 'DECISOES_PENDENTES.md';

  /// `arquivo` / `decisoes`, relative to the repository.
  final String debtsPath;
  final String decisionsPath;

  /// `lembrar_na_execucao`.
  final bool remindOnRun;

  bool get isDefault =>
      debtsPath == defaultDebtsPath &&
      decisionsPath == defaultDecisionsPath &&
      remindOnRun;

  DebtsConfig copyWith({
    String? debtsPath,
    String? decisionsPath,
    bool? remindOnRun,
  }) => DebtsConfig(
    debtsPath: debtsPath ?? this.debtsPath,
    decisionsPath: decisionsPath ?? this.decisionsPath,
    remindOnRun: remindOnRun ?? this.remindOnRun,
  );

  @override
  bool operator ==(Object other) =>
      other is DebtsConfig &&
      other.debtsPath == debtsPath &&
      other.decisionsPath == decisionsPath &&
      other.remindOnRun == remindOnRun;

  @override
  int get hashCode => Object.hash(debtsPath, decisionsPath, remindOnRun);
}

/// `bugs:` of the config (SPEC-117 R2, R3, R8, R21): what the bug finder
/// skips, its token cap, the focuses marked and the schedule.
@immutable
class BugsConfig {
  const BugsConfig({
    this.ignore = defaultIgnore,
    this.tokenCap = defaultBugTokenCap,
    this.focuses = defaultFocuses,
    this.schedule = BugSchedule.off,
  });

  /// R2: generated files and third-party folders.
  static const defaultIgnore = [
    '*.g.dart',
    '*.freezed.dart',
    '*.mocks.dart',
    '*.gr.dart',
    '*.pb.dart',
    '*.min.js',
    'build/',
    'vendor/',
    'node_modules/',
    '.dart_tool/',
    'dist/',
  ];

  /// R3: every focus but performance (`BugFocus.defaults`).
  static const defaultFocuses = [
    BugFocus.concurrency,
    BugFocus.nulls,
    BugFocus.swallowedErrors,
    BugFocus.resources,
    BugFocus.security,
    BugFocus.logic,
  ];

  /// `ignorar`: globs (`pasta/` = a folder at any depth).
  final List<String> ignore;

  /// `teto-tokens` (P3).
  final int tokenCap;

  /// `focos`: keys of [BugFocus], saved per project (R3).
  final List<BugFocus> focuses;

  /// `agendar`: desligado | semanal | apos-merge (R21).
  final BugSchedule schedule;

  bool get isDefault => this == const BugsConfig();

  BugsConfig copyWith({
    List<String>? ignore,
    int? tokenCap,
    List<BugFocus>? focuses,
    BugSchedule? schedule,
  }) => BugsConfig(
    ignore: ignore ?? this.ignore,
    tokenCap: tokenCap ?? this.tokenCap,
    focuses: focuses ?? this.focuses,
    schedule: schedule ?? this.schedule,
  );

  @override
  bool operator ==(Object other) =>
      other is BugsConfig &&
      listEquals(other.ignore, ignore) &&
      other.tokenCap == tokenCap &&
      listEquals(other.focuses, focuses) &&
      other.schedule == schedule;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(ignore),
    tokenCap,
    Object.hashAll(focuses),
    schedule,
  );
}

/// A rule of `permissoes:` (SPEC-118 R5): a glob (`*` = anything) matched
/// from the start of the command, and the level as written. It only
/// hardens: the classifier ignores one that would loosen (D4).
@immutable
class ProjectPermissionRule {
  const ProjectPermissionRule(this.pattern, this.levelText);

  final String pattern;

  /// The level as written (`HUMAN ONLY`); kept to write the file back.
  final String levelText;

  /// Null when the text is not a level.
  PermissionLevel? get level => PermissionLevel.parse(levelText);

  /// The entries of `permissoes:`: a map `padrão: nível`, or a list of
  /// such maps, of `{padrao: …, nivel: …}` or of `"padrão → nível"`.
  static List<ProjectPermissionRule> parseYaml(Object? v) {
    String text(Object? o) => o == null || o is Map || o is List
        ? ''
        : '$o'.trim().replaceAll(RegExp(r'\s+'), ' ');
    final out = <ProjectPermissionRule>[];
    void add(Object? pattern, Object? level) {
      final p = text(pattern);
      if (p.isNotEmpty) out.add(ProjectPermissionRule(p, text(level)));
    }

    void entry(Object? e) {
      if (e is Map) {
        if (e.containsKey('padrao') || e.containsKey('padrão')) {
          add(e['padrao'] ?? e['padrão'], e['nivel'] ?? e['nível']);
        } else {
          for (final kv in e.entries) {
            add(kv.key, kv.value);
          }
        }
      } else if (e != null) {
        final m = RegExp(r'^(.+?)\s*(?:→|->|=>)\s*(.+)$').firstMatch(text(e));
        if (m != null) add(m.group(1), m.group(2));
      }
    }

    if (v is List) {
      v.forEach(entry);
    } else {
      entry(v);
    }
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is ProjectPermissionRule &&
      other.pattern == pattern &&
      other.levelText == levelText;

  @override
  int get hashCode => Object.hash(pattern, levelText);
}

@immutable
class ProjectConfig {
  const ProjectConfig({
    this.specsDir = defaultSpecsDir,
    this.testCommand,
    this.lintCommand,
    this.buildCommand,
    this.formatCommand,
    this.runCommand,
    this.editorCommand,
    this.baseBranch,
    this.agent,
    this.subagents = const [],
    this.verification,
    this.blockedCommands = const [],
    this.permissionRules = const [],
    this.worktree = const WorktreeConfig(),
    this.dev,
    this.reviewer = const ReviewerConfig(),
    this.autopilot = const AutopilotConfig(),
    this.releases = const ReleasesConfig(),
    this.git = const GitConfig(),
    this.vibe = const VibeConfig(),
    this.issues = const IssuesConfig(),
    this.mergeMethod = 'merge',
    this.host,
    this.hostType,
    this.autoResolveConflicts = false,
    this.autoFixCi = false,
    this.secretIgnore = const [],
    this.debts = const DebtsConfig(),
    this.bugs = const BugsConfig(),
    this.automations = const AutomationsConfig(),
  });

  static const defaultSpecsDir = 'specs';

  /// Path of the file inside the workspace.
  static const filePath = '.promptorium/config.yml';

  /// Folder of the spec files, relative to the workspace.
  final String specsDir;
  final String? testCommand;

  /// `lint:` / `build:`: extra commands of the step gate.
  final String? lintCommand;
  final String? buildCommand;

  /// `formatar:` run after each edit, `{arquivo}` = the edited file.
  final String? formatCommand;

  /// `executar:` runs the app of a worktree ("Testar" in the Review,
  /// SPEC-032 R9).
  final String? runCommand;

  /// `editor:` opens a worktree (default `code`; SPEC-032 R9).
  final String? editorCommand;
  final String? baseBranch;
  final String? agent;
  final List<SpecSubagent> subagents;

  /// `verificacao:`; null = absent (defaults, see [gateEnabled]).
  final VerificationConfig? verification;

  /// `bloquear-comandos:` (glob, `*` = anything), added to the built-in list.
  final List<String> blockedCommands;

  /// `permissoes:` (SPEC-118 R5), in the file's order.
  final List<ProjectPermissionRule> permissionRules;
  final WorktreeConfig worktree;

  /// `dev:` (SPEC-051); null = no development server (the old "Abrir
  /// preview :porta" stays).
  final DevServerConfig? dev;
  final ReviewerConfig reviewer;
  final AutopilotConfig autopilot;
  final ReleasesConfig releases;
  final GitConfig git;

  /// `vibe:` (SPEC-069).
  final VibeConfig vibe;

  /// `issues:` (SPEC-074).
  final IssuesConfig issues;

  /// Folder of the VIBE files (SPEC-069 R3), relative to the workspace.
  String get vibeDir => vibe.dir;
  final String mergeMethod;
  final String? host, hostType;

  /// `review: resolver-conflitos: automatico` (SPEC-043 R6): the app starts
  /// the agent's conflict resolution by itself. Default `manual`.
  final bool autoResolveConflicts;

  /// `review: corrigir-ci: automatico` (SPEC-073 R11, P1): a watched PR
  /// whose CI failed gets one fix from the agent per red commit, without
  /// the user. Default `manual`.
  final bool autoFixCi;

  /// `segredos: ignorar:` (SPEC-085 R4, R15): globs of paths the Vigia de
  /// segredos does not check (`test/fixtures/**`).
  final List<String> secretIgnore;

  /// `debitos:` (SPEC-112).
  final DebtsConfig debts;

  /// `bugs:` (SPEC-117).
  final BugsConfig bugs;

  /// `automacoes:` (SPEC-120). Edited in place by [AutomationsYaml]; kept
  /// here so that [save] writes the rules back (the invalid ones as they
  /// were written).
  final AutomationsConfig automations;

  /// The verification in effect (defaults when absent).
  VerificationConfig get gate => verification ?? const VerificationConfig();

  /// The step gate runs when there is something to check: a command, or
  /// `verificacao:` written explicitly. Else the marker alone finishes a step
  /// (behaviour from before the gate).
  bool get gateEnabled =>
      testCommand != null ||
      lintCommand != null ||
      buildCommand != null ||
      verification != null;

  bool get isDefault =>
      specsDir == defaultSpecsDir && toYaml() == const ProjectConfig().toYaml();

  ProjectConfig copyWith({
    String? specsDir,
    String? Function()? testCommand,
    String? Function()? lintCommand,
    String? Function()? buildCommand,
    String? Function()? formatCommand,
    String? Function()? runCommand,
    String? Function()? editorCommand,
    String? Function()? baseBranch,
    String? Function()? agent,
    List<SpecSubagent>? subagents,
    VerificationConfig? Function()? verification,
    List<String>? blockedCommands,
    List<ProjectPermissionRule>? permissionRules,
    WorktreeConfig? worktree,
    DevServerConfig? Function()? dev,
    ReviewerConfig? reviewer,
    AutopilotConfig? autopilot,
    ReleasesConfig? releases,
    GitConfig? git,
    VibeConfig? vibe,
    IssuesConfig? issues,
    String? mergeMethod,
    String? host,
    String? hostType,
    bool? autoResolveConflicts,
    bool? autoFixCi,
    List<String>? secretIgnore,
    DebtsConfig? debts,
    BugsConfig? bugs,
    AutomationsConfig? automations,
  }) => ProjectConfig(
    specsDir: specsDir ?? this.specsDir,
    testCommand: testCommand == null ? this.testCommand : testCommand(),
    lintCommand: lintCommand == null ? this.lintCommand : lintCommand(),
    buildCommand: buildCommand == null ? this.buildCommand : buildCommand(),
    formatCommand: formatCommand == null ? this.formatCommand : formatCommand(),
    runCommand: runCommand == null ? this.runCommand : runCommand(),
    editorCommand: editorCommand == null ? this.editorCommand : editorCommand(),
    baseBranch: baseBranch == null ? this.baseBranch : baseBranch(),
    agent: agent == null ? this.agent : agent(),
    subagents: subagents ?? this.subagents,
    verification: verification == null ? this.verification : verification(),
    blockedCommands: blockedCommands ?? this.blockedCommands,
    permissionRules: permissionRules ?? this.permissionRules,
    worktree: worktree ?? this.worktree,
    dev: dev == null ? this.dev : dev(),
    reviewer: reviewer ?? this.reviewer,
    autopilot: autopilot ?? this.autopilot,
    releases: releases ?? this.releases,
    git: git ?? this.git,
    vibe: vibe ?? this.vibe,
    issues: issues ?? this.issues,
    mergeMethod: mergeMethod ?? this.mergeMethod,
    host: host ?? this.host,
    hostType: hostType ?? this.hostType,
    autoResolveConflicts: autoResolveConflicts ?? this.autoResolveConflicts,
    autoFixCi: autoFixCi ?? this.autoFixCi,
    secretIgnore: secretIgnore ?? this.secretIgnore,
    debts: debts ?? this.debts,
    bugs: bugs ?? this.bugs,
    automations: automations ?? this.automations,
  );

  // The file text holds every field (only non-defaults are written).
  @override
  bool operator ==(Object other) =>
      other is ProjectConfig && other.toYaml() == toYaml();

  @override
  int get hashCode => toYaml().hashCode;

  /// Why [dir] cannot be the specs folder (null = valid): relative, no `..`,
  /// no spaces or odd characters, not inside `.git` / `.promptorium`.
  static String? validateSpecsDir(String dir) {
    final d = dir.trim();
    if (d.isEmpty) return 'Informe a pasta das specs.';
    if (!RegExp(r'^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$').hasMatch(d)) {
      return 'Use um caminho relativo simples (ex.: docs/specs).';
    }
    final parts = d.split('/');
    if (parts.any((p) => p == '.' || p == '..')) {
      return 'O caminho não pode ter "." ou "..".';
    }
    if (parts.first == '.git' || parts.first == '.promptorium') {
      return 'Escolha outra pasta.';
    }
    return null;
  }

  /// [picked] (an absolute folder from the chooser) as a path relative to
  /// the workspace, or null when it is the workspace itself or outside it.
  static String? relativeDir(String workspacePath, String picked) {
    String norm(String p) {
      var q = p.replaceAll('\\', '/');
      while (q.length > 1 && q.endsWith('/')) {
        q = q.substring(0, q.length - 1);
      }
      return q;
    }

    final rel = relativeWithin(workspacePath, picked);
    if (rel != null) return rel.isEmpty ? null : rel;
    final root = norm(workspacePath);
    final dir = norm(picked);
    if (!dir.startsWith('$root/')) return null;
    final r = dir.substring(root.length + 1);
    return r.isEmpty ? null : r;
  }

  /// Reads the YAML text; unknown / invalid values fall back to the defaults.
  factory ProjectConfig.parse(String text) {
    Object? y;
    try {
      y = loadYaml(text);
    } catch (_) {
      return const ProjectConfig();
    }
    if (y is! Map) return const ProjectConfig();
    final root = y;
    String? str(Object? v) {
      final s = v == null || v is Map || v is List ? '' : '$v'.trim();
      return s.isEmpty ? null : s;
    }

    int? integer(Object? v, {int min = 0}) {
      final n = v is int ? v : int.tryParse('${v ?? ''}'.trim());
      return n != null && n >= min ? n : null;
    }

    double? number(Object? v) {
      final n = v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim());
      return n != null && n >= 0 ? n : null;
    }

    bool? boolean(Object? v) => switch (v) {
      bool b => b,
      'sim' || 'true' || 'yes' => true,
      'nao' || 'não' || 'false' || 'no' => false,
      _ => null,
    };

    List<String> strings(Object? v) =>
        v is List ? [for (final e in v) ?str(e)] : [?str(v)];

    Map<Object?, Object?> map(String key) =>
        root[key] is Map ? (root[key] as Map).cast() : const {};

    final dir = str(root['specs']);
    final doc = SpecDocument.parse('---\n$text\n---\n');
    const dv = VerificationConfig();
    final v = map('verificacao');
    final w = map('worktree');
    const dr = ReviewerConfig();
    final r = map('revisor');
    final a = map('autopilot');
    final rel = map('releases');
    final vb = map('vibe');
    final teto = vb['teto'] is Map
        ? (vb['teto'] as Map).cast<Object?, Object?>()
        : const <Object?, Object?>{};
    final vibeDir = str(vb['pasta']);
    final iss = map('issues');
    const di = IssuesConfig();
    final deb = map('debitos');
    final bg = map('bugs');
    String? debtPath(Object? v) {
      final p = str(v);
      return p != null && _safeRelative(p) ? p : null;
    }

    return ProjectConfig(
      automations: root is YamlMap
          ? AutomationsConfig.fromNode(root.nodes['automacoes'], text)
          : const AutomationsConfig(),
      bugs: BugsConfig(
        ignore: bg.containsKey('ignorar')
            ? strings(bg['ignorar'])
            : BugsConfig.defaultIgnore,
        tokenCap: integer(bg['teto-tokens'], min: 1000) ?? defaultBugTokenCap,
        focuses: bg.containsKey('focos')
            ? [
                for (final k in strings(bg['focos']))
                  ?BugFocus.fromKey(k.toLowerCase()),
              ]
            : BugsConfig.defaultFocuses,
        schedule: BugSchedule.fromKey(str(bg['agendar'])),
      ),
      debts: DebtsConfig(
        debtsPath: debtPath(deb['arquivo']) ?? DebtsConfig.defaultDebtsPath,
        decisionsPath:
            debtPath(deb['decisoes']) ?? DebtsConfig.defaultDecisionsPath,
        remindOnRun:
            boolean(deb['lembrar_na_execucao'] ?? deb['lembrar-na-execucao']) ??
            true,
      ),
      issues: IssuesConfig(
        closesInPr: boolean(iss['closes-no-pr']) ?? di.closesInPr,
        commentProgress:
            boolean(iss['comentar-andamento']) ?? di.commentProgress,
        checkClosed: boolean(iss['conferir-fechadas']) ?? di.checkClosed,
        createOnNewSpec:
            IssueCreateMode.fromKey(str(iss['criar-ao-criar-spec'])) ??
            di.createOnNewSpec,
        milestoneFromVersion:
            boolean(iss['milestone-da-versao']) ?? di.milestoneFromVersion,
        labels: iss.containsKey('labels') ? strings(iss['labels']) : di.labels,
        labelsByType: {
          if (iss['labels-por-tipo'] case final Map m)
            for (final e in m.entries)
              if (str(e.key) case final k?) k.toLowerCase(): strings(e.value),
        },
        screens: boolean(iss['telas']) ?? di.screens,
        commitScreens: boolean(iss['commitar-telas']) ?? di.commitScreens,
        updateBody: boolean(iss['atualizar-corpo']) ?? di.updateBody,
        cancelledLabels: iss.containsKey('labels-cancelada')
            ? strings(iss['labels-cancelada'])
            : di.cancelledLabels,
        bugLabels: iss.containsKey('labels-bug')
            ? strings(iss['labels-bug'])
            : di.bugLabels,
      ),
      vibe: VibeConfig(
        dir: vibeDir != null && validateSpecsDir(vibeDir) == null
            ? vibeDir
            : VibeConfig.defaultDir,
        maxFiles:
            integer(teto['arquivos'], min: 1) ?? VibeConfig.defaultMaxFiles,
        maxLines: integer(teto['linhas'], min: 1) ?? VibeConfig.defaultMaxLines,
        printsCommand: str(vb['prints']),
      ),
      mergeMethod:
          ['merge', 'squash', 'rebase'].contains(map('merge')['metodo'])
          ? '${map('merge')['metodo']}'
          : 'merge',
      host: str(map('hospedagem')['host']),
      hostType: str(map('hospedagem')['tipo']),
      specsDir: dir != null && validateSpecsDir(dir) == null
          ? dir
          : defaultSpecsDir,
      testCommand: str(root['testes']),
      lintCommand: str(root['lint']),
      buildCommand: str(root['build']),
      formatCommand: str(root['formatar']),
      runCommand: str(root['executar']),
      editorCommand: str(root['editor']),
      baseBranch: str(root['branch-base']),
      agent: str(root['agente']),
      subagents: doc.subagents,
      verification: root['verificacao'] is Map
          ? VerificationConfig(
              attempts: integer(v['tentativas']) ?? dv.attempts,
              timeoutSeconds:
                  integer(v['timeout'], min: 1) ?? dv.timeoutSeconds,
              requireCommit: boolean(v['exigir-commit']) ?? dv.requireCommit,
              requireCleanTree:
                  boolean(v['exigir-arvore-limpa']) ?? dv.requireCleanTree,
              countTests: boolean(v['contar-testes']) ?? dv.countTests,
              onFailure: GatePolicy.parse(v['quando-falhar']),
              stepTokenCap: integer(v['teto-tokens-etapa']) ?? dv.stepTokenCap,
              quotaMax: switch (integer(v['cota-maxima'])) {
                final n? when n <= 100 => n,
                _ => dv.quotaMax,
              },
            )
          : null,
      blockedCommands: strings(root['bloquear-comandos']),
      permissionRules: ProjectPermissionRule.parseYaml(root['permissoes']),
      worktree: WorktreeConfig(
        copy: [
          for (final f in strings(w['copiar']))
            if (_safeRelative(f)) f,
        ],
        prepare: str(w['preparar']),
        basePort: integer(w['porta-base'], min: 1),
      ),
      dev: DevServerConfig.fromYaml(root['dev']),
      reviewer: ReviewerConfig(
        enabled: boolean(r['ligado']) ?? dr.enabled,
        model: str(r['modelo']) ?? dr.model,
        budgetUsd: number(r['orcamento']) ?? dr.budgetUsd,
        rounds: integer(r['rodadas']) ?? dr.rounds,
        provider: ReviewerProvider.parse(str(r['provedor'])),
        codexModel: str(r['modelo-codex']),
      ),
      autopilot: AutopilotConfig(
        parallel: integer(a['paralelo'], min: 1),
        dailyBudgetUsd: number(a['orcamento-dia']),
      ),
      releases: ReleasesConfig(
        workflow: str(rel['workflow']),
        input: str(rel['input']),
      ),
      git: GitConfig(
        markAgentCommits:
            boolean(map('git')['marcar-commits-de-agente']) ?? false,
      ),
      autoResolveConflicts:
          '${map('review')['resolver-conflitos'] ?? ''}'.trim() == 'automatico',
      autoFixCi: '${map('review')['corrigir-ci'] ?? ''}'.trim() == 'automatico',
      secretIgnore: strings(map('segredos')['ignorar']),
    );
  }

  /// Relative path without `..` (files copied into a worktree).
  static bool _safeRelative(String p) =>
      p.isNotEmpty &&
      !p.startsWith('/') &&
      !p.split('/').any((s) => s == '..' || s.isEmpty);

  /// The file text (only what differs from the defaults).
  String toYaml() {
    final b = StringBuffer()
      ..writeln(
        '# Configuração do projeto no Promptorium (versionada com o repositório).',
      );
    if (specsDir != defaultSpecsDir) b.writeln('specs: $specsDir');
    if (testCommand != null) b.writeln('testes: ${_quote(testCommand!)}');
    if (lintCommand != null) b.writeln('lint: ${_quote(lintCommand!)}');
    if (buildCommand != null) b.writeln('build: ${_quote(buildCommand!)}');
    if (formatCommand != null) {
      b.writeln('formatar: ${_quote(formatCommand!)}');
    }
    if (runCommand != null) b.writeln('executar: ${_quote(runCommand!)}');
    if (editorCommand != null) {
      b.writeln('editor: ${_quote(editorCommand!)}');
    }
    if (baseBranch != null) b.writeln('branch-base: $baseBranch');
    if (agent != null) b.writeln('agente: $agent');
    if (subagents.isNotEmpty) {
      b.write(
        SpecDocument.parse('---\n---\n')
            .withSubagents(subagents)
            .split('---\n')[1],
      );
    }
    if (verification case final v?) {
      b
        ..writeln('verificacao:')
        ..writeln('  tentativas: ${v.attempts}')
        ..writeln('  timeout: ${v.timeoutSeconds}')
        ..writeln('  exigir-commit: ${v.requireCommit}')
        ..writeln('  exigir-arvore-limpa: ${v.requireCleanTree}');
      if (!v.countTests) b.writeln('  contar-testes: nao');
      for (final line in v.onFailure.toYamlLines()) {
        b.writeln(line);
      }
      if (v.stepTokenCap != VerificationConfig.defaultStepTokenCap) {
        b.writeln('  teto-tokens-etapa: ${v.stepTokenCap}');
      }
      if (v.quotaMax != VerificationConfig.defaultQuotaMax) {
        b.writeln('  cota-maxima: ${v.quotaMax}');
      }
    }
    if (blockedCommands.isNotEmpty) {
      b.writeln('bloquear-comandos:');
      for (final c in blockedCommands) {
        b.writeln('  - ${jsonEncode(c)}');
      }
    }
    if (permissionRules.isNotEmpty) {
      b.writeln('permissoes:');
      for (final r in permissionRules) {
        b.writeln('  - ${jsonEncode(r.pattern)}: ${jsonEncode(r.levelText)}');
      }
    }
    if (!worktree.isDefault) {
      b.writeln('worktree:');
      if (worktree.copy.isNotEmpty) {
        b.writeln('  copiar: [${worktree.copy.map(jsonEncode).join(', ')}]');
      }
      if (worktree.prepare != null) {
        b.writeln('  preparar: ${_quote(worktree.prepare!)}');
      }
      if (worktree.basePort != null) {
        b.writeln('  porta-base: ${worktree.basePort}');
      }
    }
    if (dev case final d?) {
      if (d.isShort) {
        b.writeln('dev: ${_quote(d.command)}');
      } else {
        b
          ..writeln('dev:')
          ..writeln('  comando: ${_quote(d.command)}')
          ..writeln('  pronto: ${_quote(d.readyText ?? 'porta')}');
        if (d.path != '/') b.writeln('  caminho: ${_quote(d.path)}');
      }
    }
    if (mergeMethod != 'merge') {
      b.writeln('merge:\n  metodo: $mergeMethod');
    }
    if (host != null && hostType != null) {
      b.writeln(
        'hospedagem:\n  host: ${jsonEncode(host)}\n  tipo: ${jsonEncode(hostType)}',
      );
    }
    if (!reviewer.isDefault) {
      b
        ..writeln('revisor:')
        ..writeln('  ligado: ${reviewer.enabled}')
        ..writeln('  modelo: ${reviewer.model}')
        ..writeln('  orcamento: ${reviewer.budgetUsd}')
        ..writeln('  rodadas: ${reviewer.rounds}');
      if (reviewer.explicitProvider) {
        b.writeln('  provedor: ${reviewer.provider}');
      }
      if (reviewer.codexModel case final m?) {
        b.writeln('  modelo-codex: ${jsonEncode(m)}');
      }
    }
    if (!autopilot.isDefault) {
      b.writeln('autopilot:');
      if (autopilot.parallel != null) {
        b.writeln('  paralelo: ${autopilot.parallel}');
      }
      if (autopilot.dailyBudgetUsd != null) {
        b.writeln('  orcamento-dia: ${autopilot.dailyBudgetUsd}');
      }
    }
    if (!releases.isDefault) {
      b.writeln('releases:');
      if (releases.workflow != null) {
        b.writeln('  workflow: ${_quote(releases.workflow!)}');
      }
      if (releases.input != null) {
        b.writeln('  input: ${_quote(releases.input!)}');
      }
    }
    if (!git.isDefault) {
      b.writeln('git:\n  marcar-commits-de-agente: ${git.markAgentCommits}');
    }
    if (autoResolveConflicts || autoFixCi) {
      b.writeln('review:');
      if (autoResolveConflicts) b.writeln('  resolver-conflitos: automatico');
      if (autoFixCi) b.writeln('  corrigir-ci: automatico');
    }
    if (!issues.isDefault) {
      b
        ..writeln('issues:')
        ..writeln('  closes-no-pr: ${issues.closesInPr}')
        ..writeln('  comentar-andamento: ${issues.commentProgress}')
        ..writeln('  conferir-fechadas: ${issues.checkClosed}')
        ..writeln('  criar-ao-criar-spec: ${issues.createOnNewSpec.key}')
        ..writeln('  milestone-da-versao: ${issues.milestoneFromVersion}')
        ..writeln('  labels: ${jsonEncode(issues.labels)}')
        ..writeln('  telas: ${issues.screens}')
        ..writeln('  commitar-telas: ${issues.commitScreens}')
        ..writeln('  atualizar-corpo: ${issues.updateBody}')
        ..writeln('  labels-cancelada: ${jsonEncode(issues.cancelledLabels)}')
        ..writeln('  labels-bug: ${jsonEncode(issues.bugLabels)}');
      if (issues.labelsByType.isNotEmpty) {
        b.writeln('  labels-por-tipo:');
        for (final e in issues.labelsByType.entries) {
          b.writeln('    ${e.key}: ${jsonEncode(e.value)}');
        }
      }
    }
    if (secretIgnore.isNotEmpty) {
      b
        ..writeln('segredos:')
        ..writeln('  ignorar:');
      for (final g in secretIgnore) {
        b.writeln('    - ${jsonEncode(g)}');
      }
    }
    if (!debts.isDefault) {
      b.writeln('debitos:');
      if (debts.debtsPath != DebtsConfig.defaultDebtsPath) {
        b.writeln('  arquivo: ${_quote(debts.debtsPath)}');
      }
      if (debts.decisionsPath != DebtsConfig.defaultDecisionsPath) {
        b.writeln('  decisoes: ${_quote(debts.decisionsPath)}');
      }
      if (!debts.remindOnRun) b.writeln('  lembrar_na_execucao: false');
    }
    if (!bugs.isDefault) {
      const d = BugsConfig();
      b.writeln('bugs:');
      if (!listEquals(bugs.ignore, d.ignore)) {
        b.writeln('  ignorar: ${jsonEncode(bugs.ignore)}');
      }
      if (bugs.tokenCap != d.tokenCap) {
        b.writeln('  teto-tokens: ${bugs.tokenCap}');
      }
      if (!listEquals(bugs.focuses, d.focuses)) {
        b.writeln(
          '  focos: ${jsonEncode([for (final f in bugs.focuses) f.key])}',
        );
      }
      if (bugs.schedule != d.schedule) {
        b.writeln('  agendar: ${bugs.schedule.key}');
      }
    }
    if (!vibe.isDefault) {
      b.writeln('vibe:');
      if (vibe.dir != VibeConfig.defaultDir) b.writeln('  pasta: ${vibe.dir}');
      if (vibe.printsCommand != null) {
        b.writeln('  prints: ${_quote(vibe.printsCommand!)}');
      }
      if (vibe.maxFiles != VibeConfig.defaultMaxFiles ||
          vibe.maxLines != VibeConfig.defaultMaxLines) {
        b
          ..writeln('  teto:')
          ..writeln('    arquivos: ${vibe.maxFiles}')
          ..writeln('    linhas: ${vibe.maxLines}');
      }
    }
    for (final line in automations.toYamlLines()) {
      b.writeln(line);
    }
    return b.toString();
  }

  static String _quote(String s) =>
      RegExp(r'^[A-Za-z0-9_./-][A-Za-z0-9 _./=-]*$').hasMatch(s) &&
          !s.endsWith(' ')
      ? s
      : '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  /// Config of the workspace at [workspacePath] (defaults when absent).
  static ProjectConfig loadSync(String workspacePath) {
    try {
      final f = File('$workspacePath/$filePath');
      return f.existsSync()
          ? ProjectConfig.parse(f.readAsStringSync())
          : const ProjectConfig();
    } catch (_) {
      return const ProjectConfig();
    }
  }

  /// Writes the file (removed when everything is the default).
  static Future<void> save(String workspacePath, ProjectConfig c) async {
    final f = File('$workspacePath/$filePath');
    if (c.isDefault) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(c.toYaml(), flush: true);
    await tmp.rename(f.path);
  }
}

/// Config of a workspace (by path). Invalidate after [ProjectConfig.save].
final projectConfigProvider = FutureProvider.family<ProjectConfig, String>(
  (ref, workspacePath) async => ProjectConfig.loadSync(workspacePath),
);
