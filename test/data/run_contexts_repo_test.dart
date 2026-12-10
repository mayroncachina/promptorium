import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/data/repos/run_contexts_repo.dart';
import 'package:promptorium/data/repos/step_runs_repo.dart';
import 'package:promptorium/features/context/run_context.dart';

import '../helpers/test_db.dart';

RunContext _ctx(DateTime at, String model) => RunContext(
  at: at,
  items: [
    RunContextItem(
      group: RunContextGroup.execution,
      key: RunExecKeys.model,
      label: 'modelo',
      summary: model,
    ),
  ],
);

void main() {
  test('achado 3 (SPEC-121 R11): a tentativa guarda o registro da execução '
      'que respondeu, mesmo depois de ligada ao processo novo', () async {
    final db = memoryDatabase();
    addTearDown(db.close);
    await db.customStatement(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    await db.customStatement(
      "INSERT INTO specs (id, workspace_id, code, title, path) "
      "VALUES (1, 1, 'SPEC-140', 'x', 'specs/x.md')",
    );
    await db.customStatement(
      "INSERT INTO sessions (id, workspace_id, worktree_path, branch, model) "
      "VALUES ('s1', 1, '/r', 'main', 'opus')",
    );
    final repo = RunContextsRepo(db);
    final runs = StepRunsRepo(db);
    final t0 = DateTime(2026, 12, 10, 9, 14, 5, 300);
    final first = await repo.save(_ctx(t0, 'opus'), sessionId: 's1');
    // The first run fails; the attempt is noted a minute later.
    final attempt = await runs.add(
      specId: 1,
      step: 'R3',
      kind: null,
      model: 'opus',
      sessionId: 's1',
      result: StepRunResult.retried,
      reaction: 'corrigir',
      at: t0.add(const Duration(minutes: 1)),
    );
    // The attempt runs in a new process (resume), with another record,
    // and its row is linked to it.
    final second = await repo.save(
      _ctx(t0.add(const Duration(minutes: 2)), 'sonnet'),
      sessionId: 's1',
    );
    await repo.linkStepRun(attempt, second);

    expect((await repo.byStep(1, 'R3'))[attempt]!.id, second);
    expect((await repo.originsByStep(1, 'R3'))[attempt]!.id, first);
  });
}
