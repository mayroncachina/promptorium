// SPEC-117 T3 · Fakes of the contract for the widget tests of the screens.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_debt.dart';
import 'package:promptorium/features/bugs/bug_issue_watcher.dart';
import 'package:promptorium/features/issues/issue_availability.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../../helpers/test_db.dart';

final testWorkspace = Workspace(
  id: 1,
  path: '/r',
  name: 'vitrine',
  createdAt: DateTime(2026, 12, 1),
);

class FakeScanApi implements BugScanApi {
  final requests = <BugScanRequest>[];
  final stopped = <int>[];
  final estimates = <BugScanRequest>[];
  int? running;
  final progressController = StreamController<BugScanProgress>.broadcast();
  BugScanProgress? initial;

  @override
  Future<BugEstimate> estimate(Workspace ws, BugScanRequest request) async {
    estimates.add(request);
    return const BugEstimate(
      files: 38,
      lines: 6140,
      tokens: 210000,
      duration: Duration(minutes: 7),
      usageAfter: .41,
    );
  }

  @override
  Future<int> start(Workspace ws, BugScanRequest request) async {
    requests.add(request);
    running = 9;
    return 9;
  }

  @override
  Future<void> stop(int scanId) async => stopped.add(scanId);

  @override
  Stream<BugScanProgress> progress(int scanId) async* {
    if (initial != null) yield initial!;
    yield* progressController.stream;
  }

  @override
  int? runningScan(Workspace ws) => running;
}

class FakeStore implements BugStore {
  FakeStore({List<BugScan>? scans, Map<int, List<BugFinding>>? findings})
    : scanList = scans ?? [],
      findingsBy = findings ?? {};

  final List<BugScan> scanList;
  final Map<int, List<BugFinding>> findingsBy;
  List<BugSuspicion> refutedList = const [];
  List<BugSuspicion> unverifiedList = const [];

  @override
  Future<List<BugScan>> scans(int workspaceId, {int limit = 20}) async =>
      scanList;

  /// Emits [scanList] now and on every [emitScans].
  final _scans = StreamController<List<BugScan>>.broadcast();

  void emitScans() => _scans.add(List.of(scanList));

  @override
  Stream<List<BugScan>> watchScans(int workspaceId, {int limit = 20}) async* {
    yield List.of(scanList);
    yield* _scans.stream;
  }

  @override
  Future<BugScan?> scan(int scanId) async =>
      scanList.where((s) => s.id == scanId).firstOrNull;

  @override
  Stream<BugScan?> watchScan(int scanId) =>
      Stream.value(scanList.where((s) => s.id == scanId).firstOrNull);

  @override
  Future<List<BugFinding>> findings(int scanId) async =>
      findingsBy[scanId] ?? const [];

  @override
  Stream<List<BugFinding>> watchFindings(int scanId) =>
      Stream.value(findingsBy[scanId] ?? const []);

  @override
  Future<BugFinding?> byFingerprint(int workspaceId, String fp) async => null;

  @override
  Future<List<BugFinding>> withIssue(int workspaceId) async => const [];

  @override
  Future<void> updateFinding(BugFinding finding) async {}

  @override
  Future<List<BugSuspicion>> refuted(int scanId) async => refutedList;

  @override
  Future<List<BugSuspicion>> unverified(int scanId) async => unverifiedList;
}

class FakeProver implements BugProver {
  FakeProver({this.ok = true});

  final bool ok;

  @override
  Future<bool> available(Workspace ws) async => ok;

  @override
  Future<BugProof?> prove(
    Workspace ws,
    BugFinding finding, {
    String? headSha,
  }) async => null;
}

class FakeActions implements BugActions {
  final calls = <String>[];
  final issueRequests = <BugIssueRequest>[];
  final dismissed = <(int?, BugDismissReason)>[];
  Map<int, ({int number, String title})> similar = const {};
  Object? error;

  void _maybeThrow() {
    if (error != null) throw error!;
  }

  @override
  Future<Map<int, ({int number, String title})>> similarIssues(
    Workspace ws,
    List<BugFinding> findings,
  ) async => similar;

  @override
  Future<Map<int, int>> createIssues(
    Workspace ws,
    BugIssueRequest request,
  ) async {
    _maybeThrow();
    issueRequests.add(request);
    return {
      for (final (i, f) in request.findings.indexed)
        f.id!: request.commentOn ?? 500 + i,
    };
  }

  @override
  Future<String> fixNow(Workspace ws, BugFinding finding) async {
    _maybeThrow();
    calls.add('fix:${finding.id}');
    return 'session-1';
  }

  @override
  Future<void> toDebt(Workspace ws, BugFinding finding) async {
    _maybeThrow();
    calls.add('debt:${finding.id}');
  }

  @override
  Future<String> toSpec(Workspace ws, List<BugFinding> findings) async {
    _maybeThrow();
    calls.add('spec:${findings.map((f) => f.id).join(',')}');
    return 'SPEC-118';
  }

  @override
  Future<void> dismiss(
    Workspace ws,
    BugFinding finding,
    BugDismissReason why,
  ) async {
    _maybeThrow();
    dismissed.add((finding.id, why));
  }

  @override
  Future<void> undismiss(Workspace ws, BugFinding finding) async {
    _maybeThrow();
    calls.add('undismiss:${finding.id}');
  }
}

const _proof = BugProof(
  testPath: 'test/features/issues/issue_new_spec_race_test.dart',
  testSource: 'void main() {}',
  failsBefore: true,
  passesAfter: true,
  output: 'create chamado 2 vezes',
);

BugFinding finding(
  int id,
  String title, {
  BugSeverity severity = BugSeverity.medium,
  BugConfidence confidence = BugConfidence.high,
  BugFocus focus = BugFocus.logic,
  String file = 'lib/features/issues/issue_filter.dart',
  int line = 31,
  bool proved = false,
  BugFindingState state = BugFindingState.open,
  int? issue,
  String? sessionId,
  BugDismissReason? dismissReason,
}) => BugFinding(
  id: id,
  scanId: 7,
  fingerprint: 'fp$id',
  title: title,
  focus: focus,
  file: file,
  startLine: line,
  endLine: line + 2,
  snippet: [for (var i = 0; i < 11; i++) 'line ${line - 6 + i}'].join('\n'),
  snippetStart: line - 6,
  whatHappens: 'A trava olha o estado antes do await.',
  howToReproduce: const ['Clicar duas vezes rápido em "Tentar de novo".'],
  severity: severity,
  confidence: confidence,
  suggestedFix: '@@ -141,3 +141,3 @@\n if (x) return;\n-final branch = await _branch(ws);\n+state = creating;\n final n = 1;\n',
  verification: 'o botão some ao clicar? Não. Manteve.',
  proof: proved ? _proof : null,
  state: state,
  issue: issue,
  sessionId: sessionId,
  dismissReason: dismissReason,
  foundAt: DateTime(2026, 12, 6, 23, 58),
);

/// The seven findings of the mockup (3 · Achados), plus a dismissed one.
List<BugFinding> mockFindings() => [
  finding(
    1,
    'Dois cliques em "Criar issue" criam duas issues',
    severity: BugSeverity.critical,
    focus: BugFocus.concurrency,
    file: 'lib/features/issues/issue_new_spec.dart',
    line: 142,
    proved: true,
  ),
  finding(
    2,
    'Qualquer falha do glab vira "glab não está logado"',
    severity: BugSeverity.high,
    focus: BugFocus.swallowedErrors,
    file: 'lib/core/git/glab_cli.dart',
    line: 88,
    proved: true,
  ),
  finding(
    3,
    'Timer do debounce sobrevive ao dispose e grava na spec fechada',
    severity: BugSeverity.high,
    confidence: BugConfidence.medium,
    focus: BugFocus.resources,
    file: 'lib/features/issues/issue_sync.dart',
    line: 57,
    proved: true,
  ),
  finding(
    4,
    'firstWhere sem orElse quebra com o filtro vazio',
    focus: BugFocus.nulls,
    state: BugFindingState.withIssue,
    issue: 482,
  ),
  finding(
    5,
    'Token do gh aparece no log quando a chamada falha',
    confidence: BugConfidence.medium,
    focus: BugFocus.security,
    file: 'lib/features/issues/gh_issues.dart',
    line: 64,
    state: BugFindingState.fixing,
    sessionId: 'session-9',
  ),
  finding(
    6,
    'Hash do corpo muda com CRLF: issue parece editada à mão',
    confidence: BugConfidence.medium,
    file: 'lib/features/issues/issue_body.dart',
    line: 210,
    state: BugFindingState.notFoundAgain,
  ),
  finding(
    7,
    'Data comparada no fuso local: badge "há 1 dia" erra perto da meia-noite',
    severity: BugSeverity.low,
    confidence: BugConfidence.low,
    file: 'lib/features/issues/issue_state_watcher.dart',
    line: 120,
  ),
  finding(
    8,
    'Lista de labels pode vir vazia',
    severity: BugSeverity.low,
    state: BugFindingState.dismissed,
    dismissReason: BugDismissReason.falsePositive,
  ),
];

BugScan mockScan({
  int id = 7,
  BugScanState state = BugScanState.done,
  BugScope scope = const BugScope.folder('lib/features/issues/'),
  int findings = 7,
}) => BugScan(
  id: id,
  workspaceId: 1,
  request: BugScanRequest(scope: scope, focuses: BugFocus.defaults),
  state: state,
  provider: 'claude',
  model: 'opus',
  tokens: 196000,
  startedAt: DateTime(2026, 12, 6, 23, 52),
  finishedAt: state.finished ? DateTime(2026, 12, 6, 23, 58) : null,
  findings: findings,
  refuted: 4,
);

/// The fakes and what a test of the screens overrides.
class BugHarness {
  BugHarness({
    FakeScanApi? api,
    FakeStore? store,
    FakeProver? prover,
    FakeActions? actions,
  }) : api = api ?? FakeScanApi(),
       store = store ?? FakeStore(),
       prover = prover ?? FakeProver(),
       actions = actions ?? FakeActions();

  final FakeScanApi api;
  final FakeStore store;
  final FakeProver prover;
  final FakeActions actions;

  /// Workspaces whose finding issues were checked (R16).
  final issueChecks = <int>[];

  /// The findings whose debt form opened (R18) and what the form returns
  /// (null = cancelled).
  final debtForms = <int?>[];
  String? Function(BugFinding f) debtFormResult = (f) => 'DT-0${f.id}';

  List<Override> overrides(AppDatabase db) => [
    bugDebtFormProvider.overrideWithValue((context, ref, ws, f) async {
      debtForms.add(f.id);
      return debtFormResult(f);
    }),
    bugIssueCheckProvider.overrideWith((ref, id) async {
      issueChecks.add(id);
      return 0;
    }),
    appDatabaseProvider.overrideWithValue(db),
    bugScanApiProvider.overrideWithValue(api),
    bugStoreProvider.overrideWithValue(store),
    bugProverProvider.overrideWithValue(prover),
    bugActionsProvider.overrideWithValue(actions),
    issueAvailabilityProvider.overrideWith(
      (ref, root) async =>
          const IssueAvailability.ok(repo: 'mayroncachina/promptorium'),
    ),
  ];

  /// Pumps [child] at [size] and returns the container.
  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(1366, 768),
    Color? background,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    addTearDown(db.close);
    final c = ProviderContainer(overrides: overrides(db));
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(backgroundColor: background, body: child),
        ),
      ),
    );
    await settle(tester);
    return c;
  }
}

/// A few frames for the futures and streams of the fakes.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}
