// SPEC-123 T4 · The reading points of the box (R13–R17): the menu, the
// Atividades, the notifications and the Quadro card count from the
// registry `needsMe`, so every number is the same. The tray radar reads it
// in `tray_radar.dart`.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../ui/shell/navigation.dart';
import '../activities/activities_state.dart' show activitiesProvider;
import '../activities/activity.dart';
import '../automations/automations_backend.dart'
    show automationAllRequestsProvider;
import 'needs_me.dart';

// --- the menu (R13) -------------------------------------------------------------

/// The sidebar counters from the box [box] (snoozed and dismissed already
/// out). Início counts the whole box (every workspace); Atividades the live
/// processes of the band 1 ([forYou], the same list the tab "Para você"
/// shows). The screens of one workspace (Quadro, Sessões, Prompt, Review)
/// count the items of [activeWorkspaceId] that are theirs.
Map<AppSection, int> navBadgesOf(
  List<NeedItem> box, {
  required int? activeWorkspaceId,
  int forYou = 0,
}) {
  var tasks = 0, sessions = 0, prompt = 0, review = 0;
  if (activeWorkspaceId != null) {
    for (final i in box) {
      if (i.workspaceId != activeWorkspaceId) continue;
      switch (i.kind) {
        case NeedKind.step:
          tasks++;
        case NeedKind.conflict when i.step != null:
          tasks++;
        case NeedKind.approval || NeedKind.question || NeedKind.plan:
          // Approvals and plans of Prompt conversations count on the Prompt
          // (SPEC-055 R4).
          if (i.conversationId != null) {
            prompt++;
          } else if (i.sessionId != null) {
            sessions++;
          }
        case NeedKind.review || NeedKind.pr:
          review++;
        default:
          break;
      }
    }
  }
  return {
    if (box.isNotEmpty) AppSection.home: box.length,
    if (forYou > 0) AppSection.activities: forYou,
    if (tasks > 0) AppSection.tasks: tasks,
    if (sessions > 0) AppSection.sessions: sessions,
    if (prompt > 0) AppSection.prompt: prompt,
    if (review > 0) AppSection.review: review,
  };
}

// --- the Atividades (R15) -------------------------------------------------------

/// The ids of the [activities] whose band-1 item is in the box [box] (not
/// snoozed): the tab "Para você" and the counter of Atividades. An item
/// without an activity of its own (an A/B duel) lights the activity of its
/// spec that asks for the person.
Set<String> forYouActivityIds(List<Activity> activities, List<NeedItem> box) {
  final ids = <String>{};
  final specs = <(int, int)>{};
  for (final i in box) {
    if (i.band != NeedBand.agent) continue;
    if (i.activityId case final id?) {
      ids.add(id);
    } else if (i.specId case final spec?) {
      specs.add((i.workspaceId, spec));
    }
  }
  return {
    for (final a in activities)
      if (ids.contains(a.id) ||
          (a.needsYou &&
              a.specId != null &&
              specs.contains((a.workspaceId, a.specId!))))
        a.id,
  };
}

/// The tab "Para você" of the Atividades (R15).
final activitiesForYouProvider = Provider.autoDispose<Set<String>>(
  (ref) => forYouActivityIds(
    ref.watch(activitiesProvider),
    ref.watch(needsMeProvider),
  ),
);

/// The requests of the rules (SPEC-120) in the box, not snoozed: they are
/// not activities, but they join the tab "Para você" and its counter.
/// Read from the requests and the snoozes (the same [NeedKey] the box
/// uses), so the screen does not build the whole registry.
final activitiesForYouRequestsProvider = Provider.autoDispose<Set<String>>((
  ref,
) {
  if (!ref.watch(needReadsAutomationsProvider)) return const {};
  final requests = ref.watch(automationAllRequestsProvider);
  if (requests.isEmpty) return const {};
  final hidden = ref.watch(needHiddenKeysProvider);
  final now = DateTime.now();
  return {
    for (final (ws, r) in requests)
      if (!r.expired(now) && !hidden.contains(NeedKey.automation(ws.id, r.id)))
        NeedKey.automation(ws.id, r.id),
  };
});

/// What the tab "Para você" counts: the activities of the band 1 plus the
/// requests of the rules (SPEC-120 R16).
final activitiesForYouCountProvider = Provider.autoDispose<int>(
  (ref) =>
      ref.watch(activitiesForYouProvider).length +
      ref.watch(activitiesForYouRequestsProvider).length,
);

/// Counters of the sidebar (UX v2, SPEC-123 R13): read from the box.
final navBadgesProvider = Provider.autoDispose<Map<AppSection, int>>((ref) {
  // No workspace open: nothing waits, and the registry is not started.
  final ws = ref.watch(activeWorkspaceProvider);
  if (ws == null) return const {};
  return navBadgesOf(
    ref.watch(needsMeProvider),
    activeWorkspaceId: ws.id,
    forYou: ref.watch(activitiesForYouCountProvider),
  );
});

// --- the notifications (R16) ----------------------------------------------------

/// The notification keys (`AgentRequest.key`, SPEC-086) of the items the
/// box hides (snoozed or dismissed): they do not notify.
Set<String> hiddenAlertKeys(Iterable<NeedItem> all, Set<String> hidden) => {
  if (hidden.isNotEmpty)
    for (final i in all)
      if (hidden.contains(i.key)) ?i.alertKey,
};

/// [hiddenAlertKeys] of the registry. Without a snooze stored it does not
/// read the registry.
final needHiddenAlertKeysProvider = Provider.autoDispose<Set<String>>((ref) {
  final hidden = ref.watch(needHiddenKeysProvider);
  if (hidden.isEmpty) return const {};
  return hiddenAlertKeys(ref.watch(needsMeAllProvider), hidden);
});

// --- the Quadro card (R17) ------------------------------------------------------

/// What the box says about one spec, for its card: the reason of its first
/// item and whether every item of it is snoozed or dismissed ("adiado").
/// The pulse of the card does not read it (D7): it follows the source.
@immutable
class NeedCardInfo {
  const NeedCardInfo({
    required this.reason,
    required this.snoozed,
    this.ownReason = true,
  });

  /// `Para você · 2 perguntas em aberto`.
  final String reason;
  final bool snoozed;

  /// Whether the card shows [reason]: false when the card already says it
  /// in its own words ("pronta para review").
  final bool ownReason;

  @override
  bool operator ==(Object other) =>
      other is NeedCardInfo &&
      other.reason == reason &&
      other.snoozed == snoozed &&
      other.ownReason == ownReason;

  @override
  int get hashCode => Object.hash(reason, snoozed, ownReason);
}

/// The card of [specId] from [all] (the registry in the order of the box,
/// snoozed included) and the [hidden] keys. Null = the box has nothing for
/// the spec.
NeedCardInfo? needCardOf(int specId, List<NeedItem> all, Set<String> hidden) {
  NeedItem? first, firstShown;
  for (final i in all) {
    if (i.specId != specId) continue;
    first ??= i;
    if (!hidden.contains(i.key)) {
      firstShown = i;
      break;
    }
  }
  final item = firstShown ?? first;
  if (item == null) return null;
  return NeedCardInfo(
    reason: 'Para você · ${item.reason.split(' · ').first}',
    snoozed: firstShown == null,
    ownReason: item.kind != NeedKind.review,
  );
}

/// The card of each spec ([needCardOf]); read by the Quadro.
final needCardProvider = Provider.autoDispose.family<NeedCardInfo?, int>(
  (ref, specId) => needCardOf(
    specId,
    ref.watch(needsMeAllProvider),
    ref.watch(needHiddenKeysProvider),
  ),
);
