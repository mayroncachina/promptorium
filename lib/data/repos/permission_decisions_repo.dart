import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show immutable;

import '../../core/permissions/command_checker.dart';
import '../../core/permissions/permission_level.dart';
import '../../core/permissions/permission_log.dart';
import '../db/app_database.dart';

/// Most decisions "Ver registro" lists (SPEC-126 R11).
const permissionLogLimit = 200;

/// The record of the permission decisions (schema v45, SPEC-126 R11). The
/// rows go away with their session or conversation (cascade).
class PermissionDecisionsRepo {
  PermissionDecisionsRepo(this._db);

  final AppDatabase _db;

  $PermissionDecisionsTable get _t => _db.permissionDecisions;

  static PermissionLogEntry _of(PermissionDecisionRow r) => PermissionLogEntry(
    id: r.id,
    sessionId: r.sessionId,
    conversationId: r.conversationId,
    sessionTitle: r.sessionTitle,
    projectPath: r.projectPath,
    toolUseId: r.toolUseId,
    tool: r.tool,
    command: r.command,
    categoryId: r.category,
    level: PermissionLevel.fromKey(r.level) ?? PermissionLevel.ask,
    decidedBy: DecidedBy.fromKey(r.decidedBy),
    outcome: DecisionOutcome.fromKey(r.outcome),
    rule: r.rule,
    verdict: CheckVerdict.values.where((v) => v.name == r.verdict).firstOrNull,
    reason: r.reason,
    risk: r.risk,
    tokens: r.tokens,
    at: r.createdAt,
  );

  /// Stores [e] (its command already masked); returns it with its id.
  Future<PermissionLogEntry> add(PermissionLogEntry e) async {
    final id = await _db
        .into(_t)
        .insert(
          PermissionDecisionsCompanion.insert(
            sessionId: Value(e.sessionId),
            conversationId: Value(e.conversationId),
            sessionTitle: Value(e.sessionTitle),
            projectPath: Value(e.projectPath),
            toolUseId: Value(e.toolUseId),
            tool: e.tool,
            command: maskedLogCommand(e.command),
            category: e.categoryId,
            level: e.level.key,
            decidedBy: e.decidedBy.key,
            outcome: e.outcome.key,
            rule: Value(e.rule),
            verdict: Value(e.verdict?.name),
            reason: Value(e.reason),
            risk: Value(e.risk),
            tokens: Value(e.tokens),
            createdAt: e.at,
          ),
        );
    return e.copyWith(id: id);
  }

  SimpleSelectStatement<$PermissionDecisionsTable, PermissionDecisionRow>
  _recent({PermissionLevel? level, int limit = permissionLogLimit}) =>
      _db.select(_t)
        ..where(
          (r) =>
              level == null ? const Constant(true) : r.level.equals(level.key),
        )
        ..orderBy([
          (r) => OrderingTerm.desc(r.createdAt),
          (r) => OrderingTerm.desc(r.id),
        ])
        ..limit(limit);

  /// The newest [limit] decisions, of [level] when given (newest first).
  Future<List<PermissionLogEntry>> recent({
    PermissionLevel? level,
    int limit = permissionLogLimit,
  }) async => [
    for (final r in await _recent(level: level, limit: limit).get()) _of(r),
  ];

  Stream<List<PermissionLogEntry>> watchRecent({
    PermissionLevel? level,
    int limit = permissionLogLimit,
  }) => _recent(
    level: level,
    limit: limit,
  ).watch().map((rows) => [for (final r in rows) _of(r)]);

  /// Every decision of a session (oldest first).
  Stream<List<PermissionLogEntry>> watchSession(String sessionId) =>
      (_db.select(_t)
            ..where((r) => r.sessionId.equals(sessionId))
            ..orderBy([(r) => OrderingTerm.asc(r.id)]))
          .watch()
          .map((rows) => [for (final r in rows) _of(r)]);

  /// Every decision of a conversation (a VIBE; oldest first).
  Stream<List<PermissionLogEntry>> watchConversation(int conversationId) =>
      (_db.select(_t)
            ..where((r) => r.conversationId.equals(conversationId))
            ..orderBy([(r) => OrderingTerm.asc(r.id)]))
          .watch()
          .map((rows) => [for (final r in rows) _of(r)]);

  /// The checks of the conferente since [since], every project (canvas 3,
  /// "Últimos 7 dias"): each row with a verdict, the reused ones included.
  Future<CheckerWeek> checksSince(DateTime since) async => CheckerWeek.of(
    await (_db.select(_t)..where(
          (r) =>
              r.verdict.isNotNull() & r.createdAt.isBiggerOrEqualValue(since),
        ))
        .get(),
  );

  /// How many decisions [projectPath] has ("37 neste projeto").
  Stream<int> watchCountOf(String projectPath) {
    final n = _t.id.count();
    return (_db.selectOnly(_t)
          ..addColumns([n])
          ..where(_t.projectPath.equals(projectPath)))
        .watchSingle()
        .map((r) => r.read(n) ?? 0);
  }
}

/// What the conferente did in a period (canvas 3): how many checks, the
/// tokens and how many of each verdict.
@immutable
class CheckerWeek {
  const CheckerWeek({
    this.safe = 0,
    this.dangerous = 0,
    this.unavailable = 0,
    this.tokens = 0,
  });

  factory CheckerWeek.of(Iterable<PermissionDecisionRow> rows) {
    var safe = 0, dangerous = 0, unavailable = 0, tokens = 0;
    for (final r in rows) {
      switch (r.verdict) {
        case 'safe':
          safe++;
        case 'dangerous':
          dangerous++;
        case 'unavailable':
          unavailable++;
        default:
          continue;
      }
      tokens += r.tokens;
    }
    return CheckerWeek(
      safe: safe,
      dangerous: dangerous,
      unavailable: unavailable,
      tokens: tokens,
    );
  }

  final int safe;
  final int dangerous;
  final int unavailable;
  final int tokens;

  int get total => safe + dangerous + unavailable;
}
