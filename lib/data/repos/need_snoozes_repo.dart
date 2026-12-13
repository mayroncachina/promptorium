import 'package:drift/drift.dart';

import '../db/app_database.dart';

/// The snoozes and dismissals of the box "Para você" (schema v47, SPEC-123
/// R10, R11). Storage only: the rules (the bands, the options, when an item
/// comes back) live in `lib/features/home/need_snoozes.dart`.
class NeedSnoozesRepo {
  NeedSnoozesRepo(this._db);

  final AppDatabase _db;

  $NeedSnoozesTable get _t => _db.needSnoozes;

  /// Every row, oldest first.
  Stream<List<NeedSnoozeRow>> watchAll() =>
      (_db.select(_t)..orderBy([(r) => OrderingTerm.asc(r.createdAt)])).watch();

  Future<List<NeedSnoozeRow>> all() =>
      (_db.select(_t)..orderBy([(r) => OrderingTerm.asc(r.createdAt)])).get();

  Future<NeedSnoozeRow?> byKey(String key) =>
      (_db.select(_t)..where((r) => r.needKey.equals(key))).getSingleOrNull();

  /// Writes the row of [row]'s key, replacing what was there (a snooze
  /// over a snooze, a dismissal over a snooze).
  /// The nulls are written too (a dismissal clears the time of a snooze).
  Future<void> put(NeedSnoozeRow row) =>
      _db.into(_t).insertOnConflictUpdate(row.toCompanion(false));

  /// Brings [key] back (a snooze ended by hand, a dismissal undone).
  Future<void> remove(String key) =>
      (_db.delete(_t)..where((r) => r.needKey.equals(key))).go();

  /// Removes [keys] (the cleanup).
  Future<int> removeAll(Iterable<String> keys) {
    final list = keys.toList();
    if (list.isEmpty) return Future.value(0);
    return (_db.delete(_t)..where((r) => r.needKey.isIn(list))).go();
  }
}
