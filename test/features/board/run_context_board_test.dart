import 'dart:io';

import 'package:drift/drift.dart' show Value;

import 'package:flutter_test/flutter_test.dart';
import '../../helpers/temp_dir.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/board/spec_runner.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/context/widgets/run_context_views.dart'
    show runContextSinceLastProvider;
import 'package:promptorium/features/sessions/session_manager.dart';

import '../../core/git/git_test_utils.dart' show gitIn;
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

  test('E2E B4 (R14): o refazer projeta o modelo da última tentativa, não '
      'o do plano; sem a worktree, não compara', () async {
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

    // The Orchestrator's plan of the step changes: the redo keeps the
    // model of the last attempt all the same.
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
    expect(input?.model, 'haiku');
    expect(input?.effort, 'low');

    // The last attempt escalated to sonnet in another session: the redo
    // runs with it (`SpecRunner.redo` takes the step's session).
    final db = f.c.read(appDatabaseProvider);
    await db
        .into(db.sessions)
        .insert(
          session
              .toCompanion(false)
              .copyWith(
                id: const Value('escalada'),
                model: const Value('sonnet'),
                effort: const Value('medium'),
              ),
        );
    await f.c
        .read(specStepsRepoProvider)
        .set(f.spec.id, 'R1', StepStatus.needsInput, sessionId: 'escalada');
    input = await m.runContextInputFor(f.spec.id, 'R1');
    expect(input?.model, 'sonnet');
    expect(input?.effort, 'medium');
    // Still in the folder of the record.
    expect(input?.root, session.worktreePath);

    // The worktree was removed: nothing to compare with.
    deleteTempDir(Directory(session.worktreePath));
    expect(await m.runContextInputFor(f.spec.id, 'R1'), isNull);
  });

  test('E2E B4 (R14): "desde a última tentativa mudou" mede o ponto para '
      'onde o refazer volta, não o worktree que ele descarta', () async {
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
    await f.commit('R1');
    f.cli.last.emit(resultLine('ETAPA CONCLUÍDA: R1'));
    await waitFor(() async => (await f.states())['R1'] == StepStatus.done);
    expect((await f.row('R1')).startSha, isNotNull);

    // An attempt committed new instructions after the start of R1: the
    // redo resets the worktree and discards them.
    final wt = await f.worktree();
    File('$wt/AGENTS.md').writeAsStringSync('# regras novas\n');
    await gitIn(wt, ['add', '.']);
    await gitIn(wt, ['commit', '-q', '-m', 'SPEC-001 R1: instruções']);

    final since = await f.c.read(
      runContextSinceLastProvider((f.spec.id, 'R1')).future,
    );
    expect(since, isNotNull);
    expect(
      since!.now.item(RunContextGroup.instructions, 'AGENTS.md'),
      since.last.context.item(RunContextGroup.instructions, 'AGENTS.md'),
    );
    expect(since.line ?? '', isNot(contains('AGENTS.md')));
    // The worktree keeps the attempt's commit until the redo runs.
    expect(File('$wt/AGENTS.md').readAsStringSync(), '# regras novas\n');
  });
}
