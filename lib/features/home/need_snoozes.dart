// SPEC-123 T2 · Snooze and dismiss (R10, R11). The table `need_snoozes`
// keeps, against the stable key of each item, until when it is snoozed or
// that it was dismissed, and the stamp of its source at that moment. The
// rules are pure functions of (now, rows, the current stamps); the
// providers feed them, and a timer wakes the box when a snooze ends.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/repos/need_snoozes_repo.dart';
import 'needs_me.dart';

/// The options of "Adiar" (R10).
enum NeedSnoozeOption {
  /// One hour from now.
  hour('hour', 'Por 1 hora'),

  /// Tomorrow at 9:00.
  tomorrow('tomorrow', 'Até amanhã às 9h'),

  /// Until the source changes (no time).
  change('change', 'Até a próxima mudança do item');

  const NeedSnoozeOption(this.key, this.label);

  /// Persisted in `need_snoozes.mode`: do not rename.
  final String key;
  final String label;

  static NeedSnoozeOption? fromKey(String? key) {
    for (final o in values) {
      if (o.key == key) return o;
    }
    return null;
  }
}

/// How long the tab "Dispensados" looks back (R11).
const needDismissedWindow = Duration(days: 30);

/// How long after the box starts the cleanup waits, so every source has
/// loaded before a missing one counts as gone.
const needCleanupWarmUp = Duration(minutes: 2);

/// How often the cleanup runs after the first time.
const needCleanupEvery = Duration(hours: 1);

/// When a snooze of [option] made at [now] on an item of [band] ends; null
/// = only when the source changes. The band 1 never goes past
/// [NeedBand.maxSnooze] (one hour): an agent is stopped waiting, so even
/// "até a próxima mudança" ends then.
DateTime? needSnoozeUntil(
  NeedSnoozeOption option,
  NeedBand band, {
  required DateTime now,
}) {
  final until = switch (option) {
    NeedSnoozeOption.hour => now.add(const Duration(hours: 1)),
    NeedSnoozeOption.tomorrow => DateTime(now.year, now.month, now.day + 1, 9),
    NeedSnoozeOption.change => null,
  };
  final max = band.maxSnooze;
  if (max == null) return until;
  final cap = now.add(max);
  return until == null || until.isAfter(cap) ? cap : until;
}

/// The current stamp of each item, by key (null = the source is gone).
Map<String, String> needStampsOf(Iterable<NeedItem> items) => {
  for (final i in items) i.key: i.stamp,
};

/// Whether [row] still holds its item at [now]. [stamp] is the current
/// stamp of the item, null when the source is gone.
///
/// - A different stamp brings it back, snoozed or dismissed (R10, R11).
/// - A snooze ends at its time; "até a próxima mudança" has none.
/// - A dismissal holds while the stamp holds.
bool needSnoozeHolds(
  NeedSnoozeRow row, {
  required DateTime now,
  required String? stamp,
}) {
  if (stamp != null && stamp != row.stamp) return false;
  if (row.dismissedAt != null) return true;
  final until = row.until;
  return until == null || now.isBefore(until);
}

/// The keys the box hides at [now] (snoozed or dismissed): what
/// `needHiddenProvider` answers. Only items that exist count.
Set<String> needHiddenKeys({
  required DateTime now,
  required Iterable<NeedSnoozeRow> snoozes,
  required Map<String, String> stamps,
}) => {
  for (final r in snoozes)
    if (stamps[r.needKey] case final stamp?)
      if (needSnoozeHolds(r, now: now, stamp: stamp)) r.needKey,
};

/// When the next snooze in [snoozes] ends after [now] (null = none): the
/// timer of the box wakes then.
DateTime? nextNeedWake(DateTime now, Iterable<NeedSnoozeRow> snoozes) {
  DateTime? next;
  for (final r in snoozes) {
    final until = r.until;
    if (r.dismissedAt != null || until == null || !until.isAfter(now)) {
      continue;
    }
    if (next == null || until.isBefore(next)) next = until;
  }
  return next;
}

/// The rows the cleanup removes: the snoozes that ended (their time passed,
/// the stamp changed or the source is gone) and the dismissals that ended
/// (the stamp changed) or whose source is gone and that left the tab
/// "Dispensados" (older than [needDismissedWindow]). A dismissal whose
/// source still exists stays: removing it would bring the item back.
Set<String> staleNeedSnoozes({
  required DateTime now,
  required Iterable<NeedSnoozeRow> snoozes,
  required Map<String, String> stamps,
}) {
  final out = <String>{};
  for (final r in snoozes) {
    final stamp = stamps[r.needKey];
    final dismissed = r.dismissedAt;
    if (dismissed == null) {
      if (stamp == null || !needSnoozeHolds(r, now: now, stamp: stamp)) {
        out.add(r.needKey);
      }
    } else if (stamp != null) {
      if (stamp != r.stamp) out.add(r.needKey);
    } else if (now.difference(dismissed) > needDismissedWindow) {
      out.add(r.needKey);
    }
  }
  return out;
}

/// A row of the tabs "Adiados" and "Dispensados": the stored state and the
/// item as the sources see it now (null = the source is gone, like a
/// refused suggestion).
@immutable
class NeedSnoozed {
  const NeedSnoozed(this.row, this.item);

  final NeedSnoozeRow row;
  final NeedItem? item;

  String get key => row.needKey;
  NeedKind? get kind => item?.kind ?? NeedKey.kindOf(row.needKey);
  String get ref => item?.ref ?? row.ref;
  String get title => item?.title ?? row.title;
  int? get workspaceId => item?.workspaceId ?? row.workspaceId;

  /// When it comes back by itself (null = when the source changes).
  DateTime? get until => row.until;
  NeedSnoozeOption? get option => NeedSnoozeOption.fromKey(row.mode);
  DateTime? get dismissedAt => row.dismissedAt;
  String? get reason => row.reason;

  @override
  String toString() => 'NeedSnoozed(${row.needKey})';
}

/// The tab "Adiados" (R10): the snoozes that still hold, of items that
/// exist, the next to come back first ("até a próxima mudança" last).
List<NeedSnoozed> snoozedNeeds({
  required DateTime now,
  required Iterable<NeedSnoozeRow> snoozes,
  required Iterable<NeedItem> items,
}) {
  final byKey = {for (final i in items) i.key: i};
  final out = [
    for (final r in snoozes)
      if (r.dismissedAt == null)
        if (byKey[r.needKey] case final item?)
          if (needSnoozeHolds(r, now: now, stamp: item.stamp))
            NeedSnoozed(r, item),
  ];
  out.sort((a, b) {
    final x = a.until, y = b.until;
    if (x == null || y == null) {
      if (x != y) return x == null ? 1 : -1;
    } else {
      final c = x.compareTo(y);
      if (c != 0) return c;
    }
    return a.row.createdAt.compareTo(b.row.createdAt);
  });
  return out;
}

/// The tab "Dispensados" (R11): the dismissals of the last 30 days that
/// still hold (the source is gone or has the same stamp), newest first.
List<NeedSnoozed> dismissedNeeds({
  required DateTime now,
  required Iterable<NeedSnoozeRow> snoozes,
  required Iterable<NeedItem> items,
}) {
  final byKey = {for (final i in items) i.key: i};
  final since = now.subtract(needDismissedWindow);
  final out = [
    for (final r in snoozes)
      if (r.dismissedAt case final at? when !at.isBefore(since))
        if (needSnoozeHolds(r, now: now, stamp: byKey[r.needKey]?.stamp))
          NeedSnoozed(r, byKey[r.needKey]),
  ];
  out.sort((a, b) => b.dismissedAt!.compareTo(a.dismissedAt!));
  return out;
}

/// Dismissing an item of the bands 1 or 2 (R11).
class NeedNotDismissible implements Exception {
  const NeedNotDismissible(this.key, this.band);

  final String key;
  final NeedBand band;

  @override
  String toString() =>
      'NeedNotDismissible($key): a faixa "${band.label}" não pode ser '
      'dispensada';
}

/// What `U` undoes (R9): the row of [key] before the last snooze or
/// dismissal (null = there was none).
@immutable
class NeedSnoozeUndo {
  const NeedSnoozeUndo(this.key, this.previous);

  final String key;
  final NeedSnoozeRow? previous;
}

/// The actions of the box on the table (R10, R11). Only the state of the
/// box changes: refusing a debt suggestion when it is dismissed is the
/// screen's call to the action of SPEC-112 (D2).
class NeedSnoozeActions {
  NeedSnoozeActions(this._repo, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final NeedSnoozesRepo _repo;
  final DateTime Function() _clock;

  /// Snoozes [item] with [option] (R10); in the band 1, for one hour at
  /// most.
  Future<NeedSnoozeUndo> snooze(NeedItem item, NeedSnoozeOption option) async {
    final now = _clock();
    final previous = await _repo.byKey(item.key);
    await _repo.put(
      NeedSnoozeRow(
        needKey: item.key,
        until: needSnoozeUntil(option, item.band, now: now),
        mode: option.key,
        stamp: item.stamp,
        ref: item.ref,
        title: item.title,
        workspaceId: item.workspaceId,
        createdAt: now,
      ),
    );
    return NeedSnoozeUndo(item.key, previous);
  }

  /// Dismisses [item] (R11): only the bands 3 and 4, else
  /// [NeedNotDismissible]. [reason] is the line of the tab "Dispensados"
  /// ("a sugestão foi recusada em Débitos e decisões").
  Future<NeedSnoozeUndo> dismiss(NeedItem item, {String? reason}) async {
    if (!item.dismissible) throw NeedNotDismissible(item.key, item.band);
    final now = _clock();
    final previous = await _repo.byKey(item.key);
    await _repo.put(
      NeedSnoozeRow(
        needKey: item.key,
        dismissedAt: now,
        reason: reason,
        stamp: item.stamp,
        ref: item.ref,
        title: item.title,
        workspaceId: item.workspaceId,
        createdAt: now,
      ),
    );
    return NeedSnoozeUndo(item.key, previous);
  }

  /// "Trazer de volta" (R10): ends the snooze of [key].
  Future<void> bringBack(String key) async {
    final row = await _repo.byKey(key);
    if (row != null && row.dismissedAt == null) await _repo.remove(key);
  }

  /// "Desfazer" in the tab "Dispensados" (R11).
  Future<void> undoDismiss(String key) async {
    final row = await _repo.byKey(key);
    if (row?.dismissedAt != null) await _repo.remove(key);
  }

  /// `U` (R9): puts back what the last snooze or dismissal replaced.
  Future<void> undo(NeedSnoozeUndo undo) async {
    final previous = undo.previous;
    if (previous == null) {
      await _repo.remove(undo.key);
    } else {
      await _repo.put(previous);
    }
  }

  /// Removes the rows that no longer hold anything (see
  /// [staleNeedSnoozes]); [items] = every item, hidden ones included.
  Future<int> cleanUp(Iterable<NeedItem> items) async => _repo.removeAll(
    staleNeedSnoozes(
      now: _clock(),
      snoozes: await _repo.all(),
      stamps: needStampsOf(items),
    ),
  );
}

// --- providers -----------------------------------------------------------------

/// The clock of the box (tests use a fake one).
final needClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final needSnoozesRepoProvider = Provider(
  (ref) => NeedSnoozesRepo(ref.watch(appDatabaseProvider)),
);

/// Every row of `need_snoozes`.
final needSnoozeRowsProvider = StreamProvider<List<NeedSnoozeRow>>(
  (ref) => ref.watch(needSnoozesRepoProvider).watchAll(),
);

/// Snooze, dismiss, bring back and undo (the screen of T3 calls these).
final needSnoozeActionsProvider = Provider(
  (ref) => NeedSnoozeActions(
    ref.watch(needSnoozesRepoProvider),
    clock: ref.watch(needClockProvider),
  ),
);

/// "Now" for the snoozes: moves when the rows change and when the next
/// snooze ends (the timer of R10), so a snoozed item comes back on time.
class NeedNow extends Notifier<DateTime> {
  Timer? _timer;

  @override
  DateTime build() {
    ref.listen(needSnoozeRowsProvider, (_, _) => _tick());
    ref.onDispose(() => _timer?.cancel());
    final now = ref.read(needClockProvider)();
    _schedule(now);
    return now;
  }

  void _tick() {
    final now = ref.read(needClockProvider)();
    state = now;
    _schedule(now);
  }

  void _schedule(DateTime now) {
    _timer?.cancel();
    _timer = null;
    final rows = ref.read(needSnoozeRowsProvider).value ?? const [];
    final next = nextNeedWake(now, rows);
    if (next == null) return;
    _timer = Timer(next.difference(now), _tick);
  }
}

final needNowProvider = NotifierProvider<NeedNow, DateTime>(NeedNow.new);

/// Removes the rows that no longer hold anything: [needCleanupWarmUp]
/// after the box starts, so every source has loaded, then every
/// [needCleanupEvery]. Idle while the table is empty.
class NeedSnoozeJanitor extends Notifier<int> {
  Timer? _timer;
  bool _ran = false;

  @override
  int build() {
    ref.listen(needSnoozeRowsProvider, (_, _) => _schedule());
    ref.onDispose(() => _timer?.cancel());
    _schedule();
    return 0;
  }

  void _schedule() {
    final rows = ref.read(needSnoozeRowsProvider).value ?? const [];
    if (rows.isEmpty) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer(_ran ? needCleanupEvery : needCleanupWarmUp, _run);
  }

  Future<void> _run() async {
    _timer = null;
    _ran = true;
    final removed = await ref
        .read(needSnoozeActionsProvider)
        .cleanUp(ref.read(needsMeAllProvider));
    if (!ref.mounted) return;
    state += removed;
    _schedule();
  }
}

/// Lives with [needHiddenKeysProvider], which keeps the registry it reads
/// listened (a cleanup over a registry not loaded would see every source
/// gone).
final needSnoozeJanitorProvider =
    NotifierProvider.autoDispose<NeedSnoozeJanitor, int>(NeedSnoozeJanitor.new);

/// How long a snooze or dismissal made on the screen hides its item before
/// the table shows it (E2E M6): the write normally lands in milliseconds.
const needPendingHideFor = Duration(seconds: 10);

/// The snoozes and dismissals just made on the screen, by key, with the
/// stamp written: the item leaves the box at once, without waiting for the
/// table to emit (E2E M6: "até a próxima mudança" once took more than 3 s
/// to hide). A key leaves this set when the table holds its row with that
/// stamp, when it is undone, or after [needPendingHideFor].
class NeedPendingHidden extends Notifier<Map<String, String>> {
  final _timers = <String, Timer>{};

  @override
  Map<String, String> build() {
    ref.listen(needSnoozeRowsProvider, (_, rows) {
      if (state.isEmpty) return;
      final stored = {
        for (final r in rows.value ?? const <NeedSnoozeRow>[])
          r.needKey: r.stamp,
      };
      for (final e in state.entries.toList()) {
        if (stored[e.key] == e.value) remove(e.key);
      }
    });
    ref.onDispose(() {
      for (final t in _timers.values) {
        t.cancel();
      }
    });
    return const {};
  }

  void add(String key, String stamp) {
    _timers.remove(key)?.cancel();
    _timers[key] = Timer(needPendingHideFor, () => remove(key));
    state = {...state, key: stamp};
  }

  void remove(String key) {
    _timers.remove(key)?.cancel();
    if (state.containsKey(key)) state = {...state}..remove(key);
  }
}

final needPendingHiddenProvider =
    NotifierProvider<NeedPendingHidden, Map<String, String>>(
      NeedPendingHidden.new,
    );

/// The keys the box hides now (snoozed or dismissed).
final needHiddenKeysProvider = Provider.autoDispose<Set<String>>((ref) {
  ref.watch(needSnoozeJanitorProvider);
  final pending = ref.watch(needPendingHiddenProvider).keys;
  final rows = ref.watch(needSnoozeRowsProvider).value ?? const [];
  if (rows.isEmpty) return pending.isEmpty ? const {} : pending.toSet();
  return {
    ...pending,
    ...needHiddenKeys(
      now: ref.watch(needNowProvider),
      snoozes: rows,
      stamps: needStampsOf(ref.watch(needsMeAllProvider)),
    ),
  };
});

/// The tab "Adiados" (R10), every workspace.
final needSnoozedProvider = Provider.autoDispose<List<NeedSnoozed>>((ref) {
  final rows = ref.watch(needSnoozeRowsProvider).value ?? const [];
  if (rows.isEmpty) return const [];
  return snoozedNeeds(
    now: ref.watch(needNowProvider),
    snoozes: rows,
    items: ref.watch(needsMeAllProvider),
  );
});

/// The tab "Dispensados" (R11), last 30 days, every workspace.
final needDismissedProvider = Provider.autoDispose<List<NeedSnoozed>>((ref) {
  final rows = ref.watch(needSnoozeRowsProvider).value ?? const [];
  if (rows.isEmpty) return const [];
  return dismissedNeeds(
    now: ref.watch(needNowProvider),
    snoozes: rows,
    items: ref.watch(needsMeAllProvider),
  );
});
