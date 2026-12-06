import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/data/repos/conversations_repo.dart';
import 'package:promptorium/data/repos/sessions_repo.dart';
import 'package:promptorium/data/repos/tasks_repo.dart';

/// v1 shape (Fase 3) of the tables touched by the v3 upgrade.
const v1TasksAndConversations = [
  ('CREATE TABLE tasks (id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT, '
      'spec_id INTEGER NULL, workspace_id INTEGER NOT NULL, '
      'code TEXT NOT NULL, title TEXT NOT NULL, '
      "status TEXT NOT NULL DEFAULT 'backlog', agent_name TEXT NULL, "
      "depends_on TEXT NOT NULL DEFAULT '[]', "
      'created_at INTEGER NOT NULL DEFAULT 0)'),
  ('CREATE TABLE conversations (id INTEGER NOT NULL PRIMARY KEY '
      'AUTOINCREMENT, workspace_id INTEGER NOT NULL, title TEXT NOT NULL, '
      "provider TEXT NOT NULL DEFAULT 'claude', model TEXT NOT NULL, "
      'session_id TEXT NULL, created_at INTEGER NOT NULL DEFAULT 0)'),
];

/// v2–v4 shape of `sessions` (touched by the v5 upgrade).
const v2Sessions =
    'CREATE TABLE sessions (id TEXT NOT NULL PRIMARY KEY, '
    'workspace_id INTEGER NOT NULL REFERENCES workspaces (id), '
    'task_id INTEGER NULL, agent_name TEXT NULL, title TEXT NULL, '
    'permission_mode TEXT NULL, '
    'worktree_path TEXT NOT NULL, branch TEXT NOT NULL, '
    "status TEXT NOT NULL DEFAULT 'running', model TEXT NOT NULL, "
    'cost_usd REAL NOT NULL DEFAULT 0, '
    'tokens_in INTEGER NOT NULL DEFAULT 0, '
    'tokens_out INTEGER NOT NULL DEFAULT 0, '
    'started_at INTEGER NOT NULL DEFAULT 0, ended_at INTEGER NULL)';

/// Drops what came after [version] from a database created with the
/// current schema and stamps [version] (the next open migrates it again).
Future<void> downgrade(AppDatabase db, int version) async {
  if (version < 41) {
    for (final t in ['bug_suspicions', 'bug_findings', 'bug_scans']) {
      await db.customStatement('DROP TABLE IF EXISTS $t');
    }
  }
  if (version < 40) {
    await db.customStatement('DROP TABLE IF EXISTS approach_critiques');
  }
  if (version < 39) {
    await db.customStatement('DROP TABLE IF EXISTS instruction_interviews');
  }
  if (version < 38) {
    await db.customStatement(
      'ALTER TABLE spec_steps DROP COLUMN plan_provider',
    );
    for (final c in ['provider', 'tokens_in', 'tokens_out', 'diverted']) {
      await db.customStatement('ALTER TABLE step_runs DROP COLUMN $c');
    }
  }
  if (version < 37) {
    await db.customStatement('DROP TABLE IF EXISTS debt_links');
  }
  if (version < 36) {
    for (final c in ['provider', 'model']) {
      await db.customStatement('ALTER TABLE review_comments DROP COLUMN $c');
    }
  }
  if (version < 35) {
    await db.customStatement(
      'ALTER TABLE sessions DROP COLUMN parent_session_id',
    );
  }
  if (version < 33) {
    await db.customStatement('DROP TABLE IF EXISTS secret_waivers');
  }
  if (version < 32) {
    await db.customStatement('DROP TABLE IF EXISTS restore_points');
  }
  if (version < 31) {
    await db.customStatement('DROP TABLE IF EXISTS usage_entries');
  }
  if (version < 30) {
    await db.customStatement('DROP TABLE IF EXISTS activity_events');
  }
  if (version < 29) {
    await db.customStatement('DROP TABLE IF EXISTS snippets');
  }
  if (version < 15) {
    for (final c in ['provider', 'external_id', 'run_config']) {
      await db.customStatement('ALTER TABLE sessions DROP COLUMN $c');
    }
    await db.customStatement(
      'ALTER TABLE conversations DROP COLUMN run_config',
    );
  }
  if (version < 14) {
    await db.customStatement('ALTER TABLE sessions DROP COLUMN duel_id');
    await db.customStatement('DROP TABLE spec_duels');
  }
  if (version < 13) {
    await db.customStatement('ALTER TABLE specs DROP COLUMN gate_resends');
    await db.customStatement('ALTER TABLE specs DROP COLUMN rejected_hunks');
  }
  if (version < 12) {
    await db.customStatement('ALTER TABLE sessions DROP COLUMN pid');
    await db.customStatement('DROP TABLE notifications');
  }
  if (version < 11) {
    await db.customStatement('ALTER TABLE specs DROP COLUMN board_order');
    await db.customStatement('DROP TABLE spec_suggestions');
  }
  if (version < 10) {
    for (final c in [
      'worktree_index',
      'prepared_at',
      'review_phase',
      'review_rounds',
      'merge_override',
    ]) {
      await db.customStatement('ALTER TABLE specs DROP COLUMN $c');
    }
    await db.customStatement('DROP TABLE review_comments');
    await db.customStatement('DROP TABLE spec_criteria');
    await db.customStatement('ALTER TABLE spec_steps DROP COLUMN body');
  }
  if (version < 9) {
    for (final c in [
      'start_sha',
      'start_stash',
      'gate_report',
      'gate_attempts',
    ]) {
      await db.customStatement('ALTER TABLE spec_steps DROP COLUMN $c');
    }
    for (final t in ['autopilot_states', 'review_drafts', 'pending_notices']) {
      await db.customStatement('DROP TABLE $t');
    }
  }
  await db.customStatement('PRAGMA user_version = $version');
}

void main() {
  test('v15 → v16 preserves comments and adds resolved state and partial external index', () async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig16-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces(path,name) VALUES('/r','r')",
    );
    await db.customStatement(
      "INSERT INTO specs(workspace_id,code,title,path) VALUES(1,'SPEC-001','a','specs/a.md')",
    );
    await db.customStatement(
      "INSERT INTO review_comments(spec_id,round,author,body) VALUES(1,1,'revisor','preservar')",
    );
    await db.customStatement('DROP INDEX review_comments_external');
    // v26 (SPEC-050): the index of the comments by session.
    await db.customStatement('DROP INDEX review_comments_external_session');
    for (final column in ['resolved', 'resolved_at', 'external_id']) {
      await db.customStatement(
        'ALTER TABLE review_comments DROP COLUMN $column',
      );
    }
    await db.customStatement('PRAGMA user_version = 15');
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final row = await db.select(db.reviewComments).getSingle();
    expect(row.body, 'preservar');
    expect(row.resolved, isFalse);
    expect(row.resolvedAt, isNull);
    expect(row.externalId, isNull);
    final index = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE name='review_comments_external'",
        )
        .getSingle();
    expect(
      index.read<String>('sql'),
      contains('WHERE external_id IS NOT NULL'),
    );
  });

  test('v1 → v2 adds sessions.title and sessions.permission_mode', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          // Schema v1 (Fase 3) of the two tables the upgrade touches.
          raw.execute(
            'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
            'created_at INTEGER NOT NULL DEFAULT (CAST(strftime(\'%s\', '
            'CURRENT_TIMESTAMP) AS INTEGER)))',
          );
          raw.execute(
            'CREATE TABLE sessions (id TEXT NOT NULL PRIMARY KEY, '
            'workspace_id INTEGER NOT NULL REFERENCES workspaces (id), '
            'task_id INTEGER NULL, agent_name TEXT NULL, '
            'worktree_path TEXT NOT NULL, branch TEXT NOT NULL, '
            "status TEXT NOT NULL DEFAULT 'running', model TEXT NOT NULL, "
            'cost_usd REAL NOT NULL DEFAULT 0, '
            'tokens_in INTEGER NOT NULL DEFAULT 0, '
            'tokens_out INTEGER NOT NULL DEFAULT 0, '
            'started_at INTEGER NOT NULL DEFAULT 0, ended_at INTEGER NULL)',
          );
          v1TasksAndConversations.forEach(raw.execute);
          raw.execute("INSERT INTO workspaces (path, name) VALUES ('/r', 'r')");
          raw.execute(
            "INSERT INTO sessions (id, workspace_id, worktree_path, branch, "
            "model) VALUES ('old', 1, '/r', 'main', 'haiku')",
          );
          raw.userVersion = 1;
        },
      ),
    );
    addTearDown(db.close);
    await db.ensureOpen();

    final repo = SessionsRepo(db);
    final old = await repo.getById('old');
    expect(old!.title, isNull);
    expect(old.permissionMode, isNull);
    await repo.insert(
      id: 'new',
      workspaceId: 1,
      worktreePath: '/r',
      branch: 'main',
      model: 'haiku',
      title: 'Nova',
      permissionMode: 'plan',
    );
    final n = await repo.getById('new');
    expect(n!.title, 'Nova');
    expect(n.permissionMode, 'plan');
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, db.schemaVersion);
  });

  test('v2 → v4 adds conversation columns, conversation_events, '
      'tasks.body and tasks.requirement', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute(
            'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
            'created_at INTEGER NOT NULL DEFAULT 0)',
          );
          v1TasksAndConversations.forEach(raw.execute);
          raw.execute(v2Sessions);
          raw.execute("INSERT INTO workspaces (path, name) VALUES ('/r', 'r')");
          raw.execute(
            "INSERT INTO conversations (workspace_id, title, model) "
            "VALUES (1, 'Antiga', 'sonnet')",
          );
          raw.execute(
            "INSERT INTO tasks (workspace_id, code, title) "
            "VALUES (1, 'T-001', 'Antiga')",
          );
          raw.userVersion = 2;
        },
      ),
    );
    addTearDown(db.close);
    await db.ensureOpen();

    final convs = ConversationsRepo(db);
    final old = await convs.getById(1);
    expect(old!.mode, 'ask');
    expect(old.claudeSessionId, isNull);
    expect(old.tokensIn, 0);
    expect(old.messageCount, 0);
    await convs.appendEvent(1, type: 'promptorium_user', json: '{}');
    expect(await convs.events(1), hasLength(1));

    final tasks = TasksRepo(db);
    expect((await tasks.getById(1))!.body, isNull);
    expect((await tasks.getById(1))!.requirement, isNull);
    // Old `T-NNN` codes count for the next `TASK-NNN` (Fase 8).
    expect(await tasks.nextCode(1), 'TASK-002');
    final t = await tasks.insert(
      workspaceId: 1,
      code: 'TASK-002',
      title: 'Nova',
      body: 'corpo',
      requirement: 'R1',
    );
    expect(t.body, 'corpo');
    expect(t.requirement, 'R1');
  });

  test(
    'v3 → v4 adds tasks.requirement and preserves the existing rows',
    () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(
              'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
              'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
              'created_at INTEGER NOT NULL DEFAULT 0)',
            );
            raw.execute(v1TasksAndConversations.first);
            raw.execute('ALTER TABLE tasks ADD COLUMN body TEXT NULL');
            raw.execute(v2Sessions);
            raw.execute(
              "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
            );
            raw.execute(
              'INSERT INTO tasks (workspace_id, code, title, status, '
              'agent_name, depends_on, body) VALUES '
              "(1, 'T-007', 'Antiga', 'review', 'dev', "
              "'[\"T-001\"]', 'corpo antigo')",
            );
            raw.userVersion = 3;
          },
        ),
      );
      addTearDown(db.close);
      await db.ensureOpen();

      final tasks = TasksRepo(db);
      final old = (await tasks.getById(1))!;
      expect(old.code, 'T-007');
      expect(old.title, 'Antiga');
      expect(old.status, TaskStatus.review);
      expect(old.agentName, 'dev');
      expect(old.dependsOn, ['T-001']);
      expect(old.body, 'corpo antigo');
      expect(old.requirement, isNull);
      expect(await tasks.nextCode(1), 'TASK-008');
      final v = await db.customSelect('PRAGMA user_version').getSingle();
      expect(v.data.values.single, db.schemaVersion);
    },
  );

  test('v4 → v5 adds sessions.base_branch, merge_commit and pr_url '
      '(existing rows preserved; merged status round-trips)', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute(
            'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
            'created_at INTEGER NOT NULL DEFAULT 0)',
          );
          raw.execute(v2Sessions);
          raw.execute("INSERT INTO workspaces (path, name) VALUES ('/r', 'r')");
          raw.execute(
            'INSERT INTO sessions (id, workspace_id, worktree_path, branch, '
            "model, title, status) VALUES ('old', 1, '/wt', 'pr/x', "
            "'haiku', 'Antiga', 'completed')",
          );
          raw.userVersion = 4;
        },
      ),
    );
    addTearDown(db.close);
    await db.ensureOpen();
    final repo = SessionsRepo(db);
    final old = (await repo.getById('old'))!;
    expect(old.title, 'Antiga');
    expect(old.status, SessionStatus.completed);
    expect(old.baseBranch, isNull);
    expect(old.mergeCommit, isNull);
    expect(old.prUrl, isNull);
    await repo.setMerged('old', 'abc123');
    await repo.setPrUrl('old', 'https://example.com/pr/1');
    final m = (await repo.getById('old'))!;
    expect(m.status, SessionStatus.merged);
    expect(m.mergeCommit, 'abc123');
    expect(m.prUrl, 'https://example.com/pr/1');
    expect(m.endedAt, isNotNull);
    await repo.insert(
      id: 'new',
      workspaceId: 1,
      worktreePath: '/wt2',
      branch: 'pr/y',
      model: 'haiku',
      baseBranch: 'main',
    );
    expect((await repo.getById('new'))!.baseBranch, 'main');
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, db.schemaVersion);
  });

  test(
    'v6 → v7 adds sessions.effort and drops the daily token totals',
    () async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute(
              'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
              'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
              'created_at INTEGER NOT NULL DEFAULT 0)',
            );
            raw.execute(
              v2Sessions.replaceFirst(
                'ended_at INTEGER NULL)',
                'ended_at INTEGER NULL, base_branch TEXT NULL, '
                    'merge_commit TEXT NULL, pr_url TEXT NULL)',
              ),
            );
            raw.execute(
              'CREATE TABLE app_settings (key TEXT NOT NULL PRIMARY KEY, '
              'value TEXT NOT NULL)',
            );
            raw.execute(
              "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
            );
            raw.execute(
              'INSERT INTO sessions (id, workspace_id, worktree_path, branch, '
              "model) VALUES ('old', 1, '/wt', 'pr/x', 'opus')",
            );
            raw.execute(
              'INSERT INTO app_settings (key, value) VALUES '
              "('usage.2026-10-15', '{}'), ('workspace.active', '1'), "
              "('usage.rateLimit', '{}')",
            );
            raw.userVersion = 6;
          },
        ),
      );
      addTearDown(db.close);
      await db.ensureOpen();
      final repo = SessionsRepo(db);
      expect((await repo.getById('old'))!.effort, isNull);
      await repo.insert(
        id: 'new',
        workspaceId: 1,
        worktreePath: '/wt2',
        branch: 'pr/y',
        model: 'sonnet',
        effort: 'medium',
      );
      expect((await repo.getById('new'))!.effort, 'medium');
      final keys = [
        for (final r
            in await db.customSelect('SELECT key FROM app_settings').get())
          r.read<String>('key'),
      ];
      expect(keys, unorderedEquals(['workspace.active', 'usage.rateLimit']));
    },
  );

  test('v7 → v8: tasks of a spec become step states, stage and spec '
      'dependencies; loose tasks stay', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) {
          raw.execute(
            'CREATE TABLE workspaces (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, '
            'created_at INTEGER NOT NULL DEFAULT 0)',
          );
          raw.execute(
            'CREATE TABLE specs (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, workspace_id INTEGER NOT NULL, code TEXT NOT NULL, '
            "title TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'draft', "
            'path TEXT NOT NULL, UNIQUE (workspace_id, code))',
          );
          raw.execute(
            'CREATE TABLE tasks (id INTEGER NOT NULL PRIMARY KEY '
            'AUTOINCREMENT, spec_id INTEGER NULL, workspace_id INTEGER NOT NULL, '
            'code TEXT NOT NULL, title TEXT NOT NULL, '
            "status TEXT NOT NULL DEFAULT 'backlog', agent_name TEXT NULL, "
            "body TEXT NULL, requirement TEXT NULL, depends_on TEXT NOT NULL "
            "DEFAULT '[]', created_at INTEGER NOT NULL DEFAULT 0)",
          );
          raw.execute(
            v2Sessions.replaceFirst(
              'ended_at INTEGER NULL)',
              'ended_at INTEGER NULL, base_branch TEXT NULL, '
                  'merge_commit TEXT NULL, pr_url TEXT NULL, effort TEXT NULL)',
            ),
          );
          raw.execute("INSERT INTO workspaces (path, name) VALUES ('/r', 'r')");
          raw.execute(
            'INSERT INTO specs (workspace_id, code, title, status, path) VALUES '
            "(1, 'SPEC-001', 'Base', 'approved', 'specs/SPEC-001.md'), "
            "(1, 'SPEC-002', 'Telas', 'approved', 'specs/SPEC-002.md'), "
            "(1, 'SPEC-003', 'Feita', 'approved', 'specs/SPEC-003.md')",
          );
          raw.execute(
            'INSERT INTO tasks (spec_id, workspace_id, code, title, status, '
            'requirement, depends_on) VALUES '
            "(1, 1, 'TASK-001', 'a', 'done', 'R1', '[]'), "
            "(1, 1, 'TASK-002', 'b', 'backlog', 'R2', '[\"TASK-001\"]'), "
            "(1, 1, 'TASK-003', 'b2', 'done', 'R2', '[]'), "
            "(2, 1, 'TASK-004', 'c', 'running', 'R1', "
            "'[\"TASK-002\",\"TASK-005\"]'), "
            "(3, 1, 'TASK-005', 'd', 'done', 'R1', '[]'), "
            "(NULL, 1, 'TASK-006', 'solta', 'backlog', NULL, '[]'), "
            "(2, 1, 'TASK-007', 'sem req', 'backlog', NULL, '[]')",
          );
          raw.execute(
            'INSERT INTO sessions (id, workspace_id, task_id, worktree_path, '
            "branch, model) VALUES ('s4', 1, 4, '/wt', 'pr/x', 'sonnet')",
          );
          raw.userVersion = 7;
        },
      ),
    );
    addTearDown(db.close);
    await db.ensureOpen();

    final specs = {for (final s in await db.select(db.specs).get()) s.code: s};
    expect(specs['SPEC-001']!.stage, SpecStage.backlog);
    expect(specs['SPEC-002']!.stage, SpecStage.running);
    expect(specs['SPEC-003']!.stage, SpecStage.done);
    expect(specs['SPEC-001']!.dependsOn, isEmpty);
    expect(specs['SPEC-002']!.dependsOn, ['SPEC-001', 'SPEC-003']);
    expect(specs['SPEC-001']!.requirements, isEmpty); // filled by the sync
    expect(specs['SPEC-001']!.autoAdvance, isTrue);

    final steps = {
      for (final s in await db.select(db.specSteps).get())
        '${specs.values.firstWhere((x) => x.id == s.specId).code}/${s.step}':
            s.status,
    };
    expect(steps, {
      'SPEC-001/R1': StepStatus.done,
      'SPEC-001/R2': StepStatus.pending, // one of its two tasks is open
      'SPEC-002/R1': StepStatus.pending,
      'SPEC-003/R1': StepStatus.done,
    });
    expect(
      (await SessionsRepo(db).getById('s4'))!.specId,
      specs['SPEC-002']!.id,
    );
    final legacy = await TasksRepo(db).watchLegacy(1).first;
    expect(legacy.map((t) => t.code), ['TASK-006', 'TASK-007']);
  });

  test('v8 → v9 adds the gate / checkpoint columns of spec_steps and the '
      'autopilot, review draft and notice tables; rows survive', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig9-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    // Current schema, then taken back to v8.
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await db.customStatement(
      'INSERT INTO specs (workspace_id, code, title, path) VALUES '
      "(1, 'SPEC-001', 'A', 'specs/a.md')",
    );
    await db.customStatement(
      "INSERT INTO spec_steps (spec_id, step, status) VALUES (1, 'R1', 'done')",
    );
    await downgrade(db, 8);
    await db.close();

    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.read<int>('user_version'), db.schemaVersion);
    final row = await db.select(db.specSteps).getSingle();
    expect(row.status, StepStatus.done);
    expect(row.gateAttempts, 0);
    expect(row.startSha, isNull);
    await db
        .into(db.autopilotStates)
        .insert(AutopilotStatesCompanion.insert(workspaceId: const Value(1)));
    await db
        .into(db.reviewDrafts)
        .insert(ReviewDraftsCompanion.insert(sessionId: 's', data: '{}'));
    expect(await db.select(db.autopilotStates).get(), hasLength(1));
  });

  test('v9 → v10 adds the worktree / review columns of specs and '
      'review_comments; rows survive', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig10-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await db.customStatement(
      'INSERT INTO specs (workspace_id, code, title, path, stage) VALUES '
      "(1, 'SPEC-001', 'A', 'specs/a.md', 'review')",
    );
    await downgrade(db, 9);
    await db.close();

    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final spec = await db.select(db.specs).getSingle();
    expect(spec.stage, SpecStage.review);
    expect(spec.reviewRounds, 0);
    expect(spec.worktreeIndex, isNull);
    await db
        .into(db.reviewComments)
        .insert(
          ReviewCommentsCompanion.insert(
            specId: Value(spec.id),
            round: 1,
            author: 'revisor',
            body: 'faltou teste',
          ),
        );
    expect(await db.select(db.reviewComments).get(), hasLength(1));
  });

  test('v10 → v11 adds specs.board_order and spec_suggestions', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig11-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await db.customStatement(
      'INSERT INTO specs (workspace_id, code, title, path) VALUES '
      "(1, 'SPEC-001', 'A', 'specs/a.md')",
    );
    await downgrade(db, 10);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    expect((await db.select(db.specs).getSingle()).boardOrder, isNull);
    await db
        .into(db.specSuggestions)
        .insert(SpecSuggestionsCompanion.insert(specId: 1, body: 'x'));
    expect((await db.select(db.specSuggestions).getSingle()).state, 'pendente');
  });

  // SPEC-078 R5.
  test('v28 → v29 creates snippets by workspace; deleting the workspace '
      'deletes them and deleting the conversation keeps the label', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig29-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await downgrade(db, 28);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, appSchemaVersion);
    final index = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE name = 'snippets_body_hash'",
        )
        .getSingle();
    expect(index.read<String>('sql'), contains('workspace_id, body_hash'));

    final conv = await db
        .into(db.conversations)
        .insert(
          ConversationsCompanion.insert(
            workspaceId: 1,
            title: 'Pedidos atrasados',
            model: 'opus',
          ),
        );
    await db
        .into(db.snippets)
        .insert(
          SnippetsCompanion.insert(
            workspaceId: 1,
            name: 'Atrasados',
            nameKey: 'atrasados',
            body: 'select 1;',
            bodyHash: 'h',
            originConversationId: Value(conv),
            originLabel: const Value('Pedidos atrasados'),
          ),
        );
    await (db.delete(db.conversations)..where((c) => c.id.equals(conv))).go();
    final kept = await db.select(db.snippets).getSingle();
    expect(kept.originConversationId, isNull);
    expect(kept.originLabel, 'Pedidos atrasados');

    await db.customStatement('DELETE FROM workspaces WHERE id = 1');
    expect(await db.select(db.snippets).get(), isEmpty);
  });

  // SPEC-080 R6.
  test('v29 → v30 creates the journal by workspace with its index; deleting '
      'the workspace deletes it', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig30-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await downgrade(db, 29);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, appSchemaVersion);
    final index = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE name = 'activity_events_at'",
        )
        .getSingle();
    expect(index.read<String>('sql'), contains('workspace_id, at'));

    await db
        .into(db.activityEvents)
        .insert(
          ActivityEventsCompanion.insert(
            workspaceId: 1,
            kind: 'pr',
            outcome: 'ok',
            title: 'PR #267',
            groupKey: 'pr:267',
            at: DateTime(2026, 11, 16, 23, 14),
            prNumber: const Value(267),
          ),
        );
    final row = await db.select(db.activityEvents).getSingle();
    expect(row.detail, '');
    expect(row.prNumber, 267);

    await db.customStatement('DELETE FROM workspaces WHERE id = 1');
    expect(await db.select(db.activityEvents).get(), isEmpty);
  });
  // SPEC-081 R1.
  test('v30 → v31 creates usage_entries and its indexes; deleting the spec '
      'deletes them and deleting the session keeps them', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig30-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await db.customStatement(
      "INSERT INTO specs (workspace_id, code, title, path) "
      "VALUES (1, 'SPEC-001', 'x', 'specs/x.md')",
    );
    await downgrade(db, 30);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, appSchemaVersion);
    final indexes = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND tbl_name = 'usage_entries' AND name LIKE 'usage_entries_%'",
        )
        .get();
    expect(
      {for (final r in indexes) r.read<String>('name')},
      {'usage_entries_spec', 'usage_entries_workspace'},
    );
    expect((await db.select(db.specs).getSingle()).code, 'SPEC-001');

    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: 1,
            worktreePath: '/r',
            branch: 'main',
            model: 'sonnet',
            specId: const Value(1),
          ),
        );
    for (final spec in [1, null]) {
      await db
          .into(db.usageEntries)
          .insert(
            UsageEntriesCompanion.insert(
              workspaceId: const Value(1),
              specId: Value(spec),
              source: UsageSource.etapa,
              sessionId: const Value('s1'),
              at: DateTime(2026, 11, 17),
              tokensIn: const Value(10),
            ),
          );
    }
    await (db.delete(db.sessions)..where((s) => s.id.equals('s1'))).go();
    final kept = await db.select(db.usageEntries).get();
    expect(kept, hasLength(2));
    expect(kept.every((e) => e.sessionId == null), isTrue);

    await db.customStatement('DELETE FROM specs WHERE id = 1');
    final left = await db.select(db.usageEntries).get();
    expect(left.single.specId, isNull);
  });
  // SPEC-084 R3, R13.
  test('v31 → v32 creates restore_points; deleting the session deletes '
      'its points', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig30-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await downgrade(db, 31);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, appSchemaVersion);
    final index = await db
        .customSelect(
          "SELECT sql FROM sqlite_master WHERE name = 'restore_points_session'",
        )
        .getSingle();
    expect(index.read<String>('sql'), contains('session_id, turn'));

    await SessionsRepo(db).insert(
      id: 's1',
      workspaceId: 1,
      worktreePath: '/r',
      branch: 'main',
      model: 'opus',
    );
    await db
        .into(db.restorePoints)
        .insert(
          RestorePointsCompanion.insert(
            workspaceId: 1,
            sessionId: const Value('s1'),
            worktreePath: '/r',
            turn: 1,
            startedAt: DateTime(2026, 11, 17),
            startHead: 'a',
            startSha: 'b',
          ),
        );
    expect(await db.select(db.restorePoints).get(), hasLength(1));
    await SessionsRepo(db).delete('s1');
    expect(await db.select(db.restorePoints).get(), isEmpty);
  });
  // SPEC-085 R11 (v33).
  test('v32 → v33 creates the secret waivers by workspace; deleting the '
      'workspace deletes them', () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    final tmp = Directory.systemTemp.createTempSync('promptorium-mig30-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/db.sqlite');
    var db = AppDatabase(NativeDatabase(file));
    await db.ensureOpen();
    await db.customStatement(
      "INSERT INTO workspaces (path, name) VALUES ('/r', 'r')",
    );
    await downgrade(db, 32);
    await db.close();
    db = AppDatabase(NativeDatabase(file));
    addTearDown(db.close);
    await db.ensureOpen();
    final v = await db.customSelect('PRAGMA user_version').getSingle();
    expect(v.data.values.single, appSchemaVersion);
    await db
        .into(db.secretWaivers)
        .insert(
          SecretWaiversCompanion.insert(
            workspaceId: 1,
            rule: 'stripe',
            path: 'src/a.ts',
            fingerprint: 'f',
            scope: 'valor',
            reason: 'chave de teste revogada',
            origin: 'manual',
          ),
        );
    final row = await db.select(db.secretWaivers).getSingle();
    expect(row.lastUsedAt, isNotNull);
    await db.customStatement('DELETE FROM workspaces WHERE id = 1');
    expect(await db.select(db.secretWaivers).get(), isEmpty);
  });
}
