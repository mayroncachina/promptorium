import 'package:drift/drift.dart';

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
