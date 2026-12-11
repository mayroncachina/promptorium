import 'package:drift/drift.dart';

import '../../features/context/run_context.dart';
import '../db/app_database.dart';

/// A saved record (SPEC-121 D4) with its row id.
class SavedRunContext {
  const SavedRunContext({
    required this.id,
    required this.context,
    required this.hash,
    this.sessionId,
    this.eventSeq,
  });

  final int id;
  final RunContext context;

  /// `RunContext.hash` as stored.
  final String hash;
  final String? sessionId;
  final int? eventSeq;
}

/// The records of the context of the runs (SPEC-121). They go away with
/// their session (cascade, D6); `step_runs.context_id` is set to null.
class RunContextsRepo {
  RunContextsRepo(this._db);

  final AppDatabase _db;

  $RunContextsTable get _t => _db.runContexts;

  static SavedRunContext? _of(RunContextRow r) {
    final c = RunContext.decode(r.json);
    if (c == null) return null;
    return SavedRunContext(
      id: r.id,
      context: c,
      hash: r.hash,
      sessionId: r.sessionId,
      eventSeq: r.eventSeq,
    );
  }

  /// Stores [context] and returns its id.
  Future<int> save(RunContext context, {String? sessionId, int? eventSeq}) =>
      _db
          .into(_t)
          .insert(
            RunContextsCompanion.insert(
              sessionId: Value(sessionId),
              eventSeq: Value(eventSeq),
              format: RunContext.formatVersion,
              json: context.encode(),
              hash: context.hash,
              createdAt: Value(context.at),
            ),
          );

  /// Replaces the record [id] (the agent's proof completed it, D2).
  Future<void> update(int id, RunContext context) =>
      (_db.update(_t)..where((r) => r.id.equals(id))).write(
        RunContextsCompanion(
          json: Value(context.encode()),
          hash: Value(context.hash),
        ),
      );

  /// Points the record to the `promptorium_run` event that announced it.
  Future<void> setEventSeq(int id, int seq) =>
      (_db.update(_t)..where((r) => r.id.equals(id))).write(
        RunContextsCompanion(eventSeq: Value(seq)),
      );

  Future<SavedRunContext?> byId(int id) async {
    final r = await (_db.select(
      _t,
    )..where((r) => r.id.equals(id))).getSingleOrNull();
    return r == null ? null : _of(r);
  }

  /// The records of a session, oldest first: one per start of its process
  /// (D3), for the selector of the card (R10).
  Future<List<SavedRunContext>> bySession(String sessionId) async {
    final rows =
        await (_db.select(_t)
              ..where((r) => r.sessionId.equals(sessionId))
              ..orderBy([
                (r) => OrderingTerm.asc(r.createdAt),
                (r) => OrderingTerm.asc(r.id),
              ]))
            .get();
    return [for (final r in rows) ?_of(r)];
  }

  Stream<List<SavedRunContext>> watchSession(String sessionId) =>
      (_db.select(_t)
            ..where((r) => r.sessionId.equals(sessionId))
            ..orderBy([
              (r) => OrderingTerm.asc(r.createdAt),
              (r) => OrderingTerm.asc(r.id),
            ]))
          .watch()
          .map((rows) => [for (final r in rows) ?_of(r)]);

  /// The record of an attempt of a step (`step_runs.context_id`, R11).
  Future<SavedRunContext?> byStepRun(int stepRunId) async {
    final run = await (_db.select(
      _db.stepRuns,
    )..where((r) => r.id.equals(stepRunId))).getSingleOrNull();
    final id = run?.contextId;
    return id == null ? null : byId(id);
  }

  /// Links an attempt of a step to its record.
  Future<void> linkStepRun(int stepRunId, int contextId) =>
      (_db.update(_db.stepRuns)..where((r) => r.id.equals(stepRunId))).write(
        StepRunsCompanion(contextId: Value(contextId)),
      );

  /// The records of the attempts of [step] of a spec, oldest first, keyed
  /// by `step_runs.id` (what the Tentativas list compares, R11).
  Future<Map<int, SavedRunContext>> byStep(int specId, String step) async {
    final runs =
        await (_db.select(_db.stepRuns)..where(
              (r) =>
                  r.specId.equals(specId) &
                  r.step.equals(step) &
                  r.contextId.isNotNull(),
            ))
            .get();
    final out = <int, SavedRunContext>{};
    for (final r in runs) {
      final c = await byId(r.contextId!);
      if (c != null) out[r.id] = c;
    }
    return out;
  }

  /// For each automatic attempt of [step] (`reaction` set), the record of
  /// the run it answered: the last record of its session started at or
  /// before the attempt (R11). Run 0 of an execution shows it, apart from
  /// the record of the process that answered (`context_id`). A row that
  /// already points to the new session that answered it (a `refazer`) has
  /// none there: then the last record of the spec's sessions before it.
  Future<Map<int, SavedRunContext>> originsByStep(
    int specId,
    String step,
  ) async {
    final attempts =
        await (_db.select(_db.stepRuns)..where(
              (r) =>
                  r.specId.equals(specId) &
                  r.step.equals(step) &
                  r.reaction.isNotNull() &
                  r.sessionId.isNotNull(),
            ))
            .get();
    final out = <int, SavedRunContext>{};
    final bySessionCache = <String, List<SavedRunContext>>{};
    List<SavedRunContext>? ofSpec;
    SavedRunContext? lastBefore(Iterable<SavedRunContext> records, DateTime t) {
      SavedRunContext? origin;
      for (final c in records) {
        // The row's time is stored in seconds; the record keeps its
        // milliseconds.
        if (c.context.at.difference(t) >= const Duration(seconds: 1)) break;
        origin = c;
      }
      return origin;
    }

    for (final a in attempts) {
      final records = bySessionCache[a.sessionId!] ??= await bySession(
        a.sessionId!,
      );
      var origin = lastBefore(records, a.createdAt);
      if (origin == null) {
        ofSpec ??= await _bySpecSessions(specId);
        origin = lastBefore(ofSpec, a.createdAt);
      }
      if (origin != null) out[a.id] = origin;
    }
    return out;
  }

  /// The records of every session of [specId], oldest first.
  Future<List<SavedRunContext>> _bySpecSessions(int specId) async {
    final q =
        _db.select(_t).join([
            innerJoin(_db.sessions, _db.sessions.id.equalsExp(_t.sessionId)),
          ])
          ..where(_db.sessions.specId.equals(specId))
          ..orderBy([OrderingTerm.asc(_t.createdAt), OrderingTerm.asc(_t.id)]);
    return [for (final r in await q.get()) ?_of(r.readTable(_t))];
  }
}
