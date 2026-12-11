import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/board/spec_runner.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/sessions/session_manager.dart';

import 'orchestrator/orchestrator_fixture.dart';

/// SPEC-121 T2: the step sessions of the Quadro record their context, and
/// the step runs point to it (R1, R7, R8, R11).
void main() {
  late OrchestratorFixture f;

  tearDown(() => f.dispose());

  test('a step session records spec, step kind and the labelled prompt; '
      'the step run points to the record', () async {
    f = await OrchestratorFixture.create();
    await f.plan({
      for (final r in ['R1', 'R2', 'R3', 'R4'])
        r: (StepKind.mecanica, 'haiku', 'low'),
    });
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    final session = (await f.sessions()).first;
    var saved = await f.c.read(runContextsRepoProvider).bySession(session.id);
    for (var i = 0; i < 200 && saved.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      saved = await f.c.read(runContextsRepoProvider).bySession(session.id);
    }
    expect(saved, hasLength(1));
    final ctx = saved.single.context;
    expect(ctx.of(RunContextGroup.spec), isNotEmpty);
    expect(ctx.exec(RunExecKeys.stepKind), StepKind.mecanica.name);
    final labels = [for (final i in ctx.of(RunContextGroup.additions)) i.label];
    expect(labels, contains('modelo do prompt da etapa'));
    // Hash and size only: the prompt text is not in the record.
    expect(ctx.encode(), isNot(contains('Implemente a etapa')));

    await f.commit('R1');
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    final runs = await f.c.read(stepRunsRepoProvider).bySpec(f.spec.id);
    expect(runs, isNotEmpty);
    expect(runs.last.contextId, saved.single.id);
    final byRun = await f.c
        .read(runContextsRepoProvider)
        .byStepRun(runs.last.id);
    expect(byRun?.id, saved.single.id);
  });

  test('achado 8 (R14): "antes de rodar" usa o modelo que a próxima '
      'execução escolheria; sem a worktree, não compara', () async {
    f = await OrchestratorFixture.create();
    await f.plan({
      for (final r in ['R1', 'R2', 'R3', 'R4'])
        r: (StepKind.mecanica, 'haiku', 'low'),
    });
    await f.c.read(specRunnerProvider).runNext(f.spec.id);
    await settle();
    final session = (await f.sessions()).first;
    await f.commit('R1');
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    final m = f.c.read(sessionManagerProvider.notifier);
    var input = await m.runContextInputFor(f.spec.id, 'R1');
    expect(input?.model, 'haiku');

    // The Orchestrator's plan of the step changes: the next run is opus.
    await f.c
        .read(specStepsRepoProvider)
        .setPlan(
          f.spec.id,
          'R1',
          kind: StepKind.mecanica.name,
          model: 'opus',
          effort: 'high',
        );
    input = await m.runContextInputFor(f.spec.id, 'R1');
    expect(input?.model, 'opus');
    expect(input?.effort, 'high');

    // The worktree was removed: nothing to compare with.
    Directory(session.worktreePath).deleteSync(recursive: true);
    expect(await m.runContextInputFor(f.spec.id, 'R1'), isNull);
  });
}
