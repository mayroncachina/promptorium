import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/core/git/issue_host.dart' show IssueLifecycle;
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_events.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/review/ci_fixer.dart' show CiRecord;
import 'package:promptorium/features/review/pr_babysitter.dart';

import '../../helpers/test_db.dart';

// --- fakes ------------------------------------------------------------------------

class FakeGit implements AutomationGit {
  String? local;
  String? remote;

  /// `child -> parent` (first parents).
  final parents = <String, String>{};
  final commits = <String, AutomationCommit>{};
  final tagList = <AutomationTagRef>[];

  /// `from..to` → files.
  final diffs = <String, List<String>>{};
  bool logFails = false;

  /// A first-parent commit [sha] on top of [parent].
  void commit(
    String sha,
    String parent, {
    List<String> files = const [],
    String message = 'feat: x',
    DateTime? at,
  }) {
    parents[sha] = parent;
    commits[sha] = AutomationCommit(
      sha: sha,
      parent: parent,
      at: at ?? DateTime(2026, 12, 1),
      author: 'ana',
      message: message,
      files: files,
    );
  }

  @override
  Future<String?> head(String path) async => local;

  @override
  Future<({String? local, String? remote})> defaultBranchHeads(
    String path,
  ) async => (local: local, remote: remote);

  @override
  Future<bool> isAncestor(String path, String a, String b) async {
    String? c = b;
    while (c != null) {
      if (c == a) return true;
      c = parents[c];
    }
    return false;
  }

  @override
  Future<String?> commitBefore(String path, DateTime before) async => null;

  @override
  Future<List<AutomationCommit>> firstParentCommits(
    String path,
    String from,
    String to,
  ) async {
    if (logFails) throw const GitException('log');
    final out = <AutomationCommit>[];
    String? c = to;
    while (c != null && c != from) {
      out.add(commits[c]!);
      c = parents[c];
    }
    return out.reversed.toList();
  }

  @override
  Future<List<String>> changedFiles(
    String path,
    String from,
    String to,
  ) async => diffs['$from..$to'] ?? const [];

  @override
  Future<List<AutomationTagRef>> tags(String path) async => tagList;
}

class FakePrs implements AutomationPrReader {
  final prs = <AutomationKnownPr>[];
  final statuses = <String, PrStatus>{};
  final records = <String, CiRecord>{};
  final asked = <String>[];
  String? me = 'eu';

  @override
  Future<List<AutomationKnownPr>> knownPrs(Workspace ws) async => prs;

  @override
  Future<PrStatus?> status(AutomationKnownPr pr) async {
    asked.add(pr.sessionId);
    return statuses[pr.sessionId];
  }

  @override
  Future<String?> myLogin(Workspace ws) async => me;

  @override
  CiRecord ciRecord(String sessionId) => records[sessionId] ?? const CiRecord();
}

class FakeIssues implements AutomationIssueReader {
  final closed = <AutomationClosedIssue>[];
  final labelsOf = <int, List<String>>{};

  @override
  Future<List<AutomationClosedIssue>> closedIssues(Workspace ws) async =>
      closed;

  @override
  Future<List<String>> labels(Workspace ws, int number) async =>
      labelsOf[number] ?? const [];
}

class FakeSpecs implements AutomationSpecReader {
  final rows = <AutomationSpecRow>[];
  final types = <int, String>{};

  @override
  Future<List<AutomationSpecRow>> specs(Workspace ws) async => [...rows];

  @override
  Future<String?> specType(Workspace ws, AutomationSpecRow spec) async =>
      types[spec.id];
}

// --- helpers ----------------------------------------------------------------------

final ws = Workspace(
  id: 7,
  path: '/tmp/loja',
  name: 'loja',
  createdAt: DateTime(2026),
);

PrCheck check(String name, String state, {String workflow = 'CI'}) =>
    PrCheck(name: name, state: state, workflow: workflow);

PrStatus pr({
  String head = 'c1',
  List<PrCheck> checks = const [],
  List<PrComment> comments = const [],
  String state = 'OPEN',
}) => PrStatus(state: state, headSha: head, checks: checks, comments: comments);

PrComment comment(
  String author,
  DateTime at, {
  String body = 'ajuste isto',
  String kind = 'comentário',
  String? id,
}) => PrComment(
  author: author,
  body: body,
  at: at,
  kind: kind,
  externalId: id ?? 'github:${at.millisecondsSinceEpoch}',
);

AutomationOccurrence occ(
  AutomationEvent event, {
  List<String>? paths,
  String? tag,
  List<String> labels = const [],
  AutomationCloseReason? reason,
  List<String> jobs = const [],
  String? author,
  bool byMe = false,
  bool changesRequested = false,
  String? specType,
  AutomationOrigin? origin,
  DateTime? slot,
}) => AutomationOccurrence(
  workspaceId: 1,
  event: event,
  id: 'x',
  at: slot ?? DateTime(2026),
  target: AutomationTarget(kind: AutomationTargetKind.commits, slot: slot),
  paths: paths,
  tag: tag,
  labels: labels,
  closeReason: reason,
  jobs: jobs,
  author: author,
  byMe: byMe,
  changesRequested: changesRequested,
  specType: specType,
  origin: origin,
);

void main() {
  late DateTime now;
  DateTime clock() => now;

  setUp(() => now = DateTime(2026, 12, 10, 10));

  // --- merge ------------------------------------------------------------------------

  group('merge na main', () {
    late FakeGit git;
    late MergeEventSource source;

    setUp(() {
      git = FakeGit()..local = 'a';
      source = MergeEventSource(git, clock);
    });

    test('sem cursor só lembra a cabeça', () async {
      final poll = await source.poll(ws);
      expect(poll.seeded, isTrue);
      expect(poll.occurrences, isEmpty);
      expect(poll.cursor, 'a');
    });

    test('um merge vira uma ocorrência com os arquivos', () async {
      git
        ..commit('b', 'a', files: ['lib/x.dart'], message: 'Merge #12')
        ..local = 'b';
      final poll = await source.poll(ws, cursor: 'a');
      expect(poll.cursor, 'b');
      final o = poll.occurrences.single;
      expect(o.event, AutomationEvent.merge);
      expect(o.id, 'merge-na-main:b');
      expect(o.workspaceId, 7);
      expect(o.target.range, 'a..b');
      expect(o.paths, ['lib/x.dart']);
      expect(o.origin, isNull);
    });

    test('desde o cursor: dois merges com o app fechado', () async {
      git
        ..commit('b', 'a', files: ['lib/x.dart'], at: DateTime(2026, 12, 5))
        ..commit('c', 'b', files: ['docs/y.md'], at: DateTime(2026, 12, 6))
        ..remote = 'c';
      final poll = await source.poll(ws, cursor: 'a');
      expect([for (final o in poll.occurrences) o.target.to], ['b', 'c']);
      expect(poll.cursor, 'c');
      // Read again from the new cursor: nothing.
      expect((await source.poll(ws, cursor: poll.cursor)).occurrences, isEmpty);
    });

    test('sem log, o intervalo inteiro numa ocorrência', () async {
      git
        ..commit('b', 'a')
        ..local = 'b'
        ..logFails = true
        ..diffs['a..b'] = ['lib/z.dart'];
      final o = (await source.poll(ws, cursor: 'a')).occurrences.single;
      expect(o.id, 'merge-na-main:a..b');
      expect(o.paths, ['lib/z.dart']);
    });

    test('história reescrita recomeça sem evento', () async {
      git.local = 'z';
      final poll = await source.poll(ws, cursor: 'a');
      expect(poll.occurrences, isEmpty);
      expect(poll.cursor, 'z');
      expect(poll.seeded, isTrue);
    });

    test('commit com a marca de uma regra leva a origem (R12)', () async {
      git
        ..commit('b', 'a', message: 'fix: ci\n\n${automationOriginMark('r1')}')
        ..local = 'b';
      final o = (await source.poll(ws, cursor: 'a')).occurrences.single;
      expect(o.origin?.kind, AutomationOriginKind.rule);
      expect(o.origin!.causedByRule('r1'), isTrue);
    });
  });

  // --- tag ----------------------------------------------------------------------------

  group('nova tag', () {
    late FakeGit git;
    late TagEventSource source;

    setUp(() {
      git = FakeGit()
        ..tagList.add(
          AutomationTagRef('v1.0.0', sha: 't1', at: DateTime(2026, 11)),
        );
      source = TagEventSource(git, clock);
    });

    test('sem cursor lembra as tags que existem', () async {
      final poll = await source.poll(ws);
      expect(poll.seeded, isTrue);
      expect(jsonDecode(poll.cursor), ['v1.0.0']);
    });

    test('tag nova traz a anterior e os arquivos desde ela', () async {
      final cursor = (await source.poll(ws)).cursor;
      git
        ..tagList.add(
          AutomationTagRef('v1.1.0', sha: 't2', at: DateTime(2026, 12, 8)),
        )
        ..diffs['t1..t2'] = ['lib/a.dart'];
      final poll = await source.poll(ws, cursor: cursor);
      final o = poll.occurrences.single;
      expect(o.event, AutomationEvent.newTag);
      expect(o.tag, 'v1.1.0');
      expect(o.target.previousTag, 'v1.0.0');
      expect(o.target.range, 't1..t2');
      expect(o.paths, ['lib/a.dart']);
      expect(o.at, DateTime(2026, 12, 8));
      expect((await source.poll(ws, cursor: poll.cursor)).occurrences, isEmpty);
    });

    test('desde o cursor: duas tags, a mais antiga primeiro', () async {
      final cursor = (await source.poll(ws)).cursor;
      git.tagList.addAll([
        AutomationTagRef('v1.2.0', sha: 't3', at: DateTime(2026, 12, 9)),
        AutomationTagRef('v1.1.0', sha: 't2', at: DateTime(2026, 12, 8)),
      ]);
      final poll = await source.poll(ws, cursor: cursor);
      expect([for (final o in poll.occurrences) o.tag], ['v1.1.0', 'v1.2.0']);
      expect(poll.occurrences.last.target.previousTag, 'v1.1.0');
    });

    test('a primeira tag do repositório não sabe os arquivos', () async {
      git.tagList.clear();
      final cursor = (await source.poll(ws)).cursor;
      git.tagList.add(AutomationTagRef('v0.1.0', sha: 't0', at: now));
      final o = (await source.poll(ws, cursor: cursor)).occurrences.single;
      expect(o.paths, isNull);
    });
  });

  // --- issue ----------------------------------------------------------------------------

  group('issue fechada', () {
    late FakeIssues issues;
    late IssueClosedEventSource source;

    setUp(() {
      issues = FakeIssues();
      source = IssueClosedEventSource(issues);
    });

    AutomationClosedIssue closed(
      int n,
      DateTime at, {
      IssueLifecycle l = IssueLifecycle.merged,
    }) => AutomationClosedIssue(
      specId: n,
      specCode: 'SPEC-0$n',
      number: n,
      closedAt: at,
      lifecycle: l,
    );

    test('issue fechada depois do cursor, com labels e motivo', () async {
      issues.closed.add(closed(1, DateTime(2026, 12, 1)));
      final cursor = (await source.poll(ws)).cursor;
      issues
        ..closed.add(
          closed(2, DateTime(2026, 12, 9), l: IssueLifecycle.cancelled),
        )
        ..labelsOf[2] = ['bug'];
      final poll = await source.poll(ws, cursor: cursor);
      final o = poll.occurrences.single;
      expect(o.event, AutomationEvent.issueClosed);
      expect(o.target.issueNumber, 2);
      expect(o.target.specCode, 'SPEC-02');
      expect(o.labels, ['bug']);
      expect(o.closeReason, AutomationCloseReason.cancelled);
      expect((await source.poll(ws, cursor: poll.cursor)).occurrences, isEmpty);
    });

    test('reaberta e fechada de novo é evento de novo', () async {
      issues.closed.add(closed(1, DateTime(2026, 12, 1)));
      final cursor = (await source.poll(ws)).cursor;
      issues.closed
        ..clear()
        ..add(closed(1, DateTime(2026, 12, 9)));
      final o = (await source.poll(ws, cursor: cursor)).occurrences.single;
      expect(o.closeReason, AutomationCloseReason.done);
    });
  });

  // --- CI -----------------------------------------------------------------------------

  group('CI falhou', () {
    late FakePrs prs;
    late CiFailedEventSource source;

    setUp(() {
      prs = FakePrs()
        ..prs.add(
          const AutomationKnownPr(
            sessionId: 's1',
            url: 'https://github.com/o/r/pull/12',
            specId: 31,
            specCode: 'SPEC-031',
          ),
        );
      source = CiFailedEventSource(prs, clock);
    });

    test('commit novo vermelho, com os jobs que falharam', () async {
      prs.statuses['s1'] = pr(head: 'c1', checks: [check('test', 'SUCCESS')]);
      final cursor = (await source.poll(ws)).cursor;
      prs.statuses['s1'] = pr(
        head: 'c2',
        checks: [
          check('test', 'FAILURE', workflow: 'Flutter'),
          check('lint', 'SUCCESS'),
        ],
      );
      final poll = await source.poll(ws, cursor: cursor);
      final o = poll.occurrences.single;
      expect(o.event, AutomationEvent.ciFailed);
      expect(o.id, 'ci-falhou:s1:c2');
      expect(o.target.prNumber, 12);
      expect(o.target.sessionId, 's1');
      expect(o.target.specCode, 'SPEC-031');
      expect(o.jobs, ['test', 'Flutter']);
      expect(o.origin, isNull);
      // The same red commit is not news twice.
      expect((await source.poll(ws, cursor: poll.cursor)).occurrences, isEmpty);
    });

    test('espera os checks terminarem', () async {
      final cursor = (await source.poll(ws)).cursor;
      prs.statuses['s1'] = pr(
        head: 'c2',
        checks: [check('test', 'FAILURE'), check('e2e', 'IN_PROGRESS')],
      );
      final poll = await source.poll(ws, cursor: cursor);
      expect(poll.occurrences, isEmpty);
      prs.statuses['s1'] = pr(
        head: 'c2',
        checks: [check('test', 'FAILURE'), check('e2e', 'SUCCESS')],
      );
      expect(
        (await source.poll(ws, cursor: poll.cursor)).occurrences,
        hasLength(1),
      );
    });

    test('o commit da correção do CI leva a origem (R12)', () async {
      final cursor = (await source.poll(ws)).cursor;
      prs
        ..statuses['s1'] = pr(head: 'fix', checks: [check('test', 'FAILURE')])
        ..records['s1'] = const CiRecord(sha: 'c2', auto: true, fixSha: 'fix');
      final o = (await source.poll(ws, cursor: cursor)).occurrences.single;
      expect(
        o.origin,
        const AutomationOrigin(AutomationOriginKind.ciFix, auto: true),
      );
    });

    test('só PRs que o app conhece (D11)', () async {
      // A status the reader could give for a PR no session has is never
      // asked: the source reads only the known PRs.
      prs.statuses['estranho'] = pr(head: 'x', checks: [check('t', 'FAILURE')]);
      final cursor = (await source.poll(ws)).cursor;
      final poll = await source.poll(ws, cursor: cursor);
      expect(poll.occurrences, isEmpty);
      expect(prs.asked.toSet(), {'s1'});
    });
  });

  // --- comment ------------------------------------------------------------------------

  group('PR recebeu comentário', () {
    late FakePrs prs;
    late PrCommentEventSource source;

    setUp(() {
      prs = FakePrs()
        ..prs.add(
          const AutomationKnownPr(
            sessionId: 's1',
            url: 'https://github.com/o/r/pull/12',
          ),
        )
        ..statuses['s1'] = pr(
          comments: [comment('bia', DateTime.utc(2026, 12, 1))],
        );
      source = PrCommentEventSource(prs, clock);
    });

    test('comentário novo, com autor, eu e review', () async {
      final cursor = (await source.poll(ws)).cursor;
      prs.statuses['s1'] = pr(
        comments: [
          comment('bia', DateTime.utc(2026, 12, 1)),
          comment(
            'bia',
            DateTime.utc(2026, 12, 9),
            kind: 'review: CHANGES_REQUESTED',
          ),
          comment('EU', DateTime.utc(2026, 12, 9, 1)),
          comment(
            'eu',
            DateTime.utc(2026, 12, 9, 2),
            body: '<!-- promptorium:SPEC-031 --> progresso',
          ),
        ],
      );
      final poll = await source.poll(ws, cursor: cursor);
      final list = poll.occurrences;
      expect(list, hasLength(3));
      expect(list[0].author, 'bia');
      expect(list[0].changesRequested, isTrue);
      expect(list[0].byMe, isFalse);
      expect(list[1].byMe, isTrue);
      expect(list[2].origin?.kind, AutomationOriginKind.app);
      expect((await source.poll(ws, cursor: poll.cursor)).occurrences, isEmpty);
    });

    test('PR novo no cursor conta só o que veio depois da leitura', () async {
      now = DateTime.utc(2026, 12, 5);
      final cursor = (await source.poll(ws)).cursor;
      prs
        ..prs.add(
          const AutomationKnownPr(
            sessionId: 's2',
            url: 'https://github.com/o/r/pull/13',
          ),
        )
        ..statuses['s2'] = pr(
          comments: [
            comment('ana', DateTime.utc(2026, 11, 1)),
            comment('ana', DateTime.utc(2026, 12, 6)),
          ],
        );
      final o = (await source.poll(ws, cursor: cursor)).occurrences.single;
      expect(o.target.prNumber, 13);
      expect(o.at, DateTime.utc(2026, 12, 6));
    });
  });

  // --- spec ---------------------------------------------------------------------------

  group('spec criada', () {
    test('spec nova depois do cursor, com o tipo', () async {
      final specs = FakeSpecs()
        ..rows.add(const AutomationSpecRow(id: 1, code: 'SPEC-001'));
      final source = SpecCreatedEventSource(specs, clock);
      final cursor = (await source.poll(ws)).cursor;
      expect(cursor, '1');
      specs
        ..rows.addAll(const [
          AutomationSpecRow(id: 2, code: 'SPEC-002', title: 'Carrinho'),
          AutomationSpecRow(id: 3, code: 'SPEC-003'),
        ])
        ..types[2] = 'recurso';
      final poll = await source.poll(ws, cursor: cursor);
      expect(
        [for (final o in poll.occurrences) o.target.specCode],
        ['SPEC-002', 'SPEC-003'],
      );
      expect(poll.occurrences.first.specType, 'recurso');
      expect(poll.cursor, '3');
    });
  });

  // --- schedule -----------------------------------------------------------------------

  group('horário', () {
    const weekly = AutomationConditions(
      cadence: AutomationCadence.weekly,
      weekday: DateTime.monday,
      hour: 9,
    );
    const daily = AutomationConditions(
      cadence: AutomationCadence.daily,
      hour: 18,
      minute: 30,
    );

    test('sem cursor lembra o último horário, sem evento', () async {
      // 2026-12-10 is a Thursday.
      final poll = await ScheduleEventSource(clock)
          .poll(ws, conditions: weekly);
      expect(poll.seeded, isTrue);
      expect(DateTime.parse(poll.cursor), DateTime(2026, 12, 7, 9));
    });

    test('semanal: o horário de segunda dispara uma vez', () async {
      final source = ScheduleEventSource(clock);
      now = DateTime(2026, 12, 14, 8, 59);
      final cursor = (await source.poll(ws, conditions: weekly)).cursor;
      expect(
        (await source.poll(ws, cursor: cursor, conditions: weekly)).occurrences,
        isEmpty,
      );
      now = DateTime(2026, 12, 14, 9, 5);
      final poll = await source.poll(ws, cursor: cursor, conditions: weekly);
      final o = poll.occurrences.single;
      expect(o.event, AutomationEvent.schedule);
      expect(o.target.slot, DateTime(2026, 12, 14, 9));
      expect(weekly.matches(o), isTrue);
      expect(
        (await source.poll(
          ws,
          cursor: poll.cursor,
          conditions: weekly,
        )).occurrences,
        isEmpty,
      );
    });

    test('desde o cursor: três dias perdidos, um por dia', () async {
      final source = ScheduleEventSource(clock);
      final cursor = DateTime(2026, 12, 6, 18, 30).toIso8601String();
      now = DateTime(2026, 12, 9, 20);
      final poll = await source.poll(ws, cursor: cursor, conditions: daily);
      expect(
        [for (final o in poll.occurrences) o.target.slot],
        [
          DateTime(2026, 12, 7, 18, 30),
          DateTime(2026, 12, 8, 18, 30),
          DateTime(2026, 12, 9, 18, 30),
        ],
      );
      expect(DateTime.parse(poll.cursor), DateTime(2026, 12, 9, 18, 30));
    });
  });

  // --- conditions (R3) ----------------------------------------------------------------

  group('condições', () {
    test('caminhos: merge que toca lib/** passa, o que não toca não', () {
      const c = AutomationConditions(paths: ['lib/**']);
      expect(
        c.matches(occ(AutomationEvent.merge, paths: ['lib/a/b.dart'])),
        isTrue,
      );
      expect(
        c.mismatch(occ(AutomationEvent.merge, paths: ['docs/a.md'])),
        isNotNull,
      );
      // Unknown files (the first tag): passes.
      expect(c.matches(occ(AutomationEvent.newTag)), isTrue);
    });

    test('tag: padrão v*', () {
      const c = AutomationConditions(tagPattern: 'v*');
      expect(c.matches(occ(AutomationEvent.newTag, tag: 'v1.2.0')), isTrue);
      expect(c.matches(occ(AutomationEvent.newTag, tag: 'nightly')), isFalse);
    });

    test('issue: labels', () {
      const c = AutomationConditions(labels: ['Bug']);
      expect(
        c.matches(occ(AutomationEvent.issueClosed, labels: ['bug', 'ui'])),
        isTrue,
      );
      expect(
        c.matches(occ(AutomationEvent.issueClosed, labels: ['docs'])),
        isFalse,
      );
    });

    test('issue: motivo', () {
      const c = AutomationConditions(closeReason: AutomationCloseReason.done);
      expect(
        c.matches(
          occ(AutomationEvent.issueClosed, reason: AutomationCloseReason.done),
        ),
        isTrue,
      );
      expect(
        c.matches(
          occ(
            AutomationEvent.issueClosed,
            reason: AutomationCloseReason.cancelled,
          ),
        ),
        isFalse,
      );
    });

    test('CI: nome do job ou do workflow', () {
      const c = AutomationConditions(jobs: ['test*']);
      expect(
        c.matches(occ(AutomationEvent.ciFailed, jobs: ['test-unit', 'CI'])),
        isTrue,
      );
      expect(c.matches(occ(AutomationEvent.ciFailed, jobs: ['lint'])), isFalse);
    });

    test('comentário: autor "não eu" por padrão', () {
      const c = AutomationConditions();
      expect(c.matches(occ(AutomationEvent.prComment, author: 'bia')), isTrue);
      expect(
        c.mismatch(occ(AutomationEvent.prComment, author: 'eu', byMe: true)),
        'comentário seu',
      );
    });

    test('comentário: autor qualquer ou um login', () {
      const anyone = AutomationConditions(
        author: AutomationConditions.authorAnyone,
      );
      expect(
        anyone.matches(occ(AutomationEvent.prComment, byMe: true)),
        isTrue,
      );
      const bia = AutomationConditions(author: '@Bia');
      expect(
        bia.matches(occ(AutomationEvent.prComment, author: 'bia')),
        isTrue,
      );
      expect(
        bia.matches(occ(AutomationEvent.prComment, author: 'ana')),
        isFalse,
      );
    });

    test('comentário: do próprio app nunca é evento (R2)', () {
      const anyone = AutomationConditions(
        author: AutomationConditions.authorAnyone,
      );
      expect(
        anyone.matches(
          occ(
            AutomationEvent.prComment,
            author: 'bia',
            origin: const AutomationOrigin(AutomationOriginKind.app),
          ),
        ),
        isFalse,
      );
    });

    test('comentário: pede mudança', () {
      const c = AutomationConditions(changesRequested: true);
      expect(
        c.matches(occ(AutomationEvent.prComment, changesRequested: true)),
        isTrue,
      );
      expect(c.matches(occ(AutomationEvent.prComment)), isFalse);
    });

    test('spec: tipo', () {
      const c = AutomationConditions(specTypes: ['recurso']);
      expect(
        c.matches(occ(AutomationEvent.specCreated, specType: 'Recurso')),
        isTrue,
      );
      expect(
        c.matches(occ(AutomationEvent.specCreated, specType: 'correcao')),
        isFalse,
      );
      expect(c.matches(occ(AutomationEvent.specCreated)), isFalse);
    });

    test('horário: dia e hora', () {
      const c = AutomationConditions(weekday: DateTime.friday, hour: 9);
      expect(
        c.matches(
          occ(AutomationEvent.schedule, slot: DateTime(2026, 12, 11, 9)),
        ),
        isTrue,
      );
      expect(
        c.matches(
          occ(AutomationEvent.schedule, slot: DateTime(2026, 12, 10, 9)),
        ),
        isFalse,
      );
    });

    test('a regra confere também o evento', () {
      final rule = AutomationRule.create(
        id: 'r',
        name: 'r',
        event: AutomationEvent.merge,
        action: AutomationAction.notify,
      );
      expect(rule.matches(occ(AutomationEvent.merge, paths: ['a'])), isTrue);
      expect(rule.matches(occ(AutomationEvent.newTag)), isFalse);
    });
  });

  // --- real adapters ------------------------------------------------------------------

  group('adaptadores', () {
    test('só sessões com PR são PRs conhecidos (D11)', () async {
      final container = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          automationClockProvider.overrideWithValue(() => DateTime.now()),
        ],
      );
      addTearDown(container.dispose);
      final w = await container
          .read(workspacesRepoProvider)
          .add(path: '/tmp/loja', name: 'loja');
      final spec = await container
          .read(specsRepoProvider)
          .insert(workspaceId: w.id, code: 'SPEC-031', title: 't', path: 'p');
      final sessions = container.read(sessionsRepoProvider);
      for (final id in ['com-pr', 'sem-pr']) {
        await sessions.insert(
          id: id,
          workspaceId: w.id,
          worktreePath: '/tmp/wt-$id',
          branch: id,
          model: 'm',
          specId: id == 'com-pr' ? spec.id : null,
        );
      }
      await sessions.setPrUrl('com-pr', 'https://github.com/o/r/pull/12');
      final known = await container
          .read(automationPrReaderProvider)
          .knownPrs(w);
      expect(known, hasLength(1));
      expect(known.single.sessionId, 'com-pr');
      expect(known.single.specCode, 'SPEC-031');
      expect(known.single.number, 12);
    });

    test('git de verdade: merges pela primeira mãe e tags', () async {
      final dir = await Directory.systemTemp.createTemp('automation_git');
      addTearDown(() => dir.delete(recursive: true));
      Future<String> run(List<String> args) async {
        final r = await Process.run('git', args, workingDirectory: dir.path);
        if (r.exitCode != 0) fail('git $args: ${r.stderr}');
        return '${r.stdout}'.trim();
      }

      await run(['init', '-q', '-b', 'main']);
      await run(['config', 'core.autocrlf', 'false']);
      await run(['config', 'user.email', 't@t']);
      await run(['config', 'user.name', 'Teste']);
      await File('${dir.path}/a.txt').writeAsString('a');
      await run(['add', '.']);
      await run(['commit', '-qm', 'inicial']);
      final base = await run(['rev-parse', 'HEAD']);
      await run(['tag', 'v0.1.0']);
      await run(['checkout', '-qb', 'feat']);
      await Directory('${dir.path}/lib').create();
      await File('${dir.path}/lib/x.dart').writeAsString('x');
      await run(['add', '.']);
      await run(['commit', '-qm', 'feat: x']);
      await run(['checkout', '-q', 'main']);
      await run([
        'merge',
        '--no-ff',
        '-qm',
        'Merge feat\n\n${automationOriginMark('r1')}',
        'feat',
      ]);
      final merge = await run(['rev-parse', 'HEAD']);
      await run(['tag', '-a', 'v0.2.0', '-m', 'v0.2.0']);

      final git = GitAutomationGit((root) => GitService(root));
      final commits = await git.firstParentCommits(dir.path, base, merge);
      expect(commits, hasLength(1));
      expect(commits.single.sha, merge);
      expect(commits.single.parent, base);
      expect(commits.single.files, ['lib/x.dart']);
      expect(automationOriginIn(commits.single.message)?.ruleId, 'r1');

      final tags = {for (final t in await git.tags(dir.path)) t.name: t};
      expect(tags.keys.toSet(), {'v0.1.0', 'v0.2.0'});
      expect(tags['v0.2.0']!.sha, merge);
      expect(tags['v0.1.0']!.sha, base);
      expect(await git.changedFiles(dir.path, base, merge), ['lib/x.dart']);
    });
  });
}
