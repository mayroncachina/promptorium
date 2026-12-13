import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_engine.dart';
import 'package:promptorium/features/automations/automation_events.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/automations/automation_switches.dart';

import '../../helpers/test_db.dart';

/// A source that lists what was [add]ed after the cursor (an index).
class FakeSource implements AutomationEventSource {
  FakeSource(this.event);

  @override
  final AutomationEvent event;

  @override
  Duration get period => Duration.zero;

  final items = <AutomationOccurrence>[];

  void add(AutomationOccurrence o) => items.add(o);

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final i = int.tryParse(cursor ?? '');
    if (i == null) {
      return AutomationPoll(const [], '${items.length}', seeded: true);
    }
    return AutomationPoll(items.sublist(i), '${items.length}');
  }
}

class FakeRunner implements AutomationActionRunner {
  final runs = <AutomationRunRequest>[];
  int tokens = 0;
  bool busyElsewhere = false;

  /// When set, runs wait for it.
  Completer<void>? gate;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => busyElsewhere;

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    runs.add(request);
    await gate?.future;
    return AutomationActionResult(tokens: tokens, link: 'scan:${runs.length}');
  }
}

class FakeBell implements AutomationBell {
  final notices = <AutomationNotice>[];

  @override
  Future<void> notify(AutomationNotice notice) async => notices.add(notice);
}

void main() {
  late ProviderContainer container;
  late Directory dir;
  late Workspace ws;
  late FakeRunner runner;
  late FakeBell bell;
  late FakeSource merges;
  late FakeSource ci;
  late DateTime now;
  var paused = false;
  double? quota;
  var rules = <AutomationRule>[];

  final bugs = AutomationRule.create(
    id: 'bugs-apos-merge',
    name: 'Bugs depois do merge',
    event: AutomationEvent.merge,
    action: AutomationAction.bugFinder,
    conditions: const AutomationConditions(paths: ['lib/**']),
  );

  /// A new engine: a new run of the app.
  AutomationEngine engine({
    Map<AutomationEvent, AutomationEventSource>? sources,
    Future<List<AutomationRule>> Function(Workspace ws)? ruleLoader,
  }) => AutomationEngine(
    settings: container.read(appSettingsRepoProvider),
    sources:
        sources ??
        {AutomationEvent.merge: merges, AutomationEvent.ciFailed: ci},
    runner: runner,
    bell: bell,
    workspaces: () async => [ws],
    rules: ruleLoader ?? (_) async => rules,
    paused: () => paused,
    quotaUsed: () => quota,
    clock: () => now,
    period: null,
  );

  var shaN = 0;
  AutomationOccurrence merge({
    List<String> files = const ['lib/a.dart'],
    String message = 'merge',
    DateTime? at,
  }) {
    final parent = 'c$shaN';
    final sha = 'c${++shaN}';
    return AutomationOccurrence(
      workspaceId: ws.id,
      event: AutomationEvent.merge,
      id: 'merge-na-main:$sha',
      at: at ?? now,
      target: AutomationTarget(
        kind: AutomationTargetKind.commits,
        from: parent,
        to: sha,
      ),
      paths: files,
      origin: automationOriginIn(message),
      summary: '$sha · $message',
    );
  }

  AutomationOccurrence ciRed(
    String session,
    String sha, {
    AutomationOrigin? origin,
  }) => AutomationOccurrence(
    workspaceId: ws.id,
    event: AutomationEvent.ciFailed,
    id: 'ci-falhou:$session:$sha',
    at: now,
    target: AutomationTarget(
      kind: AutomationTargetKind.pullRequest,
      sessionId: session,
      specCode: 'SPEC-031',
      prNumber: 12,
      to: sha,
    ),
    jobs: const ['test'],
    origin: origin,
    summary: 'CI falhou na SPEC-031',
  );

  Future<void> settle(List<AutomationCheckOutcome> outs) =>
      Future.wait([for (final o in outs) ?o.done]);

  Future<List<AutomationRunRecord>> history() =>
      AutomationRunLog(container.read(appSettingsRepoProvider)).runs(ws.id);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('motor');
    container = ProviderContainer(
      overrides: [databaseOverride(memoryDatabase())],
    );
    ws = await container
        .read(workspacesRepoProvider)
        .add(path: dir.path, name: 'vitrine');
    runner = FakeRunner();
    bell = FakeBell();
    merges = FakeSource(AutomationEvent.merge);
    ci = FakeSource(AutomationEvent.ciFailed);
    now = DateTime(2026, 12, 4, 18); // a Friday
    paused = false;
    quota = null;
    rules = [bugs];
    shaN = 0;
  });

  tearDown(() async {
    container.dispose();
    await dir.delete(recursive: true);
  });

  test('a primeira leitura só guarda o cursor', () async {
    merges.add(merge());
    final outs = await engine().tick();
    expect(outs.single.kind, AutomationCheckKind.seeded);
    expect(runner.runs, isEmpty);
    expect(bell.notices, isEmpty);
  });

  test('merge ao vivo roda a ação com o teto da regra', () async {
    final e = engine();
    await e.tick();
    merges.add(merge());
    final outs = await e.tick();
    await settle(outs);
    expect(outs.single.kind, AutomationCheckKind.started);
    expect(runner.runs.single.tokenCap, 60000);
    expect(runner.runs.single.target.range, 'c0..c1');
    expect(runner.runs.single.originMark, 'promptorium:regra=bugs-apos-merge');

    // A merge that does not touch lib/** does not fire.
    merges.add(merge(files: const ['docs/x.md']));
    await settle(await e.tick());
    expect(runner.runs, hasLength(1));
  });

  test('a ação grava de qual regra veio o que ela começou (R16)', () async {
    final e = engine();
    await e.tick();
    merges.add(merge());
    runner.gate = Completer<void>();
    final outs = await e.tick();
    for (var i = 0; i < 50 && runner.runs.isEmpty; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    // Still running: the scan already says which rule started it.
    await runner.runs.single.started!('bugs:varredura:41');
    final log = AutomationRunLog(container.read(appSettingsRepoProvider));
    expect(await log.origins(ws.id), {'bugs:varredura:41': bugs.name});
    runner.gate!.complete();
    await settle(outs);
    // The history's link counts too.
    expect((await log.origins(ws.id))['scan:1'], bugs.name);
  });

  test('app fechado por 3 dias: uma execução para os merges e um aviso só '
      '(R8)', () async {
    await engine().tick(); // Friday: seeds.

    // Closed on Saturday and Sunday: two merges.
    merges
      ..add(merge(at: DateTime(2026, 12, 5, 10)))
      ..add(merge(at: DateTime(2026, 12, 6, 15)));

    // Monday: the app opens.
    now = DateTime(2026, 12, 7, 9);
    runner.tokens = 41000;
    final outs = await engine().tick();
    await settle(outs);

    expect(outs.single.kind, AutomationCheckKind.started);
    expect(outs.single.origin, AutomationRunOrigin.recovered);
    expect(runner.runs, hasLength(1));
    final run = runner.runs.single;
    expect(run.origin, AutomationRunOrigin.recovered);
    expect(run.occurrences, hasLength(2));
    expect(run.target.range, 'c0..c2'); // the whole range
    expect(bell.notices, hasLength(1));
    expect(
      bell.notices.single.title,
      '2 eventos enquanto o app estava fechado',
    );
    expect(
      bell.notices.single.body,
      'Bugs depois do merge rodou uma vez para os 2 eventos',
    );
    final h = (await history()).single;
    expect(h.result, AutomationRunResult.ran);
    expect(h.origin, AutomationRunOrigin.recovered);
    expect(h.events, 2);
    expect(h.tokens, 41000);
    expect(h.link, 'scan:1');
  });

  test('horário perdido por 3 dias roda uma vez (R8)', () async {
    final daily = AutomationRule.create(
      id: 'bugs-todo-dia',
      name: 'Bugs todo dia',
      event: AutomationEvent.schedule,
      action: AutomationAction.bugFinder,
      conditions: const AutomationConditions(
        cadence: AutomationCadence.daily,
        hour: 9,
      ),
    );
    rules = [daily];
    final sources = {AutomationEvent.schedule: ScheduleEventSource(() => now)};
    await engine(sources: sources).tick();
    now = DateTime(2026, 12, 7, 10);
    final outs = await engine(sources: sources).tick();
    await settle(outs);
    expect(runner.runs, hasLength(1));
    expect(runner.runs.single.occurrences, hasLength(3));
    expect(runner.runs.single.target.slot, DateTime(2026, 12, 7, 9));
  });

  test('mais de 7 dias atrás fica como perdido, sem rodar (R8)', () async {
    await engine().tick();
    merges
      ..add(merge(at: DateTime(2026, 11, 20)))
      ..add(merge(at: DateTime(2026, 12, 3)));
    now = DateTime(2026, 12, 7, 9);
    await settle(await engine().tick());
    expect(runner.runs.single.occurrences, hasLength(1));
    expect(runner.runs.single.target.range, 'c1..c2');
    final h = await history();
    expect(h.map((r) => r.result), [
      AutomationRunResult.ran,
      AutomationRunResult.lost,
    ]);
    expect(bell.notices.single.body, contains('1 evento de mais de 7 dias'));
  });

  test('teto do dia: espera até amanhã e avisa uma vez (R9)', () async {
    final e = engine();
    await e.tick();
    await e.tick(); // not recovering any more
    runner.tokens = 150000;

    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs.single.tokenCap, 60000);

    // What is left of the day caps the next run.
    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs[1].tokenCap, 50000);

    // 300 mil spent: on hold, without moving the cursor.
    merges.add(merge());
    var outs = await e.tick();
    expect(outs.single.kind, AutomationCheckKind.held);
    expect(outs.single.hold, AutomationHoldReason.dailyCap);
    merges.add(merge());
    outs = await e.tick();
    expect(outs.single.kind, AutomationCheckKind.held);
    expect(runner.runs, hasLength(2));
    final notices = [
      for (final n in bell.notices)
        if (n.title.contains('em espera até amanhã')) n,
    ];
    expect(notices, hasLength(1));
    expect(
      (await history()).where((r) => r.result == AutomationRunResult.held),
      hasLength(1),
    );

    // The next day: one run for both held merges.
    now = now.add(const Duration(days: 1));
    await settle(await e.tick());
    expect(runner.runs, hasLength(3));
    expect(runner.runs.last.occurrences, hasLength(2));
    expect(runner.runs.last.target.range, 'c2..c4');
  });

  test(
    'cota acima de 80%: fica na fila e roda depois de renovar (R10)',
    () async {
      final e = engine();
      await e.tick();
      await e.tick();
      quota = 0.85;
      merges.add(merge());
      final outs = await e.tick();
      expect(outs.single.kind, AutomationCheckKind.held);
      expect(outs.single.hold, AutomationHoldReason.quota);
      merges.add(merge());
      await e.tick();
      expect(runner.runs, isEmpty);
      final held = (await history()).single;
      expect(held.result, AutomationRunResult.held);
      expect(held.detail, contains('80%'));

      quota = 0.3; // renewed
      await settle(await e.tick());
      expect(runner.runs.single.occurrences, hasLength(2));
    },
  );

  test('"só avisar" não gasta tokens e não espera a cota', () async {
    rules = [
      AutomationRule.create(
        id: 'avisar',
        name: 'Avisar merge',
        event: AutomationEvent.merge,
        action: AutomationAction.notify,
      ),
    ];
    final e = engine();
    await e.tick();
    quota = 0.99;
    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs, hasLength(1));
  });

  test('pausa: registra, não avança o cursor e espera "Rodar agora" '
      '(R11)', () async {
    final e = engine();
    await e.tick();
    await e.tick();
    paused = true;
    merges
      ..add(merge())
      ..add(merge());
    final outs = await e.tick();
    expect(outs.single.kind, AutomationCheckKind.waiting);
    expect(outs.single.events, 2);
    expect(runner.runs, isEmpty);
    expect((await e.waiting(ws)).single.events, 2);

    // Back on: still waiting for the person.
    paused = false;
    expect((await e.tick()).single.kind, AutomationCheckKind.waiting);
    expect(runner.runs, isEmpty);

    final run = await e.runWaiting(ws, bugs);
    await run.done;
    expect(run.kind, AutomationCheckKind.started);
    expect(runner.runs.single.occurrences, hasLength(2));
    expect(await e.waiting(ws), isEmpty);
  });

  test('pausa: "Descartar" pula os eventos esperando', () async {
    final e = engine();
    await e.tick();
    await e.tick();
    paused = true;
    merges.add(merge());
    await e.tick();
    paused = false;
    expect(await e.discardWaiting(ws, bugs), 1);
    expect(await e.waiting(ws), isEmpty);
    await settle(await e.tick());
    expect(runner.runs, isEmpty);
    expect((await history()).single.result, AutomationRunResult.ignored);

    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs.single.occurrences, hasLength(1));
  });

  test(
    'evento causado pela própria regra não a dispara de novo (R12)',
    () async {
      final e = engine();
      await e.tick();
      merges.add(merge(message: 'fix\n\n${automationOriginMark(bugs.id)}'));
      await settle(await e.tick());
      expect(runner.runs, isEmpty);

      // The mark of another rule does not hold this one.
      merges.add(merge(message: 'fix\n\n${automationOriginMark('outra')}'));
      await settle(await e.tick());
      expect(runner.runs, hasLength(1));
    },
  );

  test('corrigir CI não dispara no commit vermelho da própria correção '
      '(R6, R12)', () async {
    rules = [
      AutomationRule.create(
        id: 'ci-corrigir',
        name: 'CI falhou → corrigir',
        event: AutomationEvent.ciFailed,
        action: AutomationAction.fixCi,
        mode: AutomationMode.automatic,
      ),
    ];
    final e = engine();
    await e.tick();
    ci.add(
      ciRed(
        's1',
        'f1',
        origin: const AutomationOrigin(AutomationOriginKind.ciFix, auto: true),
      ),
    );
    await settle(await e.tick());
    expect(runner.runs, isEmpty);
    ci.add(ciRed('s1', 'p2'));
    await settle(await e.tick());
    expect(runner.runs.single.target.sessionId, 's1');
  });

  test('a mesma regra não roda em paralelo; "já em andamento" (R12)', () async {
    final e = engine();
    await e.tick();
    runner.gate = Completer<void>();
    merges.add(merge());
    final first = await e.tick();
    expect(first.single.kind, AutomationCheckKind.started);
    merges.add(merge());
    expect((await e.tick()).single.kind, AutomationCheckKind.busy);
    runner.gate!.complete();
    await settle(first);
    runner.gate = null;

    // The held merge runs at the next tick.
    await settle(await e.tick());
    expect(runner.runs, hasLength(2));

    // Running by another path (a scan opened by hand).
    runner.busyElsewhere = true;
    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs, hasLength(2));
    expect((await history()).first.result, AutomationRunResult.alreadyRunning);
  });

  group('modo perguntar (R5)', () {
    final fix = AutomationRule.create(
      id: 'ci-corrigir',
      name: 'CI falhou → corrigir',
      event: AutomationEvent.ciFailed,
      action: AutomationAction.fixCi,
    );

    test('deixa um pedido; "Rodar" roda', () async {
      expect(fix.mode, AutomationMode.ask);
      rules = [fix];
      final e = engine();
      await e.tick();
      await e.tick();
      ci.add(ciRed('s1', 'a1'));
      final outs = await e.tick();
      expect(outs.single.kind, AutomationCheckKind.asked);
      expect(runner.runs, isEmpty);
      final req = (await e.pendingRequests(ws)).single;
      expect(req.summary, 'CI falhou na SPEC-031');
      expect(req.estimate, fix.tokenCap);
      expect(bell.notices.single.title, 'CI falhou na SPEC-031 · Corrigir CI?');
      expect(bell.notices.single.requestId, req.id);

      // A new red commit of the same PR updates the request.
      ci.add(ciRed('s1', 'a2'));
      await e.tick();
      final updated = (await e.pendingRequests(ws)).single;
      expect(updated.id, req.id);
      expect(updated.events, 2);
      expect(updated.target.to, 'a2');

      final run = await e.approve(ws, req.id);
      await run!.done;
      expect(runner.runs.single.origin, AutomationRunOrigin.requested);
      expect(runner.runs.single.target.to, 'a2');
      expect(await e.pendingRequests(ws), isEmpty);
      expect((await history()).single.origin, AutomationRunOrigin.requested);
    });

    test('"Ignorar" e expirar em 24 h não rodam nada', () async {
      rules = [fix];
      final e = engine();
      await e.tick();
      await e.tick();
      ci.add(ciRed('s1', 'a1'));
      ci.add(ciRed('s2', 'b1'));
      await e.tick();
      final reqs = await e.pendingRequests(ws);
      expect(reqs, hasLength(2));

      await e.ignore(ws, reqs.first.id);
      now = now.add(const Duration(hours: 24));
      await e.tick();
      expect(await e.pendingRequests(ws), isEmpty);
      expect(await e.approve(ws, reqs.last.id), isNull);
      expect(runner.runs, isEmpty);
      final h = await history();
      expect(h.map((r) => r.result), [
        AutomationRunResult.ignored,
        AutomationRunResult.ignored,
      ]);
      expect(h.first.detail, 'expirou em 24 h');
    });
  });

  test('regra alterada no projeto não roda (R18b)', () async {
    const yml = '''
automacoes:
  - id: bugs-apos-merge
    nome: Bugs depois do merge
    quando: merge-na-main
    faca: bug-finder
    modo: automatico
    teto-tokens: 60000
''';
    final file = File('${dir.path}/.promptorium/config.yml');
    await file.create(recursive: true);
    await file.writeAsString(yml);
    final switches = container.read(automationSwitchesProvider);
    await switches.setEnabled(
      ws.id,
      'bugs-apos-merge',
      true,
      rule: AutomationsFile.load(dir.path).byId('bugs-apos-merge'),
    );
    final e = engine(
      ruleLoader: (ws) =>
          switches.enabledRules(ws.id, AutomationsFile.load(ws.path)),
    );
    await e.tick();

    // A teammate raises the cap.
    await file.writeAsString(
      yml.replaceFirst('teto-tokens: 60000', 'teto-tokens: 500000'),
    );
    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs, isEmpty);

    // Renaming alone keeps it running.
    await file.writeAsString(
      yml.replaceFirst('Bugs depois do merge', 'Bugs pós-merge'),
    );
    merges.add(merge());
    await settle(await e.tick());
    expect(runner.runs, hasLength(1));
  });

  test(
    'a agenda antiga (D7) roda no relógio do motor, no seu período',
    () async {
      var ticks = 0;
      final e = AutomationEngine(
        settings: container.read(appSettingsRepoProvider),
        sources: {AutomationEvent.merge: merges},
        runner: runner,
        bell: bell,
        workspaces: () async => [ws],
        rules: (_) async => rules,
        paused: () => paused,
        quotaUsed: () => quota,
        clock: () => now,
        period: null,
        legacy: [
          AutomationLegacySource(
            'bugs.agendar',
            const Duration(minutes: 10),
            () async => ticks++,
          ),
          AutomationLegacySource(
            'quebrada',
            const Duration(minutes: 10),
            () async => throw StateError('falhou'),
          ),
        ],
      );
      await e.tick();
      expect(ticks, 1);
      now = now.add(const Duration(minutes: 2));
      await e.tick();
      expect(ticks, 1);
      now = now.add(const Duration(minutes: 8));
      await e.tick();
      expect(ticks, 2);
    },
  );
}
