// SPEC-120 T4 · O agendamento do bug finder pela regra (D7): os cenários
// de `bug_schedule_test.dart`, agora pelo motor, com as fontes de verdade
// (merge e horário) e o adaptador do bug finder.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_actions.dart';
import 'package:promptorium/features/automations/automation_engine.dart';
import 'package:promptorium/features/automations/automation_events.dart';
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';

import '../../helpers/test_db.dart';

class FakeGit implements AutomationGit {
  String? local;
  String? remote;
  final parents = <String, String>{};
  String? before = 'old';
  DateTime? askedBefore;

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
  Future<String?> commitBefore(String path, DateTime at) async {
    askedBefore = at;
    return before;
  }

  @override
  Future<List<AutomationCommit>> firstParentCommits(
    String path,
    String from,
    String to,
  ) async {
    final out = <AutomationCommit>[];
    String? c = to;
    while (c != null && c != from) {
      out.add(
        AutomationCommit(
          sha: c,
          parent: parents[c],
          at: DateTime(2026, 12, 7, 8),
          files: const ['lib/a.dart'],
          message: 'Merge pull request',
        ),
      );
      c = parents[c];
    }
    return out.reversed.toList();
  }

  @override
  Future<List<String>> changedFiles(
    String path,
    String from,
    String to,
  ) async => const ['lib/a.dart'];

  @override
  Future<List<AutomationTagRef>> tags(String path) async => const [];
}

class FakeApi implements BugScanApi {
  final started = <BugScanRequest>[];
  int? running;

  @override
  Future<int> start(Workspace ws, BugScanRequest request) async {
    started.add(request);
    return started.length;
  }

  @override
  Stream<BugScanProgress> progress(int scanId) => const Stream.empty();

  @override
  int? runningScan(Workspace ws) => running;

  @override
  Future<BugEstimate> estimate(Workspace ws, BugScanRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> stop(int scanId) async {}
}

class FakeStore implements BugStore {
  final byScan = <int, List<BugFinding>>{};

  @override
  Future<BugScan?> scan(int scanId) async => BugScan(
    id: scanId,
    workspaceId: 1,
    request: const BugScanRequest(
      scope: BugScope.repository(),
      focuses: [BugFocus.logic],
    ),
    state: BugScanState.done,
    tokens: 20000,
    startedAt: DateTime(2026),
  );

  @override
  Future<List<BugFinding>> findings(int scanId) async => byScan[scanId] ?? [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeBell implements AutomationBell {
  final notices = <AutomationNotice>[];

  @override
  Future<void> notify(AutomationNotice notice) async => notices.add(notice);
}

void main() {
  late ProviderContainer container;
  late Workspace ws;
  late FakeGit git;
  late FakeApi api;
  late FakeStore store;
  late FakeBell bell;
  late DateTime now;
  var paused = false;
  var rules = <AutomationRule>[];

  setUp(() async {
    container = ProviderContainer(
      overrides: [databaseOverride(memoryDatabase())],
    );
    ws = await container
        .read(workspacesRepoProvider)
        .add(path: '/tmp/ws', name: 'loja');
    git = FakeGit()
      ..local = 'm1'
      ..remote = 'm1'
      ..parents.addAll({'m2': 'm1', 'm3': 'm2'});
    api = FakeApi();
    store = FakeStore();
    bell = FakeBell();
    now = DateTime(2026, 12, 6, 10); // a Sunday
    paused = false;
    rules = [AutomationTemplates.bugsAfterMerge()];
  });

  tearDown(() => container.dispose());

  /// A new engine: a new run of the app.
  AutomationEngine engine() => AutomationEngine(
    settings: container.read(appSettingsRepoProvider),
    sources: {
      AutomationEvent.merge: MergeEventSource(git, () => now),
      AutomationEvent.schedule: ScheduleEventSource(() => now),
    },
    runner: AutomationActions([
      BugFinderAutomationAction(
        api: api,
        store: store,
        git: git,
        bell: bell,
        focuses: (_) => const [BugFocus.nulls],
        clock: () => now,
      ),
    ]),
    bell: bell,
    workspaces: () async => [ws],
    rules: (_) async => rules,
    paused: () => paused,
    quotaUsed: () => null,
    clock: () => now,
    period: null,
  );

  Future<List<AutomationCheckOutcome>> tick(AutomationEngine e) async {
    final outs = await e.tick();
    await Future.wait([for (final o in outs) ?o.done]);
    return outs;
  }

  Future<List<AutomationRunRecord>> history() =>
      AutomationRunLog(container.read(appSettingsRepoProvider)).runs(ws.id);

  group('Bugs depois do merge', () {
    test('a primeira vez só lembra a ponta', () async {
      final e = engine();
      expect((await tick(e)).single.kind, AutomationCheckKind.seeded);
      now = now.add(const Duration(minutes: 10));
      expect((await tick(e)).single.kind, AutomationCheckKind.none);
      expect(api.started, isEmpty);
    });

    test('um merge novo varre o merge, uma vez por ponta', () async {
      final e = engine();
      await tick(e);
      git.local = 'm2';
      now = now.add(const Duration(minutes: 10));
      final out = await tick(e);
      expect(out.single.kind, AutomationCheckKind.started);
      final r = api.started.single;
      expect(r.scope, const BugScope.since('m1..m2'));
      expect(r.depth, BugScanDepth.quick);
      expect(r.prove, isFalse);
      expect(r.scheduled, isTrue);
      // The push moves the remote to the same head: not again.
      git.remote = 'm2';
      now = now.add(const Duration(minutes: 10));
      await tick(e);
      expect(api.started, hasLength(1));
      // A merge on the host, seen by the remote tracking ref.
      git.remote = 'm3';
      now = now.add(const Duration(minutes: 10));
      await tick(e);
      expect(api.started.last.scope, const BugScope.since('m2..m3'));
      final runs = await history();
      expect(runs.first.tokens, 20000);
      expect(runs.first.link, AutomationLinks.bugScan(2));
    });

    test('dois merges com o app fechado: uma varredura do intervalo', () async {
      await tick(engine());
      git.local = 'm3';
      now = now.add(const Duration(days: 1));
      await tick(engine());
      expect(api.started.single.scope, const BugScope.since('m1..m3'));
      expect(bell.notices.single.title, contains('enquanto o app'));
    });

    test('com uma varredura rodando: já em andamento, sem outra', () async {
      final e = engine();
      await tick(e);
      git.local = 'm2';
      api.running = 7;
      now = now.add(const Duration(minutes: 10));
      await tick(e);
      expect(api.started, isEmpty);
      expect(
        (await history()).first.result,
        AutomationRunResult.alreadyRunning,
      );
    });

    test('história reescrita: recomeça dali, sem varrer', () async {
      final e = engine();
      await tick(e);
      git
        ..local = 'x9'
        ..remote = 'x9';
      now = now.add(const Duration(minutes: 10));
      await tick(e);
      expect(api.started, isEmpty);
    });

    test('"Pausar automáticos" segura a regra do bug finder', () async {
      final e = engine();
      await tick(e);
      git.local = 'm2';
      paused = true;
      now = now.add(const Duration(minutes: 10));
      expect((await tick(e)).single.kind, AutomationCheckKind.waiting);
      expect(api.started, isEmpty);
      paused = false;
      final out = await e.runWaiting(ws, rules.single);
      await out.done;
      expect(api.started.single.scope, const BugScope.since('m1..m2'));
    });

    test('sino só com achado alto ou crítico confiável', () async {
      final e = engine();
      await tick(e);
      store.byScan[1] = [
        BugFinding(
          scanId: 1,
          fingerprint: 'f',
          title: 't',
          focus: BugFocus.logic,
          file: 'lib/a.dart',
          startLine: 1,
          endLine: 1,
          snippet: '',
          snippetStart: 1,
          whatHappens: '',
          howToReproduce: const [],
          severity: BugSeverity.critical,
          confidence: BugConfidence.high,
          foundAt: DateTime(2026),
        ),
      ];
      git.local = 'm2';
      now = now.add(const Duration(minutes: 10));
      await tick(e);
      expect(bell.notices.single.title, 'Bug grave encontrado');
    });
  });

  group('Bugs toda semana', () {
    setUp(() => rules = [AutomationTemplates.bugsWeekly()]);

    test('no horário: as mudanças da semana, rápida, sem provar', () async {
      final e = engine();
      expect((await tick(e)).single.kind, AutomationCheckKind.seeded);
      expect(api.started, isEmpty);
      now = DateTime(2026, 12, 7, 9, 5); // Monday, after 09:00
      await tick(e);
      final r = api.started.single;
      expect(git.askedBefore, DateTime(2026, 11, 30, 9));
      expect(r.scope, const BugScope.since('old'));
      expect(r.depth, BugScanDepth.quick);
      expect(r.prove, isFalse);
      expect(r.scheduled, isTrue);
      expect(r.focuses, [BugFocus.nulls]);
    });

    test('perdida com o app fechado: roda na abertura, com aviso', () async {
      await tick(engine());
      now = DateTime(2026, 12, 8, 10); // Tuesday: Monday was missed
      await tick(engine());
      expect(api.started, hasLength(1));
      expect(git.askedBefore, DateTime(2026, 11, 30, 9));
      expect(bell.notices.single.title, contains('enquanto o app'));
      expect(bell.notices.single.body, contains('Bugs toda semana'));
    });

    test('a semana de mais de 7 dias fica perdida no histórico', () async {
      await tick(engine());
      now = DateTime(2026, 12, 14, 9, 30); // the second Monday
      await tick(engine());
      expect(api.started, hasLength(1));
      expect(git.askedBefore, DateTime(2026, 12, 7, 9));
      expect([
        for (final r in await history()) r.result,
      ], containsAll([AutomationRunResult.lost, AutomationRunResult.ran]));
    });

    test('nada mudou na semana: não varre', () async {
      final e = engine();
      await tick(e);
      git
        ..local = 'h1'
        ..before = 'h1';
      now = DateTime(2026, 12, 7, 9, 5);
      await tick(e);
      expect(api.started, isEmpty);
      expect((await history()).first.detail, contains('nada mudou'));
    });
  });
}
