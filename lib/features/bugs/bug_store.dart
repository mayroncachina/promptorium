// SPEC-117 P1 · As varreduras e os achados do bug finder no banco local
// (tabelas `bug_scans`, `bug_findings` e `bug_suspicions`, migração v41).
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';
import 'bug_contract.dart';

/// [BugStore] sobre o drift, mais o que só o serviço usa.
class DriftBugStore implements BugStore {
  DriftBugStore(this._db) {
    // R9: a scan still `running` at the first use was cut by the app
    // closing. Nothing of this process runs before the store exists.
    ready = interruptRunning().then((_) {}, onError: (_) {});
  }

  final AppDatabase _db;

  /// Completes after the scans of a previous run were marked interrupted.
  late final Future<void> ready;

  $BugScansTable get _s => _db.bugScans;
  $BugFindingsTable get _f => _db.bugFindings;
  $BugSuspicionsTable get _q => _db.bugSuspicions;

  // --- conversões -----------------------------------------------------------

  static BugScan scanOf(BugScanRow r) => BugScan(
    id: r.id,
    workspaceId: r.workspaceId,
    request: BugScanRequest(
      scope:
          BugScope.fromKey(r.scopeKind, r.scopeValue) ??
          const BugScope.repository(),
      focuses: _focuses(r.focuses),
      depth: BugScanDepth.fromKey(r.depth) ?? BugScanDepth.standard,
      prove: r.prove,
      tokenCap: r.tokenCap,
      scheduled: r.scheduled,
    ),
    state: BugScanState.fromKey(r.state) ?? BugScanState.failed,
    provider: r.provider,
    model: r.model,
    tokens: r.tokens,
    headSha: r.headSha,
    startedAt: r.startedAt,
    finishedAt: r.finishedAt,
    findings: r.findings,
    refuted: r.refuted,
    error: r.error,
  );

  static List<BugFocus> _focuses(String raw) {
    try {
      return [for (final k in jsonDecode(raw) as List) ?BugFocus.fromKey('$k')];
    } catch (_) {
      return const [];
    }
  }

  static List<String> _strings(String raw) {
    try {
      return [for (final s in jsonDecode(raw) as List) '$s'];
    } catch (_) {
      return const [];
    }
  }

  static BugProof? _proof(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return BugProof.fromJson((jsonDecode(raw) as Map).cast());
    } catch (_) {
      return null;
    }
  }

  static BugFinding findingOf(BugFindingRow r) => BugFinding(
    id: r.id,
    scanId: r.scanId,
    fingerprint: r.fingerprint,
    title: r.title,
    focus: BugFocus.fromKey(r.focus) ?? BugFocus.logic,
    file: r.file,
    symbol: r.symbol,
    startLine: r.startLine,
    endLine: r.endLine,
    snippet: r.snippet,
    snippetStart: r.snippetStart,
    whatHappens: r.whatHappens,
    howToReproduce: _strings(r.howToReproduce),
    severity: BugSeverity.fromKey(r.severity) ?? BugSeverity.medium,
    confidence: BugConfidence.fromKey(r.confidence) ?? BugConfidence.medium,
    suggestedFix: r.suggestedFix,
    verification: r.verification,
    proof: _proof(r.proof),
    state: BugFindingState.fromKey(r.state) ?? BugFindingState.open,
    issue: r.issue,
    sessionId: r.sessionId,
    dismissReason: BugDismissReason.fromKey(r.dismissReason),
    foundAt: r.foundAt,
  );

  static BugSuspicion suspicionOf(BugSuspicionRow r) => BugSuspicion(
    title: r.title,
    focus: BugFocus.fromKey(r.focus) ?? BugFocus.logic,
    file: r.file,
    line: r.line,
    refutedBecause: r.refutedBecause,
    verified: r.verified,
  );

  BugFindingsCompanion _companion(BugFinding f, int workspaceId) =>
      BugFindingsCompanion(
        scanId: Value(f.scanId),
        workspaceId: Value(workspaceId),
        fingerprint: Value(f.fingerprint),
        title: Value(f.title),
        focus: Value(f.focus.key),
        file: Value(f.file),
        symbol: Value(f.symbol),
        startLine: Value(f.startLine),
        endLine: Value(f.endLine),
        snippet: Value(f.snippet),
        snippetStart: Value(f.snippetStart),
        whatHappens: Value(f.whatHappens),
        howToReproduce: Value(jsonEncode(f.howToReproduce)),
        severity: Value(f.severity.key),
        confidence: Value(f.confidence.key),
        suggestedFix: Value(f.suggestedFix),
        verification: Value(f.verification),
        proof: Value(f.proof == null ? null : jsonEncode(f.proof!.toJson())),
        state: Value(f.state.key),
        issue: Value(f.issue),
        sessionId: Value(f.sessionId),
        dismissReason: Value(f.dismissReason?.key),
        foundAt: Value(f.foundAt),
      );

  // --- BugStore -------------------------------------------------------------

  SimpleSelectStatement<$BugScansTable, BugScanRow> _ofWorkspace(
    int workspaceId,
    int limit,
  ) => _db.select(_s)
    ..where((s) => s.workspaceId.equals(workspaceId))
    ..orderBy([
      (s) => OrderingTerm.desc(s.startedAt),
      (s) => OrderingTerm.desc(s.id),
    ])
    ..limit(limit);

  @override
  Future<List<BugScan>> scans(int workspaceId, {int limit = 20}) async => [
    for (final r in await _ofWorkspace(workspaceId, limit).get()) scanOf(r),
  ];

  @override
  Stream<List<BugScan>> watchScans(int workspaceId, {int limit = 20}) =>
      _ofWorkspace(
        workspaceId,
        limit,
      ).watch().map((rows) => [for (final r in rows) scanOf(r)]);

  @override
  Future<BugScan?> scan(int scanId) async {
    final r = await (_db.select(
      _s,
    )..where((s) => s.id.equals(scanId))).getSingleOrNull();
    return r == null ? null : scanOf(r);
  }

  @override
  Stream<BugScan?> watchScan(int scanId) =>
      (_db.select(_s)..where((s) => s.id.equals(scanId)))
          .watchSingleOrNull()
          .map((r) => r == null ? null : scanOf(r));

  SimpleSelectStatement<$BugFindingsTable, BugFindingRow> _ofScan(int scanId) =>
      _db.select(_f)
        ..where((f) => f.scanId.equals(scanId))
        ..orderBy([(f) => OrderingTerm.asc(f.id)]);

  @override
  Future<List<BugFinding>> findings(int scanId) async => [
    for (final r in await _ofScan(scanId).get()) findingOf(r),
  ];

  @override
  Stream<List<BugFinding>> watchFindings(int scanId) =>
      _ofScan(scanId)
          .watch()
          .map((rows) => [for (final r in rows) findingOf(r)]);

  @override
  Future<BugFinding?> byFingerprint(int workspaceId, String fingerprint) async {
    final r =
        await (_db.select(_f)
              ..where(
                (f) =>
                    f.workspaceId.equals(workspaceId) &
                    f.fingerprint.equals(fingerprint),
              )
              ..orderBy([(f) => OrderingTerm.desc(f.id)])
              ..limit(1))
            .getSingleOrNull();
    return r == null ? null : findingOf(r);
  }

  /// The latest row of each fingerprint of [workspaceId] in [file]: what a
  /// new suspicion is matched against when its title changed (R13).
  Future<List<BugFinding>> latestInFile(int workspaceId, String file) async {
    final rows =
        await (_db.select(_f)
              ..where(
                (f) => f.workspaceId.equals(workspaceId) & f.file.equals(file),
              )
              ..orderBy([(f) => OrderingTerm.desc(f.id)]))
            .get();
    final seen = <String>{};
    return [
      for (final r in rows)
        if (seen.add(r.fingerprint)) findingOf(r),
    ];
  }

  @override
  Future<List<BugFinding>> withIssue(int workspaceId) async {
    final rows =
        await (_db.select(_f)
              ..where(
                (f) => f.workspaceId.equals(workspaceId) & f.issue.isNotNull(),
              )
              ..orderBy([(f) => OrderingTerm.desc(f.id)]))
            .get();
    // The latest row of each fingerprint.
    final seen = <String>{};
    return [
      for (final r in rows)
        if (seen.add(r.fingerprint)) findingOf(r),
    ];
  }

  @override
  Future<void> updateFinding(BugFinding finding) async {
    final id = finding.id;
    if (id == null) throw ArgumentError('achado sem id');
    await (_db.update(_f)..where((f) => f.id.equals(id))).write(
      BugFindingsCompanion(
        state: Value(finding.state.key),
        issue: Value(finding.issue),
        sessionId: Value(finding.sessionId),
        dismissReason: Value(finding.dismissReason?.key),
        proof: Value(
          finding.proof == null ? null : jsonEncode(finding.proof!.toJson()),
        ),
        verification: Value(finding.verification),
      ),
    );
  }

  @override
  Future<List<BugSuspicion>> refuted(int scanId) async => [
    for (final r
        in await (_db.select(_q)
              ..where(
                (q) => q.scanId.equals(scanId) & q.refutedBecause.isNotNull(),
              )
              ..orderBy([(q) => OrderingTerm.asc(q.id)]))
            .get())
      suspicionOf(r),
  ];

  @override
  Future<List<BugSuspicion>> unverified(int scanId) async => [
    for (final r
        in await (_db.select(_q)
              ..where(
                (q) =>
                    q.scanId.equals(scanId) &
                    q.refutedBecause.isNull() &
                    q.verified.equals(false),
              )
              ..orderBy([(q) => OrderingTerm.asc(q.id)]))
            .get())
      suspicionOf(r),
  ];

  // --- só o serviço -----------------------------------------------------------

  /// The suspicions that did not become findings: knocked down and
  /// unverified (R8: "não conferidas").
  Future<List<BugSuspicion>> suspicions(int scanId) async => [
    for (final r
        in await (_db.select(_q)
              ..where((q) => q.scanId.equals(scanId))
              ..orderBy([(q) => OrderingTerm.asc(q.id)]))
            .get())
      suspicionOf(r),
  ];

  /// Records a new scan as running and returns its id.
  Future<int> createScan(
    int workspaceId,
    BugScanRequest request, {
    String? headSha,
    DateTime? startedAt,
  }) => _db
      .into(_s)
      .insert(
        BugScansCompanion.insert(
          workspaceId: workspaceId,
          scopeKind: request.scope.kind.key,
          scopeValue: Value(request.scope.value),
          focuses: jsonEncode([for (final f in request.focuses) f.key]),
          depth: request.depth.key,
          prove: Value(request.prove),
          tokenCap: request.tokenCap,
          scheduled: Value(request.scheduled),
          state: BugScanState.running.key,
          headSha: Value(headSha),
          startedAt: startedAt ?? DateTime.now(),
        ),
      );

  /// Updates the running numbers of a scan.
  Future<void> updateScan(
    int scanId, {
    String? provider,
    String? model,
    int? tokens,
    int? findings,
    int? refuted,
  }) => (_db.update(_s)..where((s) => s.id.equals(scanId))).write(
    BugScansCompanion(
      provider: provider == null ? const Value.absent() : Value(provider),
      model: model == null ? const Value.absent() : Value(model),
      tokens: tokens == null ? const Value.absent() : Value(tokens),
      findings: findings == null ? const Value.absent() : Value(findings),
      refuted: refuted == null ? const Value.absent() : Value(refuted),
    ),
  );

  /// Closes a scan.
  Future<void> finishScan(
    int scanId, {
    required BugScanState state,
    required int tokens,
    required int findings,
    required int refuted,
    String? provider,
    String? model,
    String? error,
  }) => (_db.update(_s)..where((s) => s.id.equals(scanId))).write(
    BugScansCompanion(
      state: Value(state.key),
      tokens: Value(tokens),
      findings: Value(findings),
      refuted: Value(refuted),
      provider: provider == null ? const Value.absent() : Value(provider),
      model: model == null ? const Value.absent() : Value(model),
      error: Value(error),
      finishedAt: Value(DateTime.now()),
    ),
  );

  /// Stores [finding] of a scan of [workspaceId] and returns it with its id.
  Future<BugFinding> insertFinding(BugFinding finding, int workspaceId) async {
    final id = await _db.into(_f).insert(_companion(finding, workspaceId));
    return finding.copyWith(id: id);
  }

  Future<void> insertSuspicions(int scanId, List<BugSuspicion> list) async {
    if (list.isEmpty) return;
    await _db.batch(
      (b) => b.insertAll(_q, [
        for (final s in list)
          BugSuspicionsCompanion.insert(
            scanId: scanId,
            title: s.title,
            focus: s.focus.key,
            file: s.file,
            line: s.line,
            refutedBecause: Value(s.refutedBecause),
            verified: Value(s.verified),
          ),
      ]),
    );
  }

  /// The latest finished scan of [workspaceId] with [scope] other than
  /// [except] (R13).
  Future<BugScan?> previousOfScope(
    int workspaceId,
    BugScope scope, {
    required int except,
  }) async {
    final r =
        await (_db.select(_s)
              ..where(
                (s) =>
                    s.workspaceId.equals(workspaceId) &
                    s.scopeKind.equals(scope.kind.key) &
                    (scope.value == null
                        ? s.scopeValue.isNull()
                        : s.scopeValue.equals(scope.value!)) &
                    s.id.equals(except).not() &
                    s.state.equals(BugScanState.running.key).not(),
              )
              ..orderBy([
                (s) => OrderingTerm.desc(s.startedAt),
                (s) => OrderingTerm.desc(s.id),
              ])
              ..limit(1))
            .getSingleOrNull();
    return r == null ? null : scanOf(r);
  }

  /// R9: scans left `running` by a run of the app that closed become
  /// `interrupted`. Returns how many.
  Future<int> interruptRunning() =>
      (_db.update(
        _s,
      )..where((s) => s.state.equals(BugScanState.running.key))).write(
        BugScansCompanion(
          state: Value(BugScanState.interrupted.key),
          finishedAt: Value(DateTime.now()),
        ),
      );
}
