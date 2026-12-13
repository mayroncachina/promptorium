import 'dart:async';
import 'dart:io' show Directory;
import 'dart:convert' show jsonEncode;
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/claude_event.dart';
import '../../core/claude/managed_hooks.dart';
import '../../core/secrets/secret_guard.dart';
import '../../core/claude/run_extensions.dart';
import '../../core/claude/run_prefs.dart';
import '../../core/claude/usage_tracker.dart';
import '../../core/git/agent_trailer.dart';
import '../../core/mcp/app_mcp_config.dart';
import '../../core/mcp/app_mcp_server.dart' show AppMcpServer, McpAccess;
import '../../core/codex/codex_provider.dart'
    show CodexRun, codexLevelRefusedSubtype;
import '../../core/permissions/action_classifier.dart';
import '../../core/permissions/command_checker.dart';
import '../../core/permissions/levels_mode.dart' show loadPermissionContext;
import '../../core/permissions/permission_gate.dart';
import '../../core/permissions/permission_log.dart';
import '../../core/permissions/command_checker_run.dart'
    show commandCheckCacheProvider;
import '../../core/permissions/permission_rules_store.dart'
    show permissionRulesStoreProvider;
import '../../core/providers/permission_policy.dart' show levelsWorktreeHint;
import '../../core/codex/codex_probe.dart' show codexNoSandboxMessage;
import '../../core/providers/provider_availability.dart';
import '../../core/mcp/app_mcp_tools.dart' show alwaysAllowSuggestions;
import '../../core/providers/agent_registry.dart';
import '../../core/providers/provider_preferences.dart';
import '../../data/providers.dart';
import '../../data/repos/conversations_repo.dart';
import '../board/spec_runner.dart' show gateRunningProvider;
import '../project/project_config.dart';
import '../mcp/mcp_rules.dart';
import '../sessions/session_manager.dart'
    show
        LiveTool,
        liveToolOfNeutral,
        recordLiveTool,
        PendingApproval,
        SessionManager,
        liveTextLine,
        sessionIdGeneratorProvider;
import '../sessions/restore/restore_service.dart';
import '../context/compaction_controller.dart';
import '../context/context_tracker.dart';
import '../sessions/timeline.dart';
import '../cost/usage_ledger.dart';
import '../sessions/timeline_provider.dart';
import '../specs/spec_service.dart' show specServiceProvider;
import 'refine_origin.dart';

/// Runtime state of a conversation with a live agent process.
@immutable
class LiveConversation {
  const LiveConversation({
    this.alive = true,
    this.busy = false,
    this.approvals = const [],
    this.busySince,
    this.recent = const [],
    this.calls = 0,
    this.lastText,
    this.conferred = const {},
  });

  /// SPEC-126 R3: actions the conferente said safe and that ran with no
  /// card, by tool call id, with the decision and its verdict.
  final Map<String, PermissionDecision> conferred;

  /// When the running turn started (SPEC-076).
  final DateTime? busySince;

  /// The newest top-level tool calls, newest first (SPEC-076 R3).
  final List<LiveTool> recent;
  final int calls;
  final String? lastText;

  LiveTool? get tool => recent.firstOrNull;

  final bool alive;

  /// A message was sent and its `result` has not arrived yet.
  final bool busy;
  final List<PendingApproval> approvals;
}

/// Why the conversation of a VIBE takes no request while its gate runs
/// (SPEC-071 R5).
String vibeGateBusyMessage(String code) =>
    'Verificando $code: espere o gate terminar para mandar um pedido novo.';

@immutable
class ConversationManagerState {
  const ConversationManagerState({this.live = const {}});

  final Map<int, LiveConversation> live;

  bool isAlive(int id) => live[id]?.alive ?? false;

  bool isBusy(int id) => live[id]?.busy ?? false;

  List<PendingApproval> approvalsOf(int id) =>
      live[id]?.approvals ?? const <PendingApproval>[];
}

class ConversationException implements Exception {
  const ConversationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Folder key of the levels hook of conversation [id] (SPEC-118 R7), apart
/// from the sessions' ids.
String conversationHookKey(int id) => 'conversa-$id';

/// Conversation title from its first message (first line, ≤ [max] chars).
String conversationTitle(String text, {int max = 60}) {
  final line = text
      .split('\n')
      .map((l) => l.trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '');
  final clean = line
      .replaceAll(RegExp(r'^[#>*\-\s]+'), '')
      .replaceAll(RegExp(r'[`*_]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.isEmpty) return 'Nova conversa';
  if (clean.length <= max) return clean;
  final cut = clean.substring(0, max);
  final space = cut.lastIndexOf(' ');
  return '${(space > max ~/ 2 ? cut.substring(0, space) : cut).trimRight()}…';
}

class _Run {
  _Run(this.run, this.mode, this.model, this.title, this.lastCost, this.sid);

  final AgentRun run;
  final PromptMode mode;
  final String model;
  String title;

  /// Workspace of the conversation (SPEC-096 R15: switching workspaces
  /// ends its idle Codex processes).
  int? workspaceId;

  /// Claude session id used by this process (`--session-id` / `--resume`).
  final String sid;
  double lastCost;

  /// Last `total_cost_usd` of this process (SPEC-081 R1).
  double? seenCost;
  bool busy = false;
  DateTime? busySince;
  bool stopping = false;
  bool sawInit = false;

  /// "Compactar agora" is running (SPEC-087 R9).
  bool compacting = false;

  /// SPEC-076 R3.
  final List<LiveTool> recent = [];
  int calls = 0;
  String? lastText;
  final List<PermissionRequest> pending = [];
  final Map<String, DateTime> pendingAt = {};
  final DateTime started = DateTime.now();

  /// SPEC-118 R6, R8: the VIBE runs in "Por níveis": each request is
  /// classified by [classifier] before it becomes a card.
  Future<ActionClassifier> Function()? classifier;

  /// The level of each card of a run in "Por níveis" (SPEC-118 R11).
  final Map<String, PermissionDecision> pendingLevels = {};

  /// SPEC-126 R3: the CHECKED requests the conferente said safe (approved
  /// with no card), by tool call id (`tool_use_id`, else the request id).
  final Map<String, PermissionDecision> conferred = {};

  /// SPEC-118 E2E (V1): the project root and the VIBE's spec code, for the
  /// app rule of "Sempre permitir neste projeto" on its cards.
  String? levelsProject;
  String? levelsWhere;

  /// Key of the folder of the levels hook (`~/.promptorium/run/<key>/`),
  /// null when the run has none; [hookOffset] = bytes of its log read.
  String? hookKey;
  ManagedHooks? hooks;
  int hookOffset = 0;

  /// SPEC-126 R11: the AUTO the levels hook released, already recorded.
  final autoLogged = AutoLogDedup();

  /// Link to the Promptorium MCP (SPEC-052), closed when the process ends.
  McpRunLink? mcp;
  AppMcpServer? mcpServer;
  Future<void> queue = Future.value();
  Map<String, dynamic>? lastJson;
  int? lastSeq;
  StreamSubscription<ClaudeEvent>? sub;
  StreamSubscription<String>? logSub;
}

/// Free conversations of the Prompt screen (plano, Fase 6): one agent
/// process per live conversation, running in the **workspace root** (no
/// worktree). Events are stored in `conversation_events` (except stream
/// deltas) and feed [conversationTimelineProvider].
///
/// The mode / model are applied when the process starts; changing them on a
/// live conversation restarts it with `--resume` on the next message.
class ConversationManager extends Notifier<ConversationManagerState> {
  final Map<int, _Run> _runs = {};
  final Map<int, Future<_Run>> _starting = {};
  bool _shuttingDown = false;

  @override
  ConversationManagerState build() {
    ref.onDispose(() {
      for (final r in _runs.values) {
        r.stopping = true;
        r.run.stop(timeout: const Duration(seconds: 2));
      }
    });
    return const ConversationManagerState();
  }

  ConversationsRepo get _repo => ref.read(conversationsRepoProvider);

  // --- public API ------------------------------------------------------------

  /// Creates a conversation in [workspace] and sends [text]. Returns its id.
  /// [model] null = the conversation default of Configurações ([RunPrefs]).
  /// [origin] is stored only when [mode] is [PromptMode.refine] (SPEC-021).
  Future<int> create({
    required Workspace workspace,
    required String text,
    PromptMode mode = PromptMode.ask,
    String? model,
    String? providerId,
    List<ImagePart> images = const [],
    RefineOrigin? origin,
    int? specId,
    String? title,
  }) async {
    final msg = text.trim();
    if (msg.isEmpty) throw const ConversationException('Escreva uma mensagem.');
    final selected =
        providerId ?? ref.read<String>(defaultAgentProvider(workspace.id));
    // Refused before the row exists: no empty conversation is left behind.
    _promptProvider(selected);
    final refine = mode == PromptMode.refine;
    // SPEC-026 R8: the spec text when the conversation starts (the Specs
    // screen saves the editor before opening it, so this is the disk text).
    final base = refine && origin != null
        ? await _specText(workspace, origin.specCode)
        : null;
    final c = await _repo.insert(
      workspaceId: workspace.id,
      title: title ?? conversationTitle(msg),
      model: model ?? providerModel(ref, selected, RunKind.conversation),
      provider: selected,
      mode: mode.name,
      refineSpecCode: refine ? origin?.specCode : null,
      refineOrigin: refine ? origin?.source.name : null,
      refineBaseText: base,
      specId: specId,
    );
    await send(c.id, msg, images: images);
    return c.id;
  }

  Future<String?> _specText(Workspace ws, String code) async {
    try {
      final spec = await ref.read(specsRepoProvider).getByCode(ws.id, code);
      if (spec == null) return null;
      return ref.read(specServiceProvider).readSync(ws, spec);
    } catch (e) {
      debugPrint('conversa: texto-base de $code: $e');
      return null;
    }
  }

  /// Sends a message; (re)starts the process when needed.
  Future<void> send(
    int id,
    String text, {
    List<ImagePart> images = const [],
  }) async {
    final msg = text.trim();
    if (msg.isEmpty) return;
    final conv = await _repo.getById(id);
    if (conv == null) throw ConversationException('Conversa $id não existe.');
    // SPEC-056 R7: a message brings an archived conversation back.
    if (conv.archivedAt != null) await _repo.unarchive(id);
    if (conv.specId != null) await _vibeMessage(conv);
    var r = _runs[id];
    // SPEC-096 R7: with the Codex turn running, the message directs it
    // (`turn/steer`); it does not open a turn nor restart the process.
    final steer = r != null && r.busy && r.run is CodexRun
        ? r.run as CodexRun
        : null;
    if (r != null && steer != null && steer.steering) {
      final run = r;
      final codex = steer;
      await _enqueue(id, run, () async {
        final json = AppEventTypes.userMessage(msg, DateTime.now());
        final row = await _repo.appendEvent(
          id,
          type: AppEventTypes.user,
          json: jsonEncode(json),
        );
        await _repo.countMessage(id);
        _timeline(id).push(UnknownEvent(json), seq: row.seq);
      });
      await codex.send(msg, images: images);
      return;
    }
    final mode = PromptMode.fromName(conv.mode);
    if (r != null && (r.mode != mode || r.model != conv.model)) {
      await _note(
        id,
        'Modo/modelo alterado (${mode.label} · '
        '${isClaudeCode(conv.provider) ? modelLabel(conv.model) : conv.model}); '
        'reiniciando com --resume',
      );
      await _stopRun(id, r);
      r = null;
    }
    r ??= await _ensureStarted(conv);
    final run = r;
    // SPEC-084 R1, P5: a VIBE turn gets a restore point (not the Prompt
    // conversations in the root).
    final point = conv.specId == null ? null : await _checkpoint(conv, msg);
    await _enqueue(id, run, () async {
      final json = AppEventTypes.userMessage(msg, DateTime.now());
      final row = await _repo.appendEvent(
        id,
        type: AppEventTypes.user,
        json: jsonEncode(json),
      );
      await _repo.countMessage(id);
      _timeline(id).push(UnknownEvent(json), seq: row.seq);
      if (point != null) {
        await ref.read(restoreServiceProvider).attachSeq(point.id, row.seq);
      }
    });
    run
      ..busy = true
      ..busySince = DateTime.now()
      ..calls = 0;
    _publish();
    await run.run.send(msg, images: images);
  }

  /// "Compactar agora" (SPEC-087 R9): the native `/compact` on the idle
  /// agent (started with `--resume` when closed), one request at a time.
  /// The access mode stays the conversation's; a failure keeps the history.
  Future<void> compactNow(int id, {String? focus}) async {
    final conv = await _repo.getById(id);
    if (conv == null) throw ConversationException('Conversa $id não existe.');
    // SPEC-107 R8: decided by the capability, not by the provider name.
    if (!capabilitiesFor(conv.provider)
        .supports(ProviderCapability.compactNow)) {
      throw const ConversationException(
        'Este agente não tem um comando nativo de compactação confirmado.',
      );
    }
    var r = _runs[id];
    if (r != null && (r.busy || r.compacting)) {
      throw const ConversationException(
        'Espere a resposta atual: compactar só com o agente ocioso.',
      );
    }
    r ??= await _ensureStarted(conv);
    final run = r
      ..busy = true
      ..compacting = true
      ..busySince = DateTime.now();
    _publish();
    final agent = run.run;
    if (agent is CodexRun) {
      // SPEC-107 R8, R9: `thread/compact/start`, once, without focus.
      await _note(id, 'Compactação pedida pelo app (thread/compact/start).');
      try {
        await agent.compactNow();
      } catch (_) {
        run
          ..busy = false
          ..compacting = false
          ..busySince = null;
        _publish();
        rethrow;
      }
      return;
    }
    await _note(id, 'Compactação pedida pelo app (/compact).');
    await run.run.send(compactCommand(focus));
  }

  /// Restore point of the start of a VIBE turn, in its worktree (SPEC-084
  /// R1); a failure only becomes a note.
  Future<RestorePoint?> _checkpoint(Conversation conv, String msg) async {
    try {
      final ws = await ref
          .read(workspacesRepoProvider)
          .getById(conv.workspaceId);
      if (ws == null) return null;
      final r = await ref
          .read(restoreServiceProvider)
          .start(
            workspaceId: ws.id,
            worktree: await _vibeWorktree(conv, ws),
            conversationId: conv.id,
            prompt: msg,
          );
      if (r.failure != null) {
        await _note(conv.id, 'Ponto de restauração não gravado: ${r.failure}');
      }
      if (r.large.isNotEmpty) {
        await _note(conv.id, SessionManager.largeFilesNote(r.large));
      }
      return r.point;
    } catch (e) {
      debugPrint('conversa ${conv.id}: ponto de restauração — $e');
      return null;
    }
  }

  /// A message to the conversation of a VIBE (SPEC-069 R7): the VIBE is
  /// still open, and one in Review comes back to Em execução, since the
  /// Review starts over.
  Future<void> _vibeMessage(Conversation conv) async {
    final specs = ref.read(specsRepoProvider);
    final spec = await specs.getById(conv.specId!);
    if (spec == null) {
      throw const ConversationException('A VIBE desta conversa não existe.');
    }
    if (spec.stage == SpecStage.done) {
      throw ConversationException(
        '${spec.code} já foi mergeada: comece uma VIBE nova com "Fazer como '
        'tarefa".',
      );
    }
    // SPEC-071 R5: the gate checks a fixed state of the worktree.
    if (ref.read(gateRunningProvider).contains(spec.id)) {
      throw ConversationException(vibeGateBusyMessage(spec.code));
    }
    if (spec.stage == SpecStage.review) {
      await specs.setStage(spec.id, SpecStage.running);
      await note(
        conv.id,
        'Pedido novo: ${spec.code} voltou para Em execução e o Review '
        'recomeça.',
      );
    }
  }

  /// The worktree a VIBE conversation runs in (SPEC-069 R4). Never the
  /// workspace root: without its worktree the agent does not start.
  Future<String> _vibeWorktree(Conversation conv, Workspace ws) async {
    final spec = await ref.read(specsRepoProvider).getById(conv.specId!);
    final wt = spec?.worktreePath;
    String norm(String p) => Directory(p).absolute.uri.normalizePath().path;
    if (wt == null ||
        !Directory(wt).existsSync() ||
        norm(wt) == norm(ws.path)) {
      throw ConversationException(
        '${spec?.code ?? 'A VIBE'} não tem worktree próprio: o agente não '
        'roda no checkout principal.',
      );
    }
    return wt;
  }

  /// A line of the app in the conversation (gate results of a VIBE…, what
  /// the agent created through the Promptorium MCP, SPEC-052 R8).
  Future<void> note(int id, String text, {bool error = false}) =>
      _note(id, text, error: error);

  /// SPEC-118 R6: "Por níveis" only in a conversation with its worktree (a
  /// VIBE), as the YOLO of the sessions.
  Future<void> setMode(int id, PromptMode mode) async {
    if (mode == PromptMode.levels) {
      final conv = await _repo.getById(id);
      if (conv?.specId == null) {
        throw const ConversationException(levelsWorktreeHint);
      }
    }
    await _repo.setMode(id, mode.name);
  }

  /// The conversation goes on from [sessionId] (the fork of the side chosen
  /// in a comparison, SPEC-079 R11), with its model and mode. A live
  /// process of the old session is stopped: the next message resumes the
  /// new one. [sessionId] null keeps the session.
  ///
  /// SPEC-108 R9: [provider] moves the conversation to the chosen side's
  /// provider, between turns and by an explicit choice, so it needs that
  /// provider's session; [effort] becomes the conversation's.
  Future<void> adoptSession(
    int id,
    String? sessionId, {
    required String model,
    required PromptMode mode,
    String? provider,
    String? effort,
  }) async {
    final r = _runs[id];
    if (r != null) await _stopRun(id, r);
    if (provider != null && sessionId == null) {
      final conv = await _repo.getById(id);
      if (conv != null && conv.provider != provider) {
        throw const ConversationException(
          'Este lado não chegou a começar: retome-o antes de passar a '
          'conversa para ele.',
        );
      }
    }
    if (effort != null) {
      // Kept only when it is not the provider's preference, which then
      // still follows Configurações.
      final target = provider ?? (await _repo.getById(id))?.provider;
      final own =
          target == null ||
          effort != providerEffort(ref, target, RunKind.conversation);
      await ref
          .read(appSettingsProvider.notifier)
          .set(conversationEffortKey(id), own ? effort : '');
    }
    await _repo.update(
      id,
      ConversationsCompanion(
        claudeSessionId: sessionId == null
            ? const Value.absent()
            : Value(sessionId),
        provider: provider == null ? const Value.absent() : Value(provider),
        model: Value(model),
        mode: Value(mode.name),
      ),
    );
  }

  Future<void> setModel(int id, String model) async {
    // The effort brought by a comparison was of the model it chose.
    final key = conversationEffortKey(id);
    if (ref.read(appSettingsProvider)[key]?.isNotEmpty ?? false) {
      await ref.read(appSettingsProvider.notifier).set(key, '');
    }
    await _repo.setModel(id, model);
  }

  Future<void> approve(
    int id,
    String requestId, {
    bool always = false,
    Map<String, dynamic>? updatedInput,
  }) async {
    final r = _runs[id];
    final levels = r?.pendingLevels[requestId];
    final req = _take(id, requestId);
    if (r == null || req == null) return;
    // SPEC-052 R4: criar_* only ever "nesta sessão".
    final s = alwaysAllowSuggestions(req.toolName, req.permissionSuggestions);
    await r.run.approve(
      requestId,
      updatedPermissions: always && s.isNotEmpty ? [s.first] : null,
      updatedInput: updatedInput,
    );
    // SPEC-126 R11: the person decided the card.
    if (levels != null) {
      unawaited(
        _logDecision(
          id,
          r,
          permissionLogEntry(
            req,
            levels,
            by: DecidedBy.person,
            outcome: DecisionOutcome.approved,
          ),
        ),
      );
    }
  }

  Future<void> deny(
    int id,
    String requestId, {
    String message = AppEventTypes.deniedMessage,
  }) async {
    final r = _runs[id];
    final levels = r?.pendingLevels[requestId];
    final req = _take(id, requestId);
    if (r == null || req == null) return;
    if (levels != null) {
      unawaited(
        _logDecision(
          id,
          r,
          permissionLogEntry(
            req,
            levels,
            by: DecidedBy.person,
            outcome: DecisionOutcome.denied,
          ),
        ),
      );
    }
    // SPEC-026 R4: the denied edit stays in the conversation, marked.
    final toolUseId = req.toolUseId;
    if (toolUseId != null) {
      await _enqueue(id, r, () async {
        final json = AppEventTypes.deniedMessageEvent(toolUseId);
        final row = await _repo.appendEvent(
          id,
          type: AppEventTypes.denied,
          json: jsonEncode(json),
        );
        _timeline(id).push(UnknownEvent(json), seq: row.seq);
      });
    }
    await r.run.deny(requestId, message);
  }

  /// SPEC-096 R15: leaving [workspaceId] ends its idle Codex processes (no
  /// turn running, nothing waiting for an answer); the next message resumes
  /// the thread. A turn on its way keeps running. Returns the ids ended.
  Future<List<int>> releaseCodexOf(int workspaceId) async {
    final ended = <int>[];
    for (final MapEntry(key: id, value: r) in _runs.entries.toList()) {
      if (r.workspaceId != workspaceId ||
          r.run is! CodexRun ||
          r.busy ||
          r.stopping ||
          r.pending.isNotEmpty) {
        continue;
      }
      ended.add(id);
      await _stopRun(id, r);
    }
    return ended;
  }

  /// "Interromper" (SPEC-096 R7): the Codex turn ends as interrupted
  /// (`turn/interrupt`) and the process stays; other providers stop.
  Future<void> interrupt(int id) async {
    final r = _runs[id];
    if (r == null) return;
    if (r.run case final CodexRun codex) {
      await codex.interrupt();
      return;
    }
    await _stopRun(id, r);
  }

  /// "Executar plano" of a Codex conversation (SPEC-096 R5): the Codex has
  /// no `ExitPlanMode`, so a new turn in Editar carries the plan.
  Future<void> executePlan(int id, String plan) async {
    await setMode(id, PromptMode.edit);
    await send(id, planExecutionMessage(plan));
  }

  /// Stops the process (the next message resumes it).
  Future<void> stop(int id) async {
    final r = _runs[id];
    if (r != null) await _stopRun(id, r);
  }

  /// App closing: stop every process (see `SessionManager.shutdown`).
  Future<void> shutdown({Duration timeout = const Duration(seconds: 2)}) async {
    _shuttingDown = true;
    await Future.wait([
      for (final r in _runs.values.toList())
        r.run.stop(timeout: timeout).then((_) {}, onError: (_) {}),
    ]);
  }

  bool isAlive(int id) => _runs.containsKey(id);

  // --- lifecycle -------------------------------------------------------------

  Future<_Run> _ensureStarted(Conversation conv) {
    final r = _runs[conv.id];
    if (r != null) return Future.value(r);
    return _starting[conv.id] ??= _startRun(conv).whenComplete(() {
      _starting.remove(conv.id);
    });
  }

  /// Marking of the conversation's commits (`Prompt`); null when the
  /// project has it off.
  Future<Map<String, String>?> _agentEnv(Conversation conv, String root) async {
    if (!ProjectConfig.loadSync(root).git.markAgentCommits) return null;
    final env = await agentCommitEnv(
      enabled: true,
      hooks: ref.read(agentGitHooksProvider),
      git: await ref.read(gitVersionProvider.future),
      model: agentModelLabel(conv.model, conv.provider),
      origin: promptOrigin,
    );
    return env.isEmpty ? null : env;
  }

  /// The provider of a Prompt conversation, or why it cannot run there.
  /// Checked before a new conversation is stored, so a refusal never
  /// leaves an empty one behind.
  AgentProvider _promptProvider(String id) {
    final provider = ref.read(agentProviderByIdProvider(id));
    if (!provider.enabled) {
      throw ConversationException(
        '${provider.displayName} ainda não está disponível.',
      );
    }
    final flows = ref.read(providerFlowsProvider);
    if (!flows.allows(id, AppFlow.prompt)) {
      throw ConversationException(
        flows.refusal(id, provider.displayName, AppFlow.prompt),
      );
    }
    // SPEC-096 R10a: no sandbox, no Codex in the Prompt (nothing runs in
    // the project root without it).
    if (id == ProviderCapabilities.codex.providerId &&
        ref.read(providerAvailabilityProvider(id)).value?.sandboxWarning !=
            null) {
      throw ConversationException(codexNoSandboxMessage());
    }
    return provider;
  }

  Future<_Run> _startRun(Conversation conv) async {
    if (_shuttingDown) {
      throw const ConversationException('O aplicativo está sendo encerrado.');
    }
    final ws = await ref.read(workspacesRepoProvider).getById(conv.workspaceId);
    if (ws == null) {
      throw const ConversationException('Workspace da conversa não existe.');
    }
    final provider = _promptProvider(conv.provider);
    // SPEC-069 R4: the conversation of a VIBE edits its worktree only.
    final cwd = conv.specId == null ? ws.path : await _vibeWorktree(conv, ws);
    final resume = conv.claudeSessionId;
    final sid = resume ?? ref.read(sessionIdGeneratorProvider)();
    final mode = PromptMode.fromName(conv.mode);
    // SPEC-118 R6: "Por níveis" only in the worktree of a VIBE; a Prompt
    // conversation in the root runs it as Editar.
    final levels = mode == PromptMode.levels && conv.specId != null;
    final classifier = levels ? await _vibeClassifier(conv, ws, cwd) : null;
    // SPEC-118 E2E (V1): where its "Sempre permitir" rules come from.
    final levelsWhere = levels
        ? (await ref.read(specsRepoProvider).getById(conv.specId!))?.code ??
              'VIBE “${conv.title}”'
        : null;
    final mcp = await readMcpRuleArgs(ref.read(mcpToolRulesRepoProvider));
    final prefs = ref.read(runPrefsProvider);
    // SPEC-052 R1, R8: the app's MCP server for Claude conversations;
    // "Perguntar" only reads. "Refinar" is an internal run (out of scope).
    final caps = provider.capabilities;
    final mcpLink =
        caps.supports(ProviderCapability.appMcpServer) &&
            mode != PromptMode.refine
        ? await openMcpRun(
            ref,
            workspaceId: ws.id,
            sessionId: sid,
            conversationId: conv.id,
            title: conv.title,
            access: mode == PromptMode.ask ? McpAccess.read : McpAccess.write,
          )
        : null;
    final hookKey = levels ? conversationHookKey(conv.id) : null;
    final AgentRun run;
    try {
      run = await provider.start(
        AgentStartOptions(
          workingDirectory: cwd,
          mode: mode == PromptMode.levels ? PromptMode.edit : mode,
          levels: levels,
          sessionId: resume == null ? sid : null,
          resumeId: resume,
          model: conv.model,
          effort: effortArg(
            conversationEffort(ref.read(appSettingsProvider), conv.id) ??
                providerEffort(ref, conv.provider, RunKind.conversation),
          ),
          appMcpConfigs: [?mcpLink?.configPath],
          appAllowedTools: mcpLink?.allowedTools ?? const [],
          // R5: each provider gets only its own extras.
          extras: extrasFor(
            caps,
            claude: ClaudeExtras(
              autocompact: prefs.autocompact,
              mcpAllowedTools: mcp.allowed,
              mcpDisallowedTools: [
                ...mcp.disallowed,
                ...?mcpLink?.disallowedTools,
              ],
              settingsFile: caps.supports(ProviderCapability.managedHooks)
                  ? (levels
                            ? await _levelsHookSettings(
                                hookKey!,
                                classifier!,
                                cwd: cwd,
                                root: ws.path,
                                workspaceId: conv.workspaceId,
                              )
                            : null) ??
                        await runSettingsFile(ref)
                  : null,
            ),
            // SPEC-107 R6, P1: the Codex threshold preference; SPEC-105 R9:
            // "Bloqueado" becomes `disabled_tools`.
            codex: CodexExtras(
              compactLimit: prefs.codexAutocompact,
              mcpDisallowedTools: mcp.disallowed,
            ),
          ),
          // SPEC-048: commits of the Prompt (end of a plan) are marked too.
          environment: await _agentEnv(conv, ws.path),
        ),
      );
    } catch (e) {
      await closeMcpRun(ref.read(appMcpServerProvider), mcpLink);
      await _note(
        conv.id,
        'Falha ao iniciar ${provider.displayName}: $e',
        error: true,
      );
      throw ConversationException(
        'Falha ao iniciar ${provider.displayName}: $e',
      );
    }
    final r = _Run(run, mode, conv.model, conv.title, conv.costUsd, sid)
      ..workspaceId = conv.workspaceId
      ..mcp = mcpLink
      ..mcpServer = mcpLink == null ? null : ref.read(appMcpServerProvider)
      ..classifier = classifier
      ..levelsProject = levels ? ws.path : null
      ..levelsWhere = levelsWhere
      ..hookKey = hookKey
      ..hooks = hookKey == null ? null : ref.read(managedHooksProvider);
    // SPEC-118 R6, R8: the Codex run decides AUTO and HUMAN ONLY itself.
    if (run case final CodexRun codex when classifier != null) {
      codex.levelGate = (tool, input) async =>
          (await classifier()).classifyTool(tool, input);
    }
    _runs[conv.id] = r;
    // SPEC-087 R7: what this execution received (effective threshold).
    final runJson = ContextEventTypes.runEvent(
      autocompact: prefs.autocompactOf(conv.provider),
      model: conv.model,
      provider: conv.provider,
      instructionSources: run is CodexRun ? run.instructionSources : null,
    );
    final runRow = await _repo.appendEvent(
      conv.id,
      type: ContextEventTypes.run,
      json: jsonEncode(runJson),
    );
    _timeline(conv.id).push(UnknownEvent(runJson), seq: runRow.seq);
    r.logSub = run.logs.listen(
      (l) => debugPrint('conversa[${conv.id}] $l'),
      onError: (_) {},
    );
    r.sub = run.events.listen(
      (e) => _enqueue(conv.id, r, () => _handle(conv.id, r, e)),
      onDone: () => _enqueue(conv.id, r, () => _onExit(conv.id, r)),
    );
    _publish();
    return r;
  }

  Future<void> _stopRun(int id, _Run r) async {
    r.stopping = true;
    await r.run.stop();
    // Wait for the exit bookkeeping so a restart does not race with it.
    await r.queue;
    if (identical(_runs[id], r)) _runs.remove(id);
    _publish();
  }

  Future<void> _enqueue(int id, _Run r, Future<void> Function() job) {
    final next = r.queue.then((_) => job()).catchError((
      Object e,
      StackTrace st,
    ) {
      debugPrint('conversa $id: $e\n$st');
    });
    r.queue = next;
    return next;
  }

  Future<void> _handle(int id, _Run r, ClaudeEvent e) async {
    if (!ref.mounted) return;
    int? seq;
    if (isStoredEvent(e)) {
      if (identical(e.json, r.lastJson) && e.json.isNotEmpty) {
        seq = r.lastSeq;
      } else {
        final row = await _repo.appendEvent(
          id,
          type: eventTypeKey(e),
          json: eventJson(e),
        );
        r
          ..lastJson = e.json
          ..lastSeq = row.seq;
        seq = row.seq;
      }
    }

    switch (e) {
      case SystemInit():
        if (!r.sawInit) {
          r.sawInit = true;
          await recordKnownExtensions(ref, e.json);
          // The session exists in the CLI now: later starts use --resume.
          await _repo.setClaudeSession(id, e.sessionId ?? r.sid);
        }
      case PermissionRequest():
        // SPEC-118 R8: in "Por níveis", AUTO is approved and HUMAN ONLY
        // refused before any card, as in the sessions.
        final levels = await _levelsOf(id, r, e);
        if (levels != null) {
          final answer = await answerByLevel(r.run, e, levels);
          if (answer == LevelAnswer.refused) {
            await _levelRefused(
              id,
              refusalTextOf(levels),
              provider: r.run is CodexRun ? 'codex' : 'claude',
            );
          }
          if (answer == LevelAnswer.conferred) {
            // SPEC-126 R3: the "conferido" seal, by tool call.
            r.conferred[e.toolUseId ?? e.requestId] = levels;
          }
          // SPEC-126 R11: AUTO and conferido (HUMAN ONLY in _levelRefused).
          unawaited(
            _logDecision(id, r, levelAnswerLogEntry(e, levels, answer)),
          );
          if (answer != LevelAnswer.card) break;
          r.pendingLevels[e.requestId] = levels;
        }
        r.pending.add(e);
        r.pendingAt[e.requestId] = DateTime.now();
      case SystemOther() when e.subtype == codexLevelAutoSubtype:
        // SPEC-126 R11: an AUTO the Codex's levels released, once per
        // action (the record only, nothing in the timeline).
        if (hookAutoLogEntry(e.json) case final entry?
            when r.autoLogged.firstTime(entry)) {
          unawaited(_logDecision(id, r, entry));
        }
      case SystemOther() when e.subtype == codexLevelRefusedSubtype:
        // SPEC-118 R12: a HUMAN ONLY the Codex run declined by the levels.
        await _levelRefused(
          id,
          codexLevelRefusalText(e.json),
          provider: 'codex',
        );
      case ControlCancel():
        _take(id, e.requestId);
      case AssistantMessage() when e.parentToolUseId == null:
        for (final b in e.blocks) {
          if (b is ToolUseBlock && !r.recent.any((t) => t.id == b.id)) {
            r.recent.insert(0, LiveTool.fromBlock(b));
            if (r.recent.length > 5) r.recent.removeLast();
            r.calls++;
          }
          if (b is TextBlock && b.text.trim().isNotEmpty) {
            r.lastText = liveTextLine(b.text);
          }
        }
      case ToolResult() when e.parentToolUseId == null:
        final i = r.recent.indexWhere((t) => t.id == e.toolUseId);
        if (i >= 0) r.recent[i] = r.recent[i].finished();
      // SPEC-095: a file change or command of any provider.
      case FileChangeEvent() || CommandEvent():
        if (recordLiveTool(r.recent, liveToolOfNeutral(e)!)) r.calls++;
      case Result():
        final turn = turnCost(
          e.totalCostUsd,
          lastSeen: r.seenCost,
          stored: r.lastCost,
        );
        r.seenCost = e.totalCostUsd;
        r.lastCost = math.max(r.lastCost, e.totalCostUsd);
        final u = e.usage;
        await _repo.recordResult(
          id,
          totalCostUsd: r.lastCost,
          tokensIn:
              u.inputTokens +
              u.cacheCreationInputTokens +
              u.cacheReadInputTokens,
          tokensOut: u.outputTokens,
        );
        // SPEC-087 R9: a compaction is not a message of the conversation.
        if (!r.compacting) await _repo.countMessage(id);
        // SPEC-081 R1: one entry per turn (VIBE, refinement, Prompt).
        await ref
            .read(usageLedgerProvider)
            .recordConversationTurn(id, e, costUsd: turn);
        // SPEC-087 R7, R12: threshold and composition, without a turn.
        if (r.run case final ContextUsageRun run) {
          unawaited(run.requestContextUsage());
        }
        r.busy = false;
        // SPEC-118 R12: what the levels hook refused in this turn.
        await _readHooks(id, r);
        if (r.compacting) {
          r.compacting = false;
        } else {
          // SPEC-084 R1: the end of a VIBE turn (the next start waits for
          // it).
          unawaited(ref.read(restoreServiceProvider).end(conversationId: id));
        }
      case RateLimit():
        await ref.read(usageTrackerProvider).handle(e);
      default:
        break;
    }

    _timeline(id).push(e, seq: seq);
    if (e is PermissionRequest ||
        e is Result ||
        e is ControlCancel ||
        e is AssistantMessage ||
        e is ToolResult) {
      _publish();
    }
  }

  Future<void> _onExit(int id, _Run r) async {
    await r.logSub?.cancel();
    final code = await r.run.exitCode;
    if (identical(_runs[id], r)) {
      _runs.remove(id);
      // SPEC-126 R6: the verdicts of the conversation go with its process.
      if (ref.mounted) {
        ref.read(commandCheckCacheProvider).forget('conversa-$id');
      }
    }
    // SPEC-052 R2: the token dies with the process.
    await closeMcpRun(r.mcpServer, r.mcp);
    if (r.hookKey case final key?) {
      if (ref.mounted) await _readHooks(id, r);
      await r.hooks?.cleanup(key);
    }
    if (!ref.mounted || _shuttingDown) return;
    _publish();
    if (r.busy) {
      await ref.read(restoreServiceProvider).end(conversationId: id);
    }
    if (!r.stopping && r.busy) {
      await _note(
        id,
        'O processo do agente encerrou antes de responder (código $code)',
        error: true,
      );
    } else if (r.stopping && r.busy) {
      await _note(id, 'Resposta interrompida');
    }
  }

  PermissionRequest? _take(int id, String requestId) {
    final r = _runs[id];
    if (r == null) return null;
    final i = r.pending.indexWhere((p) => p.requestId == requestId);
    if (i < 0) return null;
    final req = r.pending.removeAt(i);
    r.pendingAt.remove(requestId);
    r.pendingLevels.remove(requestId);
    _publish();
    return req;
  }

  // --- Níveis de permissão (SPEC-118) ----------------------------------------

  /// The classifier of a VIBE in [cwd] (its worktree): its branches, the
  /// project's `config.yml`, the person's profile and the app rules of the
  /// project, read at each request (a rule created mid-run counts).
  Future<Future<ActionClassifier> Function()> _vibeClassifier(
    Conversation conv,
    Workspace ws,
    String cwd,
  ) async {
    final spec = await ref.read(specsRepoProvider).getById(conv.specId!);
    final store = ref.read(permissionRulesStoreProvider);
    return () async => ActionClassifier(
      await loadPermissionContext(
        store,
        cwd: cwd,
        root: ws.path,
        branch: spec?.branch,
        baseBranch: spec?.baseBranch,
      ),
    );
  }

  /// SPEC-118 R7: the `--settings` of a Claude VIBE in "Por níveis", with
  /// the hook "Níveis de permissão" answering `allow` for AUTO and `deny`
  /// for HUMAN ONLY (`niveis_allow`), as the sessions do. Null = no hook
  /// (off in Automações, no `python3`, an error): the app still decides
  /// every request (R8), only slower.
  Future<String?> _levelsHookSettings(
    String key,
    Future<ActionClassifier> Function() classifier, {
    required String cwd,
    required String root,
    required int workspaceId,
  }) async {
    final hooks = ref.read(managedHooksProvider);
    if (hooks == null) return null;
    final settings = ref.read(appSettingsProvider.notifier);
    if (settings.get(ManagedHook.block.settingKey) == '0') return null;
    try {
      if (!await pythonAvailable()) return null;
      final config = ProjectConfig.loadSync(root);
      // SPEC-085 R1 (decided 11/12): AUTO lets the agent commit and push
      // without asking, so the Vigia de segredos checks them in the hook,
      // as in the sessions, and not only at the VIBE's gate.
      final enabled = {ManagedHook.block};
      Map<String, Object?>? secrets;
      if (settings.get(ManagedHook.secrets.settingKey) != '0') {
        try {
          secrets = await ref
              .read(secretGuardProvider)
              .hookJson(workspaceId: workspaceId, root: cwd);
          enabled.add(ManagedHook.secrets);
        } catch (e) {
          debugPrint('conversa $key: regras do vigia não preparadas — $e');
        }
      }
      final plan = hooks.plan(
        key,
        enabled: enabled,
        secrets: secrets,
        rules: blockRules(
          projectGlobs: config.blockedCommands,
          root: root,
          cwd: cwd,
        ),
        permissions: (await classifier()).hookJson(),
        allowAuto: true,
      );
      return await hooks.prepareClaude(
        plan,
        extra: disabledExtensionsJson(ref.read(runExtensionsProvider)),
      );
    } catch (e) {
      debugPrint('conversa $key: hook de níveis não preparado — $e');
      return null;
    }
  }

  /// The level of [e] when the run is in "Por níveis"; null otherwise (or
  /// when it cannot be classified: the card, as in Editar). A CHECKED one
  /// comes back with the conferente's verdict.
  Future<PermissionDecision?> _levelsOf(
    int id,
    _Run r,
    PermissionRequest e,
  ) async {
    final classifier = r.classifier;
    if (classifier == null) return null;
    final ActionClassifier c;
    final PermissionDecision d;
    try {
      c = await classifier();
      d = classifyPermissionRequest(c, e);
    } catch (err) {
      debugPrint('conversa $id: pedido sem nível — $err');
      return null;
    }
    // SPEC-126 R3, R7: a CHECKED goes to the conferente first.
    return checkByLevel(
      ref.read(commandCheckerProvider),
      e,
      d,
      sessionId: 'conversa-$id',
      cwd: c.context.sessionDir,
      stepTitle: r.levelsWhere,
    );
  }

  /// R12: a HUMAN ONLY refused shows in the conversation as the hook's
  /// blocks do in a session (a note with the rule, no secret).
  Future<void> _levelRefused(
    int id,
    String text, {
    required String provider,
  }) async {
    await _note(id, text, error: true);
    if (!ref.mounted) return;
    ref
        .read(hookActivityProvider.notifier)
        .add(
          HookActivity(
            hook: ManagedHook.block,
            text: text,
            at: DateTime.now(),
            error: true,
            provider: provider,
          ),
        );
    // SPEC-126 R11: every HUMAN ONLY refusal, whoever declined it.
    unawaited(_logDecision(id, _runs[id], refusalLogEntry(text)));
  }

  /// SPEC-126 R11: keeps [entry] in the record, as the VIBE's decision
  /// (its conversation, title and project). Never fails the run.
  Future<void> _logDecision(int id, _Run? r, PermissionLogEntry? entry) async {
    if (entry == null || !ref.mounted) return;
    try {
      final conv = await _repo.getById(id);
      await ref
          .read(permissionDecisionsRepoProvider)
          .add(
            entry.copyWith(
              conversationId: id,
              sessionTitle: r?.levelsWhere == null
                  ? (r?.title ?? conv?.title ?? '')
                  : '${r!.levelsWhere} · ${r.title}',
              projectPath: r?.levelsProject,
            ),
          );
    } catch (err) {
      debugPrint('conversa $id: decisão não registrada — $err');
    }
  }

  /// The refusals the levels hook wrote since the last read (R12).
  Future<void> _readHooks(int id, _Run r) async {
    final key = r.hookKey;
    final hooks = r.hooks;
    if (key == null || hooks == null) return;
    try {
      final (items, offset) = await hooks.readLog(key, r.hookOffset);
      r.hookOffset = offset;
      for (final a in items) {
        if (a.released case final e?) {
          // SPEC-126 R11: an AUTO the hook released, once per action.
          if (r.autoLogged.firstTime(e)) unawaited(_logDecision(id, r, e));
          continue;
        }
        await _note(id, a.text, error: a.error);
        if (ref.mounted) ref.read(hookActivityProvider.notifier).add(a);
        // SPEC-126 R11: a HUMAN ONLY the levels hook refused.
        unawaited(_logDecision(id, r, refusalLogEntry(a.text)));
      }
    } catch (e) {
      debugPrint('conversa $id: log de hooks não lido — $e');
    }
  }

  void _publish() {
    if (!ref.mounted) return;
    state = ConversationManagerState(
      live: {
        for (final MapEntry(:key, :value) in _runs.entries)
          key: LiveConversation(
            alive: value.run.isRunning,
            busy: value.busy,
            busySince: value.busy ? value.busySince : null,
            recent: List.unmodifiable(value.recent),
            calls: value.calls,
            lastText: value.lastText,
            conferred: Map.unmodifiable(value.conferred),
            approvals: [
              for (final p in value.pending)
                PendingApproval(
                  sessionId: value.sid,
                  sessionTitle: value.title,
                  request: p,
                  receivedAt: value.pendingAt[p.requestId] ?? value.started,
                  levels: value.pendingLevels[p.requestId],
                  levelsProject: value.levelsProject,
                  levelsWhere: value.levelsWhere,
                ),
            ],
          ),
      },
    );
  }

  ConversationTimelineNotifier _timeline(int id) =>
      ref.read(conversationTimelineProvider(id).notifier);

  Future<void> _note(int id, String text, {bool error = false}) async {
    final json = AppEventTypes.noteMessage(text, error: error);
    final row = await _repo.appendEvent(
      id,
      type: AppEventTypes.note,
      json: jsonEncode(json),
    );
    _timeline(id).push(UnknownEvent(json), seq: row.seq);
  }
}

final conversationManagerProvider =
    NotifierProvider<ConversationManager, ConversationManagerState>(
      ConversationManager.new,
    );

/// Timeline of one conversation (`conversation_events` + live events).
class ConversationTimelineNotifier extends StoredTimelineNotifier {
  ConversationTimelineNotifier(this.conversationId);

  final int conversationId;

  @override
  String get debugName => 'conversa $conversationId';

  @override
  Future<List<StoredTimelineEvent>> loadStored() async => [
    for (final r
        in await ref.read(conversationsRepoProvider).events(conversationId))
      (json: r.json, at: r.createdAt, seq: r.seq),
  ];
}

final conversationTimelineProvider =
    NotifierProvider.family<
      ConversationTimelineNotifier,
      TimelineSnapshot,
      int
    >(ConversationTimelineNotifier.new);

/// Conversation shown in the Prompt screen (null = new conversation draft).
class SelectedConversation extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;
}

final selectedConversationProvider =
    NotifierProvider<SelectedConversation, int?>(SelectedConversation.new);

/// Provider / model / mode chosen for the next new conversation.
@immutable
class PromptDraft {
  const PromptDraft({
    this.providerId = ClaudeCodeProvider.providerId,
    this.model = 'inherit',
    this.mode = PromptMode.ask,
  });

  final String providerId;
  final String model;
  final PromptMode mode;

  PromptDraft copyWith({String? providerId, String? model, PromptMode? mode}) =>
      PromptDraft(
        providerId: providerId ?? this.providerId,
        model: model ?? this.model,
        mode: mode ?? this.mode,
      );
}

class PromptDraftController extends Notifier<PromptDraft> {
  PromptDraft? _chosen;
  int? _workspace;
  @override
  PromptDraft build() {
    final ws = ref.watch(activeWorkspaceProvider)?.id;
    if (_workspace != ws) {
      _chosen = null;
      _workspace = ws;
    }
    final provider = ref.watch(activeAgentProvider);
    ref.watch(runPrefsProvider);
    final draft =
        _chosen ??
        PromptDraft(
          providerId: provider,
          model: providerModel(ref, provider, RunKind.conversation),
        );
    // "Desligar o Codex" (SPEC-096 P1): a provider turned off in
    // Configurações is not offered; the draft goes back to the Claude Code.
    if (ref.watch(providerFlowsProvider).isOff(draft.providerId)) {
      return PromptDraft(
        model: providerModel(
          ref,
          ClaudeCodeProvider.providerId,
          RunKind.conversation,
        ),
        mode: draft.mode,
      );
    }
    return draft;
  }

  void set(PromptDraft d) {
    _chosen = d;
    state = d;
  }
}

final promptDraftProvider =
    NotifierProvider<PromptDraftController, PromptDraft>(
      PromptDraftController.new,
    );

/// `app_settings` key of the effort a conversation received from the side
/// chosen in a comparison (SPEC-108 R9; no migration).
String conversationEffortKey(int id) => 'prompt.esforco.$id';

/// The effort of one conversation; null = the provider's preference.
String? conversationEffort(Map<String, String> settings, int id) {
  final e = settings[conversationEffortKey(id)];
  return e == null || e.isEmpty ? null : e;
}

/// The message of "Executar plano" (SPEC-096 R5).
String planExecutionMessage(String plan) =>
    'Execute o plano abaixo, editando os arquivos necessários.\n\n$plan';

/// `sonnet` → `Sonnet`; `inherit` → `Modelo padrão`.
String modelLabel(String model) {
  if (model.isEmpty || model == 'inherit') return 'Modelo padrão';
  return model[0].toUpperCase() + model.substring(1);
}
