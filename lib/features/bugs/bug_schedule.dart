// SPEC-117 T5 · Agendamento (R21, P4).
//
// The scheduled scan runs only with the app open: at start and on a timer
// (every 10 minutes). Nothing is installed in the system. Per workspace with
// `bugs.agendar` ≠ desligado:
//
// - semanal: 7 days after the last scheduled run, the changes since its head
//   (the first time, since the commit of 7 days ago). Overdue at start (the
//   time passed with the app closed) → runs and leaves a notice in the bell.
// - apos-merge: when the default branch (local or the remote's tracking ref)
//   moves forward, the changes of that move.
//
// Always quick, never proves, `scheduled: true`. Rings the bell only for a
// finding high or critical with confidence medium or high.
//
// SPEC-120 D7: the schedule becomes rules ("Bugs depois do merge", "Bugs
// toda semana"). Until a workspace converts its `bugs.agendar`, this
// scheduler is a source of the automation engine: the engine ticks it
// ([bugScheduleLegacyPeriod]) instead of a timer of its own, and "Pausar
// automáticos" holds it ([BugScheduleAction.paused]: nothing is consumed,
// the next check after the pause scans what it missed). A workspace whose
// `automacoes:` already has the bug finder on the same event leaves it to
// the rule.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yaml/yaml.dart';

import '../../core/git/git_service.dart';
import '../../data/providers.dart';
import '../activities/automation_pause.dart';
import '../automations/automation_rule.dart';
import '../project/project_config.dart';
import '../repository/repository_info.dart';
import 'bug_contract.dart';

// --- config ---------------------------------------------------------------------

/// What the schedule reads of `bugs:` in config.yml ([BugsConfig]).
@immutable
class BugScheduleConfig {
  const BugScheduleConfig({
    this.schedule = BugSchedule.off,
    this.focuses = const [],
    this.tokenCap = defaultBugTokenCap,
  });

  final BugSchedule schedule;

  /// `bugs.focos`; empty = [BugFocus.defaults].
  final List<BugFocus> focuses;

  /// `bugs.teto-tokens`.
  final int tokenCap;

  List<BugFocus> get effectiveFocuses =>
      focuses.isEmpty ? BugFocus.defaults : focuses;

  /// Parses the `bugs:` section of the text of a config.yml.
  static BugScheduleConfig parse(String yamlText) {
    final Object? doc;
    try {
      doc = loadYaml(yamlText);
    } catch (_) {
      return const BugScheduleConfig();
    }
    if (doc is! Map) return const BugScheduleConfig();
    final bugs = doc['bugs'];
    if (bugs is! Map) return const BugScheduleConfig();
    final rawFocuses = bugs['focos'];
    final keys = rawFocuses is List
        ? rawFocuses.map((e) => '$e'.trim())
        : rawFocuses is String
        ? rawFocuses.split(',').map((e) => e.trim())
        : const <String>[];
    final focuses = <BugFocus>{for (final k in keys) ?BugFocus.fromKey(k)}
        .toList();
    final cap = bugs['teto-tokens'];
    return BugScheduleConfig(
      schedule: BugSchedule.fromKey(
        bugs['agendar'] == null ? null : '${bugs['agendar']}'.trim(),
      ),
      focuses: focuses,
      tokenCap: cap is int && cap > 0
          ? cap
          : int.tryParse('${cap ?? ''}') ?? defaultBugTokenCap,
    );
  }
}

/// The event of the rule that replaces [schedule] (SPEC-120 D7).
AutomationEvent? bugScheduleRuleEvent(BugSchedule schedule) =>
    switch (schedule) {
      BugSchedule.afterMerge => AutomationEvent.merge,
      BugSchedule.weekly => AutomationEvent.schedule,
      BugSchedule.off => null,
    };

/// [config] already has a rule with the bug finder on the event of
/// [schedule]: the rule runs it, not the old schedule (D7).
bool bugScheduleHasRule(AutomationsConfig config, BugSchedule schedule) {
  final event = bugScheduleRuleEvent(schedule);
  return event != null &&
      config.rules.any(
        (r) => r.action == AutomationAction.bugFinder && r.event == event,
      );
}

/// The `bugs:` of the workspace at [workspacePath] (defaults when absent).
/// Off when `automacoes:` already has the rule of the schedule (D7).
BugScheduleConfig readBugScheduleConfig(String workspacePath) {
  try {
    final config = ProjectConfig.loadSync(workspacePath);
    final b = config.bugs;
    return BugScheduleConfig(
      schedule: bugScheduleHasRule(config.automations, b.schedule)
          ? BugSchedule.off
          : b.schedule,
      focuses: b.focuses,
      tokenCap: b.tokenCap,
    );
  } catch (_) {
    return const BugScheduleConfig();
  }
}

final bugScheduleConfigProvider =
    Provider<BugScheduleConfig Function(String workspacePath)>(
      (ref) => readBugScheduleConfig,
    );

// --- git ------------------------------------------------------------------------

/// The git the schedule needs (faked in tests).
abstract class BugScheduleGit {
  /// HEAD of the checkout at [path] (null without commits).
  Future<String?> head(String path);

  /// Heads of the default branch: the local one and the remote's tracking
  /// ref (each null when absent).
  Future<({String? local, String? remote})> defaultBranchHeads(String path);

  /// `git merge-base --is-ancestor <ancestor> <descendant>`.
  Future<bool> isAncestor(String path, String ancestor, String descendant);

  /// `git rev-list -1 --before=<before> HEAD` (null when HEAD is younger).
  Future<String?> commitBefore(String path, DateTime before);
}

class GitBugScheduleGit implements BugScheduleGit {
  GitBugScheduleGit(this._gitFor);

  final GitService Function(String root) _gitFor;

  @override
  Future<String?> head(String path) => _gitFor(path).headSha();

  @override
  Future<({String? local, String? remote})> defaultBranchHeads(
    String path,
  ) async {
    final info = await readRepositoryInfo(
      path,
      _gitFor,
      configuredBase: ProjectConfig.loadSync(path).baseBranch,
    );
    final git = _gitFor(path);
    final branch = info.defaultBranch;
    return (
      local: await git.resolveRef('refs/heads/$branch'),
      remote: info.remote == null
          ? null
          : await git.resolveRef('refs/remotes/${info.remote}/$branch'),
    );
  }

  @override
  Future<bool> isAncestor(
    String path,
    String ancestor,
    String descendant,
  ) async {
    try {
      await _gitFor(path)
          .git(['merge-base', '--is-ancestor', ancestor, descendant]);
      return true;
    } on GitException {
      return false;
    }
  }

  @override
  Future<String?> commitBefore(String path, DateTime before) async {
    try {
      final out = (await _gitFor(path).git([
        'rev-list',
        '-1',
        '--before=${before.toUtc().toIso8601String()}',
        'HEAD',
      ])).trim();
      return out.isEmpty ? null : out;
    } on GitException {
      return null;
    }
  }
}

final bugScheduleGitProvider = Provider<BugScheduleGit>(
  (ref) => GitBugScheduleGit(ref.watch(gitServiceFactoryProvider)),
);

/// Where the default branch went since the head last seen.
enum DefaultBranchMoveKind {
  /// No default branch (no commits, no remote's ref).
  absent,

  /// Nothing seen yet, or the history was rewritten (reset, force push):
  /// remember [DefaultBranchMove.head] and start again from there.
  seed,

  /// Still at (or behind) the head seen.
  same,

  /// Moved forward to [DefaultBranchMove.head].
  ahead,
}

@immutable
class DefaultBranchMove {
  const DefaultBranchMove(this.kind, [this.head]);

  final DefaultBranchMoveKind kind;

  /// [DefaultBranchMoveKind.seed]: the head to remember;
  /// [DefaultBranchMoveKind.ahead]: the furthest head ahead of the one seen.
  final String? head;
}

/// The move of the default branch (local or the remote's tracking ref) of
/// [path] since [seen]. Shared by the after-merge schedule and the merge
/// source of the automations (SPEC-120 D7).
Future<DefaultBranchMove> defaultBranchMove(
  BugScheduleGit git,
  String path,
  String? seen,
) async {
  final heads = await git.defaultBranchHeads(path);
  final candidates = {?heads.local, ?heads.remote}.toList();
  if (candidates.isEmpty) {
    return const DefaultBranchMove(DefaultBranchMoveKind.absent);
  }

  // The furthest of the candidates (the local one when they diverge).
  Future<String> furthest(List<String> list) async {
    var best = list.first;
    for (final c in list.skip(1)) {
      if (c != best && await git.isAncestor(path, best, c)) best = c;
    }
    return best;
  }

  if (seen == null) {
    return DefaultBranchMove(
      DefaultBranchMoveKind.seed,
      await furthest(candidates),
    );
  }
  final ahead = <String>[
    for (final c in candidates)
      if (c != seen && await git.isAncestor(path, seen, c)) c,
  ];
  if (ahead.isNotEmpty) {
    return DefaultBranchMove(
      DefaultBranchMoveKind.ahead,
      await furthest(ahead),
    );
  }
  final behindOrSame = <bool>[
    for (final c in candidates)
      c == seen || await git.isAncestor(path, c, seen),
  ];
  if (behindOrSame.every((b) => b)) {
    return const DefaultBranchMove(DefaultBranchMoveKind.same);
  }
  return DefaultBranchMove(
    DefaultBranchMoveKind.seed,
    await furthest(candidates),
  );
}

// --- clock, period, keys ----------------------------------------------------------

final bugScheduleClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// How often the automation engine ticks the schedule (SPEC-120 D7).
const bugScheduleLegacyPeriod = Duration(minutes: 10);

/// "Pausar automáticos" (SPEC-076 R8, SPEC-120 R11), read at each check.
final bugSchedulePausedProvider = Provider<bool Function()>(
  (ref) =>
      () => automationPaused(ref),
);

/// How often [BugScheduler.start] checks on its own timer (null = only when
/// called: the tests, where a periodic timer would outlive the test). The
/// app does not call it: the automation engine ticks the scheduler.
final bugSchedulePeriodProvider = Provider<Duration?>(
  (ref) => Platform.environment.containsKey('FLUTTER_TEST')
      ? null
      : const Duration(minutes: 10),
);

/// The weekly cadence.
const bugScheduleWeek = Duration(days: 7);

/// `app_settings`: the last weekly run of a workspace (JSON `at`, `sha`).
String bugScheduleWeeklyKey(int workspaceId) =>
    'bugs.agenda.semanal.$workspaceId';

/// `app_settings`: the head of the default branch already scanned (or seen
/// first) by the after-merge schedule of a workspace.
String bugScheduleMergeKey(int workspaceId) => 'bugs.agenda.merge.$workspaceId';

/// The bell notice of an overdue weekly scan (R21).
const bugScheduleLateNotice =
    'A varredura semanal de bugs estava atrasada e rodou agora';

// --- the scheduler ----------------------------------------------------------------

/// What one check of a workspace did.
enum BugScheduleAction {
  /// Schedule off, not due, nothing new.
  none,

  /// "Pausar automáticos" is on: nothing is consumed (SPEC-120 R11).
  paused,

  /// Due, but a scan of the workspace is running: tried again later.
  busy,

  /// First sight of the default branch (after-merge): only remembered.
  seeded,

  /// Due, but nothing changed since the last run: only recorded.
  nothingNew,
  started,
}

@immutable
class BugScheduleOutcome {
  const BugScheduleOutcome(
    this.action, {
    this.scanId,
    this.request,
    this.late = false,
    this.done,
  });

  final BugScheduleAction action;
  final int? scanId;
  final BugScanRequest? request;

  /// The weekly scan was overdue at start (the notice was left).
  final bool late;

  /// Completes when the started scan finished and the bell was decided.
  final Future<void>? done;
}

class BugScheduler {
  BugScheduler(this._ref);

  final Ref _ref;
  Timer? _timer;

  /// When this app run started checking: a weekly run due before it was
  /// missed with the app closed.
  DateTime? _startedAt;

  /// Workspaces with a check or a scheduled scan in flight.
  final _busy = <int>{};

  DateTime _now() => _ref.read(bugScheduleClockProvider)();

  /// Checks every workspace now and keeps checking every
  /// [bugSchedulePeriodProvider].
  Future<void> start() {
    _startedAt ??= _now();
    final period = _ref.read(bugSchedulePeriodProvider);
    if (period != null && _timer == null) {
      _timer = Timer.periodic(period, (_) => unawaited(tick()));
    }
    return tick();
  }

  /// One check of every workspace.
  Future<List<BugScheduleOutcome>> tick() async {
    _startedAt ??= _now();
    final List<Workspace> all;
    try {
      all = await _ref.read(workspacesRepoProvider).getAll();
    } catch (e) {
      debugPrint('Agenda de bugs: $e');
      return const [];
    }
    return [for (final ws in all) await check(ws)];
  }

  /// One check of [ws].
  Future<BugScheduleOutcome> check(Workspace ws) async {
    _startedAt ??= _now();
    if (_busy.contains(ws.id)) {
      return const BugScheduleOutcome(BugScheduleAction.busy);
    }
    final config = _ref.read(bugScheduleConfigProvider)(ws.path);
    if (config.schedule == BugSchedule.off) {
      return const BugScheduleOutcome(BugScheduleAction.none);
    }
    if (_ref.read(bugSchedulePausedProvider)()) {
      return const BugScheduleOutcome(BugScheduleAction.paused);
    }
    _busy.add(ws.id);
    var keep = false;
    try {
      final out = switch (config.schedule) {
        BugSchedule.weekly => await _weekly(ws, config),
        BugSchedule.afterMerge => await _afterMerge(ws, config),
        BugSchedule.off => const BugScheduleOutcome(BugScheduleAction.none),
      };
      if (out.done != null) {
        keep = true;
        unawaited(out.done!.whenComplete(() => _busy.remove(ws.id)));
      }
      return out;
    } catch (e) {
      debugPrint('Agenda de bugs (${ws.name}): $e');
      return const BugScheduleOutcome(BugScheduleAction.none);
    } finally {
      if (!keep) _busy.remove(ws.id);
    }
  }

  bool _scanRunning(Workspace ws) =>
      _ref.read(bugScanApiProvider).runningScan(ws) != null;

  Future<BugScheduleOutcome> _weekly(
    Workspace ws,
    BugScheduleConfig config,
  ) async {
    final settings = _ref.read(appSettingsRepoProvider);
    final git = _ref.read(bugScheduleGitProvider);
    final now = _now();
    final last = decodeBugScheduleWeekly(
      await settings.get(bugScheduleWeeklyKey(ws.id)),
    );
    final due = last?.at.add(bugScheduleWeek);
    if (due != null && now.isBefore(due)) {
      return const BugScheduleOutcome(BugScheduleAction.none);
    }
    if (_scanRunning(ws)) {
      return const BugScheduleOutcome(BugScheduleAction.busy);
    }
    final head = await git.head(ws.path);
    if (head == null) return const BugScheduleOutcome(BugScheduleAction.none);
    final since =
        last?.sha ??
        await git.commitBefore(ws.path, now.subtract(bugScheduleWeek));
    Future<void> record() => settings.set(
      bugScheduleWeeklyKey(ws.id),
      jsonEncode({'at': now.toIso8601String(), 'sha': head}),
    );
    if (since == head) {
      await record();
      return const BugScheduleOutcome(BugScheduleAction.nothingNew);
    }
    final request = _request(
      since == null ? const BugScope.repository() : BugScope.since(since),
      config,
    );
    final id = await _ref.read(bugScanApiProvider).start(ws, request);
    await record();
    final late = due != null && due.isBefore(_startedAt!);
    if (late) {
      await _bell('Varredura de bugs', '$bugScheduleLateNotice · ${ws.name}');
    }
    return BugScheduleOutcome(
      BugScheduleAction.started,
      scanId: id,
      request: request,
      late: late,
      done: _follow(ws, id),
    );
  }

  Future<BugScheduleOutcome> _afterMerge(
    Workspace ws,
    BugScheduleConfig config,
  ) async {
    final settings = _ref.read(appSettingsRepoProvider);
    final git = _ref.read(bugScheduleGitProvider);
    final key = bugScheduleMergeKey(ws.id);
    final seen = await settings.get(key);
    final move = await defaultBranchMove(git, ws.path, seen);
    switch (move.kind) {
      case DefaultBranchMoveKind.absent:
      case DefaultBranchMoveKind.same:
        return const BugScheduleOutcome(BugScheduleAction.none);
      case DefaultBranchMoveKind.seed:
        await settings.set(key, move.head!);
        return const BugScheduleOutcome(BugScheduleAction.seeded);
      case DefaultBranchMoveKind.ahead:
        break;
    }
    if (_scanRunning(ws)) {
      return const BugScheduleOutcome(BugScheduleAction.busy);
    }
    final next = move.head!;
    final request = _request(BugScope.since('$seen..$next'), config);
    final id = await _ref.read(bugScanApiProvider).start(ws, request);
    await settings.set(key, next);
    return BugScheduleOutcome(
      BugScheduleAction.started,
      scanId: id,
      request: request,
      done: _follow(ws, id),
    );
  }

  BugScanRequest _request(BugScope scope, BugScheduleConfig config) =>
      BugScanRequest(
        scope: scope,
        focuses: config.effectiveFocuses,
        depth: BugScanDepth.quick,
        prove: false,
        tokenCap: config.tokenCap,
        scheduled: true,
      );

  /// Waits for the scan [scanId] to end; rings the bell only for a serious
  /// finding with confidence medium or high (else it stays in the history).
  Future<void> _follow(Workspace ws, int scanId) async {
    try {
      await _ref.read(bugScanApiProvider).progress(scanId).drain<void>();
    } catch (e) {
      debugPrint('Agenda de bugs (${ws.name}): $e');
    }
    try {
      final serious = notifiableFindings(
        await _ref.read(bugStoreProvider).findings(scanId),
      );
      if (serious.isEmpty) return;
      final n = serious.length;
      await _bell(
        n == 1 ? 'Bug grave encontrado' : 'Bugs graves encontrados',
        '${ws.name}: $n ${n == 1 ? 'achado alto ou crítico' : 'achados altos ou críticos'} '
        'na varredura agendada',
      );
    } catch (e) {
      debugPrint('Agenda de bugs (${ws.name}): $e');
    }
  }

  Future<void> _bell(String title, String body) => _ref
      .read(notificationsRepoProvider)
      .add(title: title, body: body, section: 'project')
      .catchError((Object e) => debugPrint('Agenda de bugs: $e'));

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// The findings a scheduled scan rings the bell for (R21): high or critical,
/// confidence medium or high, not dismissed.
List<BugFinding> notifiableFindings(Iterable<BugFinding> findings) => [
  for (final f in findings)
    if (f.severity.serious &&
        f.confidence.level >= BugConfidence.medium.level &&
        f.state != BugFindingState.dismissed)
      f,
];

/// The last weekly run kept under [bugScheduleWeeklyKey].
({DateTime at, String? sha})? decodeBugScheduleWeekly(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final j = jsonDecode(raw) as Map<String, Object?>;
    final at = DateTime.tryParse('${j['at']}');
    if (at == null) return null;
    return (at: at, sha: j['sha'] as String?);
  } catch (_) {
    return null;
  }
}

final bugSchedulerProvider = Provider<BugScheduler>((ref) {
  final s = BugScheduler(ref);
  ref.onDispose(s.dispose);
  return s;
});
