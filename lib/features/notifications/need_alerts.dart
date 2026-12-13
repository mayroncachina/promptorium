// SPEC-123 R16 · The notification without a robot: the new items of the
// band 2 ("Entrega travada") and the critical findings of the bug finder
// go out as a system notification with the icon of the app, once per item.
// The rules against spam are the ones of SPEC-086 ([planAlerts]): nothing
// with the window in front, the wait of 3 s, a summary from three at once,
// and the notification closes when the item leaves the box. The box already
// leaves the snoozed and the dismissed out, so they never notify.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../bugs/bug_contract.dart' show BugSeverity;
import '../home/need_actions.dart' show openNeedsMe;
import '../home/needs_me.dart';
import '../sessions/app_notifier.dart';
import 'agent_alerts.dart'
    show
        AlertSettings,
        alertDelay,
        alertNoActionsHint,
        alertSettingsProvider,
        alertSummaryMin,
        namesList,
        windowActiveProvider;
import 'alert_target.dart';

/// Where the items already notified are kept (`app_settings`, JSON of
/// key → ISO time), so "uma vez por item" survives reopening the app.
const needAlertsNotifiedKey = 'needs.notified';

/// How long a notified key is remembered.
const needAlertsMemory = Duration(days: 30);

/// Whether [i] notifies without a robot (R16): the band 2 and a critical
/// finding. The band 1 has the robot (SPEC-086).
bool needNotifies(NeedItem i) =>
    i.band == NeedBand.delivery ||
    (i.kind == NeedKind.bug && i.finding?.severity == BugSeverity.critical);

/// What [planNeedAlerts] remembers between two runs.
@immutable
class NeedAlertsMemory {
  const NeedAlertsMemory({
    this.firstSeen = const {},
    this.notified = const {},
    this.open = const {},
    this.summary = const {},
  });

  /// When each candidate was first seen (the wait of 3 s).
  final Map<String, DateTime> firstSeen;

  /// The items already notified (or seen with the window in front), with
  /// when: never again. Persisted ([needAlertsNotifiedKey]).
  final Map<String, DateTime> notified;

  /// The items with a notification of their own open.
  final Set<String> open;

  /// The items of the open summary (empty = none).
  final Set<String> summary;
}

sealed class NeedAlertAction {
  const NeedAlertAction();
}

/// Shows the notification of one item.
class ShowNeedAlert extends NeedAlertAction {
  const ShowNeedAlert(this.item);
  final NeedItem item;

  @override
  String toString() => 'ShowNeedAlert(${item.key})';
}

/// Shows (or updates) the summary of several items.
class ShowNeedSummary extends NeedAlertAction {
  const ShowNeedSummary(this.items, {this.update = false});
  final List<NeedItem> items;
  final bool update;

  @override
  String toString() => 'ShowNeedSummary(${items.length}, update: $update)';
}

/// Closes the notification of the item [key].
class CloseNeedAlert extends NeedAlertAction {
  const CloseNeedAlert(this.key);
  final String key;

  @override
  String toString() => 'CloseNeedAlert($key)';
}

class CloseNeedSummary extends NeedAlertAction {
  const CloseNeedSummary();

  @override
  String toString() => 'CloseNeedSummary()';
}

/// The rules, pure: from what was shown ([previous]) and the box now
/// ([box], without the snoozed and the dismissed), what to show and close.
({NeedAlertsMemory memory, List<NeedAlertAction> actions}) planNeedAlerts(
  NeedAlertsMemory previous,
  List<NeedItem> box,
  DateTime now, {
  required bool windowActive,
  AlertSettings settings = const AlertSettings(),
}) {
  final actions = <NeedAlertAction>[];
  final candidates = [
    for (final i in box)
      if (needNotifies(i)) i,
  ];
  final keys = {for (final i in candidates) i.key};
  final firstSeen = {for (final k in keys) k: previous.firstSeen[k] ?? now};
  final notified = {
    for (final e in previous.notified.entries)
      if (now.difference(e.value) < needAlertsMemory) e.key: e.value,
  };
  // An item that left the box (answered, snoozed, dismissed): its
  // notification closes.
  final open = <String>{};
  for (final k in previous.open) {
    keys.contains(k) ? open.add(k) : actions.add(CloseNeedAlert(k));
  }
  var summary = previous.summary.intersection(keys);
  if (previous.summary.isNotEmpty && summary.isEmpty) {
    actions.add(const CloseNeedSummary());
  }

  NeedAlertsMemory memory() => NeedAlertsMemory(
    firstSeen: firstSeen,
    notified: notified,
    open: open,
    summary: summary,
  );

  // SPEC-086 R2: with the window in front (or the option off) nothing goes
  // out, what is open closes and what is in the box counts as seen.
  if (windowActive || !settings.agents) {
    for (final k in open) {
      actions.add(CloseNeedAlert(k));
    }
    open.clear();
    if (summary.isNotEmpty) actions.add(const CloseNeedSummary());
    summary = const {};
    for (final k in keys) {
      notified[k] ??= now;
    }
    return (memory: memory(), actions: actions);
  }

  // SPEC-086 R11: new items, after the wait.
  final fresh = [
    for (final i in candidates)
      if (!notified.containsKey(i.key) &&
          now.difference(firstSeen[i.key]!) >= alertDelay)
        i,
  ];
  if (fresh.isEmpty) return (memory: memory(), actions: actions);
  for (final i in fresh) {
    notified[i.key] = now;
  }
  // SPEC-086 R10: three or more at once (or a summary open) make one.
  if (summary.isNotEmpty || fresh.length >= alertSummaryMin) {
    final keysNow = {...summary, ...fresh.map((i) => i.key)};
    for (final i in fresh) {
      if (open.remove(i.key)) actions.add(CloseNeedAlert(i.key));
    }
    actions.add(
      ShowNeedSummary([
        for (final i in candidates)
          if (keysNow.contains(i.key)) i,
      ], update: summary.isNotEmpty),
    );
    summary = keysNow;
  } else {
    for (final i in fresh) {
      actions.add(ShowNeedAlert(i));
      open.add(i.key);
    }
  }
  return (memory: memory(), actions: actions);
}

// --- the texts ---------------------------------------------------------------

/// `Achado crítico · calculadora`, `PR #25 · CI falhou em test`.
String needAlertTitle(NeedItem i) => i.kind == NeedKind.bug
    ? 'Achado crítico · ${i.workspaceName}'
    : '${i.ref} · ${i.reason}';

/// `Divisão por zero sem erro — Bug finder · lib/a.dart:12 · confiança
/// alta`, `Divisão com erro claro · calculadora`.
String needAlertBody(NeedItem i) => i.kind == NeedKind.bug
    ? '${i.title} — ${i.reason}'
    : '${i.title} · ${i.workspaceName}';

/// `3 novos em Para você`.
String needSummaryTitle(ShowNeedSummary s) =>
    '${s.items.length} novos em Para você';

/// `PR #25, bug a1b2c3 e SPEC-013 · etapa 2`.
String needSummaryBody(ShowNeedSummary s) =>
    namesList([for (final i in s.items) i.ref]);

// --- the store --------------------------------------------------------------

Map<String, DateTime> decodeNeedNotified(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    return {
      for (final e in m.entries)
        if (e.value is String) e.key: ?DateTime.tryParse(e.value as String),
    };
  } catch (_) {
    return const {};
  }
}

String encodeNeedNotified(Map<String, DateTime> m) => jsonEncode({
  for (final e in m.entries) e.key: e.value.toUtc().toIso8601String(),
});

// --- the runner -------------------------------------------------------------

/// Runs [planNeedAlerts] when the box, the window or the clock change, and
/// turns its actions into notifications without a robot.
class NeedAlerts extends Notifier<NeedAlertsMemory> {
  Future<void> _effects = Future.value();
  bool _disposed = false;
  final _ids = <String, int>{};
  int? _summaryId;
  Timer? _timer;

  /// `now` of the planner (tests).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  @override
  NeedAlertsMemory build() {
    ref.listen(needsMeProvider, (_, _) => _run());
    ref.listen(windowActiveProvider, (_, _) => _run());
    ref.listen(alertSettingsProvider, (_, _) => _run());
    // The settings load after this starts (splash): what was stored joins
    // the memory then (E2E 123b: reopening notified the PR again).
    ref.listen(
      appSettingsProvider.select((m) => m[needAlertsNotifiedKey]),
      (_, _) => _run(),
    );
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
    });
    Future.microtask(_run);
    return NeedAlertsMemory(
      notified: decodeNeedNotified(
        ref.read(appSettingsProvider)[needAlertsNotifiedKey],
      ),
    );
  }

  /// One pass of the rules (tests).
  void tick() => _run();

  void _run() {
    if (_disposed) return;
    final box = ref.read(needsMeProvider);
    final settings = ref.read(appSettingsProvider.notifier);
    // What is stored and not in memory yet (the settings loaded late): a
    // mark is never dropped because its item has not reached the box; it
    // only expires after [needAlertsMemory].
    final stored = decodeNeedNotified(
      ref.read(appSettingsProvider)[needAlertsNotifiedKey],
    );
    if (stored.keys.any((k) => !state.notified.containsKey(k))) {
      state = NeedAlertsMemory(
        firstSeen: state.firstSeen,
        notified: {...stored, ...state.notified},
        open: state.open,
        summary: state.summary,
      );
    }
    final plan = planNeedAlerts(
      state,
      box,
      clock(),
      windowActive: ref.read(windowActiveProvider),
      settings: ref.read(alertSettingsProvider),
    );
    state = plan.memory;
    // Before the settings load, writing would replace what is stored.
    if (settings.loaded && !mapEquals(stored, state.notified)) {
      unawaited(
        settings
            .set(needAlertsNotifiedKey, encodeNeedNotified(state.notified))
            .catchError((Object _) {}),
      );
    }
    for (final a in plan.actions) {
      _effects = _effects.then((_) => _disposed ? null : _apply(a)).catchError((
        Object error,
      ) {
        debugPrint('notificação: falha ao avisar da caixa — $error');
      });
    }
    // The wait of 3 s needs a clock while a new item waits for it.
    final waiting = box.any(
      (i) => needNotifies(i) && !state.notified.containsKey(i.key),
    );
    if (waiting && _timer == null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _run());
    } else if (!waiting) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> _apply(NeedAlertAction a) async {
    final notifier = ref.read(appNotifierProvider);
    switch (a) {
      case ShowNeedAlert(:final item):
        final id = await notifier.show(
          needAlertTitle(item),
          needAlertBody(item),
          noActionsHint: alertNoActionsHint,
          actions: const [clickAction, openAction],
          onClick: () => _open(item),
        );
        if (id == null) return;
        if (_disposed || !state.open.contains(item.key)) {
          await notifier.close(id);
        } else {
          _ids[item.key] = id;
        }
      case ShowNeedSummary():
        final id = await notifier.show(
          needSummaryTitle(a),
          needSummaryBody(a),
          replaces: _summaryId,
          noActionsHint: alertNoActionsHint,
          actions: const [clickAction, openAction],
          onClick: () => openNeedsMe(ref.read),
        );
        if (id == null) return;
        if (_disposed || state.summary.isEmpty) {
          await notifier.close(id);
        } else {
          _summaryId = id;
        }
      case CloseNeedAlert(:final key):
        final id = _ids.remove(key);
        if (id != null) await notifier.close(id);
      case CloseNeedSummary():
        final id = _summaryId;
        _summaryId = null;
        if (id != null) await notifier.close(id);
    }
  }

  /// The click: the item's destination; gone = the box says so.
  Future<void> _open(NeedItem item) async {
    final pending = ref.read(needsMeProvider).any((i) => i.key == item.key);
    await openAlertTarget(ref.read, item.target, pending: pending);
  }
}

final needAlertsProvider = NotifierProvider<NeedAlerts, NeedAlertsMemory>(
  NeedAlerts.new,
);
