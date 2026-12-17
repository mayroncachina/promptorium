import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../ui/widgets/app_icon.dart';
import '../claude/claude_args.dart';
import '../claude/claude_event.dart';
import '../claude/claude_process.dart' show ProcessStarter;
import '../permissions/action_classifier.dart' show PermissionDecision;
import '../permissions/permission_level.dart';
import '../permissions/permission_gate.dart' show providerAskKey;
import '../providers/agent_provider.dart';
import '../providers/capabilities.dart';
import '../providers/context_events.dart';
import '../providers/permission_policy.dart';
import 'codex_mcp_overrides.dart';
import 'codex_neutral.dart';
import 'codex_quota.dart' show codexRateLimitUpdates;
import 'codex_rpc.dart';
import '../fs/user_home.dart';
import '../process/platform_process.dart';

class CodexModel {
  const CodexModel(this.id, this.efforts, this.modalities);
  final String id;
  final List<String> efforts;
  final List<String> modalities;
}

class CodexProvider implements AgentProvider {
  CodexProvider({
    String executable = 'codex',
    String Function()? resolveExecutable,
    this.starter,
    this.clientVersion,
    CodexMcpLister? mcpLister,
  }) : _resolve = resolveExecutable ?? (() => executable),
       _mcpLister = mcpLister ?? defaultCodexMcpLister;

  /// `codex mcp list --json` names (SPEC-105): which servers a run may
  /// override.
  final CodexMcpLister _mcpLister;

  /// Resolved only when used: listing the provider never runs the CLI.
  final String Function() _resolve;
  String get executable => _resolve();
  final ProcessStarter? starter;

  /// The app version sent in `initialize.clientInfo` (SPEC-093 D13).
  final String? Function()? clientVersion;

  @override
  String get id => 'codex';
  @override
  String get displayName => 'Codex';
  @override
  AppIconData get icon => AppIcons.code;
  @override
  bool get enabled => true;
  @override
  List<String> get models => const ['inherit'];

  @override
  ProviderCapabilities get capabilities => ProviderCapabilities.codex;

  @override
  Future<AgentRun> start(AgentStartOptions options) async {
    validateOptions(options);
    final args = ['app-server'];
    final mcp = await _mcpArgs(options);
    args.addAll(mcp.args);
    for (final MapEntry(:key, :value)
        in options.codex.configOverrides.entries) {
      args.addAll(['-c', '$key=$value']);
    }
    // SPEC-104 R1: the project's CLAUDE.md reaches the Codex by an override
    // of this run (proved by SPEC-093 R10); nothing goes to ~/.codex nor to
    // the repository. An `AGENTS.md` still comes first (Codex order, P5).
    if (capabilities.supports(ProviderCapability.instructionsFallback) &&
        !options.codex.configOverrides.containsKey(
          codexInstructionsOverrideKey,
        )) {
      args.addAll(['-c', codexInstructionsOverride]);
    }
    final Process process;
    // SPEC-096 R15: the real App Server leads its own process group.
    // Windows: no setsid, but taskkill /T ends the tree (SPEC-128 R6).
    final group = starter == null && (Platform.isWindows || _setsidAvailable());
    try {
      process = await (starter ?? (group ? _startGroup : _start))(
        executable,
        args,
        workingDirectory: options.workingDirectory,
        environment: mcp.token == null
            ? options.environment
            : {...?options.environment, codexAppMcpTokenVar: mcp.token!},
      );
    } on ProcessException {
      throw const AgentUnavailable(
        'Codex CLI não encontrado. Instale o Codex e confira o PATH em Configurações → Provedores.',
      );
    }
    final run = CodexRun(
      CodexRpc(process, group: group),
      options,
      args: args,
      clientVersion: clientVersion?.call(),
      skillRoots: capabilities.supports(ProviderCapability.skillsExtraRoots)
          ? codexSkillRoots(
              options.workingDirectory,
              home: options.environment?['HOME'] ?? homeDirOrNull(),
            )
          : const [],
    );
    try {
      await run.open();
      return run;
    } catch (_) {
      await run.stop(timeout: const Duration(seconds: 2));
      rethrow;
    }
  }

  /// SPEC-105 R7–R9: the MCP of the run by `-c` overrides. Read-only
  /// runs turn every configured server off (fails closed when they cannot
  /// be listed); "Bloqueado" rules become `disabled_tools`; the app's
  /// server comes from its `--mcp-config` file, with its token in the
  /// environment.
  Future<({List<String> args, String? token})> _mcpArgs(
    AgentStartOptions o,
  ) async {
    final readOnly = o.access.readOnly;
    final disallowed = o.codex.mcpDisallowedTools;
    var servers = const <String>[];
    if (readOnly || disallowed.isNotEmpty) {
      try {
        servers = await _mcpLister(executable, o.workingDirectory);
      } catch (e) {
        if (readOnly) {
          throw AgentUnavailable(
            'Codex: não deu para listar os servidores MCP (codex mcp list) '
            'para desligá-los neste modo de leitura. $e',
          );
        }
      }
    }
    CodexAppMcp? app;
    for (final path in o.appMcpConfigs) {
      app ??= readAppMcpConfig(path);
    }
    return (
      args: codexMcpOverrides(
        servers: servers,
        readOnly: readOnly,
        disallowed: disallowed,
        app: app,
      ),
      token: app?.token,
    );
  }

  /// Fail closed rather than send Claude flags or silently drop a control.
  /// Extras of another provider are programming errors: the services
  /// consult [capabilities] and never build them (SPEC-094 R5, R6). The
  /// app's MCP server goes by override (SPEC-105 R7).
  static void validateOptions(AgentStartOptions o) {
    checkExtras('codex', o.extras);
    if (o.forkSession && o.resumeId == null) {
      throw const AgentUnavailable('Codex: fork exige a thread de origem.');
    }
    final raw = o.codex.compactLimit;
    if (raw != null && raw != 'auto') {
      if (!RegExp(r'^\d+[kKmM]?$').hasMatch(raw)) {
        throw const AgentUnavailable('Codex: limiar de compactação inválido.');
      }
    }
  }

  static bool _setsidAvailable() =>
      File('/usr/bin/setsid').existsSync() || File('/bin/setsid').existsSync();

  /// `setsid codex app-server …`: Dart's children are not group leaders, so
  /// `setsid` does not fork and the pid stays the App Server's. A missing
  /// executable fails here, as without `setsid`.
  static Future<Process> _startGroup(
    String exe,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    if (exe.contains('/') && !File(exe).existsSync()) {
      throw ProcessException(exe, args, 'não encontrado');
    }
    if (Platform.isWindows) {
      return _start(
        exe,
        args,
        workingDirectory: workingDirectory,
        environment: environment,
      );
    }
    return Process.start(
      'setsid',
      [exe, ...args],
      workingDirectory: workingDirectory,
      environment: environment,
    );
  }

  static Future<Process> _start(
    String exe,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    // Windows: `codex.cmd` of npm becomes `node codex.js` (SPEC-128 R3).
    final cli = cliCommand(exe, environment: environment);
    return Process.start(
      cli.executable,
      [...cli.prefix, ...args],
      workingDirectory: workingDirectory,
      environment: environment,
    );
  }
}

/// `-c` key of the instructions override (SPEC-104 R1).
const codexInstructionsOverrideKey = 'project_doc_fallback_filenames';

/// The override itself: the Codex reads `CLAUDE.md` where there is no
/// `AGENTS.md` (SPEC-093 R10).
const codexInstructionsOverride = '$codexInstructionsOverrideKey=["CLAUDE.md"]';

/// `<cwd>/.claude/skills` and `~/.claude/skills`, the ones that exist
/// (SPEC-104 R6).
List<String> codexSkillRoots(String? cwd, {String? home}) => [
  for (final base in [cwd, home])
    if (base != null &&
        base.isNotEmpty &&
        _dirExists('$base/.claude/skills'))
      '$base/.claude/skills',
];

/// A folder that exists; a name the system refuses (`<` on Windows) is not.
bool _dirExists(String path) {
  try {
    return Directory(path).existsSync();
  } on FileSystemException {
    return false;
  }
}

/// [sources] relative to [cwd] when inside it (`CLAUDE.md`,
/// `packages/api/AGENTS.md`); others stay absolute.
List<String> relativeInstructionSources(List<String> sources, String? cwd) {
  if (cwd == null || cwd.isEmpty) return sources;
  if (localPath().isAbsolute(cwd) && !cwd.startsWith('/')) {
    return [for (final s in sources) relativeOrSelf(cwd, s)];
  }
  final base = cwd.endsWith('/') ? cwd : '$cwd/';
  return [
    for (final s in sources) s.startsWith(base) ? s.substring(base.length) : s,
  ];
}

/// The App Server persists threads; local ids are never passed as Codex ids.
class CodexRun implements ManagedAgentRun, RefusalReasonRun {
  CodexRun(
    this.rpc,
    this.options, {
    required this.args,
    this.clientVersion,
    this.skillRoots = const [],
  }) {
    _sub = rpc.messages.stream.listen(
      _message,
      onDone: () {
        unawaited(_events.close());
      },
    );
  }
  final CodexRpc rpc;
  final AgentStartOptions options;

  /// Version of the app in `clientInfo` (null in tests = `0.0.0`).
  final String? clientVersion;

  /// Skill folders of the Claude handed to this App Server by
  /// `skills/extraRoots/set` before the first turn (SPEC-104 R6).
  final List<String> skillRoots;

  /// Instruction files the App Server loaded, as `thread/start` /
  /// `thread/resume` reported (`instructionSources`, SPEC-104 R2): the
  /// proof, relative to the working directory when inside it. Null = the
  /// server did not report it.
  List<String>? instructionSources;

  /// Whether `skills/extraRoots/set` was accepted by this App Server.
  bool skillRootsApplied = false;
  @override
  final List<String> args;
  late final StreamSubscription<Map<String, dynamic>> _sub;
  final _events = StreamController<ClaudeEvent>();
  final _pending = <String, (Object, String, Map<String, dynamic>)>{};
  final _texts = <String, StringBuffer>{};
  final _finishedItems = <String>{};
  final _startedTools = <String>{};
  final _models = <CodexModel>[];

  /// `fileChange` items seen in this turn, by id: the approval request
  /// does not carry the changes (SPEC-093 D5).
  final _fileItems = <String, Map<String, dynamic>>{};

  /// SPEC-103 P2: the block rules applied to command approvals while the
  /// app's hooks are not active; returns the rule that refuses the
  /// command, or null. A refused command never reaches the person.
  String? Function(Map<String, dynamic> params)? commandFilter;

  /// SPEC-118 R6, R8: in "Por níveis", the level of each approval request
  /// (`Bash` with the command, `Edit` with the files). Under `untrusted`
  /// every command asks (T1), so AUTO and HUMAN ONLY are resolved here,
  /// without a card, a row or a notification: AUTO is accepted, HUMAN ONLY
  /// declined with the reason by `turn/steer` (D10). ASK and an edit whose
  /// files are not known yet reach the app as before. Null = every request
  /// reaches the app.
  Future<PermissionDecision> Function(
    String toolName,
    Map<String, dynamic> input,
  )?
  levelGate;

  /// "Interromper" was asked: the turn ends as interrupted by the person
  /// (SPEC-096 P3).
  bool _interruptAsked = false;
  String? _thread;
  String? _turn;
  bool _busy = false;
  bool _stopping = false;
  String _answer = '';
  Map<String, dynamic> _lastUsage = const {};
  Map<String, dynamic> _baselineUsage = const {};
  Map<String, dynamic> _totalUsage = const {};

  /// SPEC-110: the conversation went back, and the totals of the thread with
  /// it: the next turn counts from its own first call.
  bool _rebaseline = false;

  /// The conversation of this thread went back (`thread/revert`).
  void conversationReverted() => _rebaseline = true;
  ClaudePermissionMode? _permissionMode;

  /// Model of the thread (for the context readings, SPEC-095 R3).
  String? _model;

  /// A `contextCompaction` item running: its id, and the size the App
  /// Server reported meanwhile (the post-compaction size, R4).
  String? _compacting;
  int? _compactedTokens;

  /// "Compactar agora" (`thread/compact/start`, SPEC-107 R8) is running as
  /// its own turn: its `turn/completed` ends it with a `result` that is not
  /// a work turn (`num_turns: 0`, as the Claude `/compact`).
  bool _compactTurn = false;

  /// Turns whose compaction was already marked (R7), by the
  /// `contextCompaction` item or by the deprecated `thread/compacted`: the
  /// two never mark the same turn twice.
  final _itemCompactedTurns = <String>{};
  final _notifiedCompactedTurns = <String>{};

  @override
  Stream<ClaudeEvent> get events => _events.stream;
  @override
  Stream<String> get logs => rpc.logs.stream;
  @override
  bool get isRunning => !rpc.exited;
  @override
  Future<int> get exitCode => rpc.exitCode;
  @override
  int get pid => rpc.process.pid;

  void _emit(Map<String, dynamic> json) {
    if (_events.isClosed) return;
    _events.add(ClaudeEvent.fromJson(_clean(json)));
  }

  // Scrub before persistence; never store raw App Server authentication.
  Map<String, dynamic> _clean(Map<String, dynamic> json) =>
      CodexRpc.redactJson({
        ...json,
        'provider': 'codex',
        'session_id': _thread,
        if (_turn != null) 'turn_id': _turn,
      }) as Map<String, dynamic>;

  /// A file change: stored with the diff cut to the limit (R12), the whole
  /// diff kept in the live event.
  void _emitFile(Map<String, dynamic> json, String? diff) {
    if (_events.isClosed) return;
    final full = diff == null ? null : CodexRpc.redact(diff);
    final clean = _clean(json);
    if (full != null) {
      final cut = NeutralLimits.cut(full);
      clean['diff'] = cut.text;
      if (cut.cut > 0) clean['diff_cut'] = cut.cut;
    }
    _events.add(FileChangeEvent.live(clean, full));
  }

  bool get _readOnly => _access != null
      ? _access == AgentAccess.ask || _access == AgentAccess.plan
      : options.mode == PromptMode.ask ||
            options.mode == PromptMode.plan ||
            _permissionMode == ClaudePermissionMode.plan;

  /// Access chosen with the turn stopped (SPEC-096 R14): the Codex takes
  /// a policy per `turn/start`, so the next turn uses it.
  AgentAccess? _access;

  AgentAccess get access => _access ?? options.access;

  ({String sandbox, String approval}) get _policy => codexAccessPolicy(
    _readOnly ? AgentAccess.ask : access,
    extras: options.codex,
  );
  String get _sandbox => _policy.sandbox;
  String get _approval => _policy.approval;

  Future<void> open() async {
    _permissionMode = options.access.legacyMode;
    final init = await rpc.request('initialize', {
      'clientInfo': {
        'name': 'promptorium',
        'title': 'Promptorium',
        'version': clientVersion ?? '0.0.0',
      },
    });
    await rpc.write({'method': 'initialized', 'params': <String, dynamic>{}});
    final account = await rpc.request('account/read', {});
    if (account['requiresOpenaiAuth'] == true && account['account'] == null) {
      throw const AgentUnavailable(
        'Codex sem autenticação. Execute `codex login` e tente novamente.',
      );
    }
    String? cursor;
    final seen = <String>{};
    do {
      final catalog = await rpc.request('model/list', {
        'limit': 100,
        'cursor': ?cursor,
      });
      for (final m in catalog['data'] as List? ?? const []) {
        if (m is! Map) continue;
        _models.add(
          CodexModel(
            '${m['id']}',
            [
              for (final e
                  in m['supportedReasoningEfforts'] as List? ?? const [])
                if (e is Map && e['reasoningEffort'] is String)
                  e['reasoningEffort'] as String,
            ],
            [
              for (final v in m['inputModalities'] as List? ?? const ['text'])
                '$v',
            ],
          ),
        );
      }
      cursor = catalog['nextCursor'] as String?;
      if (cursor != null && !seen.add(cursor)) {
        throw const AgentUnavailable(
          'Codex: paginação inválida do catálogo de modelos.',
        );
      }
    } while (cursor != null);
    final requested = options.model;
    if (requested != null &&
        requested != 'inherit' &&
        !_models.any((m) => m.id == requested)) {
      throw AgentUnavailable(
        'Modelo Codex indisponível: $requested. Escolha o padrão do CLI ou atualize o catálogo.',
      );
    }
    // SPEC-104 R6: the Claude's skills, without copy nor link; the roots
    // live only in this App Server. A refusal never blocks the run.
    if (skillRoots.isNotEmpty) {
      try {
        await rpc.request('skills/extraRoots/set', {'extraRoots': skillRoots});
        skillRootsApplied = true;
      } catch (_) {
        skillRootsApplied = false;
      }
    }
    final config = <String, dynamic>{};
    if (_sentCompactLimit case final limit?) {
      config['model_auto_compact_token_limit'] = limit;
    }
    // Read before the thread, so `thread/start` stays the last request of
    // the opening; emitted after the init.
    final agentConfig = await _readConfig();
    final resume = options.resumeId;
    // SPEC-093 D1, SPEC-096 R10: the thread always opens `read-only` +
    // `never` — a writable sandbox on `thread/*` makes the App Server save
    // trust in ~/.codex/config.toml. The real policy goes on each
    // `turn/start`.
    final result = await rpc.request(
      resume == null
          ? 'thread/start'
          : options.forkSession
          ? 'thread/fork'
          : 'thread/resume',
      {
        'threadId': ?resume,
        if (resume != null) 'excludeTurns': true,
        'cwd': options.workingDirectory,
        'sandbox': codexThreadSandbox,
        'approvalPolicy': codexThreadApproval,
        if (requested != null && requested != 'inherit') 'model': requested,
        if (options.appendSystemPrompt != null)
          'developerInstructions': options.appendSystemPrompt,
        if (config.isNotEmpty) 'config': config,
      },
    );
    final thread = result['thread'];
    _thread = thread is Map ? thread['id'] as String? : null;
    if (_thread == null || _thread!.isEmpty) {
      throw const AgentUnavailable(
        'Codex não devolveu o identificador da thread.',
      );
    }
    final sources = result['instructionSources'];
    instructionSources = sources is List
        ? relativeInstructionSources([
            for (final s in sources) '$s',
          ], options.workingDirectory)
        : null;
    final model = '${result['model'] ?? requested ?? 'inherit'}';
    _model = model == 'inherit' ? null : model;
    final effort = options.effort;
    final selected = _models.where((m) => m.id == model).firstOrNull;
    if (effort != null &&
        effort != 'default' &&
        (selected == null || !selected.efforts.contains(effort))) {
      throw AgentUnavailable(
        'Esforço Codex indisponível para $model: $effort.',
      );
    }
    _emit({
      'type': 'system',
      'subtype': 'init',
      'model': model,
      'cwd': options.workingDirectory,
      'permissionMode': _readOnly
          ? 'plan'
          : _permissionMode?.cliValue ?? options.mode.name,
      // Perguntar and Planejar share the sandbox but keep their names.
      'permission_label': codexAccessLabel(access),
      'sandbox': _sandbox,
      'approvalPolicy': _approval,
      if (_sandbox == 'workspace-write' &&
          options.codex.writableRoots.isNotEmpty)
        'writableRoots': options.codex.writableRoots,
      'codex_version': init['userAgent'],
      'instruction_sources': ?instructionSources,
      'models': [
        for (final m in _models)
          {'id': m.id, 'efforts': m.efforts, 'modalities': m.modalities},
      ],
    });
    // SPEC-107 R10: what the App Server says it loaded (AGENTS.md, the
    // CLAUDE.md fallback of SPEC-104), as proof of loading.
    // [instructionSources] (SPEC-104) keeps them relative; the event keeps
    // what the server sent, with the cwd to show them.
    if (sources is List) {
      final loaded = [
        for (final s in sources)
          if (s is String && s.isNotEmpty) s,
      ];
      if (loaded.isNotEmpty) {
        _emit(
          ContextAppEvents.instructionsEvent(
            provider: 'codex',
            sources: loaded,
            cwd: options.workingDirectory,
          ),
        );
      }
    }
    if (agentConfig != null) _emit(agentConfig);
  }

  /// SPEC-107 R6, P2: the compaction limit (and its scope) in effect for
  /// this directory, from `config/read` (no model call). Best effort: a
  /// missing answer leaves the value the app sent. The app's own limit
  /// goes as a thread override, which the config layers do not see: then
  /// the sent value is the effective one and only the scope is used.
  Future<Map<String, dynamic>?> _readConfig() async {
    try {
      final r = await rpc
          .request('config/read', {'cwd': options.workingDirectory})
          .timeout(const Duration(seconds: 3));
      final config = r['config'];
      if (config is! Map) return null;
      final limit = _sentCompactLimit == null
          ? config['model_auto_compact_token_limit']
          : null;
      final scope = config['model_auto_compact_token_limit_scope'];
      if (limit is! num && scope is! String) return null;
      return ContextAppEvents.agentConfigEvent(
        provider: 'codex',
        autocompactLimit: limit is num ? limit.toInt() : null,
        autocompactScope: scope is String ? scope : null,
      );
    } catch (_) {
      // Older App Servers or a slow answer: the panel shows the sent value.
      return null;
    }
  }

  /// `model_auto_compact_token_limit` the app sends (null = the agent's
  /// default).
  int? get _sentCompactLimit {
    final compact = options.codex.compactLimit;
    if (compact == null || compact == 'auto') return null;
    final unit = compact.toLowerCase();
    final mult = unit.endsWith('k')
        ? 1000
        : unit.endsWith('m')
        ? 1000000
        : 1;
    return int.parse(unit.replaceAll(RegExp('[km]'), '')) * mult;
  }

  /// "Compactar agora" (SPEC-107 R8): `thread/compact/start` once, with
  /// the thread idle. The compaction runs as a turn (SPEC-093 R14) and
  /// ends with a `result` of `num_turns: 0`. Never a "resuma" prompt, and
  /// no focus: the App Server takes none (R9).
  Future<void> compactNow() async {
    if (_busy) {
      throw const AgentUnavailable(
        'Espere a resposta atual: compactar só com o agente ocioso.',
      );
    }
    _busy = true;
    _compactTurn = true;
    _interruptAsked = false;
    _answer = '';
    _lastUsage = const {};
    _baselineUsage = _totalUsage;
    try {
      await rpc.request('thread/compact/start', {'threadId': _thread});
    } catch (_) {
      _busy = false;
      _compactTurn = false;
      rethrow;
    }
  }

  /// Model of the thread (null = not reported).
  String? get model => _model;

  /// The selected model takes images (the `image` modality); else the
  /// app sends pictures as files (SPEC-051 R8).
  bool get supportsImages =>
      _models
          .where((m) => m.id == (_model ?? options.model))
          .firstOrNull
          ?.modalities
          .contains('image') ??
      false;

  /// `UserInput` of a message: text plus images as data URLs (SPEC-093
  /// R11 proved both data URL and `localImage`).
  static List<Map<String, dynamic>> _input(
    String text,
    List<ImagePart> images,
  ) => [
    {'type': 'text', 'text': text},
    for (final image in images)
      {
        'type': 'image',
        'url': 'data:${image.mediaType};base64,${image.base64}',
      },
  ];

  /// The turn's sandbox policy (SPEC-096 R10): `workspaceWrite` carries the
  /// writable roots (the worktree's slice of the git common dir).
  Map<String, dynamic> get _sandboxPolicy => switch (_sandbox) {
    'danger-full-access' => {'type': 'dangerFullAccess'},
    'read-only' => {'type': 'readOnly'},
    _ => {
      'type': 'workspaceWrite',
      if (options.codex.writableRoots.isNotEmpty)
        'writableRoots': options.codex.writableRoots,
    },
  };

  /// Whether a message sent now goes into the running turn (`turn/steer`).
  bool get steering => _busy && _turn != null;

  @override
  Future<void> send(String text, {List<ImagePart> images = const []}) async {
    if (images.isNotEmpty) {
      // The thread's model (the CLI default when `inherit`, SPEC-100 R6).
      final model = _model ?? options.model;
      final selected = _models.where((m) => m.id == model).firstOrNull;
      if (selected == null || !selected.modalities.contains('image')) {
        throw const AgentUnavailable(
          'Selecione um modelo Codex com suporte confirmado a imagens.',
        );
      }
    }
    if (_busy) {
      // SPEC-096 R7: a message during the turn directs it (`turn/steer`,
      // proved by SPEC-093 R13); before the turn has an id, it waits.
      final turn = _turn;
      if (turn == null) {
        throw const AgentUnavailable(
          'Codex já está respondendo. Aguarde ou interrompa o turno.',
        );
      }
      await rpc.request('turn/steer', {
        'threadId': _thread,
        'expectedTurnId': turn,
        'input': _input(text, images),
      });
      return;
    }
    _busy = true;
    _interruptAsked = false;
    _answer = '';
    _texts.clear();
    _finishedItems.clear();
    _startedTools.clear();
    _fileItems.clear();
    _lastUsage = const {};
    _baselineUsage = _totalUsage;
    try {
      final r = await rpc.request('turn/start', {
        'threadId': _thread,
        'approvalPolicy': _approval,
        'sandboxPolicy': _sandboxPolicy,
        'input': _input(text, images),
        if (options.effort != null && options.effort != 'default')
          'effort': options.effort,
        if (options.jsonSchema != null)
          'outputSchema': jsonDecode(options.jsonSchema!),
      });
      if (_busy) _turn ??= (r['turn'] as Map?)?['id'] as String?;
    } catch (_) {
      _busy = false;
      rethrow;
    }
  }

  void _message(Map<String, dynamic> m) {
    final p = m['params'] is Map<String, dynamic>
        ? m['params'] as Map<String, dynamic>
        : <String, dynamic>{};
    if (p['threadId'] != null && p['threadId'] != _thread) return;
    // SPEC-110: the copy of the conversation made by `thread/fork` in this
    // connection announces itself (`thread/started`): not this run's.
    if (_thread != null && p['thread'] is Map) {
      final other = (p['thread'] as Map)['id'];
      if (other != null && other != _thread) return;
    }
    final method = m['method'];
    if (m['id'] != null) {
      _request(m['id']!, '$method', p);
      return;
    }
    switch (method) {
      case 'turn/started':
        _turn = (p['turn'] as Map?)?['id'] as String?;
        // SPEC-110 R6: the turn's id right after its message.
        if (_turn != null) {
          _emit({'type': 'system', 'subtype': codexTurnStartedSubtype});
        }
      case 'turn/plan/updated':
        final plan = codexTurnPlan(p);
        if (plan != null) _emit(plan);
      case 'item/agentMessage/delta':
        final id = '${p['itemId']}';
        final text = '${p['delta'] ?? ''}';
        _texts.putIfAbsent(id, StringBuffer.new).write(text);
        _emit({
          'type': 'stream_event',
          'item_id': id,
          'event': {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'text_delta', 'text': text},
          },
        });
      case 'item/started':
      case 'item/completed':
        if (p['item'] is Map<String, dynamic>) {
          _item(
            p['item'] as Map<String, dynamic>,
            complete: method == 'item/completed',
          );
        }
      case 'thread/tokenUsage/updated':
        // SPEC-095 R4: `last` is the context; during a compaction it is the
        // new size (`inputTokens = 0`), reported on the compaction event.
        final ctx = codexContextUsage(p, model: _model);
        if (_compacting != null) {
          _compactedTokens = ctx?['tokens'] as int?;
        } else if (ctx != null) {
          _emit(ctx);
        }
        final usage = p['tokenUsage'] as Map?;
        _totalUsage = Map<String, dynamic>.from(usage?['total'] as Map? ?? {});
        if (_rebaseline && usage?['last'] is Map) {
          _rebaseline = false;
          final call = usage!['last'] as Map;
          _baselineUsage = {
            for (final MapEntry(:key, :value) in _totalUsage.entries)
              if (value is num) key: value - (call[key] as num? ?? 0),
          };
        }
        _lastUsage = {
          for (final k in [
            'inputTokens',
            'outputTokens',
            'cachedInputTokens',
            'cacheWriteInputTokens',
            'reasoningOutputTokens',
          ])
            k:
                ((_totalUsage[k] as num? ?? 0) -
                        (_baselineUsage[k] as num? ?? 0))
                    .clamp(0, 1 << 62),
        };
      case 'mcpServer/startupStatus/updated':
        // SPEC-105 R11: the footer counts the Codex servers.
        codexMcpStartupUpdates.add(p);
      case 'account/rateLimits/updated':
        // R5, P5: passed on, never stored (the session drops it); the quota
        // store merges it into the last reading (SPEC-097 R2).
        final quota = codexQuota(p);
        if (quota != null) _emit(quota);
        codexRateLimitUpdates.add(p);
      case 'thread/compacted':
        // Deprecated in 0.170 (the `contextCompaction` item replaced it):
        // only a fallback, once per turn (SPEC-107 R7).
        final turnId = '${p['turnId'] ?? _turn ?? ''}';
        if (_compacting != null ||
            _itemCompactedTurns.contains(turnId) ||
            !_notifiedCompactedTurns.add(turnId)) {
          return;
        }
        _emit(
          CompactionEvent.toJson(
            provider: 'codex',
            phase: CompactionEventPhase.completed,
            trigger: _compactTurn ? 'manual' : 'auto',
            key: 'compacted:$turnId',
          ),
        );
      case 'model/rerouted':
        // SPEC-107 R12: the service chose another model for the turn.
        final to = p['toModel'];
        if (to is String && to.isNotEmpty) {
          _modelChanged(
            to,
            ContextAppEvents.rerouted,
            from: p['fromModel'] as String?,
          );
        }
      case 'thread/settings/updated':
        final settings = p['threadSettings'];
        final to = settings is Map ? settings['model'] : null;
        if (to is String && to.isNotEmpty && to != _model) {
          _modelChanged(to, ContextAppEvents.settings);
        }
      case 'serverRequest/resolved':
        _cancel('codex-${p['requestId']}');
      case 'turn/completed':
        final turn = p['turn'] as Map? ?? const {};
        if (!_busy) return;
        _busy = false;
        _clearPending();
        final ok = turn['status'] == 'completed';
        if (_compacting case final id?) {
          // The turn ended before the compaction item did.
          _finishedItems.add(id);
          if (ok) _itemCompactedTurns.add(_turn ?? '');
          _emit(
            CompactionEvent.toJson(
              provider: 'codex',
              phase: ok
                  ? CompactionEventPhase.completed
                  : CompactionEventPhase.failed,
              trigger: _compactTurn ? 'manual' : 'auto',
              postTokens: _compactedTokens,
              key: id,
              error: ok ? null : _turnError(turn['error']),
            ),
          );
          _compacting = null;
        }
        final compactTurn = _compactTurn;
        _compactTurn = false;
        final cached = _lastUsage['cachedInputTokens'] as num? ?? 0;
        final input = _lastUsage['inputTokens'] as num? ?? 0;
        _emit({
          'type': 'result',
          'subtype': ok
              ? 'success'
              : turn['status'] == 'interrupted'
              ? 'interrupted'
              : 'error_during_execution',
          'is_error': !ok && turn['status'] != 'interrupted',
          if (turn['status'] == 'interrupted')
            'interrupt_reason': _interruptAsked ? 'user' : 'agent',
          'result': _answer,
          // SPEC-108 R7: the turn's own time, when the server tells it.
          if (turn['durationMs'] is num)
            'duration_ms': (turn['durationMs'] as num).toInt(),
          'cost_available': false,
          // "Compactar agora" is not a work turn (SPEC-087 R9).
          'num_turns': compactTurn ? 0 : 1,
          'usage': {
            'input_tokens': (input - cached).clamp(0, 1 << 62),
            'cache_read_input_tokens': cached,
            'output_tokens': _lastUsage['outputTokens'] ?? 0,
            // Part of the output (SPEC-097 R8).
            'reasoning_output_tokens': _lastUsage['reasoningOutputTokens'] ?? 0,
          },
          if (turn['error'] != null) 'error': turn['error'],
        });
        _turn = null;
      case 'hook/started':
      case 'hook/completed':
        // SPEC-103 R6: which hook ran and how it ended; the details of the
        // app's hooks come from its hooks.log.
        final run = p['run'] as Map? ?? const {};
        _emit({
          'type': 'system',
          'subtype': 'codex_hook',
          'method': method,
          'hook': {
            for (final k in [
              'id',
              'eventName',
              'status',
              'source',
              'sourcePath',
              'statusMessage',
            ])
              if (run[k] != null) k: run[k],
            'entries': [
              for (final e in run['entries'] as List? ?? const [])
                if (e is Map) {'kind': e['kind'], 'text': e['text']},
            ],
          },
        });
      case 'error':
        if (p['willRetry'] != true) {
          _emit({'type': 'system', 'subtype': 'error', 'error': p['error']});
        }
      default:
        // Keep only the method, never raw authentication or unknown payloads.
        _emit({
          'type': 'system',
          'subtype': 'codex_notification',
          'method': method,
        });
    }
  }

  void _item(Map<String, dynamic> item, {required bool complete}) {
    final id = '${item['id']}';
    final type = item['type'];
    if (type == 'agentMessage') {
      if (!complete || !_finishedItems.add(id)) return;
      final text = '${item['text'] ?? _texts[id] ?? ''}';
      _answer = text;
      _emit({
        'type': 'assistant',
        'item_id': id,
        'message': {
          'id': id,
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      });
      return;
    }
    // SPEC-095 R7: files, commands and compactions in the neutral
    // vocabulary; no more `Edit` / `Bash` pretending to be Claude.
    switch (type) {
      case 'fileChange':
        _fileItems[id] = item;
        _fileChange(id, item, complete: complete);
        return;
      case 'commandExecution':
        if (complete ? _finishedItems.add(id) : _startedTools.add(id)) {
          _emit(codexCommand(item));
        }
        return;
      case 'contextCompaction':
        _compaction(id, complete: complete);
        return;
    }
    // SPEC-110 R1: the reasoning the App Server sends as text is a step of
    // the conversation (empty in most models: nothing to show).
    if (type == 'reasoning' && complete) {
      final text = codexReasoningText(item);
      if (text != null && _finishedItems.add(id)) {
        _emit({
          'type': 'assistant',
          'item_id': id,
          'message': {
            'id': id,
            'role': 'assistant',
            'content': [
              {'type': 'thinking', 'thinking': text},
            ],
          },
        });
      }
      return;
    }
    if (codexSilentItems.contains(type)) return;
    final name = switch (type) {
      'mcpToolCall' => 'mcp__${item['server']}__${item['tool']}',
      'webSearch' => 'WebSearch',
      'collabAgentToolCall' => 'Agent',
      _ => null,
    };
    if (name == null) {
      // R6: an item without translation is shown collapsed, not dropped.
      if (complete && _finishedItems.add(id)) _emit(codexOtherItem(item));
      return;
    }
    if (_startedTools.add(id)) {
      _emit({
        'type': 'assistant',
        'item_id': id,
        'message': {
          'id': id,
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': id,
              'name': name,
              'input': {
                if (item['query'] != null) 'query': item['query'],
                if (item['arguments'] != null) 'arguments': item['arguments'],
                if (item['prompt'] != null) 'prompt': item['prompt'],
                // SPEC-107 R12: the subagent's own threads (separate
                // contexts, never measured in the main one).
                if (item['receiverThreadIds'] is List)
                  'threads': item['receiverThreadIds'],
              },
            },
          ],
        },
      });
    }
    if (complete && _finishedItems.add(id)) {
      _emit({
        'type': 'user',
        'item_id': id,
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': id,
              'content': item['result'] ?? item['status'],
              'is_error':
                  item['status'] == 'failed' ||
                  item['status'] == 'declined' ||
                  (item['exitCode'] != null && item['exitCode'] != 0),
            },
          ],
        },
      });
    }
  }

  /// One [FileChangeEvent] per entry of `changes[]` (R1), when the item
  /// starts (proposed) and when it ends.
  void _fileChange(
    String id,
    Map<String, dynamic> item, {
    required bool complete,
  }) {
    if (!(complete ? _finishedItems.add(id) : _startedTools.add(id))) return;
    final changes = item['changes'] as List? ?? const [];
    for (var i = 0; i < changes.length; i++) {
      final c = changes[i];
      if (c is! Map<String, dynamic>) continue;
      final f = codexFileChange(
        c,
        toolUseId: id,
        index: i,
        status: item['status'],
      );
      _emitFile(f.json, f.diff);
    }
  }

  /// `contextCompaction` (R4): started, then completed with the new size
  /// when the App Server reported it meanwhile. The reading stays "aguardando
  /// medição" until the next `tokenUsage`.
  void _compaction(String id, {required bool complete}) {
    if (!complete) {
      if (!_startedTools.add(id)) return;
      _compacting = id;
      _compactedTokens = null;
      _emit(
        CompactionEvent.toJson(
          provider: 'codex',
          phase: CompactionEventPhase.started,
          trigger: _compactTurn ? 'manual' : 'auto',
          key: id,
        ),
      );
      return;
    }
    if (!_finishedItems.add(id)) return;
    // R7: the deprecated `thread/compacted` of this turn came first.
    if (_notifiedCompactedTurns.contains(_turn)) {
      _compacting = null;
      _compactedTokens = null;
      return;
    }
    _itemCompactedTurns.add(_turn ?? id);
    _emit(
      CompactionEvent.toJson(
        provider: 'codex',
        phase: CompactionEventPhase.completed,
        trigger: _compactTurn ? 'manual' : 'auto',
        postTokens: _compactedTokens,
        key: id,
      ),
    );
    _compacting = null;
    _compactedTokens = null;
  }

  /// A model change of the thread (R12): the next readings carry the new
  /// model, and the marker invalidates the capacity of the old one.
  void _modelChanged(String to, String reason, {String? from}) {
    final old = from ?? _model;
    _model = to;
    if (old == to) return;
    _emit(
      ContextAppEvents.modelChangeEvent(
        provider: 'codex',
        from: old,
        to: to,
        reason: reason,
      ),
    );
  }

  static String? _turnError(Object? error) => switch (error) {
    {'message': final String m} => m,
    final String m => m,
    _ => null,
  };

  void _request(Object id, String method, Map<String, dynamic> p) {
    final question = method == 'item/tool/requestUserInput';
    final command = method == 'item/commandExecution/requestApproval';
    final file = method == 'item/fileChange/requestApproval';
    final permissions = method == 'item/permissions/requestApproval';
    final approval = command || file || permissions;
    if (!question && !approval) {
      unawaited(
        rpc.write({
          'id': id,
          'error': {
            'code': -32601,
            'message': 'Solicitação não suportada pelo Promptorium.',
          },
        }),
      );
      return;
    }
    if (_readOnly && approval) {
      unawaited(
        rpc.write({
          'id': id,
          'result': permissions
              ? {'permissions': <String, dynamic>{}, 'scope': 'turn'}
              : {'decision': 'decline'},
        }),
      );
      return;
    }
    if ((command || file) &&
        levelGate != null &&
        access == AgentAccess.levels) {
      unawaited(_gate(id, method, p, command: command));
      return;
    }
    _ask(id, method, p);
  }

  /// [levelGate] of one request; ASK, CHECKED (the app calls the
  /// conferente, SPEC-126 R3) or a failed gate becomes the request to the
  /// app, marked as already decided ([providerAskKey]).
  Future<void> _gate(
    Object id,
    String method,
    Map<String, dynamic> p, {
    required bool command,
  }) async {
    final item = command ? null : _fileItems['${p['itemId']}'];
    // The edit's files come in its `item/started`: without them the safe
    // answer is ASK (T1).
    if (command || item != null) {
      PermissionDecision? d;
      try {
        d = await levelGate!(
          command ? 'Bash' : 'Edit',
          command
              ? {'command': '${p['command'] ?? ''}'}
              : codexFileApprovalInput(p, item),
        );
      } catch (_) {
        d = null;
      }
      if (d?.level == PermissionLevel.auto) {
        await rpc.write({
          'id': id,
          'result': {'decision': 'accept'},
        });
        return;
      }
      if (d != null && d.level == PermissionLevel.humanOnly) {
        await rpc.write({
          'id': id,
          'result': {'decision': 'decline'},
        });
        _emit({
          'type': 'system',
          'subtype': codexLevelRefusedSubtype,
          'command': command ? p['command'] : null,
          'decision': d.toJson(),
          'tool_use_id': p['itemId'],
        });
        // The decline carries no text (T1): the reason goes into the turn.
        await steerReason(d.message!);
        return;
      }
    }
    _ask(id, method, p, decidedAsk: true);
  }

  /// D10: [text] into the running turn (`turn/steer`), so the agent knows
  /// why and stops. A turn already over keeps only the timeline note.
  @override
  Future<void> deliverRefusalReason(String text) => steerReason(text);

  Future<void> steerReason(String text) async {
    final turn = _turn;
    if (!_busy || turn == null) return;
    try {
      await rpc.request('turn/steer', {
        'threadId': _thread,
        'expectedTurnId': turn,
        'input': _input(text, const []),
      });
    } catch (_) {}
  }

  void _ask(
    Object id,
    String method,
    Map<String, dynamic> p, {
    bool decidedAsk = false,
  }) {
    final question = method == 'item/tool/requestUserInput';
    final command = method == 'item/commandExecution/requestApproval';
    final file = method == 'item/fileChange/requestApproval';
    final permissions = method == 'item/permissions/requestApproval';
    if (command && commandFilter != null) {
      final rule = commandFilter!(p);
      if (rule != null) {
        unawaited(
          rpc.write({
            'id': id,
            'result': {'decision': 'decline'},
          }),
        );
        _emit({
          'type': 'system',
          'subtype': 'codex_hook_refused',
          'command': p['command'],
          'rule': rule,
          'tool_use_id': p['itemId'],
        });
        return;
      }
    }
    final key = 'codex-$id';
    _pending[key] = (id, method, p);
    _emit({
      'type': 'control_request',
      'request_id': key,
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': question
            ? 'AskUserQuestion'
            : command
            ? 'Bash'
            : permissions
            ? codexPermissionsTool
            : 'Edit',
        'tool_use_id': p['itemId'],
        'description': permissions ? codexPermissionsSummary(p) : p['reason'],
        'input': question
            ? {'questions': p['questions']}
            : file
            ? codexFileApprovalInput(p, _fileItems['${p['itemId']}'])
            : p,
        // SPEC-096 R6: "Aprovar nesta conversa" = `acceptForSession`, only
        // where the App Server offers it (never under `untrusted`, never
        // for permissions, which are granted for the turn only).
        'permission_suggestions': [
          if (!permissions && codexOffersSession(p)) codexSessionSuggestion,
        ],
        providerAskKey: ?(decidedAsk ? true : null),
      },
    });
  }

  void _cancel(String key) {
    if (_pending.remove(key) != null) {
      _emit({'type': 'control_cancel_request', 'request_id': key});
    }
  }

  void _clearPending() {
    for (final key in _pending.keys.toList()) {
      _cancel(key);
    }
  }

  @override
  Future<void> approve(
    String requestId, {
    List<Object?>? updatedPermissions,
    Map<String, dynamic>? updatedInput,
  }) async {
    final p = _pending[requestId];
    if (p == null) {
      throw const AgentUnavailable('A solicitação Codex já foi resolvida.');
    }
    var decision = 'accept';
    if (updatedPermissions != null) {
      // Only "Aprovar nesta conversa" (acceptForSession); nothing that
      // writes in the global (no execpolicy amendment, SPEC-093 D6).
      final session = updatedPermissions.any(
        (s) => s is Map && s['type'] == codexSessionSuggestion['type'],
      );
      if (!session || !codexOffersSession(p.$3)) {
        throw const AgentUnavailable(
          'Codex: persistência dessa permissão ainda não validada.',
        );
      }
      decision = 'acceptForSession';
    }
    final question = p.$2 == 'item/tool/requestUserInput';
    final permissions = p.$2 == 'item/permissions/requestApproval';
    final answers = <String, dynamic>{};
    if (question) {
      final input = updatedInput?['answers'] as Map? ?? const {};
      for (final q in p.$3['questions'] as List? ?? const []) {
        if (q is! Map) continue;
        final answer = input[q['id']] ?? input[q['question']];
        if (answer == null) {
          throw const AgentUnavailable('Responda todas as perguntas do Codex.');
        }
        answers['${q['id']}'] = {
          'answers': answer is List ? answer : ['$answer'],
        };
      }
    }
    await rpc.write({
      'id': p.$1,
      'result': question
          ? {'answers': answers}
          : permissions
          // R6: what was asked, for this turn only.
          ? {
              'permissions': {
                for (final k in ['fileSystem', 'network'])
                  if ((p.$3['permissions'] as Map?)?[k] != null)
                    k: (p.$3['permissions'] as Map)[k],
              },
              'scope': 'turn',
            }
          : {'decision': decision},
    });
    _cancel(requestId);
  }

  @override
  Future<void> deny(String requestId, String message) async {
    final p = _pending[requestId];
    if (p == null) return;
    await rpc.write({
      'id': p.$1,
      'result': switch (p.$2) {
        'item/tool/requestUserInput' => {'answers': <String, dynamic>{}},
        'item/permissions/requestApproval' => {
          'permissions': <String, dynamic>{},
          'scope': 'turn',
        },
        _ => {'decision': 'decline'},
      },
    });
    _cancel(requestId);
  }

  /// `hooks/list` of this thread (SPEC-103 R5): the hooks the App Server
  /// will really run, with their origin and trust.
  Future<Map<String, dynamic>> hooksList() =>
      rpc.request('hooks/list', {'threadId': _thread});

  @override
  Future<void> interrupt() async {
    if (_turn != null && _busy) {
      _interruptAsked = true;
      await rpc.request('turn/interrupt', {
        'threadId': _thread,
        'turnId': _turn,
      });
    }
  }

  @override
  Future<void> setPermissionMode(ClaudePermissionMode mode) async {
    if (_busy) {
      throw const AgentUnavailable(
        'Pare o turno antes de alterar as permissões Codex.',
      );
    }
    // R14: valid from the next `turn/start`; the thread stays read-only.
    _access = codexAccessFor(mode);
    _permissionMode = mode;
  }

  @override
  Future<int> stop({Duration timeout = const Duration(seconds: 5)}) async {
    if (!_stopping) {
      _stopping = true;
      _clearPending();
    }
    final code = await rpc.stop(timeout: timeout);
    await _sub.cancel();
    unawaited(_events.close());
    return code;
  }
}

/// `system` subtype of a HUMAN ONLY declined by the levels in the Codex
/// (SPEC-118 R12): the timeline shows the refusal and its rule.
const codexLevelRefusedSubtype = 'codex_level_refused';

/// Sandbox and approval of every `thread/start|resume|fork` (SPEC-093 D1):
/// read-only never saves trust in ~/.codex/config.toml; the turn raises it.
const codexThreadSandbox = 'read-only';
const codexThreadApproval = 'never';

/// Tool name of `item/permissions/requestApproval` in the approval card.
const codexPermissionsTool = 'Permissões';

/// The suggestion behind "Aprovar nesta conversa" (SPEC-096 R6, P2): the
/// App Server's `acceptForSession`, valid until the process ends.
const codexSessionSuggestion = <String, dynamic>{
  'type': 'codexAcceptForSession',
  'destination': 'session',
};

/// Whether the request offers `acceptForSession`: always for file changes;
/// for commands, only when `availableDecisions` lists it (absent = the
/// `on-request` default, which offers it; `untrusted` does not, SPEC-093 R7).
bool codexOffersSession(Map<String, dynamic> p) {
  final decisions = p['availableDecisions'];
  if (decisions is! List) return true;
  return decisions.contains('acceptForSession');
}

/// "rede; gravar em /a, /b" of a permissions request (SPEC-096 R6).
String codexPermissionsSummary(Map<String, dynamic> p) {
  final perms = p['permissions'] as Map? ?? const {};
  final parts = <String>[];
  final net = perms['network'];
  if (net is Map && net['enabled'] == true) parts.add('acesso à rede');
  final fs = perms['fileSystem'];
  if (fs is Map) {
    final write = [
      for (final w in fs['write'] as List? ?? const []) '$w',
      for (final e in fs['entries'] as List? ?? const [])
        if (e is Map && e['access'] == 'write' && e['path'] is Map)
          '${(e['path'] as Map)['path'] ?? (e['path'] as Map)['pattern'] ?? ''}',
    ].where((w) => w.isNotEmpty).toList();
    final read = [
      for (final r in fs['read'] as List? ?? const []) '$r',
      for (final e in fs['entries'] as List? ?? const [])
        if (e is Map && e['access'] == 'read' && e['path'] is Map)
          '${(e['path'] as Map)['path'] ?? (e['path'] as Map)['pattern'] ?? ''}',
    ].where((r) => r.isNotEmpty).toList();
    if (write.isNotEmpty) parts.add('gravar em ${write.join(', ')}');
    if (read.isNotEmpty) parts.add('ler ${read.join(', ')}');
  }
  final what = parts.isEmpty ? 'permissões extras' : parts.join('; ');
  final reason = p['reason'];
  return 'O Codex quer liberar $what neste turno'
      '${reason is String && reason.isNotEmpty ? ': $reason' : ''}.';
}

/// Input of a file approval card (SPEC-093 D5): the request has no
/// changes, so they come from the `fileChange` item with the same id —
/// the first path and the whole diff of every file.
Map<String, dynamic> codexFileApprovalInput(
  Map<String, dynamic> p,
  Map<String, dynamic>? item,
) {
  final changes = item?['changes'] as List? ?? const [];
  final files = <String>[];
  final diffs = <String>[];
  for (var i = 0; i < changes.length; i++) {
    final c = changes[i];
    if (c is! Map<String, dynamic>) continue;
    final f = codexFileChange(
      c,
      toolUseId: '${p['itemId']}',
      index: i,
      status: null,
    );
    final path = '${f.json['path'] ?? ''}';
    if (path.isNotEmpty) files.add(path);
    if (f.diff case final d?) diffs.add(d);
  }
  return {
    ...p,
    'file_path': ?files.firstOrNull,
    if (files.length > 1) 'files': files,
    if (diffs.isNotEmpty) 'unified_diff': diffs.join(),
  };
}
