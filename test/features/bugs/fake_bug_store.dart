import 'package:promptorium/core/git/issue_host.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';

import '../issues/fake_issue_host.dart';

/// A [BugStore] in memory (SPEC-117 T4 tests).
class FakeBugStore implements BugStore {
  final scansById = <int, BugScan>{};
  final byId = <int, BugFinding>{};
  final updates = <BugFinding>[];

  void addFinding(BugFinding f) => byId[f.id!] = f;

  @override
  Future<BugScan?> scan(int scanId) async => scansById[scanId];

  @override
  Future<List<BugScan>> scans(int workspaceId, {int limit = 20}) async => [
    for (final s in scansById.values)
      if (s.workspaceId == workspaceId) s,
  ];

  @override
  Stream<List<BugScan>> watchScans(int workspaceId, {int limit = 20}) =>
      Stream.fromFuture(scans(workspaceId, limit: limit));

  @override
  Future<List<BugFinding>> findings(int scanId) async => [
    for (final f in byId.values)
      if (f.scanId == scanId) f,
  ];

  @override
  Future<List<BugFinding>> withIssue(int workspaceId) async => [
    for (final f in byId.values)
      if (f.issue != null) f,
  ];

  @override
  Future<BugFinding?> byFingerprint(int workspaceId, String fp) async =>
      byId.values.where((f) => f.fingerprint == fp).lastOrNull;

  @override
  Future<void> updateFinding(BugFinding finding) async {
    updates.add(finding);
    byId[finding.id!] = finding;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// [FakeIssueHost] with the search of "Importar issues" and comments.
class SearchableIssueHost extends FakeIssueHost {
  SearchableIssueHost();

  /// The open issues `list` answers (any search).
  List<GhIssue> open = [];
  final searches = <String?>[];
  final comments = <(int, String)>[];
  final assigned = <String?>[];

  @override
  Future<GhIssuePage> list({
    IssueStateFilter state = IssueStateFilter.open,
    List<String> labels = const [],
    String? milestone,
    IssueAssigneeFilter assignee = IssueAssigneeFilter.any,
    String? search,
    int page = 1,
  }) async {
    searches.add(search);
    final words = (search ?? '').toLowerCase().split(' ');
    return GhIssuePage(
      issues: [
        for (final i in open)
          if (words.every((w) => i.title.toLowerCase().contains(w))) i,
      ],
      total: open.length,
      page: page,
    );
  }

  @override
  Future<int> comment(int number, String body) async {
    comments.add((number, body));
    return comments.length;
  }

  @override
  Future<int> create({
    required String title,
    required String body,
    List<String> labels = const [],
    String? milestone,
    String? assignee,
  }) {
    assigned.add(assignee);
    return super.create(
      title: title,
      body: body,
      labels: labels,
      milestone: milestone,
    );
  }
}

/// A finding like the one of the mockups.
BugFinding testFinding({
  int id = 1,
  int scanId = 7,
  String fingerprint = '3f9a1c0d5e6b7a81',
  String title = 'Dois cliques em "Criar issue" criam duas issues',
  BugSeverity severity = BugSeverity.critical,
  BugFindingState state = BugFindingState.open,
  int? issue,
  BugProof? proof = const BugProof(
    testPath: 'test/features/issues/issue_new_spec_race_test.dart',
    testSource: "test('dois cliques', () {});",
    failsBefore: true,
    passesAfter: true,
  ),
  String? suggestedFix =
      '-    final branch = await _branch(ws);\n'
      '+    state = {...state, spec.id: const IssueCreationState.creating()};\n'
      '+    final branch = await _branch(ws);',
  int startLine = 141,
  int endLine = 144,
}) => BugFinding(
  id: id,
  scanId: scanId,
  fingerprint: fingerprint,
  title: title,
  focus: BugFocus.concurrency,
  file: 'lib/features/issues/issue_new_spec.dart',
  symbol: 'IssueCreationController.start',
  startLine: startLine,
  endLine: endLine,
  snippet: 'final branch = await _branch(ws);',
  snippetStart: 138,
  whatHappens:
      'A trava olha o estado antes do `await _branch(ws)`, mas o estado só '
      'vira "criando" depois dele.',
  howToReproduce: const [
    'Nova spec no modo perguntar, com a rede caída.',
    'Clicar duas vezes rápido em "Tentar de novo": saem duas issues.',
  ],
  severity: severity,
  confidence: BugConfidence.high,
  suggestedFix: suggestedFix,
  proof: proof,
  state: state,
  issue: issue,
  foundAt: DateTime(2026, 12, 5, 14),
);

BugScan testScan({
  int id = 7,
  String? headSha = '8f6e0d0a1b2c3d4e',
  int findings = 7,
}) => BugScan(
  id: id,
  workspaceId: 1,
  request: const BugScanRequest(
    scope: BugScope.folder('lib/features/issues/'),
    focuses: [BugFocus.concurrency],
  ),
  state: BugScanState.done,
  headSha: headSha,
  startedAt: DateTime(2026, 12, 5, 14),
  findings: findings,
);
