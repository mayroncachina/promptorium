import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/git/git_root.dart';
import '../core/git/repo_setup.dart';
import '../core/process/process_runner.dart';
import '../core/permissions/permission_log.dart';
import 'db/app_database.dart';
import 'repos/activity_events_repo.dart';
import 'repos/agent_settings_repo.dart';
import 'repos/app_settings_repo.dart';
import 'repos/conversations_repo.dart';
import 'repos/durable_state_repo.dart';
import 'repos/mcp_tool_rules_repo.dart';
import 'repos/notifications_repo.dart';
import 'repos/permission_decisions_repo.dart';
import 'repos/project_plans_repo.dart';
import 'repos/spec_drafts_repo.dart';
import 'repos/review_comments_repo.dart';
import 'repos/saved_prompts_repo.dart';
import 'repos/run_contexts_repo.dart';
import 'repos/sessions_repo.dart';
import 'repos/restore_points_repo.dart';
import 'repos/secret_waivers_repo.dart';
import 'repos/snippets_repo.dart';
import 'repos/spec_duels_repo.dart';
import 'repos/spec_notes_repo.dart';
import 'repos/spec_steps_repo.dart';
import 'repos/debt_links_repo.dart';
import 'repos/instruction_interviews_repo.dart';
import 'repos/approach_critiques_repo.dart';
import 'repos/spec_suggestions_repo.dart';
import 'repos/specs_repo.dart';
import 'repos/sprints_repo.dart';
import 'repos/step_runs_repo.dart';
import 'repos/tasks_repo.dart';
import 'repos/usage_entries_repo.dart';
import 'repos/workspaces_repo.dart';

export 'db/app_database.dart';
export 'repos/app_settings_repo.dart' show AppSettingKeys;
export '../core/permissions/permission_log.dart' show PermissionLogEntry;

/// The app database. Tests override it with
/// `AppDatabase(NativeDatabase.memory())`.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase.open();
  ref.onDispose(db.close);
  return db;
});

// --- repositories -----------------------------------------------------------

final workspacesRepoProvider = Provider(
  (ref) => WorkspacesRepo(ref.watch(appDatabaseProvider)),
);
final specsRepoProvider = Provider(
  (ref) => SpecsRepo(ref.watch(appDatabaseProvider)),
);
final sprintsRepoProvider = Provider(
  (ref) => SprintsRepo(ref.watch(appDatabaseProvider)),
);
final specStepsRepoProvider = Provider(
  (ref) => SpecStepsRepo(ref.watch(appDatabaseProvider)),
);
final tasksRepoProvider = Provider(
  (ref) => TasksRepo(ref.watch(appDatabaseProvider)),
);
final sessionsRepoProvider = Provider(
  (ref) => SessionsRepo(ref.watch(appDatabaseProvider)),
);
final conversationsRepoProvider = Provider(
  (ref) => ConversationsRepo(ref.watch(appDatabaseProvider)),
);
final savedPromptsRepoProvider = Provider(
  (ref) => SavedPromptsRepo(ref.watch(appDatabaseProvider)),
);
final agentSettingsRepoProvider = Provider(
  (ref) => AgentSettingsRepo(ref.watch(appDatabaseProvider)),
);
final mcpToolRulesRepoProvider = Provider(
  (ref) => McpToolRulesRepo(ref.watch(appDatabaseProvider)),
);
final appSettingsRepoProvider = Provider(
  (ref) => AppSettingsRepo(ref.watch(appDatabaseProvider)),
);
final projectPlansRepoProvider = Provider(
  (ref) => ProjectPlansRepo(ref.watch(appDatabaseProvider)),
);
final specDraftsRepoProvider = Provider(
  (ref) => SpecDraftsRepo(ref.watch(appDatabaseProvider)),
);
final reviewCommentsRepoProvider = Provider(
  (ref) => ReviewCommentsRepo(ref.watch(appDatabaseProvider)),
);
final debtLinksRepoProvider = Provider(
  (ref) => DebtLinksRepo(ref.watch(appDatabaseProvider)),
);
final instructionInterviewsRepoProvider = Provider(
  (ref) => InstructionInterviewsRepo(ref.watch(appDatabaseProvider)),
);
final approachCritiquesRepoProvider = Provider(
  (ref) => ApproachCritiquesRepo(ref.watch(appDatabaseProvider)),
);
final specSuggestionsRepoProvider = Provider(
  (ref) => SpecSuggestionsRepo(ref.watch(appDatabaseProvider)),
);
final notificationsRepoProvider = Provider(
  (ref) => NotificationsRepo(ref.watch(appDatabaseProvider)),
);
final specDuelsRepoProvider = Provider(
  (ref) => SpecDuelsRepo(ref.watch(appDatabaseProvider)),
);
final stepRunsRepoProvider = Provider(
  (ref) => StepRunsRepo(ref.watch(appDatabaseProvider)),
);

/// Records of the context of the runs (SPEC-121).
final runContextsRepoProvider = Provider(
  (ref) => RunContextsRepo(ref.watch(appDatabaseProvider)),
);

/// The record of the permission decisions (SPEC-126 R11).
final permissionDecisionsRepoProvider = Provider(
  (ref) => PermissionDecisionsRepo(ref.watch(appDatabaseProvider)),
);

/// The decisions of one session (the timeline's seal and grouping).
final sessionPermissionLogProvider = StreamProvider.autoDispose
    .family<List<PermissionLogEntry>, String>(
      (ref, id) => ref.watch(permissionDecisionsRepoProvider).watchSession(id),
    );

/// The decisions of one conversation (a VIBE).
final conversationPermissionLogProvider = StreamProvider.autoDispose
    .family<List<PermissionLogEntry>, int>(
      (ref, id) =>
          ref.watch(permissionDecisionsRepoProvider).watchConversation(id),
    );

/// Sessions a quota divert replaced (SPEC-109 R5), of every workspace.
final divertedSessionIdsProvider = StreamProvider<Set<String>>(
  (ref) => ref.watch(stepRunsRepoProvider).watchDivertedSessionIds(),
);
final specNotesRepoProvider = Provider(
  (ref) => SpecNotesRepo(ref.watch(appDatabaseProvider)),
);
final snippetsRepoProvider = Provider(
  (ref) => SnippetsRepo(ref.watch(appDatabaseProvider)),
);
final activityEventsRepoProvider = Provider(
  (ref) => ActivityEventsRepo(ref.watch(appDatabaseProvider)),
);
final usageEntriesRepoProvider = Provider(
  (ref) => UsageEntriesRepo(ref.watch(appDatabaseProvider)),
);
final restorePointsRepoProvider = Provider(
  (ref) => RestorePointsRepo(ref.watch(appDatabaseProvider)),
);
final secretWaiversRepoProvider = Provider(
  (ref) => SecretWaiversRepo(ref.watch(appDatabaseProvider)),
);
final durableStateRepoProvider = Provider(
  (ref) => DurableStateRepo(ref.watch(appDatabaseProvider)),
);

// --- lists used by the screens ----------------------------------------------

final workspacesProvider = StreamProvider<List<Workspace>>(
  (ref) => ref.watch(workspacesRepoProvider).watchAll(),
);

final specsProvider = StreamProvider.family<List<Spec>, int>(
  (ref, workspaceId) =>
      ref.watch(specsRepoProvider).watchByWorkspace(workspaceId),
);

/// Newest progress note of each spec of a workspace (SPEC-052 R7).
final latestSpecNotesProvider = StreamProvider.family<Map<int, SpecNote>, int>(
  (ref, workspaceId) =>
      ref.watch(specNotesRepoProvider).watchLatestByWorkspace(workspaceId),
);

/// Every progress note of a spec, newest first (SPEC-052 R7).
final specNotesProvider = StreamProvider.family<List<SpecNote>, int>(
  (ref, specId) => ref.watch(specNotesRepoProvider).watchBySpec(specId),
);

final sprintsProvider = StreamProvider.family<List<Sprint>, int>(
  (ref, workspaceId) =>
      ref.watch(sprintsRepoProvider).watchByWorkspace(workspaceId),
);

final tasksProvider = StreamProvider.family<List<Task>, int>(
  (ref, workspaceId) =>
      ref.watch(tasksRepoProvider).watchByWorkspace(workspaceId),
);

/// Planning draft of a workspace (null = never planned).
final projectPlanProvider = StreamProvider.family<ProjectPlan?, int>(
  (ref, workspaceId) => ref.watch(projectPlansRepoProvider).watch(workspaceId),
);

final specDraftProvider = StreamProvider.family<SpecDraft?, int>(
  (ref, workspaceId) => ref.watch(specDraftsRepoProvider).watch(workspaceId),
);

final sessionsProvider = StreamProvider.family<List<Session>, int>(
  (ref, workspaceId) =>
      ref.watch(sessionsRepoProvider).watchByWorkspace(workspaceId),
);

final sessionEventsProvider = StreamProvider.family<List<SessionEvent>, String>(
  (ref, sessionId) => ref.watch(sessionsRepoProvider).watchEvents(sessionId),
);

/// Every conversation of a workspace, archived ones included (activity, the
/// inbox and refine lookups still see them). The Prompt list reads
/// [conversationListsProvider].
final conversationsProvider = StreamProvider.family<List<Conversation>, int>(
  (ref, workspaceId) =>
      ref.watch(conversationsRepoProvider).watchByWorkspace(workspaceId),
);

/// Active and archived conversations of a workspace (SPEC-056 R6).
@immutable
class ConversationLists {
  const ConversationLists({this.active = const [], this.archived = const []});

  /// Split of [all] (newest activity first): active keep that order, archived
  /// go newest archive first.
  factory ConversationLists.of(List<Conversation> all) {
    final active = <Conversation>[];
    final archived = <Conversation>[];
    for (final c in all) {
      (c.archivedAt == null ? active : archived).add(c);
    }
    archived.sort((a, b) {
      final byTime = b.archivedAt!.compareTo(a.archivedAt!);
      return byTime != 0 ? byTime : b.id.compareTo(a.id);
    });
    return ConversationLists(active: active, archived: archived);
  }

  static const empty = ConversationLists();

  final List<Conversation> active;
  final List<Conversation> archived;

  Conversation? byId(int? id) {
    if (id == null) return null;
    for (final c in active) {
      if (c.id == id) return c;
    }
    for (final c in archived) {
      if (c.id == id) return c;
    }
    return null;
  }
}

final conversationListsProvider = Provider.family<ConversationLists, int>((
  ref,
  workspaceId,
) {
  final all = ref.watch(conversationsProvider(workspaceId)).value;
  return all == null ? ConversationLists.empty : ConversationLists.of(all);
});

/// Auto-dispose: only the Prompt screen listens (no drift stream left open
/// after leaving it).
final savedPromptsProvider = StreamProvider.autoDispose<List<SavedPrompt>>(
  (ref) => ref.watch(savedPromptsRepoProvider).watchAll(),
);

/// Snippets of a workspace, used last first (SPEC-078 R6).
final snippetsProvider = StreamProvider.family<List<Snippet>, int>(
  (ref, workspaceId) => ref.watch(snippetsRepoProvider).watch(workspaceId),
);

/// Hashes of the codes saved in a workspace (P9): one query for every block
/// of the timeline.
final snippetHashesProvider = StreamProvider.family<Set<String>, int>(
  (ref, workspaceId) => ref.watch(snippetsRepoProvider).hashes(workspaceId),
);

final agentSettingsProvider = StreamProvider<List<AgentSetting>>(
  (ref) => ref.watch(agentSettingsRepoProvider).watchAll(),
);

final mcpToolRulesProvider = StreamProvider.family<List<McpToolRule>, String>(
  (ref, server) => ref.watch(mcpToolRulesRepoProvider).watchForServer(server),
);

// --- preferences ------------------------------------------------------------

/// In-memory copy of `app_settings`, loaded by the splash ([load]) so that
/// notifiers can read preferences synchronously in `build`. Writes go to the
/// database in the background.
class AppSettingsController extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  AppSettingsRepo get _repo => ref.read(appSettingsRepoProvider);

  bool _loaded = false;

  /// Whether [load] ran: before it the map is empty, not "nothing stored",
  /// so a reader that merges and writes back waits for it.
  bool get loaded => _loaded;

  Future<void> load() async {
    state = await _repo.getAll();
    _loaded = true;
  }

  String? get(String key) => state[key];

  int? getInt(String key) => int.tryParse(state[key] ?? '');

  Future<void> set(String key, String value) {
    if (state[key] == value) return Future.value();
    state = {...state, key: value};
    return _persist(() => _repo.set(key, value));
  }

  Future<void> remove(String key) {
    if (!state.containsKey(key)) return Future.value();
    state = {...state}..remove(key);
    return _persist(() => _repo.remove(key));
  }

  Future<void> _persist(Future<Object?> Function() write) async {
    try {
      await write();
    } catch (e, st) {
      debugPrint('app_settings: falha ao gravar — $e\n$st');
    }
  }
}

final appSettingsProvider =
    NotifierProvider<AppSettingsController, Map<String, String>>(
      AppSettingsController.new,
    );

// --- active workspace -------------------------------------------------------

/// Workspace stored in `app_settings` (null = none selected / not loaded).
final activeWorkspaceProvider = Provider<Workspace?>((ref) {
  final id = int.tryParse(
    ref.watch(appSettingsProvider)[AppSettingKeys.activeWorkspace] ?? '',
  );
  if (id == null) return null;
  final list = ref.watch(workspacesProvider).value ?? const <Workspace>[];
  for (final w in list) {
    if (w.id == id) return w;
  }
  return null;
});

/// Validates a folder and returns its git root (see [resolveGitRoot]).
/// Overridden in widget tests, where real file system futures do not run.
final gitRootResolverProvider = Provider<Future<String> Function(String)>(
  (ref) =>
      (folder) => resolveGitRoot(folder, run: ref.read(processRunnerProvider)),
);

/// Opens the native folder chooser; returns null when cancelled.
/// Overridden in widget tests, where platform channels do not answer.
final directoryPickerProvider =
    Provider<Future<String?> Function({String? initialDirectory})>(
      (ref) =>
          ({initialDirectory}) => getDirectoryPath(
            initialDirectory: initialDirectory,
            confirmButtonText: 'Selecionar',
          ),
    );

/// Opens the native file chooser (several files); empty when cancelled.
/// Overridden in widget tests, where platform channels do not answer.
final filePickerProvider =
    Provider<Future<List<String>> Function({String? initialDirectory})>(
      (ref) =>
          ({initialDirectory}) async => [
            for (final f in await openFiles(
              initialDirectory: initialDirectory,
              confirmButtonText: 'Anexar',
            ))
              f.path,
          ],
    );

/// Select / add / remove workspaces (title bar selector).
class WorkspaceActions {
  WorkspaceActions(this._ref);

  final Ref _ref;

  Future<void> select(int id) => _ref
      .read(appSettingsProvider.notifier)
      .set(AppSettingKeys.activeWorkspace, '$id');

  /// Validates [folder] (exists + git repository), registers its repository
  /// root and makes it active. Throws [InvalidWorkspaceFolder].
  Future<Workspace> addFolder(String folder) async {
    final root = await _ref.read(gitRootResolverProvider)(folder);
    final ws = await _ref
        .read(workspacesRepoProvider)
        .add(path: root, name: folderName(root));
    await select(ws.id);
    return ws;
  }

  /// `git init` in [folder] (see [RepoSetup.init]), then adds it.
  Future<Workspace> initFolder(
    String folder, {
    bool commitFiles = true,
    String? remoteUrl,
  }) async {
    await _ref
        .read(repoSetupProvider)
        .init(folder, commitFiles: commitFiles, remoteUrl: remoteUrl);
    return addFolder(folder);
  }

  /// `git clone` [url] into [folder] (see [RepoSetup.clone]), then adds the
  /// clone.
  Future<Workspace> cloneInto(String folder, String url) async =>
      addFolder(await _ref.read(repoSetupProvider).clone(folder, url));

  /// Unregisters the workspace (data rows cascade; files are untouched).
  Future<void> remove(int id) async {
    final settings = _ref.read(appSettingsProvider.notifier);
    if (settings.getInt(AppSettingKeys.activeWorkspace) == id) {
      await settings.remove(AppSettingKeys.activeWorkspace);
    }
    await _ref.read(workspacesRepoProvider).delete(id);
  }
}

final workspaceActionsProvider = Provider(WorkspaceActions.new);
