// SPEC-123 T1 · The registry `needsMe` (R1–R5): everything that waits for a
// decision of the person, in every open workspace, in the order of the box
// "Para você". Derived in memory from the sources (D1), like `buildInbox`;
// only the snoozes and dismissals of T2 are stored.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../data/providers.dart';
import '../activities/activities_state.dart' show activitiesProvider;
import '../activities/activity.dart';
import '../board/board_rules.dart' show StepView;
import '../board/board_screen.dart' show specStepsProvider;
import '../board/spec_runner.dart' show WorktreePrep, worktreePrepProvider;
import '../board/widgets/duel_dialog.dart' show openDuelsProvider;
import '../automations/automation_store.dart' show AutomationRequest;
import '../automations/automations_backend.dart'
    show automationAllRequestsProvider;
import '../bugs/bug_contract.dart';
import '../bugs/widgets/bug_screen_providers.dart'
    show bugFindingsProvider, bugScansProvider;
import '../debts/debt_board.dart'
    show DebtRowView, DecisionRowView, debtBoardProvider, debtKeyOf;
import '../issues/issue_state_watcher.dart' show issueStateWatcherProvider;
import '../issues/issue_status_cache.dart';
import '../notifications/alert_target.dart';
import '../prompt/conversation_manager.dart';
import '../review/conflict_resolution.dart';
import '../review/pr_babysitter.dart';
import '../review/review_logic.dart';
import '../review/review_service.dart' show reviewQueueProvider;
import '../secrets/secret_blocks.dart';
import '../sessions/session_manager.dart';
import '../specs/spec_file.dart' show SpecDocument;
import 'need_key.dart';
import 'need_snoozes.dart' show needHiddenKeysProvider;
import 'need_sources.dart';

export 'need_key.dart';
export 'need_snoozes.dart';
export 'need_sources.dart';

/// How a badge of the item reads (R8).
enum NeedBadgeTone { neutral, warning, critical }

/// `crítica grave`, `crítico`, `cancelada`, `duelo`.
@immutable
class NeedBadge {
  const NeedBadge(this.label, {this.tone = NeedBadgeTone.neutral});

  final String label;
  final NeedBadgeTone tone;

  @override
  bool operator ==(Object other) =>
      other is NeedBadge && other.label == label && other.tone == tone;

  @override
  int get hashCode => Object.hash(label, tone);

  @override
  String toString() => label;
}

/// One thing that waits for the person (R1).
@immutable
class NeedItem {
  NeedItem({
    required this.key,
    required this.kind,
    NeedBand? band,
    required this.workspaceId,
    required this.workspaceName,
    required this.ref,
    required this.title,
    required this.reason,
    required this.since,
    required this.target,
    this.seed,
    this.stamp = '',
    this.boosted = false,
    this.badges = const [],
    this.sessionId,
    this.conversationId,
    this.specId,
    this.specCode,
    this.spec,
    this.step,
    this.approval,
    this.finding,
    this.debtLink,
    this.issueNumber,
    this.prNumber,
    this.activityId,
    this.alertKey,
  }) : band = band ?? kind.band;

  /// Stable: the kind and the id of the source (see [NeedKey]). Survives
  /// reopening the app; T2 stores the snoozes against it.
  final String key;
  final NeedKind kind;
  final NeedBand band;
  final int workspaceId;
  final String workspaceName;

  /// `SPEC-122 · etapa 3`, `PR #498`, `#490`, `bug a1b2c3`.
  final String ref;

  /// One line each.
  final String title;
  final String reason;

  /// Since when it waits ("há 14 min"); the oldest comes first in a band.
  final DateTime since;

  /// Where `Enter` leads (the same [AlertTarget] of SPEC-086).
  final AlertTarget target;

  /// The robot, when an agent is behind it (SPEC-076 R5); null = an icon.
  final String? seed;

  /// The state of the source: a snooze "até a próxima mudança" and a
  /// dismissal end when it changes (T2, R10, R11). Empty = the key says it
  /// all (a new request is a new key).
  final String stamp;

  /// Goes to the top of its band: a gate with a severe critique, a critical
  /// finding (R3).
  final bool boosted;
  final List<NeedBadge> badges;

  final String? sessionId;
  final int? conversationId;
  final int? specId;
  final String? specCode;
  final Spec? spec;

  /// The stopped step of a [NeedKind.step] / step [NeedKind.conflict].
  final StepView? step;

  /// The request "Aprovar" / "Recusar" answer (null for a plan: it is
  /// answered on its screen).
  final PendingApproval? approval;
  final BugFinding? finding;
  final DebtLink? debtLink;
  final int? issueNumber;
  final int? prNumber;

  /// The row of the Atividades this item is (R5, R15): `session:<id>`,
  /// `conv:<id>`, `step:<spec>:<step>`, `secret:<key>`, `pr:<session>`.
  final String? activityId;

  /// The `AgentRequest.key` of the notification with the robot (SPEC-086)
  /// this item is, so T4 can leave the snoozed ones out.
  final String? alertKey;

  /// Only the bands 3 and 4 can be dismissed (R11).
  bool get dismissible => band.dismissible;

  /// "Aprovar" / "Recusar" (R8, R9).
  bool get approvable => approval != null;

  NeedItem copyWith({bool? boosted, List<NeedBadge>? badges}) => NeedItem(
    key: key,
    kind: kind,
    band: band,
    workspaceId: workspaceId,
    workspaceName: workspaceName,
    ref: ref,
    title: title,
    reason: reason,
    since: since,
    target: target,
    seed: seed,
    stamp: stamp,
    boosted: boosted ?? this.boosted,
    badges: badges ?? this.badges,
    sessionId: sessionId,
    conversationId: conversationId,
    specId: specId,
    specCode: specCode,
    spec: spec,
    step: step,
    approval: approval,
    finding: finding,
    debtLink: debtLink,
    issueNumber: issueNumber,
    prNumber: prNumber,
    activityId: activityId,
    alertKey: alertKey,
  );

  @override
  String toString() => 'NeedItem($key, ${band.name})';
}

/// What one workspace gives the registry. Everything but [id] and [name]
/// is optional: a source not loaded yet adds nothing.
@immutable
class NeedsMeWorkspace {
  const NeedsMeWorkspace({
    required this.id,
    required this.name,
    this.sessions = const [],
    this.specs = const [],
    this.stepRows = const [],
    this.conversations = const [],
    this.reviewQueue = const [],
    this.duels = const [],
    this.resolutions = const {},
    this.issues = const {},
    this.issueKept = const {},
    this.bugs = const [],
    this.debtSuggestions = const [],
    this.debts = const [],
    this.decisions = const [],
    this.openQuestions = const {},
    this.queue = const {},
    this.warned = const {},
    this.severeCritiques = const {},
    this.automationRequests = const [],
  });

  final int id;
  final String name;
  final List<Session> sessions;
  final List<Spec> specs;
  final List<SpecStep> stepRows;
  final List<Conversation> conversations;
  final List<ReviewItem> reviewQueue;

  /// The open A/B attempts (`openDuelsProvider`).
  final List<SpecDuel> duels;

  /// The conflict resolution of each session (SPEC-043).
  final Map<String, ConflictResolution> resolutions;

  /// The cached state of the issue of each spec (SPEC-116), by spec id.
  final Map<int, CachedIssueStatus> issues;

  /// What "Manter" stored for the warning of each spec (`dismissKey`).
  final Map<int, String> issueKept;

  /// The findings of the latest scan of the bug finder.
  final List<BugFinding> bugs;

  /// The links of `debt_links` (the pending suggestions among them).
  final List<DebtLink> debtSuggestions;
  final List<DebtRowView> debts;
  final List<DecisionRowView> decisions;

  /// The open questions of the specs about to run, by spec id.
  final Map<int, SpecOpenQuestions> openQuestions;

  /// The specs in the queue of the Autopilot or scheduled, with the label
  /// (`próxima do Autopilot`, `agendada · 18:00`), by spec id.
  final Map<int, String> queue;

  /// Specs the person tried to run with open questions (R4).
  final Set<int> warned;

  /// `specId:stepId` of the gates with a severe critique (SPEC-115).
  final Set<String> severeCritiques;

  /// The pending requests of the rules in the mode "perguntar" (SPEC-120).
  final List<AutomationRequest> automationRequests;
}

/// What is live in the whole app.
@immutable
class NeedsMeLive {
  const NeedsMeLive({
    this.sessions = const SessionManagerState(),
    this.conversations = const ConversationManagerState(),
    this.prWatches = const {},
    this.secrets = const {},
    this.diverted = const {},
    this.preps = const {},
    this.activities = const [],
  });

  final SessionManagerState sessions;
  final ConversationManagerState conversations;
  final Map<String, PrWatch> prWatches;
  final Map<String, PendingSecret> secrets;

  /// Sessions the quota ended and whose step went on elsewhere (SPEC-109).
  final Set<String> diverted;
  final Map<int, WorktreePrep> preps;

  /// The Atividades (SPEC-076): what they say needs the person and no
  /// source covers becomes an item of its own.
  final List<Activity> activities;
}

/// Every item of [workspaces], one per thing (R5), in the order of the box
/// (R3).
List<NeedItem> buildNeedsMe(
  List<NeedsMeWorkspace> workspaces,
  NeedsMeLive live, {
  required DateTime now,
}) {
  final items = <NeedItem>[];
  for (final ws in workspaces) {
    items.addAll([
      ...needsFromApprovals(ws, live),
      ...needsFromSecrets(ws, live),
      ...needsFromAutomations(ws, now: now),
      ...needsFromCritique(needsFromSteps(ws), ws.severeCritiques),
      ...needsFromDuels(ws),
      ...needsFromResolutions(ws),
      ...needsFromPrs(ws, live),
      ...needsFromInterrupted(ws, live, now: now),
      ...needsFromPreps(ws, live, now: now),
      ...needsFromReview(ws),
      ...needsFromOpenQuestions(ws),
      ...needsFromIssues(ws, now: now),
      ...needsFromBugs(ws),
      ...needsFromDebts(ws),
    ]);
  }
  final known = {for (final w in workspaces) w.id};
  items.addAll(
    needsFromActivities([
      for (final a in live.activities)
        if (known.contains(a.workspaceId)) a,
    ], items),
  );
  return sortNeeds(dedupNeeds(items));
}

/// One item per key (R5): the first wins (the sources come before the
/// Atividades).
List<NeedItem> dedupNeeds(Iterable<NeedItem> items) {
  final seen = <String>{};
  return [
    for (final i in items)
      if (seen.add(i.key)) i,
  ];
}

/// The order of the box (R3): band, then the boosted ones, then the oldest
/// first; the key keeps it stable. Workspaces do not change the order.
List<NeedItem> sortNeeds(Iterable<NeedItem> items) =>
    items.toList()..sort((a, b) {
      final band = a.band.index.compareTo(b.band.index);
      if (band != 0) return band;
      if (a.boosted != b.boosted) return a.boosted ? -1 : 1;
      final since = a.since.compareTo(b.since);
      if (since != 0) return since;
      return a.key.compareTo(b.key);
    });

/// Whether the box hides an item (snoozed or dismissed, T2).
typedef NeedHidden = bool Function(NeedItem item);

bool _noneHidden(NeedItem _) => false;

/// [items] of one workspace ([workspaceId], null = all, D6), of one band
/// ([band], null = all, R9) and not [hidden].
List<NeedItem> filterNeeds(
  Iterable<NeedItem> items, {
  int? workspaceId,
  NeedBand? band,
  NeedHidden hidden = _noneHidden,
}) => [
  for (final i in items)
    if ((workspaceId == null || i.workspaceId == workspaceId) &&
        (band == null || i.band == band) &&
        !hidden(i))
      i,
];

/// The numbers of the box: the total, by band and by workspace (R13, R14).
@immutable
class NeedCounts {
  const NeedCounts({
    this.total = 0,
    this.byBand = const {},
    this.byWorkspace = const {},
  });

  factory NeedCounts.of(Iterable<NeedItem> items) {
    final band = <NeedBand, int>{};
    final ws = <int, int>{};
    var total = 0;
    for (final i in items) {
      total++;
      band[i.band] = (band[i.band] ?? 0) + 1;
      ws[i.workspaceId] = (ws[i.workspaceId] ?? 0) + 1;
    }
    return NeedCounts(total: total, byBand: band, byWorkspace: ws);
  }

  final int total;
  final Map<NeedBand, int> byBand;
  final Map<int, int> byWorkspace;

  int ofBand(NeedBand b) => byBand[b] ?? 0;
  int ofWorkspace(int id) => byWorkspace[id] ?? 0;

  @override
  bool operator ==(Object other) =>
      other is NeedCounts &&
      other.total == total &&
      mapEquals(other.byBand, byBand) &&
      mapEquals(other.byWorkspace, byWorkspace);

  @override
  int get hashCode => Object.hash(
    total,
    Object.hashAllUnordered(byBand.entries.map((e) => (e.key, e.value))),
    Object.hashAllUnordered(byWorkspace.entries.map((e) => (e.key, e.value))),
  );
}

// --- providers -----------------------------------------------------------------

/// How many open questions the spec file [text] has (R4); 0 without a
/// file.
int openQuestionsCount(String? text) =>
    text == null ? 0 : SpecDocument.parse(text).openQuestions.length;

/// The specs about to run with open questions that the app warned of (R4):
/// the manual "Executar" that showed the warning and was not run anyway,
/// and the specs the Autopilot, "Executar tudo" or the palette started with
/// questions open (nobody saw them). They stay in the box until the
/// questions are answered, the person runs it anyway or the spec is done.
class NeedRunWarnings extends Notifier<Set<int>> {
  @override
  Set<int> build() => const {};

  void warn(int specId) {
    if (!state.contains(specId)) state = {...state, specId};
  }

  void clear(int specId) {
    if (state.contains(specId)) state = {...state}..remove(specId);
  }

  /// The spec [specId] is about to run with the file [text]: warns when it
  /// has open questions, clears when it has none. Returns how many.
  int check(int specId, String? text) {
    final n = openQuestionsCount(text);
    n > 0 ? warn(specId) : clear(specId);
    return n;
  }
}

final needRunWarningsProvider = NotifierProvider<NeedRunWarnings, Set<int>>(
  NeedRunWarnings.new,
);

/// The findings of the latest finished scan of a workspace (SPEC-117).
final needBugFindingsProvider = Provider.autoDispose
    .family<List<BugFinding>, int>((ref, workspaceId) {
      final scans = ref.watch(bugScansProvider(workspaceId)).value;
      final latest = scans
          ?.where((s) => s.id != null && s.state != BugScanState.running)
          .firstOrNull;
      if (latest == null) return const [];
      return ref.watch(bugFindingsProvider(latest.id!)).value ?? const [];
    });

/// `specId:stepId` of the steps in `needs_input` whose stored critique is
/// severe (SPEC-115).
final needSevereCritiquesProvider = FutureProvider.autoDispose
    .family<Set<String>, int>((ref, workspaceId) async {
      final rows = ref.watch(specStepsProvider(workspaceId)).value ?? const [];
      final specs = {
        for (final r in rows)
          if (r.status == StepStatus.needsInput) r.specId,
      };
      if (specs.isEmpty) return const {};
      final repo = ref.watch(approachCritiquesRepoProvider);
      final out = <String>{};
      for (final id in specs) {
        out.addAll(severeCritiqueSteps(await repo.ofSpec(id)));
      }
      return out;
    });

/// The file of a spec: its workspace and its path in the repository.
typedef NeedSpecFile = ({int workspaceId, String root, String path});

/// The open questions of a spec file and its date (R4). Read again when the
/// specs of the workspace change (a sync of the file).
final needOpenQuestionsProvider = FutureProvider.autoDispose
    .family<SpecOpenQuestions?, NeedSpecFile>((ref, f) async {
      ref.watch(specsProvider(f.workspaceId));
      final file = File(p.join(f.root, f.path));
      try {
        final text = await file.readAsString();
        return (
          questions: SpecDocument.parse(text).openQuestions,
          since: await file.lastModified(),
        );
      } on FileSystemException {
        return null;
      }
    });

/// Whether the box starts the check of the issues by itself (off under
/// `flutter test`, where it would call the host).
final needWatchesIssuesProvider = Provider<bool>(
  (ref) => !Platform.environment.containsKey('FLUTTER_TEST'),
);

/// Whether the box reads the requests of the rules (SPEC-120) by itself:
/// off under `flutter test`, where the views of the rules read the disk and
/// re-read every minute. Tests of the requests override it.
final needReadsAutomationsProvider = Provider<bool>(
  (ref) => !Platform.environment.containsKey('FLUTTER_TEST'),
);

/// The first check of the issues of a workspace and the timer of 10 min
/// (SPEC-116 R18), started by the box: a cancelled issue enters it without
/// opening the Quadro (criterion 2). Once per workspace while the app runs.
final needIssueWatchProvider = FutureProvider.family<int, int>(
  (ref, workspaceId) => ref.read(issueStateWatcherProvider).watch(workspaceId),
);

/// The inputs of every open workspace.
final needsMeInputProvider = Provider.autoDispose<List<NeedsMeWorkspace>>((
  ref,
) {
  final workspaces = ref.watch(workspacesProvider).value ?? const [];
  final settings = ref.watch(appSettingsProvider);
  final activities = ref.watch(activitiesProvider);
  final warned = ref.watch(needRunWarningsProvider);
  // SPEC-120 R16: the requests of the rules wait for the person too.
  final requests = ref.watch(needReadsAutomationsProvider)
      ? ref.watch(automationAllRequestsProvider)
      : const <(Workspace, AutomationRequest)>[];
  final out = <NeedsMeWorkspace>[];
  for (final ws in workspaces) {
    final sessions = ref.watch(sessionsProvider(ws.id)).value ?? const [];
    final specs = ref.watch(specsProvider(ws.id)).value ?? const <Spec>[];
    final queue = <int, String>{
      for (final a in activities)
        if (a.kind == ActivityKind.queued &&
            a.workspaceId == ws.id &&
            a.specId != null)
          a.specId!: a.status,
    };
    final questions = <int, SpecOpenQuestions>{};
    for (final s in specs) {
      if (!queue.containsKey(s.id) && !warned.contains(s.id)) continue;
      final q = ref
          .watch(
            needOpenQuestionsProvider((
              workspaceId: ws.id,
              root: ws.path,
              path: s.path,
            )),
          )
          .value;
      if (q != null) questions[s.id] = q;
    }
    if (ref.watch(needWatchesIssuesProvider) &&
        specs.any((s) => s.issueNumber != null)) {
      ref.listen(needIssueWatchProvider(ws.id), (_, _) {});
    }
    final issues = <int, CachedIssueStatus>{};
    final kept = <int, String>{};
    for (final s in specs) {
      if (s.issueNumber == null) continue;
      if (ref.watch(issueStatusProvider(s.id)) case final c?) issues[s.id] = c;
      if (settings[AppSettingKeys.specIssueWarnDismissed(s.id)] case final k?) {
        kept[s.id] = k;
      }
    }
    final board = ref.watch(debtBoardProvider(debtKeyOf(ws)));
    out.add(
      NeedsMeWorkspace(
        id: ws.id,
        name: ws.name,
        sessions: sessions,
        specs: specs,
        stepRows: ref.watch(specStepsProvider(ws.id)).value ?? const [],
        conversations:
            ref.watch(conversationsProvider(ws.id)).value ?? const [],
        reviewQueue: ref.watch(reviewQueueProvider(ws.id)).value ?? const [],
        duels: ref.watch(openDuelsProvider(ws.id)).value ?? const [],
        resolutions: {
          for (final s in sessions)
            s.id: ?ref.watch(conflictResolutionProvider(s.id)),
        },
        issues: issues,
        issueKept: kept,
        bugs: ref.watch(needBugFindingsProvider(ws.id)),
        debtSuggestions: board?.suggestions ?? const [],
        debts: board?.debts ?? const [],
        decisions: board?.decisions ?? const [],
        openQuestions: questions,
        queue: queue,
        warned: warned,
        severeCritiques:
            ref.watch(needSevereCritiquesProvider(ws.id)).value ?? const {},
        automationRequests: [
          for (final (w, r) in requests)
            if (w.id == ws.id) r,
        ],
      ),
    );
  }
  return out;
});

/// Every item, snoozed and dismissed included, in the order of the box.
final needsMeAllProvider = Provider.autoDispose<List<NeedItem>>(
  (ref) => buildNeedsMe(
    ref.watch(needsMeInputProvider),
    NeedsMeLive(
      sessions: ref.watch(sessionManagerProvider),
      conversations: ref.watch(conversationManagerProvider),
      prWatches: ref.watch(prBabysitterProvider),
      secrets: ref.watch(secretBlocksProvider),
      diverted: ref.watch(divertedSessionIdsProvider).value ?? const {},
      preps: ref.watch(worktreePrepProvider),
      activities: ref.watch(activitiesProvider),
    ),
    now: DateTime.now(),
  ),
);

/// What the box hides (snoozed or dismissed, T2): read from
/// `need_snoozes` against the current stamps (see `needHiddenKeys`).
final needHiddenProvider = Provider.autoDispose<NeedHidden>((ref) {
  final keys = ref.watch(needHiddenKeysProvider);
  if (keys.isEmpty) return _noneHidden;
  return (item) => keys.contains(item.key);
});

/// The box: every workspace, without the snoozed and the dismissed. The
/// menu, the tray, the Atividades and the notifications read it (R13–R16).
final needsMeProvider = Provider.autoDispose<List<NeedItem>>(
  (ref) => filterNeeds(
    ref.watch(needsMeAllProvider),
    hidden: ref.watch(needHiddenProvider),
  ),
);

/// The numbers of the box (all workspaces).
final needsMeCountsProvider = Provider.autoDispose<NeedCounts>(
  (ref) => NeedCounts.of(ref.watch(needsMeProvider)),
);

/// The scope of the box: all workspaces (D6) or "Só este workspace".
enum NeedScope { all, active }

class NeedScopeController extends Notifier<NeedScope> {
  @override
  NeedScope build() => NeedScope.all;

  void set(NeedScope scope) => state = scope;
}

final needScopeProvider = NotifierProvider<NeedScopeController, NeedScope>(
  NeedScopeController.new,
);

/// The box in its scope (the list of the Início, R6).
final needsMeScopedProvider = Provider.autoDispose<List<NeedItem>>((ref) {
  final items = ref.watch(needsMeProvider);
  if (ref.watch(needScopeProvider) == NeedScope.all) return items;
  final ws = ref.watch(activeWorkspaceProvider);
  return filterNeeds(items, workspaceId: ws?.id ?? -1);
});
