import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/board/spec_runner.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/sessions/session_manager.dart';

import 'orchestrator/orchestrator_fixture.dart';

/// SPEC-119 T2: the runner follows the reaction ladder of `quando-falhar`.
void main() {
  late OrchestratorFixture f;

  tearDown(() => f.dispose());

  /// Planned steps = Automático (R6a lets refazer, seguir and escalar act).
  Future<void> automatic() => f.plan({
    for (final r in ['R1', 'R2', 'R3', 'R4'])
      r: (StepKind.mecanica, 'haiku', 'low'),
  });

  /// Commits R1 in the worktree and answers with its marker.
  Future<void> finishR1() async {
    await f.commit('R1');
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
  }

  Future<List<String>> allNotes() async => [
    for (final s in await f.sessions()) ...await f.notes(s.id),
  ];

  test('rerodar: a flaky test passes on the second run without the agent '
      '(0 tokens)', () async {
    final tmp = Directory.systemTemp.createTempSync('flaky-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final flag = '${tmp.path}/passou';
    f = await OrchestratorFixture.create(
      config:
          "testes: test -f '$flag' || { touch '$flag'; exit 1; }\n"
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [rerodar 1, parar]\n',
    );
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    // Only the step's prompt was ever written: no resend.
    expect(f.cli.processes.first.writtenJson, hasLength(1));
    expect(
      await f.notes((await f.sessions()).first.id),
      contains('Verificação: ✗ testes · rerodar 1 de 1 · 0 tokens'),
    );
    expect(GateReport.decode((await f.row('R1')).gateReport)!.ok, isTrue);
    // R11, R12: the attempt has its row, finished with 0 tokens; the end of
    // the step is the usual row.
    final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
    final attempt = runs.firstWhere((r) => r.reaction != null);
    expect(
      (attempt.result, attempt.reaction, attempt.gateCheck),
      (StepRunResult.rerun, 'rerodar', 'testes'),
    );
    expect(attempt.attemptTokens, 0);
    expect(attempt.endedAt, isNotNull);
    expect(runs.last.result, StepRunResult.passed);
    expect(runs.last.reaction, isNull);
  });

  test('rerodar is not a resend: gate_attempts stays 0 and the next step '
      'is not moved to a new session for it', () async {
    final tmp = Directory.systemTemp.createTempSync('flaky-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final flag = '${tmp.path}/passou';
    f = await OrchestratorFixture.create(
      config:
          "testes: test -f '$flag' || { touch '$flag'; exit 1; }\n"
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [rerodar 1, parar]\n',
    );
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    expect((await f.row('R1')).gateAttempts, 0);
    await waitFor(() async => (await f.states())['R2'] == StepStatus.running);
    expect(
      await allNotes(),
      isNot(contains(contains('a verificação precisou de reenvio'))),
    );
  });

  test(
    'corrigir, then the same failure skips to refazer: a new session at '
    'the start of the step; the ladder ends in parar with the summary',
    () async {
      f = await OrchestratorFixture.create(
        config:
            'testes: "false"\n'
            'verificacao:\n'
            '  quando-falhar:\n'
            '    testes: [corrigir 2, refazer 1, parar]\n',
      );
      await automatic();
      final runner = f.c.read(specRunnerProvider);
      await runner.runNext(f.spec.id);
      await settle();
      await finishR1();
      await waitFor(() async => f.cli.last.writtenJson.length == 2);
      expect(
        f.cli.last.writtenJson.last['message']['content'],
        contains('falhou: testes'),
      );

      // The same failure again: the second corrigir is skipped.
      f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
      await waitFor(() async => f.cli.processes.length == 2);
      expect(f.prompt(1), contains('Implemente a etapa R1'));
      expect(f.prompt(1), contains('Verificação falhou'));
      final notes = await allNotes();
      expect(notes, contains('Mesma falha: pula para refazer.'));
      // R11: the attempt's line, with its tokens, when its gate ran again.
      expect(notes, contains(startsWith('Corrigir 1 de 2 · ')));
      expect(notes, contains(startsWith('Refazer 1 de 1: R1 volta ao início')));

      // The new session fails too: refazer used up → parar.
      await waitFor(() async => (await f.states())['R1'] == StepStatus.running);
      await finishR1();
      await waitFor(
        () async => (await f.states())['R1'] == StepStatus.needsInput,
      );
      expect(f.cli.processes, hasLength(2));
      expect(
        await allNotes(),
        contains(
          'R1 aguarda você. corrigiu 1×, refez 1×; a falha de `testes` não '
          'mudou',
        ),
      );
      // R11: one row per attempt, in order, with the same fingerprint.
      final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
      final attempts = [
        for (final r in runs)
          if (r.reaction != null) r,
      ];
      expect(attempts.map((r) => r.reaction), ['corrigir', 'refazer']);
      expect(attempts.map((r) => r.fingerprint).toSet(), hasLength(1));
      expect(attempts.every((r) => r.endedAt != null), isTrue);
      expect(runs.last.result, StepRunResult.failed);
      // R13: the reason stays in the report (a restart keeps it).
      expect(
        GateReport.decode((await f.row('R1')).gateReport)!.stop,
        const GateStop(GateStopKind.ladder),
      );
      // E2E B7: the refazer row is of the new session that answered it,
      // the one of its context record.
      final redo = attempts.last;
      expect(redo.sessionId, isNot(attempts.first.sessionId));
      final record = await f.c.read(runContextsRepoProvider).byStepRun(redo.id);
      if (record != null) expect(record.sessionId, redo.sessionId);
    },
  );

  test('corrigir answered without the marker: the gate runs anyway and the '
      'ladder goes on', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [corrigir 1, parar]\n',
    );
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.last.writtenJson.length == 2);

    // The agent answers the resend without `ETAPA CONCLUÍDA`.
    f.cli.last.emit(resultLine('Não consegui corrigir.'));
    await waitFor(
      () async => (await allNotes()).any((n) => n.startsWith('R1 aguarda')),
    );
    final notes = await allNotes();
    expect(
      notes,
      contains('Sem ETAPA CONCLUÍDA na correção de R1: verifica mesmo assim.'),
    );
    expect(notes, contains(startsWith('Corrigir 1 de 1 · ')));
    expect((await f.states())['R1'], StepStatus.needsInput);
    final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
    expect(runs.where((r) => r.reaction != null).single.endedAt, isNotNull);
  });

  test('a corrigir turn that ends in error stops waiting: a later turn '
      'without the marker does not resume the ladder', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [corrigir 2, parar]\n',
    );
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.last.writtenJson.length == 2);

    // The resend hits an API error: the step waits for the person.
    f.cli.last.emit(failedLine('API Error: overloaded'));
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    await settle();

    // The person asks something else; the answer has no marker.
    final id = (await f.sessions()).first.id;
    await f.c.read(sessionManagerProvider.notifier).send(id, 'Explique.');
    await waitFor(() async => f.cli.last.writtenJson.length == 3);
    f.cli.last.emit(resultLine('Era um erro da API.'));
    await settle();
    await settle();
    expect((await f.states())['R1'], StepStatus.needsInput);
    expect(f.cli.last.writtenJson, hasLength(3));
    expect(
      await allNotes(),
      isNot(contains(startsWith('Sem ETAPA CONCLUÍDA na correção'))),
    );
  });

  test('escalar right away: no resend, a new session one rung up', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [escalar, parar]\n',
    );
    await f.prefs.setMaxEscalations(1);
    await f.prefs.setAskBeforeOpus(false);
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.processes.length == 2);
    expect(f.cli.processes.first.writtenJson, hasLength(1));
    expect(f.modelOf(1), ('sonnet', 'medium'));
    expect((await f.row('R1')).escalations, 1);
  });

  test('escalar: the attempt row keeps the model that failed, for the '
      'History (R12)', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [escalar, parar]\n',
    );
    await f.prefs.setMaxEscalations(1);
    await f.prefs.setAskBeforeOpus(false);
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.processes.length == 2);
    await waitFor(() async => (await f.states())['R1'] == StepStatus.running);
    // The escalated session fails too: its gate closes the escalar row.
    await finishR1();
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    await settle();
    final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
    final up = runs.singleWhere((r) => r.reaction == 'escalar');
    expect(up.result, StepRunResult.escalated);
    expect(up.model, 'haiku');
    expect(up.endedAt, isNotNull);
    expect(runs.last.model, 'sonnet');
  });

  test('teto da etapa: no new attempt after the cap', () async {
    f = await OrchestratorFixture.create(
      config:
          // A different output each run: not the same failure (R5).
          'testes: od -An -N4 -tu4 /dev/urandom; exit 1\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [corrigir 3, parar]\n'
          '  teto-tokens-etapa: 1\n',
    );
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.last.writtenJson.length == 2);
    // The fix spends tokens; the next failure stops on the cap.
    f.cli.last.emit(contextAnswer(50000));
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(f.cli.last.writtenJson, hasLength(2));
    expect(
      await allNotes(),
      contains(startsWith('R1 aguarda você: teto de 1 tokens da etapa')),
    );
    // R13: the cap, not "a escada chegou em parar", is kept as the reason.
    final stop = GateReport.decode((await f.row('R1')).gateReport)!.stop!;
    expect(stop.kind, GateStopKind.cap);
    expect(stop.cap, 1);
    expect(stop.spent, greaterThan(1));
    expect(stop.title, 'Teto da etapa:');
  });

  test('cota: the 5 h window at 91% stops before calling the agent', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [corrigir 2, parar]\n',
    );
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    f.cli.last.emit(
      rateLimitLine(
        DateTime.now().add(const Duration(hours: 2)),
        status: 'allowed',
        used: 0.91,
      ),
    );
    await settle();
    await finishR1();
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(f.cli.last.writtenJson, hasLength(1));
    expect(
      await allNotes(),
      contains(
        startsWith('R1 aguarda você: janela de 5 h em 91% (limite 90%)'),
      ),
    );
    final stop = GateReport.decode((await f.row('R1')).gateReport)!.stop!;
    expect((stop.kind, stop.percent, stop.limit), (GateStopKind.quota, 91, 90));
    expect(stop.resetsAt, isNotNull);
  });

  test('cota with the desvio por cota on but no reserve: the step stops at '
      'cota-maxima (R8)', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [corrigir 2, parar]\n',
    );
    await automatic();
    await f.prefs.setDivertOnQuota(true);
    await f.prefs.setFallback(StepKind.mecanica, null);
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    f.cli.last.emit(
      rateLimitLine(
        DateTime.now().add(const Duration(hours: 2)),
        status: 'allowed',
        used: 0.95,
      ),
    );
    await settle();
    await finishR1();
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(f.cli.last.writtenJson, hasLength(1));
    expect(
      await allNotes(),
      contains(
        startsWith('R1 aguarda você: janela de 5 h em 95% (limite 90%)'),
      ),
    );
  });

  test('tentativas 0 at the top of the ladder: the stop says why, as '
      'before (R4)', () async {
    f = await OrchestratorFixture.create(
      config: 'testes: "false"\nverificacao:\n  tentativas: 0\n',
    );
    await f.prefs.setMaxEscalations(1);
    await f.plan({'R1': (StepKind.altoRisco, 'opus', 'high')});
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    await settle();
    expect(f.cli.last.writtenJson, hasLength(1));
    expect(
      await allNotes(),
      contains('R1 aguarda você: Opus é o topo da escada.'),
    );
    expect(
      GateReport.decode((await f.row('R1')).gateReport)!.stop,
      const GateStop(GateStopKind.top, detail: 'Opus é o topo da escada'),
    );
  });

  test('"Corrigir e verificar" answered without the marker: the gate runs '
      'anyway, as the ladder\'s corrigir', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    testes: [parar]\n',
    );
    final runner = f.c.read(specRunnerProvider);
    await runner.runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    await settle();
    final before = GateReport.decode((await f.row('R1')).gateReport)!.at;

    await runner.fixGate(f.spec.id);
    await waitFor(() async => f.cli.last.writtenJson.length == 2);
    f.cli.last.emit(resultLine('Tentei, mas não sei se resolveu.'));
    await waitFor(
      () async =>
          GateReport.decode((await f.row('R1')).gateReport)!.at != before,
    );
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(
      await allNotes(),
      contains('Sem ETAPA CONCLUÍDA na correção de R1: verifica mesmo assim.'),
    );
  });

  test('seguir em lint: the step is done with the failure kept, and the '
      'next one starts', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "true"\n'
          'lint: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    lint: [seguir]\n',
    );
    await automatic();
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    final report = GateReport.decode((await f.row('R1')).gateReport)!;
    expect(report.ok, isFalse);
    expect(report.summary, 'lint');
    expect(
      await allNotes(),
      contains(startsWith('Seguiu com falha · lint: R1 fica feita')),
    );
    // R9: the failed report waits in spec_steps.waived.
    final row = await f.row('R1');
    expect(GateReport.decode(row.waived)!.summary, 'lint');
    expect(row.waivedAck, isFalse);
    final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
    expect(runs.where((r) => r.step == 'R1').last.result, StepRunResult.waived);
    // A failed report is never the test baseline (R10).
    expect(await f.c.read(specRunnerProvider).testBaseline(f.spec.id), isNull);
    await waitFor(() async => (await f.states())['R2'] == StepStatus.running);
  });

  test('Manual: after corrigir, refazer and seguir do not act and the step '
      'waits (R6a)', () async {
    f = await OrchestratorFixture.create(
      config:
          'testes: "true"\n'
          'lint: "false"\n'
          'verificacao:\n'
          '  quando-falhar:\n'
          '    lint: [corrigir 1, refazer 1, seguir]\n',
    );
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.last.writtenJson.length == 2);
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(f.cli.processes, hasLength(1));
    expect(f.cli.last.writtenJson, hasLength(2));
  });

  test('default (no quando-falhar): resends tentativas times even on the '
      'same failure, as today (R4)', () async {
    f = await OrchestratorFixture.create(
      config: 'testes: "false"\nverificacao:\n  tentativas: 2\n',
    );
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => f.cli.last.writtenJson.length == 2);
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(() async => f.cli.last.writtenJson.length == 3);
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(
      () async => (await f.states())['R1'] == StepStatus.needsInput,
    );
    expect(f.cli.last.writtenJson, hasLength(3));
    expect((await f.row('R1')).gateAttempts, 2);
  });

  test('"Corrigir agora" of a step that went on: back to waiting with the '
      'waived report, the failure goes to its session (T4b, R9)', () async {
    f = await OrchestratorFixture.create(config: 'testes: "true"\n');
    final runner = f.c.read(specRunnerProvider);
    await runner.runNext(f.spec.id);
    await settle();
    await finishR1();
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    await settle();
    final waived = GateReport(
      at: DateTime(2026, 12, 9),
      checks: const [
        GateCheck(name: 'testes', ok: true),
        GateCheck(name: 'lint', ok: false, output: 'info · prefer const'),
      ],
    );
    await f.c.read(specStepsRepoProvider).setWaived(f.spec.id, [
      'R1',
    ], report: waived.encode());
    bool sent() => f.cli.processes.any(
      (p) => p.writtenJson.any(
        (m) => '${(m['message'] as Map?)?['content']}'.contains('falhou: lint'),
      ),
    );
    expect(sent(), isFalse);

    await runner.fixWaived(f.spec.id, 'R1');

    final row = await f.row('R1');
    // Waiting again (then running, once the session takes the message).
    expect(row.status, isNot(StepStatus.done));
    expect(row.waived, isNull);
    expect(GateReport.decode(row.gateReport)!.summary, 'lint');
    await waitFor(() async => sent());
    // Nothing waived any more: a second call refuses.
    await expectLater(
      runner.fixWaived(f.spec.id, 'R1'),
      throwsA(isA<SpecRunException>()),
    );
  });
}
