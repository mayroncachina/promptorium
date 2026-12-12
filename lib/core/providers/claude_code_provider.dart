import '../../ui/widgets/app_icon.dart';
import '../claude/claude_args.dart';
import '../claude/claude_event.dart';
import '../claude/claude_process.dart';
import 'agent_provider.dart';
import 'capabilities.dart';

/// Claude Code CLI as an [AgentProvider] (reuses [ClaudeProcess]).
class ClaudeCodeProvider implements AgentProvider {
  ClaudeCodeProvider({this.executable = 'claude', this.starter});

  final String executable;

  /// Injected `Process.start` (tests).
  final ProcessStarter? starter;

  static const providerId = 'claude';

  /// Tools removed in the "Perguntar" mode (`--disallowedTools`, bare names
  /// remove the tool — plano 0.2). Verified on CLI 2.1.300 (plano, Fase 6):
  /// with these removed and every permission prompt auto-approved, the model
  /// could not write ("No such tool available … disabled in subagents as
  /// well"). `--permission-mode plan` alone is **not** read-only: it wrote a
  /// plan file under `~/.claude/plans` and asked for `ExitPlanMode`, whose
  /// approval leaves plan mode.
  ///
  /// `Edit`/`Write`/`NotebookEdit`/`Bash` were tested; the others are listed in
  /// `system/init.tools` of 2.1.300 and also run commands or change state
  /// (`Monitor` runs shell commands, `EnterWorktree` creates a git worktree,
  /// `Cron*`/`RemoteTrigger`/`Workflow` schedule or run work).
  static const readOnlyDisallowedTools = [
    'Edit',
    'Write',
    'NotebookEdit',
    'Bash',
    'Monitor',
    'EnterWorktree',
    'CronCreate',
    'CronDelete',
    'RemoteTrigger',
    'Workflow',
  ];

  /// Allow list of the read-only runs ("Perguntar", planner, reviewer, Gerar
  /// design; F12): with `--tools` the rest does not exist, so a new
  /// writing tool of a future CLI is not let in by default.
  static const readOnlyTools = [
    'Read',
    'Glob',
    'Grep',
    'WebFetch',
    'WebSearch',
    'TodoWrite',
  ];

  @override
  String get id => providerId;

  @override
  String get displayName => 'Claude Code';

  @override
  AppIconData get icon => AppIcons.sparkle;

  @override
  bool get enabled => true;

  @override
  List<String> get models => const [
    'inherit',
    'opus',
    'sonnet',
    'haiku',
    'fable',
  ];

  @override
  ProviderCapabilities get capabilities => ProviderCapabilities.claude;

  /// Modes that never auto-approve MCP tools ("Permitido" keeps asking).
  static bool ignoresMcpAllow(PromptMode m) =>
      m == PromptMode.ask || m == PromptMode.refine;

  /// CLI options for [o] (pure; tested): the intent plus [ClaudeExtras].
  static ClaudeOptions optionsFor(AgentStartOptions o) {
    checkExtras(providerId, o.extras);
    final e = o.claude;
    final model = o.model == null || o.model!.isEmpty || o.model == 'inherit'
        ? null
        : o.model;
    return ClaudeOptions(
      sessionId: o.sessionId,
      resumeId: o.resumeId,
      forkSession: o.forkSession,
      model: model,
      effort: o.effort,
      autocompact: e.autocompact,
      maxBudgetUsd: e.maxBudgetUsd,
      maxTurns: e.maxTurns,
      agent: e.agent,
      appendSystemPrompt: o.appendSystemPrompt,
      jsonSchema: o.jsonSchema,
      settingsFile: e.settingsFile,
      mcpConfigs: [...o.appMcpConfigs, ...e.mcpConfigs],
      agentsJson: e.agentsJson,
      permissionMode: e.permissionMode ?? permissionModeFor(o.access),
      // MCP rules (Fase 11): "Perguntar" / "Refinar" ignore "Permitido" (an
      // MCP tool may write; it keeps asking) and respect "Bloqueado".
      allowedTools: [
        if (!ignoresMcpAllow(o.mode)) ...e.mcpAllowedTools,
        ...o.appAllowedTools,
      ],
      disallowedTools: [
        if (o.mode == PromptMode.ask) ...readOnlyDisallowedTools,
        ...e.mcpDisallowedTools,
      ],
      // "Perguntar": an allow list and no MCP server of the user (F12); the
      // app's own server (SPEC-052) comes in `mcpConfigs` and stays.
      tools: o.mode == PromptMode.ask ? readOnlyTools : e.tools,
      strictMcpConfig: o.mode == PromptMode.ask || e.strictMcpConfig,
    );
  }

  /// Access → `--permission-mode` (R7): Perguntar is read-only by the tool
  /// list, Planejar = `plan`, Editar = `acceptEdits`, Refinar = `default`
  /// (each edit asks), YOLO = `bypassPermissions`.
  static ClaudePermissionMode permissionModeFor(AgentAccess a) => switch (a) {
    AgentAccess.ask || AgentAccess.refine => ClaudePermissionMode.defaultMode,
    AgentAccess.plan => ClaudePermissionMode.plan,
    AgentAccess.edit => ClaudePermissionMode.acceptEdits,
    AgentAccess.yolo => ClaudePermissionMode.skipPermissions,
    AgentAccess.levels => ClaudePermissionMode.levels,
  };

  @override
  Future<AgentRun> start(AgentStartOptions options) async {
    final p = await ClaudeProcess.start(
      optionsFor(options),
      workingDirectory: options.workingDirectory,
      executable: executable,
      starter: starter,
      environment: options.environment,
    );
    return ClaudeRun(p);
  }
}

class ClaudeRun implements ManagedAgentRun, ContextUsageRun {
  ClaudeRun(this._p);

  final ClaudeProcess _p;

  @override
  int get pid => _p.pid;

  @override
  Future<void> interrupt() async {
    await _p.stop();
  }

  @override
  Future<void> setPermissionMode(ClaudePermissionMode mode) =>
      _p.setPermissionMode(mode);

  @override
  Future<void> requestContextUsage() => _p.requestContextUsage();

  @override
  Stream<ClaudeEvent> get events => _p.events;

  @override
  Stream<String> get logs => _p.logs;

  @override
  bool get isRunning => _p.isRunning;

  @override
  Future<int> get exitCode => _p.exitCode;

  @override
  List<String> get args => _p.args;

  @override
  Future<void> send(String text, {List<ImagePart> images = const []}) =>
      _p.send(text, images: images);

  @override
  Future<void> approve(
    String requestId, {
    List<Object?>? updatedPermissions,
    Map<String, dynamic>? updatedInput,
  }) => _p.allow(
    requestId,
    updatedPermissions: updatedPermissions,
    updatedInput: updatedInput,
  );

  @override
  Future<void> deny(String requestId, String message) =>
      _p.deny(requestId, message);

  @override
  Future<int> stop({Duration timeout = const Duration(seconds: 5)}) =>
      _p.stop(timeout: timeout);
}
