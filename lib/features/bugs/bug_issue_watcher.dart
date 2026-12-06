// SPEC-117 T4 · R16, R17: o estado dos achados segue a issue e a correção.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/git/issue_host.dart';
import '../../data/db/enums.dart' show SessionStatus;
import '../../data/providers.dart'
    show sessionsRepoProvider, workspacesRepoProvider;
import '../issues/issue_availability.dart';
import '../issues/issue_state_watcher.dart'
    show issueWatchPeriodProvider, withCheckedAt;
import '../issues/issue_sync.dart' show issueSyncClockProvider;
import '../project/project_config.dart';
import 'bug_actions.dart' show bugFindingWithState;
import 'bug_contract.dart';

/// What [f] becomes for the state [s] of its issue (R16); null when nothing
/// changes:
/// - closed as completed or by merge → resolved;
/// - closed as cancelled → dismissed, "issue cancelada";
/// - open again after one of those (reopened) → with issue.
/// Duplicate and not found change nothing (the badge shows them).
BugFinding? bugIssueStateChange(BugFinding f, IssueStatus s) {
  if (f.issue != s.number) return null;
  switch (s.lifecycle) {
    case IssueLifecycle.merged || IssueLifecycle.completed:
      if (f.state == BugFindingState.resolved) return null;
      return bugFindingWithState(f, BugFindingState.resolved);
    case IssueLifecycle.cancelled:
      if (f.state == BugFindingState.dismissed &&
          f.dismissReason == BugDismissReason.issueCancelled) {
        return null;
      }
      return bugFindingWithState(
        f,
        BugFindingState.dismissed,
        reason: BugDismissReason.issueCancelled,
      );
    case IssueLifecycle.open || IssueLifecycle.inReview:
      final closedByIssue =
          f.state == BugFindingState.resolved ||
          (f.state == BugFindingState.dismissed &&
              f.dismissReason == BugDismissReason.issueCancelled);
      return closedByIssue
          ? bugFindingWithState(f, BugFindingState.withIssue)
          : null;
    case IssueLifecycle.duplicate || IssueLifecycle.notFound:
      return null;
  }
}

/// The badge of the issue of each finding (R16), by `"<workspace>#<issue>"`.
/// Read with [bugIssueStatusOf].
class BugIssueStatuses extends Notifier<Map<String, IssueStatus>> {
  @override
  Map<String, IssueStatus> build() => const {};

  void put(int workspaceId, Iterable<IssueStatus> statuses) {
    state = {...state, for (final s in statuses) '$workspaceId#${s.number}': s};
  }
}

final bugIssueStatusesProvider =
    NotifierProvider<BugIssueStatuses, Map<String, IssueStatus>>(
      BugIssueStatuses.new,
    );

/// The last state read of issue [number] of [workspaceId] (null = not
/// checked yet).
IssueStatus? bugIssueStatusOf(
  Map<String, IssueStatus> statuses,
  int workspaceId,
  int number,
) => statuses['$workspaceId#$number'];

/// Checks the findings of a workspace (R16, R17): the issues of the ones
/// with issue, in one query, and the session of the ones being fixed (a
/// session merged by the Review resolves the finding). Same rhythm as the
/// spec issues: now and every [issueWatchPeriodProvider].
class BugIssueWatcher {
  BugIssueWatcher(this._ref);

  final Ref _ref;
  final _timers = <int, Timer>{};
  final _running = <int, Future<int>>{};

  Future<int> watch(int workspaceId) {
    final period = _ref.read(issueWatchPeriodProvider);
    if (period != null && !_timers.containsKey(workspaceId)) {
      _timers[workspaceId] = Timer.periodic(
        period,
        (_) => unawaited(check(workspaceId)),
      );
    }
    return check(workspaceId);
  }

  /// One check (a second call while one runs joins it). Returns how many
  /// findings changed.
  Future<int> check(int workspaceId) =>
      _running[workspaceId] ??= _check(workspaceId).whenComplete(() {
        _running.remove(workspaceId);
      });

  Future<int> _check(int workspaceId) async {
    try {
      final store = _ref.read(bugStoreProvider);
      return await _issues(store, workspaceId) +
          await _fixes(store, workspaceId);
    } catch (e) {
      debugPrint('Estado dos achados: ${'$e'.split('\n').first}');
      return 0;
    }
  }

  Future<int> _issues(BugStore store, int workspaceId) async {
    final linked = [
      for (final f in await store.withIssue(workspaceId))
        if (f.issue != null) f,
    ];
    if (linked.isEmpty) return 0;
    final ws = await _ref.read(workspacesRepoProvider).getById(workspaceId);
    if (ws == null) return 0;
    final config = ProjectConfig.loadSync(ws.path).issues;
    if (!config.checkClosed) return 0;
    final (client, _) = await issueClientOf(_ref, ws);
    if (client == null) return 0;
    final List<IssueStatus> statuses;
    try {
      statuses = await client.statuses(
        linked.map((f) => f.issue!).toSet(),
        cancelledLabels: config.cancelledLabels,
      );
    } catch (e) {
      // A failed check keeps the last badge (SPEC-116 R19).
      debugPrint('Estado das issues dos achados: $e');
      return 0;
    }
    final now = _ref.read(issueSyncClockProvider)();
    final read = [
      for (final s in statuses) s.checkedAt != null ? s : withCheckedAt(s, now),
    ];
    _ref.read(bugIssueStatusesProvider.notifier).put(workspaceId, read);
    final byNumber = {for (final s in read) s.number: s};
    var changed = 0;
    for (final f in linked) {
      final s = byNumber[f.issue];
      if (s == null) continue;
      final next = bugIssueStateChange(f, s);
      if (next == null) continue;
      await store.updateFinding(next);
      changed++;
    }
    return changed;
  }

  /// R17 · "fica resolvido quando a branch é mergeada": the session of the
  /// fix merged by the Review.
  Future<int> _fixes(BugStore store, int workspaceId) async {
    final seen = <String>{};
    final fixing = <BugFinding>[];
    for (final scan in await store.scans(workspaceId)) {
      if (scan.id == null) continue;
      for (final f in await store.findings(scan.id!)) {
        if (f.state == BugFindingState.fixing &&
            f.sessionId != null &&
            seen.add(f.fingerprint)) {
          fixing.add(f);
        }
      }
    }
    if (fixing.isEmpty) return 0;
    final sessions = _ref.read(sessionsRepoProvider);
    var changed = 0;
    for (final f in fixing) {
      final s = await sessions.getById(f.sessionId!);
      if (s?.status != SessionStatus.merged) continue;
      await store.updateFinding(
        bugFindingWithState(f, BugFindingState.resolved),
      );
      changed++;
    }
    return changed;
  }

  void dispose() {
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
  }
}

final bugIssueWatcherProvider = Provider<BugIssueWatcher>((ref) {
  final w = BugIssueWatcher(ref);
  ref.onDispose(w.dispose);
  return w;
});

/// Watched by the Quadro (next to the spec issues) and by the Bugs tab:
/// each time they open, the findings of the workspace are checked.
final bugIssueCheckProvider = FutureProvider.autoDispose.family<int, int>(
  (ref, workspaceId) => ref.read(bugIssueWatcherProvider).watch(workspaceId),
);
