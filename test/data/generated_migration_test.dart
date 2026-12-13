import 'package:drift/drift.dart' hide isNull;
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/data/repos/approach_critiques_repo.dart';
import 'package:promptorium/data/repos/instruction_interviews_repo.dart';
import 'package:promptorium/data/repos/review_comments_repo.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/data/repos/need_snoozes_repo.dart';
import 'package:promptorium/data/repos/permission_rules_repo.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/data/repos/permission_decisions_repo.dart';
import 'package:promptorium/data/repos/run_contexts_repo.dart';
import 'package:promptorium/data/repos/spec_duels_repo.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/board/orchestrator/step_plan.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_store.dart';
import 'package:promptorium/features/context/run_context.dart';

import '../generated_migrations/schema.dart';

/// Every stored schema (drift_schemas/, v8 onwards) migrates to the current
/// one and ends exactly as a fresh database (F11). Regenerate after a
/// schema change:
///   dart run drift_dev schema dump lib/data/db/app_database.dart drift_schemas/drift_schema_vN.json
///   dart run drift_dev schema steps drift_schemas/ lib/data/db/schema_versions.dart
///   dart run drift_dev schema generate drift_schemas/ test/generated_migrations/
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late SchemaVerifier verifier;

  setUpAll(() => verifier = SchemaVerifier(GeneratedHelper()));

  for (final from in GeneratedHelper.versions) {
    if (from == appSchemaVersion) continue;
    test('v$from → v$appSchemaVersion', () async {
      final schema = await verifier.schemaAt(from);
      final db = AppDatabase(schema.newConnection());
      await verifier.migrateAndValidate(db, appSchemaVersion);
      await db.close();
    });
  }

  test('v18 → v19 keeps the steps, with no plan and no escalation', () async {
    final schema = await verifier.schemaAt(18);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-001', 'x', 'specs/x.md')",
      )
      ..execute(
        "INSERT INTO spec_steps (spec_id, step, status, gate_attempts) "
        "VALUES (1, 'R1', 'done', 1)",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.specSteps).getSingle();
    expect(row.status, StepStatus.done);
    expect(row.gateAttempts, 1);
    expect(
      (
        row.kind,
        row.planModel,
        row.planReason,
        row.userPicked,
        row.escalations,
      ),
      (null, null, null, false, 0),
    );
    expect(await db.select(db.stepRuns).get(), isEmpty);
    await db.close();
  });

  test('v20 → v21 keeps the specs, all in "Sem sprint"', () async {
    final schema = await verifier.schemaAt(20);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-001', 'x', 'specs/x.md')",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.specs).getSingle();
    expect(row.code, 'SPEC-001');
    expect(row.sprintId, equals(null));
    expect(await db.select(db.sprints).get(), isEmpty);
    await db.close();
  });

  test('v21 → v22 keeps the conversations, all active', () async {
    final schema = await verifier.schemaAt(21);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO conversations (id, workspace_id, title, model) "
        "VALUES (1, 1, 'Como funciona o carrinho?', 'sonnet')",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.conversations).getSingle();
    expect(row.title, 'Como funciona o carrinho?');
    expect(row.archivedAt, equals(null));
    await db.close();
  });

  test(
    'v22 → v23 keeps the specs, none planned until the next reading',
    () async {
      final schema = await verifier.schemaAt(22);
      schema.rawDatabase
        ..execute(
          "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
        )
        ..execute(
          "INSERT INTO specs (id, workspace_id, code, title, path) "
          "VALUES (1, 1, 'SPEC-001', 'Grupos', 'specs/SPEC-001-grupos.md')",
        );
      final db = AppDatabase(schema.newConnection());
      final row = await db.select(db.specs).getSingle();
      expect(row.code, 'SPEC-001');
      expect(row.hasPlan, isFalse);
      await db.close();
    },
  );

  test(
    'v23 → v24 keeps the specs on the Quadro, with no origin in the Prompt',
    () async {
      final schema = await verifier.schemaAt(23);
      schema.rawDatabase
        ..execute(
          "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
        )
        ..execute(
          "INSERT INTO specs (id, workspace_id, code, title, path, status) "
          "VALUES (1, 1, 'SPEC-001', 'Grupos', 'specs/SPEC-001-grupos.md', "
          "'approved')",
        );
      final db = AppDatabase(schema.newConnection());
      final row = await db.select(db.specs).getSingle();
      expect(row.code, 'SPEC-001');
      expect(row.status, SpecStatus.approved);
      expect(row.originConversationId, equals(null));
      expect(row.originAnswer, equals(null));
      expect(row.originItem, equals(null));
      expect(row.originAlias, equals(null));
      expect(row.originTitle, equals(null));
      // The Bandeja is for new specs: the ones on the Quadro stay there.
      expect(row.inTray, isFalse);
      await db.close();
    },
  );

  test('v24 → v25 keeps every spec as a spec and no conversation on a '
      'VIBE', () async {
    final schema = await verifier.schemaAt(24);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path, status) "
        "VALUES (1, 1, 'SPEC-001', 'Grupos', 'specs/SPEC-001-grupos.md', "
        "'approved')",
      )
      ..execute(
        "INSERT INTO conversations (id, workspace_id, title, model) "
        "VALUES (1, 1, 'Oi', 'inherit')",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.specs).getSingle();
    expect(row.code, 'SPEC-001');
    expect(row.kind, SpecKind.spec);
    final conv = await db.select(db.conversations).getSingle();
    expect(conv.specId, equals(null));
    await db.close();
  });

  test('v25 → v26 (SPEC-050 P1) keeps the comments of the specs '
      'and takes those of a PR without spec, by session', () async {
    final schema = await verifier.schemaAt(25);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-001', 'x', 'specs/x.md')",
      )
      ..execute(
        "INSERT INTO sessions (id, workspace_id, worktree_path, branch, "
        "status, model, started_at) "
        "VALUES ('s1', 1, '/wt', 'feat/x', 'completed', 'sonnet', 0)",
      )
      ..execute(
        "INSERT INTO review_comments (spec_id, round, author, body, "
        "external_id, path, line) "
        "VALUES (1, 1, 'pr', '@ana: renomeie', 'github:9', 'a.dart', 3)",
      )
      ..execute(
        "INSERT INTO review_comments (spec_id, round, author, body) "
        "VALUES (1, 2, 'humano', 'Ajustes pedidos.')",
      );
    final db = AppDatabase(schema.newConnection());
    final rows = await (db.select(
      db.reviewComments,
    )..orderBy([(c) => OrderingTerm.asc(c.id)])).get();
    expect(rows.map((r) => (r.specId, r.sessionId, r.author, r.round)), [
      (1, null, 'pr', 1),
      (1, null, 'humano', 2),
    ]);
    expect(rows.first.externalId, 'github:9');
    expect(rows.first.path, 'a.dart');
    // A comment of the session, with no spec; the external id is unique by
    // session, so reading the PR again never duplicates it.
    final repo = ReviewCommentsRepo(db);
    final row = ReviewCommentsCompanion.insert(
      sessionId: const Value('s1'),
      round: 1,
      author: 'pr',
      body: '@ana: renomeie',
      externalId: const Value('github:9'),
    );
    await repo.insertExternal(row);
    await repo.insertExternal(row);
    final mine = await repo.bySession('s1');
    expect(mine, hasLength(1));
    expect(mine.single.specId, equals(null));
    expect(await repo.bySpec(1), hasLength(2));
    await db.close();
  });
  test('v26 → v27 (SPEC-052) keeps the specs, none created by the agent, and '
      'no notes', () async {
    final schema = await verifier.schemaAt(26);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path, status) "
        "VALUES (1, 1, 'SPEC-001', 'Grupos', 'specs/SPEC-001-grupos.md', "
        "'approved')",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.specs).getSingle();
    expect(row.code, 'SPEC-001');
    expect(row.status, SpecStatus.approved);
    expect(row.agentSession, equals(null));
    expect(await db.select(db.specNotes).get(), isEmpty);
    await db
        .into(db.specNotes)
        .insert(
          SpecNotesCompanion.insert(specId: 1, note: 'Comecei pela tabela.'),
        );
    expect(
      (await db.select(db.specNotes).getSingle()).note,
      'Comecei pela tabela.',
    );
    await db.close();
  });

  // SPEC-074: provisional number; whoever integrates last renumbers it.
  test(
    'v27 → v28 (SPEC-074) keeps the specs, none linked to an issue yet',
    () async {
      final schema = await verifier.schemaAt(27);
      schema.rawDatabase
        ..execute(
          "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
        )
        ..execute(
          "INSERT INTO specs (id, workspace_id, code, title, path, status) "
          "VALUES (1, 1, 'SPEC-023', 'Pix', 'specs/SPEC-023-pix.md', "
          "'approved')",
        );
      final db = AppDatabase(schema.newConnection());
      final row = await db.select(db.specs).getSingle();
      expect(row.code, 'SPEC-023');
      expect(row.status, SpecStatus.approved);
      expect(row.issueNumber, equals(null));
      expect(row.issueState, equals(null));
      expect(row.issueImportedAt, equals(null));
      expect(row.issueCommentPending, isFalse);
      await (db.update(db.specs)..where((s) => s.id.equals(1))).write(
        const SpecsCompanion(
          issueNumber: Value(226),
          issueState: Value(IssueState.closed),
          issueClosedBy: Value('PR #250'),
        ),
      );
      final linked = await db.select(db.specs).getSingle();
      expect(linked.issueNumber, 226);
      expect(linked.issueState, IssueState.closed);
      await db.close();
    },
  );

  test('v28 → v29 (SPEC-078) creates the snippets of a workspace', () async {
    final schema = await verifier.schemaAt(28);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db
        .into(db.snippets)
        .insert(
          SnippetsCompanion.insert(
            workspaceId: 1,
            name: 'Atrasados',
            nameKey: 'atrasados',
            body: 'select 1;',
            bodyHash: 'h',
          ),
        );
    final row = await db.select(db.snippets).getSingle();
    expect(row.uses, 0);
    expect(row.lastUsedAt, equals(null));
    expect(row.description, '');
    await db.close();
  });

  test('v29 → v30 (SPEC-080) creates the journal of a workspace', () async {
    final schema = await verifier.schemaAt(29);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db
        .into(db.activityEvents)
        .insert(
          ActivityEventsCompanion.insert(
            workspaceId: 1,
            kind: 'gate',
            outcome: 'failed',
            title: 'SPEC-077',
            groupKey: 'spec:1',
            at: DateTime(2026, 11, 16),
          ),
        );
    final row = await db.select(db.activityEvents).getSingle();
    expect(row.seed, equals(null));
    expect(row.detail, '');
    await db.close();
  });
  test('v30 → v31 (SPEC-081) creates the usage entries, nothing else '
      'changes', () async {
    final schema = await verifier.schemaAt(30);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db
        .into(db.usageEntries)
        .insert(
          UsageEntriesCompanion.insert(
            workspaceId: const Value(1),
            source: UsageSource.etapa,
            at: DateTime(2026, 11, 17),
          ),
        );
    final row = await db.select(db.usageEntries).getSingle();
    expect(row.tokensIn, 0);
    expect(row.costUsd, 0);
    expect(row.weekPct, equals(null));
    expect(row.estimated, isFalse);
    expect(
      (await db.select(db.workspaces).getSingle()).name,
      'r',
      reason: 'the workspaces are kept',
    );
    await db.close();
  });
  test(
    'v31 → v32 (SPEC-084) creates the restore points of a session',
    () async {
      final schema = await verifier.schemaAt(31);
      schema.rawDatabase.execute(
        "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
      );
      final db = AppDatabase(schema.newConnection());
      await db
          .into(db.restorePoints)
          .insert(
            RestorePointsCompanion.insert(
              workspaceId: 1,
              worktreePath: '/r',
              turn: 1,
              startedAt: DateTime(2026, 11, 17, 14, 2),
              startHead: 'a' * 40,
              startSha: 'b' * 40,
            ),
          );
      final row = await db.select(db.restorePoints).getSingle();
      expect(row.state, 'ativo');
      expect(row.largeFiles, '[]');
      expect(row.endSha, equals(null));
      await db.close();
    },
  );
  test('v32 → v33 (SPEC-085) creates the secret waivers', () async {
    final schema = await verifier.schemaAt(32);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db
        .into(db.secretWaivers)
        .insert(
          SecretWaiversCompanion.insert(
            workspaceId: 1,
            rule: 'env-file',
            path: '.env',
            fingerprint: 'f',
            scope: 'arquivo',
            reason: 'arquivo local de teste',
            origin: 'sessao:s1',
          ),
        );
    final row = await db.select(db.secretWaivers).getSingle();
    expect(row.scope, 'arquivo');
    await db.close();
  });
  test(
    'v33 → v35 (SPEC-096 R16): sessions get parentSessionId, null for '
    'the old ones; a fork points to its parent and loses it with set null',
    () async {
      final schema = await verifier.schemaAt(33);
      schema.rawDatabase.execute(
        "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
      );
      schema.rawDatabase.execute(
        'INSERT INTO sessions (id, workspace_id, worktree_path, branch, model) '
        "VALUES ('pai', 1, '/r', 'main', 'gpt')",
      );
      final db = AppDatabase(schema.newConnection());
      final old = await (db.select(
        db.sessions,
      )..where((s) => s.id.equals('pai'))).getSingle();
      expect(old.parentSessionId, equals(null));
      await db
          .into(db.sessions)
          .insert(
            SessionsCompanion.insert(
              id: 'filho',
              workspaceId: 1,
              worktreePath: '/wt',
              branch: 'b',
              model: 'gpt',
              parentSessionId: const Value('pai'),
            ),
          );
      final child = await (db.select(
        db.sessions,
      )..where((s) => s.id.equals('filho'))).getSingle();
      expect(child.parentSessionId, 'pai');
      await (db.delete(db.sessions)..where((s) => s.id.equals('pai'))).go();
      final orphan = await (db.select(
        db.sessions,
      )..where((s) => s.id.equals('filho'))).getSingle();
      expect(orphan.parentSessionId, equals(null));
      await db.close();
    },
  );
  test('v35 → v36 (SPEC-102 R9, P3): review_comments get provider and '
      'model, null for the rounds of before', () async {
    final schema = await verifier.schemaAt(35);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO sessions (id, workspace_id, worktree_path, branch, "
        "model) VALUES ('s', 1, '/r', 'main', 'haiku')",
      )
      ..execute(
        'INSERT INTO review_comments (session_id, round, author, body, '
        "verdict) VALUES ('s', 1, 'revisor', 'Ok.', 'aprovar')",
      );
    final db = AppDatabase(schema.newConnection());
    final old = await db.select(db.reviewComments).getSingle();
    expect(old.provider, equals(null));
    expect(old.model, equals(null));
    await db
        .into(db.reviewComments)
        .insert(
          ReviewCommentsCompanion.insert(
            sessionId: const Value('s'),
            round: 2,
            author: 'revisor',
            body: 'Correções pedidas.',
            verdict: const Value('corrigir'),
            provider: const Value('codex'),
            model: const Value('gpt-6.1-terra'),
          ),
        );
    final rows = await db.select(db.reviewComments).get();
    expect(rows.map((r) => (r.round, r.provider, r.model)), [
      (1, null, null),
      (2, 'codex', 'gpt-6.1-terra'),
    ]);
    await db.close();
  });
  test('v33 → v34 (SPEC-097) marks the old turns as Claude\'s', () async {
    final schema = await verifier.schemaAt(33);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        'INSERT INTO usage_entries (workspace_id, source, at, tokens_in, '
        "tokens_out, cost_usd) VALUES (1, 'etapa', 1795224676, 10, 5, 4.2)",
      );
    final db = AppDatabase(schema.newConnection());
    final row = await db.select(db.usageEntries).getSingle();
    expect(row.provider, 'claude');
    expect(row.tokensReasoning, 0);
    expect(row.costUsd, 4.2, reason: 'the cost of before stays');
    await db.close();
  });
  test('v36 → v37 (SPEC-112 R4): debt_links is created empty, with the '
      'unique code per repository', () async {
    final schema = await verifier.schemaAt(36);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-031', 'x', 'specs/x.md')",
      );
    final db = AppDatabase(schema.newConnection());
    expect(await db.select(db.debtLinks).get(), isEmpty);
    await db
        .into(db.debtLinks)
        .insert(
          DebtLinksCompanion.insert(
            repoRoot: '/r',
            kind: 'debito',
            code: const Value('DT-09'),
            originSpecId: const Value(1),
            originQuestion: const Value('Q5'),
          ),
        );
    await expectLater(
      db
          .into(db.debtLinks)
          .insert(
            DebtLinksCompanion.insert(
              repoRoot: '/r',
              kind: 'debito',
              code: const Value('DT-09'),
            ),
          ),
      throwsA(anything),
    );
    final row = await db.select(db.debtLinks).getSingle();
    expect(
      (row.code, row.originSpecId, row.originQuestion),
      ('DT-09', 1, 'Q5'),
    );
    await db.close();
  });
  test('v37 → v38 (SPEC-109 P1): the plans and attempts of before are the '
      "Claude Code's, with nothing lost", () async {
    final schema = await verifier.schemaAt(37);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-073', 'x', 'specs/x.md')",
      )
      ..execute(
        'INSERT INTO spec_steps (spec_id, step, status, gate_attempts, kind, '
        'plan_model, plan_effort, escalations, user_picked) VALUES '
        "(1, 'R1', 'done', 1, 'altoRisco', 'opus', 'high', 1, 1)",
      )
      ..execute(
        'INSERT INTO step_runs (spec_id, step, kind, model, effort, result, '
        "cost_usd) VALUES (1, 'R1', 'altoRisco', 'opus', 'high', 'passed', 4.2)",
      );
    final db = AppDatabase(schema.newConnection());
    final step = await db.select(db.specSteps).getSingle();
    expect(step.planProvider, null, reason: 'null = the Claude Code');
    expect(
      (step.status, step.kind, step.planModel, step.planEffort),
      (StepStatus.done, 'altoRisco', 'opus', 'high'),
    );
    expect((step.escalations, step.userPicked), (1, true));
    final run = await db.select(db.stepRuns).getSingle();
    expect(
      (run.provider, run.tokensIn, run.tokensOut, run.diverted),
      ('claude', null, null, null),
    );
    expect((run.model, run.costUsd), ('opus', 4.2));
    // What the app makes of it: a plan on the Claude Code.
    expect(
      stepRunPlan('R1', [step], const OrchestratorPrefs({}))?.rule,
      const StepRule('opus', 'high'),
    );
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle())
          .data
          .values
          .single,
      appSchemaVersion,
    );
    await db.close();
  });
  test('v38 → v39 (SPEC-113 R18): instruction_interviews is created empty, '
      'one per workspace, and goes with the workspace', () async {
    final schema = await verifier.schemaAt(38);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db.customStatement('PRAGMA foreign_keys = ON');
    expect(await db.select(db.instructionInterviews).get(), isEmpty);
    final repo = InstructionInterviewsRepo(db);
    await repo.start(1, provider: 'codex', data: '{"rounds":[]}');
    await repo.update(
      1,
      const InstructionInterviewsCompanion(
        threadId: Value('th-1'),
        filesHash: Value('abc'),
        model: Value('gpt-test'),
      ),
    );
    // Starting again replaces it: one interview per workspace.
    await repo.start(1, provider: 'claude');
    final row = await db.select(db.instructionInterviews).getSingle();
    expect((row.provider, row.threadId, row.tokens), ('claude', null, 0));
    await (db.delete(db.workspaces)..where((w) => w.id.equals(1))).go();
    expect(await db.select(db.instructionInterviews).get(), isEmpty);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle())
          .data
          .values
          .single,
      appSchemaVersion,
    );
    await db.close();
  });
  test(
    'v39 → v40 (SPEC-115 R5): approach_critiques is created empty, '
    'one row per gate item, and goes with the workspace and the spec',
    () async {
      final schema = await verifier.schemaAt(39);
      schema.rawDatabase
        ..execute(
          "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
        )
        ..execute(
          "INSERT INTO specs (id, workspace_id, code, title, path) "
          "VALUES (1, 1, 'SPEC-031', 'x', 'specs/x.md')",
        );
      final db = AppDatabase(schema.newConnection());
      await db.customStatement('PRAGMA foreign_keys = ON');
      expect(await db.select(db.approachCritiques).get(), isEmpty);
      final repo = ApproachCritiquesRepo(db);
      Future<ApproachCritiqueRow> save(String hash, {int? specId = 1}) =>
          repo.save(
            workspaceId: 1,
            specId: specId,
            gate: 'stepDecision',
            itemKey: 'R3',
            inputHash: hash,
            data: '{"overall":"x","options":[]}',
            provider: 'claude',
            model: 'sonnet',
            tokens: 2400,
          );
      final first = await save('h1');
      expect((first.tokens, first.model, first.specId), (2400, 'sonnet', 1));
      // "Criticar de novo": replaces the row of the item, keeps createdAt.
      final second = await save('h2');
      expect(second.createdAt, first.createdAt);
      expect(await db.select(db.approachCritiques).get(), hasLength(1));
      expect(
        await repo.byHash(
          workspaceId: 1,
          specId: 1,
          gate: 'stepDecision',
          itemKey: 'R3',
          inputHash: 'h1',
        ),
        isNull,
      );
      expect(
        (await repo.byHash(
          workspaceId: 1,
          specId: 1,
          gate: 'stepDecision',
          itemKey: 'R3',
          inputHash: 'h2',
        ))?.id,
        second.id,
      );
      // Before the spec exists (mini planejamento): a separate row.
      await save('h3', specId: null);
      expect(await db.select(db.approachCritiques).get(), hasLength(2));
      await (db.delete(db.specs)..where((s) => s.id.equals(1))).go();
      expect(await db.select(db.approachCritiques).get(), hasLength(1));
      await (db.delete(db.workspaces)..where((w) => w.id.equals(1))).go();
      expect(await db.select(db.approachCritiques).get(), isEmpty);
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        appSchemaVersion,
      );
      await db.close();
    },
  );
  test('v40 → v41 (SPEC-117 P1): the bug finder tables are created empty and '
      'go with the workspace', () async {
    final schema = await verifier.schemaAt(40);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    await db.customStatement('PRAGMA foreign_keys = ON');
    expect(await db.select(db.bugScans).get(), isEmpty);
    expect(await db.select(db.bugFindings).get(), isEmpty);
    expect(await db.select(db.bugSuspicions).get(), isEmpty);
    final store = DriftBugStore(db);
    await store.ready;
    final id = await store.createScan(
      1,
      const BugScanRequest(
        scope: BugScope.folder('lib'),
        focuses: [BugFocus.logic],
      ),
    );
    await store.insertFinding(
      BugFinding(
        scanId: id,
        fingerprint: 'fp',
        title: 't',
        focus: BugFocus.logic,
        file: 'lib/a.dart',
        startLine: 1,
        endLine: 1,
        snippet: '',
        snippetStart: 1,
        whatHappens: '',
        howToReproduce: const [],
        severity: BugSeverity.low,
        confidence: BugConfidence.low,
        foundAt: DateTime(2026),
      ),
      1,
    );
    await store.insertSuspicions(id, const [
      BugSuspicion(
        title: 's',
        focus: BugFocus.logic,
        file: 'lib/a.dart',
        line: 1,
        refutedBecause: 'r',
      ),
    ]);
    expect((await store.scan(id))!.request.scope, const BugScope.folder('lib'));
    expect(await store.findings(id), hasLength(1));
    await (db.delete(db.workspaces)..where((w) => w.id.equals(1))).go();
    expect(await db.select(db.bugScans).get(), isEmpty);
    expect(await db.select(db.bugFindings).get(), isEmpty);
    expect(await db.select(db.bugSuspicions).get(), isEmpty);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle())
          .data
          .values
          .single,
      appSchemaVersion,
    );
    await db.close();
  });
  test('v41 → v42 (SPEC-119 R9, R12): step_runs and spec_steps gain the '
      'gate policy columns; the rows of before keep them empty', () async {
    final schema = await verifier.schemaAt(41);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-001', 'x', 'specs/x.md')",
      )
      ..execute(
        "INSERT INTO spec_steps (spec_id, step, status) "
        "VALUES (1, 'R1', 'done')",
      )
      ..execute(
        "INSERT INTO step_runs (spec_id, step, model, result, created_at) "
        "VALUES (1, 'R1', 'opus', 'failed', 0)",
      );
    final db = AppDatabase(schema.newConnection());
    final run = await db.select(db.stepRuns).getSingle();
    expect(run.result, StepRunResult.failed);
    expect(
      (run.reaction, run.gateCheck, run.fingerprint, run.attemptTokens),
      (null, null, null, null),
    );
    expect(run.endedAt, isNull);
    final step = await db.select(db.specSteps).getSingle();
    expect((step.waived, step.waivedAck), (null, false));
    // The new results are stored by name, next to the old ones.
    await db
        .into(db.stepRuns)
        .insert(
          StepRunsCompanion.insert(
            specId: 1,
            step: 'R1',
            model: 'opus',
            result: StepRunResult.retried,
            reaction: const Value('corrigir'),
          ),
        );
    final rows = await db.select(db.stepRuns).get();
    expect(rows.map((r) => r.result), [
      StepRunResult.failed,
      StepRunResult.retried,
    ]);
    await db.close();
  });

  test('v42 → v43 (SPEC-121 D4, D6): run_contexts is created, step_runs '
      'gains context_id; a record goes away with its session', () async {
    final schema = await verifier.schemaAt(42);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-001', 'x', 'specs/x.md')",
      )
      ..execute(
        "INSERT INTO step_runs (spec_id, step, model, result, created_at) "
        "VALUES (1, 'R1', 'opus', 'failed', 0)",
      )
      ..execute(
        "INSERT INTO sessions (id, workspace_id, worktree_path, branch, model) "
        "VALUES ('s1', 1, '/r', 'main', 'opus')",
      );
    final db = AppDatabase(schema.newConnection());
    final run = await db.select(db.stepRuns).getSingle();
    expect(run.contextId, isNull);
    final repo = RunContextsRepo(db);
    final ctx = RunContext(
      at: DateTime.utc(2026, 12, 10),
      items: const [
        RunContextItem(
          group: RunContextGroup.execution,
          key: RunExecKeys.model,
          label: 'modelo',
          summary: 'opus',
        ),
      ],
    );
    final id = await repo.save(ctx, sessionId: 's1', eventSeq: 3);
    await repo.linkStepRun(run.id, id);
    expect((await repo.byStepRun(run.id))!.context.hash, ctx.hash);
    expect((await repo.bySession('s1')).single.eventSeq, 3);
    await db.customStatement("DELETE FROM sessions WHERE id = 's1'");
    expect(await repo.byId(id), isNull);
    expect((await db.select(db.stepRuns).getSingle()).contextId, isNull);
    await db.close();
  });

  test('v43 → v44 (SPEC-118 R11): permission_rules is created empty; the '
      'settings in app_settings stay; a rule is saved and undone', () async {
    final schema = await verifier.schemaAt(43);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO app_settings (key, value) VALUES "
        "('permissoes.perfil', '{\"perfil\":\"livre\",\"ajustes\":{}}')",
      );
    final db = AppDatabase(schema.newConnection());
    expect(await db.select(db.permissionRules).get(), isEmpty);
    final store = DbPermissionRulesStore(db);
    expect((await store.loadSettings()).profile, PermissionProfile.livre);
    final rule = await store.addRule(
      AppPermissionRule(
        projectPath: '/r',
        pattern: 'flutter build apk*',
        createdAt: DateTime(2026, 12, 10, 9, 31),
        where: 'SPEC-031',
        before: 'ASK (Comando sem categoria)',
      ),
    );
    expect((await store.rulesFor('/r')).single, rule);
    await store.removeRule(rule.id!);
    expect(await store.rulesFor('/r'), isEmpty);
    await db.close();
  });

  test('v44 → v45 (SPEC-126 R11): permission_decisions is created empty; a '
      'decision is kept and goes away with its session', () async {
    final schema = await verifier.schemaAt(44);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        'INSERT INTO sessions (id, workspace_id, worktree_path, branch, '
        "model) VALUES ('s1', 1, '/r', 'main', 'sonnet')",
      );
    final db = AppDatabase(schema.newConnection());
    expect(await db.select(db.permissionDecisions).get(), isEmpty);
    final repo = PermissionDecisionsRepo(db);
    await repo.add(
      PermissionLogEntry(
        sessionId: 's1',
        sessionTitle: 'SPEC-031 · Pagamento com Stripe',
        projectPath: '/r',
        toolUseId: 'toolu_1',
        tool: 'Bash',
        command: 'flutter pub get',
        categoryId: 'instalar-dependencias',
        level: PermissionLevel.checked,
        decidedBy: DecidedBy.checker,
        outcome: DecisionOutcome.released,
        tokens: 1200,
        at: DateTime(2026, 12, 12, 10, 3),
      ),
    );
    final e = (await repo.recent()).single;
    expect(e.conferred, isTrue);
    expect(e.tokens, 1200);
    await (db.delete(db.sessions)..where((s) => s.id.equals('s1'))).go();
    expect(await repo.recent(), isEmpty);
    await db.close();
  });

  test('v45 → v46 (SPEC-124 R11): spec_duels gets verdict, null on the '
      'duels of before; a verdict is saved and read back', () async {
    final schema = await verifier.schemaAt(45);
    schema.rawDatabase
      ..execute("INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')")
      ..execute(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-131', 'Cupons', 'specs/c.md')",
      )
      ..execute(
        "INSERT INTO spec_duels (id, spec_id, steps, base_sha, worktree_a, "
        "worktree_b, branch_a, branch_b, state, created_at) VALUES "
        "(1, 1, 'R3', '4f2a9c1', '/wa', '/wb', 'ba', 'bb', 'pronto', 0)",
      );
    final db = AppDatabase(schema.newConnection());
    final repo = SpecDuelsRepo(db);
    final before = (await repo.getById(1))!;
    expect(before.verdict, isNull);
    expect(before.steps, 'R3');
    await repo.setVerdict(1, '{"call":"A"}');
    expect((await repo.getById(1))!.verdict, '{"call":"A"}');
    await db.close();
  });

  test('v46 → v47 (SPEC-123 R10, R11): need_snoozes is created empty and '
      'keeps a snooze and a dismissal', () async {
    final schema = await verifier.schemaAt(46);
    schema.rawDatabase.execute(
      "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
    );
    final db = AppDatabase(schema.newConnection());
    final repo = NeedSnoozesRepo(db);
    expect(await repo.all(), isEmpty);
    final at = DateTime(2026, 12, 12, 16, 10);
    await repo.put(
      NeedSnoozeRow(
        needKey: 'questions:9',
        until: DateTime(2026, 12, 13, 9),
        mode: 'tomorrow',
        stamp: 'q1,q2',
        ref: 'SPEC-009',
        title: 'Atalhos de teclado',
        workspaceId: 1,
        createdAt: at,
      ),
    );
    await repo.put(
      NeedSnoozeRow(
        needKey: 'debt:7',
        dismissedAt: at,
        reason: 'a sugestão foi recusada em Débitos e decisões',
        stamp: '',
        ref: 'DT sugerido',
        title: 'Parser sem testes de precedência',
        createdAt: at,
      ),
    );
    expect((await repo.byKey('questions:9'))!.until, DateTime(2026, 12, 13, 9));
    expect((await repo.byKey('debt:7'))!.dismissedAt, at);
    await repo.remove('debt:7');
    expect((await repo.all()).map((r) => r.needKey), ['questions:9']);
    await db.close();
  });
}
