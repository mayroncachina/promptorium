// SPEC-120 T3 · O motor (R5, R8–R12, R18b).
//
// One engine for every rule, only with the app open (D1): it checks at
// start and on a timer, like the `BugScheduler` (clock and period
// injectable, no timer in tests). Per workspace and per rule turned on here
// ([AutomationSwitches.enabledRules]: never a rule "alterada no projeto"):
//
// - reads the event source from the rule's cursor (R8). The first check of
//   a rule in a run of the app is the recovery of what happened with the app
//   closed: the events of one rule become one run per target (a range of
//   merges becomes one scan of the whole range; a missed slot runs once),
//   up to 7 days back; older ones are recorded as "perdida". The bell sums
//   the recovery up in one notice;
// - drops events the rule caused itself (R12, the mark of origin), and the
//   red commit of a CI fix for the actions that touch the PR (R6);
// - "Pausar automáticos" (SPEC-076 R8, R11): the events are counted ("N
//   eventos esperando") and the cursor does not move; back on, the rule
//   waits for "Rodar agora" or "Descartar";
// - ask mode (R5): a request with "Rodar" and "Ignorar", which expires in
//   24 hours;
// - automatic mode: the cap of the day (R9: on hold until tomorrow, said
//   once) and the 5-hour quota (R10: above 80%, on hold until it renews),
//   both without moving the cursor; then the action, with the cap per run;
// - one run of a rule at a time per workspace (R12), and "já em andamento"
//   when the action is running by another path.
//
// The actions are behind [AutomationActionRunner] (T4:
// `automation_actions.dart`); the bell behind [AutomationBell].
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/repos/app_settings_repo.dart';
import '../activities/automation_pause.dart';
import '../activities/quota_forecast.dart';
import '../bugs/bug_schedule.dart'
    show bugScheduleLegacyPeriod, bugSchedulerProvider;
import 'automation_actions.dart';
import 'automation_events.dart';
import 'automation_occurrence.dart';
import 'automation_rule.dart';
import 'automation_store.dart';
import 'automation_switches.dart';

/// R8: how far back the recovery looks.
const automationRecoveryWindow = Duration(days: 7);

/// R10: above this share of the 5-hour window, runs wait.
const automationQuotaLimit = 0.8;

/// The engine's timer: the shortest period of the sources (R7); each source
/// is read at its own [AutomationEventSource.period].
const automationEnginePeriod = automationPrPeriod;

// --- the actions (T4) ----------------------------------------------------------------

/// What the engine asks an action to do.
@immutable
class AutomationRunRequest {
  const AutomationRunRequest({
    required this.workspace,
    required this.rule,
    required this.target,
    required this.occurrences,
    required this.tokenCap,
    required this.origin,
    this.started,
  });

  final Workspace workspace;
  final AutomationRule rule;

  /// R16: the action calls this with the link of what it started (the scan,
  /// the critique, the fix) as soon as it exists, so the screens show "por
  /// regra" on it while it runs. Null in tests that do not care.
  final Future<void> Function(String link)? started;

  /// What the run covers: for a range of merges, the whole range (R8).
  final AutomationTarget target;

  /// The events the run covers, oldest first (empty for a request of the
  /// ask mode, which keeps only their summaries).
  final List<AutomationOccurrence> occurrences;

  /// R9: the cap of this run (the rule's, or what is left of the day).
  final int tokenCap;
  final AutomationRunOrigin origin;

  /// R12: what the action writes (a commit message, a comment) carries this,
  /// so the event it causes does not fire the rule again.
  String get originMark => automationOriginMark(rule.id);
}

/// What an action did.
@immutable
class AutomationActionResult {
  const AutomationActionResult({
    this.result = AutomationRunResult.ran,
    this.tokens = 0,
    this.link,
    this.detail,
  });

  /// [AutomationRunResult.ran], [AutomationRunResult.capped],
  /// [AutomationRunResult.failed] or [AutomationRunResult.alreadyRunning].
  final AutomationRunResult result;
  final int tokens;

  /// What it produced (the scan, the critique, the review round, the fix).
  final String? link;
  final String? detail;
}

/// The six actions (R4), implemented in T4 (`automation_actions.dart`).
abstract class AutomationActionRunner {
  /// R12: the action is already running for [target] by another path (a
  /// scan opened by hand, a CI fix in progress).
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  );

  /// Runs the action; completes when it finished, with what it spent.
  Future<AutomationActionResult> run(AutomationRunRequest request);
}

// The adapters of the six actions and [automationActionRunnerProvider] are
// in `automation_actions.dart` (T4).

// --- what is not a rule yet (D7) ----------------------------------------------------------

/// A schedule the engine also ticks, at its own [period]: the
/// `bugs.agendar` not converted to rules yet (`BugScheduler`, D7), so it
/// runs only with the app open, from the engine's timer, and held by
/// "Pausar automáticos" like the rules.
class AutomationLegacySource {
  const AutomationLegacySource(this.name, this.period, this.tick);

  final String name;
  final Duration period;
  final Future<void> Function() tick;
}

/// The value kept under [automationCursorKey]: the cursor of a source with
/// the event it belongs to (a rule changed to another event starts again).
String automationCursorValue(AutomationEvent event, String cursor) =>
    jsonEncode({'quando': event.key, 'cursor': cursor});

// --- the bell ------------------------------------------------------------------------

/// A notice of the engine (R8 recovery, R9 cap of the day, R5 request).
@immutable
class AutomationNotice {
  const AutomationNotice({
    required this.title,
    required this.body,
    this.workspaceId,
    this.ruleId,
    this.requestId,
  });

  final String title;
  final String body;
  final int? workspaceId;
  final String? ruleId;

  /// A request of the ask mode ("Rodar" / "Ignorar").
  final String? requestId;
}

abstract class AutomationBell {
  Future<void> notify(AutomationNotice notice);
}

/// The bell of the app (`notifications`, section "project").
class NotificationsAutomationBell implements AutomationBell {
  NotificationsAutomationBell(this._ref);

  final Ref _ref;

  @override
  Future<void> notify(AutomationNotice notice) => _ref
      .read(notificationsRepoProvider)
      .add(title: notice.title, body: notice.body, section: 'project');
}

final automationBellProvider = Provider<AutomationBell>(
  NotificationsAutomationBell.new,
);

// --- outcomes ---------------------------------------------------------------------------

/// What one check of a rule did.
enum AutomationCheckKind {
  /// Not due, nothing new, no source.
  none,

  /// First read: only the cursor was kept.
  seeded,

  /// The rule is running (R12): tried again at the next tick.
  busy,

  /// Paused, or waiting for "Rodar agora" / "Descartar" (R11).
  waiting,

  /// Cap of the day or quota (R9, R10).
  held,

  /// Ask mode: a request was left (R5).
  asked,

  /// Everything was older than 7 days (R8).
  lost,

  /// The action started.
  started,

  /// The source failed.
  error,
}

/// Why a rule is on hold.
enum AutomationHoldReason {
  dailyCap('dia', 'teto do dia'),
  quota('cota', 'cota acima de 80%');

  const AutomationHoldReason(this.key, this.label);
  final String key;
  final String label;
}

@immutable
class AutomationCheckOutcome {
  const AutomationCheckOutcome(
    this.kind, {
    required this.workspaceId,
    this.ruleId,
    this.events = 0,
    this.runs = 0,
    this.lost = 0,
    this.hold,
    this.origin,
    this.done,
  });

  final AutomationCheckKind kind;
  final int workspaceId;
  final String? ruleId;

  /// The events the check found (or holds).
  final int events;

  /// The runs started (or the requests left).
  final int runs;

  /// Events older than the recovery window.
  final int lost;
  final AutomationHoldReason? hold;
  final AutomationRunOrigin? origin;

  /// Completes when the started runs finished and were recorded.
  final Future<void>? done;
}

/// The events held by the pause of a rule (R11).
@immutable
class AutomationWaiting {
  const AutomationWaiting(this.ruleId, this.events, this.since);

  final String ruleId;
  final int events;
  final DateTime? since;
}

// --- the engine --------------------------------------------------------------------------

class AutomationEngine {
  AutomationEngine({
    required AppSettingsRepo settings,
    required this._sources,
    required this._runner,
    required this._bell,
    required this._workspaces,
    required this._rules,
    required this._paused,
    required this._quotaUsed,
    this._clock = DateTime.now,
    this._period = automationEnginePeriod,
    AutomationRunLog? log,
    AutomationRequestStore? requests,
    this._legacy = const [],
  }) : _settings = settings,
       log = log ?? AutomationRunLog(settings),
       requests = requests ?? AutomationRequestStore(settings);

  final AppSettingsRepo _settings;
  final Map<AutomationEvent, AutomationEventSource> _sources;
  final AutomationActionRunner _runner;
  final AutomationBell _bell;
  final Future<List<Workspace>> Function() _workspaces;
  final Future<List<AutomationRule>> Function(Workspace ws) _rules;
  final bool Function() _paused;
  final double? Function() _quotaUsed;
  final DateTime Function() _clock;
  final Duration? _period;
  final List<AutomationLegacySource> _legacy;

  /// [AutomationLegacySource.name] → when it was last ticked.
  final _legacyPoll = <String, DateTime>{};

  final AutomationRunLog log;
  final AutomationRequestStore requests;

  Timer? _timer;

  /// `ws/rule` with a run in flight (R12).
  final _running = <String>{};

  /// `ws/rule` → when its source was last read (R7).
  final _lastPoll = <String, DateTime>{};

  /// `ws/rule` checked at least once in this run of the app: the first
  /// check is the recovery (R8).
  final _checked = <String>{};

  /// The first tick is the recovery: its notices become one (R8).
  bool _recovering = true;
  final _recoveryLines = <String>[];
  var _recoveryEvents = 0;
  var _runCounter = 0;

  static String _key(int ws, String rule) => '$ws/$rule';

  /// Checks now and keeps checking every [automationEnginePeriod].
  Future<List<AutomationCheckOutcome>> start() {
    final period = _period;
    if (period != null && _timer == null) {
      _timer = Timer.periodic(period, (_) => unawaited(tick()));
    }
    return tick();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  /// The workspace id whenever the history or the requests change: a run
  /// ended, a request was left or answered. The screens listen to it.
  Stream<int> get changes {
    late final StreamController<int> out;
    final subs = <StreamSubscription<int>>[];
    out = StreamController<int>.broadcast(
      onListen: () => subs
        ..add(log.changes.listen(out.add))
        ..add(requests.changes.listen(out.add)),
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        subs.clear();
      },
    );
    return out.stream;
  }

  /// One check of every rule of every workspace.
  Future<List<AutomationCheckOutcome>> tick() async {
    final List<Workspace> all;
    try {
      all = await _workspaces();
    } catch (e) {
      debugPrint('Automações: $e');
      return const [];
    }
    final out = <AutomationCheckOutcome>[];
    for (final ws in all) {
      await _expire(ws);
      List<AutomationRule> rules;
      try {
        rules = await _rules(ws);
      } catch (e) {
        debugPrint('Automações (${ws.name}): $e');
        continue;
      }
      for (final rule in rules) {
        out.add(await _check(ws, rule));
      }
    }
    if (_recovering) {
      _recovering = false;
      await _flushRecovery();
    }
    await _tickLegacy();
    return out;
  }

  Future<void> _tickLegacy() async {
    for (final l in _legacy) {
      final now = _clock();
      final last = _legacyPoll[l.name];
      if (last != null && now.difference(last) < l.period) continue;
      _legacyPoll[l.name] = now;
      try {
        await l.tick();
      } catch (e) {
        debugPrint('Automações (${l.name}): $e');
      }
    }
  }

  /// One check of [rule] in [ws], now (ignores the period of the source).
  Future<AutomationCheckOutcome> check(Workspace ws, AutomationRule rule) =>
      _check(ws, rule, force: true);

  // --- the check ------------------------------------------------------------------

  Future<AutomationCheckOutcome> _check(
    Workspace ws,
    AutomationRule rule, {
    bool force = false,
    bool release = false,
  }) async {
    final key = _key(ws.id, rule.id);
    AutomationCheckOutcome out(
      AutomationCheckKind kind, {
      int events = 0,
      int runs = 0,
      int lost = 0,
      AutomationHoldReason? hold,
      AutomationRunOrigin? origin,
      Future<void>? done,
    }) => AutomationCheckOutcome(
      kind,
      workspaceId: ws.id,
      ruleId: rule.id,
      events: events,
      runs: runs,
      lost: lost,
      hold: hold,
      origin: origin,
      done: done,
    );

    if (_running.contains(key)) return out(AutomationCheckKind.busy);
    final source = _sources[rule.event];
    if (source == null) return out(AutomationCheckKind.none);
    final now = _clock();
    final last = _lastPoll[key];
    if (!force && last != null && now.difference(last) < source.period) {
      return out(AutomationCheckKind.none);
    }
    _lastPoll[key] = now;
    final recovery = _checked.add(key);
    final origin = recovery
        ? AutomationRunOrigin.recovered
        : AutomationRunOrigin.live;

    final stored = await _readCursor(ws.id, rule);
    final AutomationPoll poll;
    try {
      poll = await source.poll(ws, cursor: stored, conditions: rule.conditions);
    } catch (e) {
      debugPrint('Automações (${rule.id}): $e');
      return out(AutomationCheckKind.error);
    }
    if (stored == null) {
      await _writeCursor(ws.id, rule, poll.cursor);
      return out(AutomationCheckKind.seeded);
    }
    final events = [
      for (final o in poll.occurrences)
        if (rule.matches(o) && !_causedBySelf(rule, o)) o,
    ];

    // R11: paused, the events are counted and the cursor stays.
    final waitingKey = automationWaitingKey(ws.id, rule.id);
    final waiting = await _settings.get(waitingKey);
    if (_paused() || (waiting != null && !release)) {
      if (events.isEmpty && waiting == null) {
        await _writeCursor(ws.id, rule, poll.cursor);
        return out(AutomationCheckKind.none);
      }
      if (events.isNotEmpty) {
        await _settings.set(
          waitingKey,
          jsonEncode({
            'n': events.length,
            'desde': events.first.at.toIso8601String(),
          }),
        );
      }
      return out(AutomationCheckKind.waiting, events: events.length);
    }
    if (release) await _settings.remove(waitingKey);

    if (events.isEmpty) {
      await _writeCursor(ws.id, rule, poll.cursor);
      return out(AutomationCheckKind.none);
    }

    // R8: up to 7 days back; the rest is lost.
    final cutoff = now.subtract(automationRecoveryWindow);
    final lost = [
      for (final o in events)
        if (o.at.isBefore(cutoff)) o,
    ];
    final kept = [
      for (final o in events)
        if (!o.at.isBefore(cutoff)) o,
    ];
    final groups = _group(kept);

    if (rule.mode == AutomationMode.ask) {
      await _writeCursor(ws.id, rule, poll.cursor);
      await _recordLost(ws, rule, lost, origin, now);
      for (final g in groups) {
        await _ask(ws, rule, g, origin, now);
      }
      if (recovery) {
        _noteRecovery(
          events.length,
          kept.isEmpty
              ? null
              : '${rule.name}: ${_plural(kept.length, 'evento esperando', 'eventos esperando')} você',
          lost: lost.length,
        );
      }
      return out(
        groups.isEmpty ? AutomationCheckKind.lost : AutomationCheckKind.asked,
        events: events.length,
        runs: groups.length,
        lost: lost.length,
        origin: origin,
      );
    }

    // R9, R10: on hold without moving the cursor (it runs later, grouped).
    if (groups.isNotEmpty && rule.action.usesTokens) {
      final hold = await _holdReason(ws, rule, now);
      if (hold != null) {
        await _hold(ws, rule, hold, groups, origin, now);
        return out(
          AutomationCheckKind.held,
          events: events.length,
          hold: hold,
          origin: origin,
        );
      }
    }
    await _settings.remove(automationHoldKey(ws.id, rule.id));
    await _writeCursor(ws.id, rule, poll.cursor);
    await _recordLost(ws, rule, lost, origin, now);
    if (groups.isEmpty) {
      if (recovery) _noteRecovery(events.length, null, lost: lost.length);
      return out(
        AutomationCheckKind.lost,
        events: events.length,
        lost: lost.length,
      );
    }
    if (recovery) {
      _noteRecovery(
        events.length,
        kept.length == 1
            ? '${rule.name} rodou para 1 evento'
            : '${rule.name} rodou uma vez para os ${kept.length} eventos',
        lost: lost.length,
      );
    }
    final done = _start(ws, rule, groups, origin);
    return out(
      AutomationCheckKind.started,
      events: events.length,
      runs: groups.length,
      lost: lost.length,
      origin: origin,
      done: done,
    );
  }

  /// R12: an event the rule caused (its mark), or for the actions that
  /// touch the PR the red commit of a CI fix or of a rerun (R6: the fix
  /// stops when its own commit is red).
  static bool _causedBySelf(AutomationRule rule, AutomationOccurrence o) {
    final origin = o.origin;
    if (origin == null) return false;
    if (origin.causedByRule(rule.id)) return true;
    return rule.action.touchesPr &&
        (origin.kind == AutomationOriginKind.ciFix ||
            origin.kind == AutomationOriginKind.ciRerun);
  }

  // --- grouping (R8, D9) -------------------------------------------------------------

  /// The events of a rule become one run per target: one for the commits,
  /// tags and slots of the repository; one per PR; one per spec.
  static List<_Group> _group(List<AutomationOccurrence> events) {
    final byKey = <String, List<AutomationOccurrence>>{};
    for (final o in events) {
      byKey.putIfAbsent(_groupKey(o), () => []).add(o);
    }
    return [
      for (final MapEntry(:key, :value) in byKey.entries)
        _Group(key, value, _merge(value)),
    ];
  }

  static String _groupKey(AutomationOccurrence o) {
    final t = o.target;
    return switch (t.kind) {
      AutomationTargetKind.commits ||
      AutomationTargetKind.tag ||
      AutomationTargetKind.slot => t.kind.name,
      AutomationTargetKind.pullRequest => 'pr:${t.sessionId ?? t.prNumber}',
      AutomationTargetKind.issue || AutomationTargetKind.spec =>
        'spec:${t.specId ?? t.specCode ?? t.issueNumber}',
    };
  }

  /// The target of a group: the newest event's, with the range from the
  /// oldest one (two merges → the whole range).
  static AutomationTarget _merge(List<AutomationOccurrence> events) {
    final first = events.first.target;
    final last = events.last.target;
    if (events.length == 1) return last;
    final ranged =
        last.kind == AutomationTargetKind.commits ||
        last.kind == AutomationTargetKind.tag;
    return AutomationTarget(
      kind: last.kind,
      from: ranged ? first.from : last.from,
      to: last.to,
      specId: last.specId,
      specCode: last.specCode,
      sessionId: last.sessionId,
      prNumber: last.prNumber,
      prUrl: last.prUrl,
      issueNumber: last.issueNumber,
      tag: last.tag,
      previousTag: ranged ? first.previousTag : last.previousTag,
      slot: last.slot,
    );
  }

  static String _summary(List<AutomationOccurrence> events) =>
      events.length == 1
      ? events.single.summary
      : '${events.length} eventos · ${events.last.summary}';

  // --- caps and quota (R9, R10) --------------------------------------------------------

  Future<AutomationHoldReason?> _holdReason(
    Workspace ws,
    AutomationRule rule,
    DateTime now,
  ) async {
    if (await log.spentOn(ws.id, rule.id, now) >= rule.dailyCap) {
      return AutomationHoldReason.dailyCap;
    }
    final used = _quotaUsed();
    if (used != null && used > automationQuotaLimit) {
      return AutomationHoldReason.quota;
    }
    return null;
  }

  static String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Records the hold once per episode (per day for the cap of the day) and
  /// says it once in the bell (R9).
  Future<void> _hold(
    Workspace ws,
    AutomationRule rule,
    AutomationHoldReason reason,
    List<_Group> groups,
    AutomationRunOrigin origin,
    DateTime now,
  ) async {
    final key = automationHoldKey(ws.id, rule.id);
    final mark = jsonEncode({'motivo': reason.key, 'dia': _day(now)});
    final before = await _settings.get(key);
    final same = reason == AutomationHoldReason.dailyCap
        ? before == mark
        : before != null && before.contains('"motivo":"${reason.key}"');
    if (same) return;
    await _settings.set(key, mark);
    final events = groups.fold<int>(0, (n, g) => n + g.events.length);
    final detail = reason == AutomationHoldReason.dailyCap
        ? 'teto do dia de ${rule.dailyCap} tokens: em espera até amanhã'
        : 'cota de 5 horas acima de 80%: em espera até renovar';
    await log.add(
      _record(
        ws,
        rule,
        result: AutomationRunResult.held,
        origin: origin,
        at: now,
        events: events,
        summary: _summary([for (final g in groups) ...g.events]),
        target: groups.length == 1 ? groups.single.target : null,
        detail: detail,
      ),
    );
    if (reason == AutomationHoldReason.dailyCap) {
      await _say(
        AutomationNotice(
          title: '${rule.name} em espera até amanhã',
          body: 'A regra bateu o teto do dia de ${rule.dailyCap} tokens.',
          workspaceId: ws.id,
          ruleId: rule.id,
        ),
        recoveryLine: '${rule.name}: em espera até amanhã (teto do dia)',
        events: events,
      );
    } else {
      _noteRecovery(events, '${rule.name}: em espera (cota acima de 80%)');
    }
  }

  // --- running ------------------------------------------------------------------------

  /// Runs the groups of [rule] one after the other, holding the rule's lock
  /// (R12) until the last one is recorded.
  Future<void> _start(
    Workspace ws,
    AutomationRule rule,
    List<_Group> groups,
    AutomationRunOrigin origin,
  ) {
    final key = _key(ws.id, rule.id);
    _running.add(key);
    return () async {
      try {
        for (final g in groups) {
          await _runGroup(ws, rule, g, origin);
        }
      } finally {
        _running.remove(key);
      }
    }();
  }

  Future<void> _runGroup(
    Workspace ws,
    AutomationRule rule,
    _Group g,
    AutomationRunOrigin origin,
  ) async {
    final started = _clock();
    final summary = g.summary;
    if (await _alreadyRunning(ws, rule, g.target)) {
      await log.add(
        _record(
          ws,
          rule,
          result: AutomationRunResult.alreadyRunning,
          origin: origin,
          at: started,
          events: g.count,
          summary: summary,
          target: g.target,
          detail: 'a ação já estava rodando',
        ),
      );
      return;
    }
    var cap = rule.tokenCap;
    if (rule.action.usesTokens) {
      final left = rule.dailyCap - await log.spentOn(ws.id, rule.id, started);
      if (left <= 0) {
        await log.add(
          _record(
            ws,
            rule,
            result: AutomationRunResult.held,
            origin: origin,
            at: started,
            events: g.count,
            summary: summary,
            target: g.target,
            detail: 'teto do dia de ${rule.dailyCap} tokens',
          ),
        );
        return;
      }
      if (left < cap) cap = left;
    }
    AutomationActionResult result;
    try {
      result = await _runner.run(
        AutomationRunRequest(
          workspace: ws,
          rule: rule,
          target: g.target,
          occurrences: g.events,
          tokenCap: cap,
          origin: origin,
          started: (link) => log.markOrigin(ws.id, link, rule),
        ),
      );
    } catch (e) {
      result = AutomationActionResult(
        result: AutomationRunResult.failed,
        detail: '$e',
      );
    }
    await log.add(
      _record(
        ws,
        rule,
        result: result.result,
        origin: origin,
        at: started,
        finishedAt: _clock(),
        events: g.count,
        tokens: result.tokens,
        summary: summary,
        target: g.target,
        link: result.link,
        detail: result.detail,
      ),
    );
  }

  Future<bool> _alreadyRunning(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async {
    try {
      return await _runner.inProgress(ws, rule, target);
    } catch (_) {
      return false;
    }
  }

  Future<void> _recordLost(
    Workspace ws,
    AutomationRule rule,
    List<AutomationOccurrence> lost,
    AutomationRunOrigin origin,
    DateTime now,
  ) async {
    if (lost.isEmpty) return;
    await log.add(
      _record(
        ws,
        rule,
        result: AutomationRunResult.lost,
        origin: origin,
        at: now,
        events: lost.length,
        summary: _summary(lost),
        detail: 'mais de 7 dias atrás',
      ),
    );
  }

  AutomationRunRecord _record(
    Workspace ws,
    AutomationRule rule, {
    required AutomationRunResult result,
    required AutomationRunOrigin origin,
    required DateTime at,
    DateTime? finishedAt,
    int events = 1,
    int tokens = 0,
    String summary = '',
    AutomationTarget? target,
    String? link,
    String? detail,
  }) => AutomationRunRecord(
    id: '${at.microsecondsSinceEpoch}-${_runCounter++}',
    workspaceId: ws.id,
    ruleId: rule.id,
    ruleName: rule.name,
    event: rule.event,
    action: rule.action,
    origin: origin,
    mode: rule.mode,
    result: result,
    startedAt: at,
    finishedAt: finishedAt,
    events: events,
    tokens: tokens,
    summary: summary,
    target: target,
    link: link,
    detail: detail,
  );

  // --- ask mode (R5) -------------------------------------------------------------------

  Future<void> _ask(
    Workspace ws,
    AutomationRule rule,
    _Group g,
    AutomationRunOrigin origin,
    DateTime now,
  ) async {
    final (req, isNew) = await requests.upsert(
      AutomationRequest(
        id: '${rule.id}-${now.microsecondsSinceEpoch}-${_runCounter++}',
        workspaceId: ws.id,
        ruleId: rule.id,
        ruleName: rule.name,
        action: rule.action,
        groupKey: g.key,
        target: g.target,
        createdAt: now,
        expiresAt: now.add(automationRequestTtl),
        events: g.events.length,
        summaries: [for (final o in g.events) o.summary],
        estimate: await log.estimate(ws.id, rule),
        origin: origin,
      ),
      now,
    );
    if (_recovering) return;
    await _bell.notify(
      AutomationNotice(
        title: '${req.summary} · ${_capitalize(rule.action.label)}?',
        body:
            '${rule.name}${req.events > 1 ? ' · ${req.events} eventos' : ''}'
            '${req.estimate > 0 ? ' · cerca de ${req.estimate} tokens' : ''}'
            ' · expira em 24 h${isNew ? '' : ' (atualizado)'}',
        workspaceId: ws.id,
        ruleId: rule.id,
        requestId: req.id,
      ),
    );
  }

  /// The pending requests of [ws] (expired ones are dropped at the tick).
  Future<List<AutomationRequest>> pendingRequests(Workspace ws) async => [
    for (final r in await requests.all(ws.id))
      if (!r.expired(_clock())) r,
  ];

  /// "Rodar" on the request [requestId]. Null when the request is gone or
  /// the rule no longer runs here (removed, off, changed in the project: the
  /// request is dropped). A rule that is running, or that hit the cap of the
  /// day, keeps the request ([AutomationCheckKind.busy] /
  /// [AutomationCheckKind.held]).
  Future<AutomationCheckOutcome?> approve(
    Workspace ws,
    String requestId,
  ) async {
    final now = _clock();
    final pending = [
      for (final r in await requests.all(ws.id))
        if (r.id == requestId) r,
    ];
    if (pending.isEmpty) return null;
    final req = pending.single;
    if (req.expired(now)) {
      await _expire(ws);
      return null;
    }
    final rule = [
      for (final r in await _rules(ws))
        if (r.id == req.ruleId) r,
    ].firstOrNull;
    if (rule == null) {
      await requests.take(ws.id, requestId);
      return null;
    }
    AutomationCheckOutcome out(
      AutomationCheckKind kind, {
      AutomationHoldReason? hold,
      Future<void>? done,
    }) => AutomationCheckOutcome(
      kind,
      workspaceId: ws.id,
      ruleId: rule.id,
      events: req.events,
      runs: done == null ? 0 : 1,
      hold: hold,
      origin: AutomationRunOrigin.requested,
      done: done,
    );
    if (_running.contains(_key(ws.id, rule.id))) {
      return out(AutomationCheckKind.busy);
    }
    if (rule.action.usesTokens &&
        await log.spentOn(ws.id, rule.id, now) >= rule.dailyCap) {
      return out(AutomationCheckKind.held, hold: AutomationHoldReason.dailyCap);
    }
    if (await requests.take(ws.id, requestId) == null) return null;
    final done = _start(ws, rule, [
      _Group(
        req.groupKey,
        const [],
        req.target,
        summary: req.summary,
        count: req.events,
      ),
    ], AutomationRunOrigin.requested);
    return out(AutomationCheckKind.started, done: done);
  }

  /// "Ignorar" on the request [requestId].
  Future<void> ignore(Workspace ws, String requestId) async {
    final req = await requests.take(ws.id, requestId);
    if (req == null) return;
    await log.add(_requestRecord(ws, req, 'ignorado'));
  }

  Future<void> _expire(Workspace ws) async {
    final now = _clock();
    for (final req in await requests.takeExpired(ws.id, now)) {
      await log.add(_requestRecord(ws, req, 'expirou em 24 h'));
    }
  }

  AutomationRunRecord _requestRecord(
    Workspace ws,
    AutomationRequest req,
    String detail,
  ) => AutomationRunRecord(
    id: '${_clock().microsecondsSinceEpoch}-${_runCounter++}',
    workspaceId: ws.id,
    ruleId: req.ruleId,
    ruleName: req.ruleName,
    event: _eventOf(req),
    action: req.action,
    origin: req.origin,
    mode: AutomationMode.ask,
    result: AutomationRunResult.ignored,
    startedAt: _clock(),
    events: req.events,
    summary: req.summary,
    target: req.target,
    detail: detail,
  );

  static AutomationEvent _eventOf(AutomationRequest req) =>
      switch (req.target.kind) {
        AutomationTargetKind.commits => AutomationEvent.merge,
        AutomationTargetKind.issue => AutomationEvent.issueClosed,
        AutomationTargetKind.pullRequest =>
          req.action.touchesPr
              ? AutomationEvent.ciFailed
              : AutomationEvent.prComment,
        AutomationTargetKind.tag => AutomationEvent.newTag,
        AutomationTargetKind.spec => AutomationEvent.specCreated,
        AutomationTargetKind.slot => AutomationEvent.schedule,
      };

  // --- pause (R11) ---------------------------------------------------------------------

  /// The rules of [ws] with events held by the pause ("N eventos
  /// esperando").
  Future<List<AutomationWaiting>> waiting(Workspace ws) async {
    final out = <AutomationWaiting>[];
    for (final rule in await _rules(ws)) {
      final raw = await _settings.get(automationWaitingKey(ws.id, rule.id));
      if (raw == null) continue;
      try {
        final j = jsonDecode(raw) as Map;
        out.add(
          AutomationWaiting(
            rule.id,
            (j['n'] as num?)?.toInt() ?? 0,
            DateTime.tryParse('${j['desde'] ?? ''}'),
          ),
        );
      } on Object {
        out.add(AutomationWaiting(rule.id, 0, null));
      }
    }
    return out;
  }

  /// "Rodar agora": the held events of [rule] run (grouped), unless the
  /// automatics are still paused.
  Future<AutomationCheckOutcome> runWaiting(Workspace ws, AutomationRule rule) {
    if (_paused()) {
      return Future.value(
        AutomationCheckOutcome(
          AutomationCheckKind.waiting,
          workspaceId: ws.id,
          ruleId: rule.id,
        ),
      );
    }
    return _check(ws, rule, force: true, release: true);
  }

  /// "Descartar": the held events of [rule] are dropped (recorded as
  /// ignored) and its cursor moves past them.
  Future<int> discardWaiting(Workspace ws, AutomationRule rule) async {
    final source = _sources[rule.event];
    final stored = await _readCursor(ws.id, rule);
    var n = 0;
    if (source != null && stored != null) {
      final poll = await source.poll(
        ws,
        cursor: stored,
        conditions: rule.conditions,
      );
      final events = [
        for (final o in poll.occurrences)
          if (rule.matches(o) && !_causedBySelf(rule, o)) o,
      ];
      n = events.length;
      await _writeCursor(ws.id, rule, poll.cursor);
      if (events.isNotEmpty) {
        await log.add(
          _record(
            ws,
            rule,
            result: AutomationRunResult.ignored,
            origin: AutomationRunOrigin.live,
            at: _clock(),
            events: n,
            summary: _summary(events),
            detail: 'descartado depois da pausa',
          ),
        );
      }
    }
    await _settings.remove(automationWaitingKey(ws.id, rule.id));
    return n;
  }

  // --- cursors (R8) --------------------------------------------------------------------

  /// The cursor of [rule], null when it has none or it belongs to another
  /// event (the rule was changed).
  Future<String?> _readCursor(int ws, AutomationRule rule) async {
    final raw = await _settings.get(automationCursorKey(ws, rule.id));
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      if (j is Map && j['quando'] == rule.event.key) {
        return j['cursor'] as String?;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<void> _writeCursor(int ws, AutomationRule rule, String cursor) =>
      _settings.set(
        automationCursorKey(ws, rule.id),
        automationCursorValue(rule.event, cursor),
      );

  // --- the bell ------------------------------------------------------------------------

  void _noteRecovery(int events, String? line, {int lost = 0}) {
    if (!_recovering) return;
    _recoveryEvents += events;
    if (line != null) _recoveryLines.add(line);
    if (lost > 0) {
      _recoveryLines.add(
        '${_plural(lost, 'evento', 'eventos')} de mais de 7 dias não rodou',
      );
    }
  }

  Future<void> _say(
    AutomationNotice notice, {
    String? recoveryLine,
    int events = 0,
  }) async {
    if (_recovering && recoveryLine != null) {
      _noteRecovery(events, recoveryLine);
      return;
    }
    await _bell.notify(notice);
  }

  /// R8: one notice for the whole recovery.
  Future<void> _flushRecovery() async {
    final lines = [..._recoveryLines];
    final n = _recoveryEvents;
    _recoveryLines.clear();
    _recoveryEvents = 0;
    if (n == 0 && lines.isEmpty) return;
    await _bell.notify(
      AutomationNotice(
        title:
            '${_plural(n, 'evento', 'eventos')} enquanto o app estava fechado',
        body: lines.join(' · '),
      ),
    );
  }

  static String _plural(int n, String one, String many) =>
      n == 1 ? '1 $one' : '$n $many';

  static String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
}

class _Group {
  _Group(this.key, this.events, this.target, {String? summary, int? count})
    : summary = summary ?? AutomationEngine._summary(events),
      count = count ?? events.length;

  final String key;
  final List<AutomationOccurrence> events;
  final AutomationTarget target;
  final String summary;
  final int count;
}

/// The engine's timer (null = only when called: the tests, where a periodic
/// timer would outlive the test).
final automationEnginePeriodProvider = Provider<Duration?>(
  (ref) => Platform.environment.containsKey('FLUTTER_TEST')
      ? null
      : automationEnginePeriod,
);

final automationEngineProvider = Provider<AutomationEngine>((ref) {
  final switches = ref.watch(automationSwitchesProvider);
  final engine = AutomationEngine(
    settings: ref.watch(appSettingsRepoProvider),
    sources: ref.watch(automationEventSourcesProvider),
    runner: ref.watch(automationActionRunnerProvider),
    bell: ref.watch(automationBellProvider),
    workspaces: () => ref.read(workspacesRepoProvider).getAll(),
    rules: (ws) => switches.enabledRules(ws.id, AutomationsFile.load(ws.path)),
    paused: () => automationPaused(ref),
    quotaUsed: () {
      final samples = ref.read(quotaSamplesProvider);
      if (samples.isEmpty) return null;
      final last = samples.last;
      final resets = last.resetsAt;
      // A reading from before the renewal says nothing about now (R10).
      if (resets != null && !resets.isAfter(DateTime.now())) return null;
      return last.used;
    },
    clock: ref.watch(automationClockProvider),
    period: ref.watch(automationEnginePeriodProvider),
    // D7: the `bugs.agendar` not converted yet, held by the pause too.
    legacy: [
      AutomationLegacySource(
        'bugs.agendar',
        bugScheduleLegacyPeriod,
        () => ref.read(bugSchedulerProvider).tick(),
      ),
    ],
  );
  ref.onDispose(engine.dispose);
  return engine;
});
