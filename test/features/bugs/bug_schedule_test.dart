import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_engine.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_schedule.dart';

import '../../helpers/test_db.dart';

class FakeGit implements BugScheduleGit {
  String? headSha = 'h1';
  String? local;
  String? remote;

  /// `child -> parent` (linear histories are enough here).
  final parents = <String, String>{};
  String? before = 'old';
  DateTime? askedBefore;

  @override
  Future<String?> head(String path) async => headSha;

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
}

class FakeApi implements BugScanApi {
  final started = <BugScanRequest>[];
  int? running;
  final _done = <int, StreamController<BugScanProgress>>{};

  @override
  Future<int> start(Workspace ws, BugScanRequest request) async {
    started.add(request);
    final id = started.length;
    running = id;
    _done[id] = StreamController<BugScanProgress>();
    return id;
  }

  /// Ends the scan [id].
  Future<void> finish(int id) async {
    running = null;
    await _done[id]!.close();
  }

  @override
  Stream<BugScanProgress> progress(int scanId) => _done[scanId]!.stream;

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
  Future<List<BugFinding>> findings(int scanId) async => byScan[scanId] ?? [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BugFinding finding(BugSeverity s, BugConfidence c) => BugFinding(
  scanId: 1,
  fingerprint: '${s.key}${c.key}',
  title: 't',
  focus: BugFocus.logic,
  file: 'lib/a.dart',
  startLine: 1,
  endLine: 1,
  snippet: '',
  snippetStart: 1,
  whatHappens: '',
  howToReproduce: const [],
  severity: s,
  confidence: c,
  foundAt: DateTime(2026),
);

void main() {
  late ProviderContainer container;
  late FakeGit git;
  late FakeApi api;
  late FakeStore store;
  late DateTime now;
  late BugScheduleConfig config;
  late Workspace ws;
  var paused = false;

  Future<void> boot() async {
    container = ProviderContainer(
      overrides: [
        databaseOverride(memoryDatabase()),
        bugScheduleGitProvider.overrideWithValue(git),
        bugScanApiProvider.overrideWithValue(api),
        bugStoreProvider.overrideWithValue(store),
        bugScheduleClockProvider.overrideWithValue(() => now),
        bugScheduleConfigProvider.overrideWithValue((_) => config),
        bugSchedulePausedProvider.overrideWithValue(() => paused),
      ],
    );
    ws = await container
        .read(workspacesRepoProvider)
        .add(path: '/tmp/ws', name: 'loja');
  }

  setUp(() async {
    git = FakeGit();
    api = FakeApi();
    store = FakeStore();
    now = DateTime(2026, 12, 6, 10);
    config = const BugScheduleConfig(schedule: BugSchedule.weekly);
    paused = false;
    await boot();
  });

  tearDown(() => container.dispose());

  BugScheduler scheduler() => container.read(bugSchedulerProvider);

  Future<List<String>> bell() async => [
    for (final n in await container.read(notificationsRepoProvider).recent())
      '${n.title} | ${n.body}',
  ];

  Future<void> setLastWeekly(DateTime at, String sha) => container
      .read(appSettingsRepoProvider)
      .set(
        bugScheduleWeeklyKey(ws.id),
        jsonEncode({'at': at.toIso8601String(), 'sha': sha}),
      );

  group('config', () {
    test('lê bugs.agendar, focos e teto', () {
      final c = BugScheduleConfig.parse('''
bugs:
  agendar: apos-merge
  focos: [nulos, seguranca, xyz]
  teto-tokens: 120000
''');
      expect(c.schedule, BugSchedule.afterMerge);
      expect(c.focuses, [BugFocus.nulls, BugFocus.security]);
      expect(c.tokenCap, 120000);
    });

    test('sem bugs: desligado e focos padrão', () {
      final c = BugScheduleConfig.parse('issues:\n  ligado: true\n');
      expect(c.schedule, BugSchedule.off);
      expect(c.effectiveFocuses, BugFocus.defaults);
      expect(c.tokenCap, defaultBugTokenCap);
    });

    test('lê o config.yml do workspace', () {
      final dir = Directory.systemTemp.createTempSync('bug_schedule');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/.promptorium/config.yml')
        ..createSync(recursive: true)
        ..writeAsStringSync('bugs:\n  agendar: semanal\n');
      expect(readBugScheduleConfig(dir.path).schedule, BugSchedule.weekly);
      expect(readBugScheduleConfig('/nao/existe').schedule, BugSchedule.off);
    });
  });

  test('desligado não faz nada', () async {
    config = const BugScheduleConfig();
    final out = await scheduler().check(ws);
    expect(out.action, BugScheduleAction.none);
    expect(api.started, isEmpty);
  });

  group('semanal', () {
    test(
      'primeira vez: desde o commit de 7 dias atrás, rápida, sem provar',
      () async {
        config = const BugScheduleConfig(
          schedule: BugSchedule.weekly,
          focuses: [BugFocus.nulls],
        );
        final out = await scheduler().check(ws);
        expect(out.action, BugScheduleAction.started);
        expect(out.late, isFalse);
        expect(git.askedBefore, now.subtract(const Duration(days: 7)));
        final r = api.started.single;
        expect(r.scope, const BugScope.since('old'));
        expect(r.depth, BugScanDepth.quick);
        expect(r.prove, isFalse);
        expect(r.scheduled, isTrue);
        expect(r.focuses, [BugFocus.nulls]);
        expect(await bell(), isEmpty);
      },
    );

    test('não vence antes de 7 dias', () async {
      await setLastWeekly(now.subtract(const Duration(days: 6)), 'h0');
      final out = await scheduler().check(ws);
      expect(out.action, BugScheduleAction.none);
      expect(api.started, isEmpty);
    });

    test('vence com o app aberto: desde a última, sem aviso', () async {
      await setLastWeekly(now.subtract(const Duration(days: 6)), 'h0');
      await scheduler().start();
      expect(api.started, isEmpty);
      now = now.add(const Duration(days: 1, minutes: 10));
      final out = await scheduler().check(ws);
      expect(out.action, BugScheduleAction.started);
      expect(out.late, isFalse);
      expect(api.started.single.scope, const BugScope.since('h0'));
      expect(await bell(), isEmpty);
      // The next week counts from this run.
      await api.finish(out.scanId!);
      await out.done;
      now = now.add(const Duration(days: 3));
      expect((await scheduler().check(ws)).action, BugScheduleAction.none);
    });

    test('perdida com o app fechado: roda na abertura, com aviso', () async {
      await setLastWeekly(now.subtract(const Duration(days: 9)), 'h0');
      await scheduler().start();
      expect(api.started.single.scope, const BugScope.since('h0'));
      expect(await bell(), [
        'Varredura de bugs | $bugScheduleLateNotice · loja',
      ]);
    });

    test('nada mudou desde a última: só registra', () async {
      await setLastWeekly(now.subtract(const Duration(days: 8)), 'h1');
      final out = await scheduler().check(ws);
      expect(out.action, BugScheduleAction.nothingNew);
      expect(api.started, isEmpty);
      now = now.add(const Duration(days: 1));
      expect((await scheduler().check(ws)).action, BugScheduleAction.none);
    });

    test('com uma varredura rodando: pula e tenta depois', () async {
      api.running = 99;
      final out = await scheduler().check(ws);
      expect(out.action, BugScheduleAction.busy);
      expect(api.started, isEmpty);
      api.running = null;
      expect((await scheduler().check(ws)).action, BugScheduleAction.started);
    });

    test('nunca duas ao mesmo tempo', () async {
      final first = await scheduler().check(ws);
      expect(first.action, BugScheduleAction.started);
      // Due again (clock jumped), but the first is still running.
      now = now.add(const Duration(days: 8));
      expect((await scheduler().check(ws)).action, BugScheduleAction.busy);
      expect(api.started, hasLength(1));
      await api.finish(first.scanId!);
      await first.done;
      git.headSha = 'h2';
      expect((await scheduler().check(ws)).action, BugScheduleAction.started);
      expect(api.started, hasLength(2));
    });
  });

  group('após merge', () {
    setUp(() {
      config = const BugScheduleConfig(schedule: BugSchedule.afterMerge);
      git
        ..local = 'm1'
        ..remote = 'm1'
        ..parents.addAll({'m2': 'm1', 'm3': 'm2'});
    });

    test('a primeira vez só lembra a ponta', () async {
      expect((await scheduler().check(ws)).action, BugScheduleAction.seeded);
      expect((await scheduler().check(ws)).action, BugScheduleAction.none);
      expect(api.started, isEmpty);
    });

    test('um merge novo varre o merge, uma vez por ponta', () async {
      await scheduler().check(ws);
      git.local = 'm2';
      final out = await scheduler().check(ws);
      expect(out.action, BugScheduleAction.started);
      final r = api.started.single;
      expect(r.scope, const BugScope.since('m1..m2'));
      expect(r.depth, BugScanDepth.quick);
      expect(r.prove, isFalse);
      expect(r.scheduled, isTrue);
      await api.finish(out.scanId!);
      await out.done;
      // The push moves the remote to the same head: not again.
      git.remote = 'm2';
      expect((await scheduler().check(ws)).action, BugScheduleAction.none);
      expect(api.started, hasLength(1));
      // A merge on the host, seen by the remote tracking ref.
      git.remote = 'm3';
      final next = await scheduler().check(ws);
      expect(api.started.last.scope, const BugScope.since('m2..m3'));
      await api.finish(next.scanId!);
      await next.done;
      expect(api.started, hasLength(2));
    });

    test('com uma varredura rodando: tenta o mesmo merge depois', () async {
      await scheduler().check(ws);
      git.local = 'm2';
      api.running = 7;
      expect((await scheduler().check(ws)).action, BugScheduleAction.busy);
      api.running = null;
      expect((await scheduler().check(ws)).action, BugScheduleAction.started);
      expect(api.started.single.scope, const BugScope.since('m1..m2'));
    });

    test('história reescrita: recomeça dali, sem varrer', () async {
      await scheduler().check(ws);
      git
        ..local = 'x9'
        ..remote = 'x9';
      expect((await scheduler().check(ws)).action, BugScheduleAction.seeded);
      expect(api.started, isEmpty);
    });
  });

  group('pausa e motor (SPEC-120)', () {
    test('"Pausar automáticos" segura a agenda sem consumir nada', () async {
      config = const BugScheduleConfig(schedule: BugSchedule.afterMerge);
      git
        ..local = 'm1'
        ..remote = 'm1'
        ..parents.addAll({'m2': 'm1'});
      await scheduler().check(ws);
      git.local = 'm2';
      paused = true;
      expect((await scheduler().check(ws)).action, BugScheduleAction.paused);
      expect(api.started, isEmpty);
      // Back on: the merge missed during the pause is scanned.
      paused = false;
      expect((await scheduler().check(ws)).action, BugScheduleAction.started);
      expect(api.started.single.scope, const BugScope.since('m1..m2'));
    });

    test('pausada, a semanal vencida espera', () async {
      paused = true;
      expect((await scheduler().check(ws)).action, BugScheduleAction.paused);
      expect(api.started, isEmpty);
      expect(await bell(), isEmpty);
    });

    test('o motor das automações roda a agenda antiga', () async {
      await container.read(automationEngineProvider).tick();
      expect(api.started.single.scope, const BugScope.since('old'));
      expect(api.started.single.scheduled, isTrue);
    });
  });

  group('sino', () {
    Future<List<String>> runWith(List<BugFinding> found) async {
      final out = await scheduler().check(ws);
      store.byScan[out.scanId!] = found;
      await api.finish(out.scanId!);
      await out.done;
      return bell();
    }

    test('avisa só com alto ou crítico de confiança média ou alta', () async {
      expect(
        await runWith([
          finding(BugSeverity.high, BugConfidence.medium),
          finding(BugSeverity.critical, BugConfidence.high),
          finding(BugSeverity.medium, BugConfidence.high),
        ]),
        [
          'Bugs graves encontrados | loja: 2 achados altos ou críticos '
              'na varredura agendada',
        ],
      );
    });

    test('silencioso sem achado grave e confiável', () async {
      expect(
        await runWith([
          finding(BugSeverity.critical, BugConfidence.low),
          finding(BugSeverity.medium, BugConfidence.high),
          finding(BugSeverity.low, BugConfidence.high),
        ]),
        isEmpty,
      );
    });

    test('notifiableFindings ignora descartados', () {
      final f = finding(BugSeverity.critical, BugConfidence.high);
      expect(notifiableFindings([f]), [f]);
      expect(
        notifiableFindings([f.copyWith(state: BugFindingState.dismissed)]),
        isEmpty,
      );
    });
  });
}
