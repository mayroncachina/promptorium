import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/data/repos/run_contexts_repo.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/context/run_context_collector.dart';
import 'package:promptorium/features/context/run_context_diff.dart';

RunContextItem file(
  String key, {
  String sha = 'a3f9e1',
  int lines = 212,
  String? blob,
  Map<String, String> attrs = const {},
  RunContextEvidence evidence = RunContextEvidence.planned,
}) => RunContextItem(
  group: RunContextGroup.instructions,
  key: key,
  label: key,
  path: key,
  lines: lines,
  size: lines * 40,
  sha256: sha,
  blob: blob,
  attrs: attrs,
  evidence: evidence,
);

RunContextItem exec(String key, String value, [String? label]) =>
    RunContextItem(
      group: RunContextGroup.execution,
      key: key,
      label: label ?? key,
      summary: value,
    );

RunContextItem skill(String name, {bool on = true, String sha = 'k1'}) =>
    RunContextItem(
      group: RunContextGroup.skills,
      key: name,
      label: name,
      sha256: sha,
      attrs: {
        RunContextAttrs.origin: 'projeto',
        RunContextAttrs.enabled: on ? 'sim' : 'nao',
      },
    );

RunContextItem spec({String head = 'c1', String sha = 's1'}) => RunContextItem(
  group: RunContextGroup.spec,
  key: 'docs/specs/SPEC-140.md',
  label: 'SPEC-140.md',
  path: 'docs/specs/SPEC-140.md',
  sha256: sha,
  lines: 90,
  attrs: {RunContextAttrs.head: head},
);

RunContext ctx(List<RunContextItem> items, [int day = 9]) =>
    RunContext(items: items, at: DateTime.utc(2026, 12, day, 16, 20));

void main() {
  group('diffRunContexts', () {
    test('iguais: sem mudança, mesmo com hora, HEAD e prova diferentes', () {
      final a = ctx([
        file('AGENTS.md'),
        spec(head: 'c1'),
        exec(RunExecKeys.model, 'opus', 'modelo'),
      ]);
      final b = ctx([
        file('AGENTS.md', evidence: RunContextEvidence.loaded),
        spec(head: 'c2'),
        exec(RunExecKeys.model, 'opus', 'modelo'),
      ], 10);
      final d = diffRunContexts(a, b);
      expect(d.isEmpty, isTrue);
      expect(d.unchanged, hasLength(3));
      expect(d.summaryLine(), isNull);
      expect(d.unchangedGroups, [
        RunContextGroup.instructions,
        RunContextGroup.spec,
        RunContextGroup.execution,
      ]);
    });

    test('hash e linhas mudaram: texto curto e Ver diff', () {
      final d = diffRunContexts(
        ctx([file('AGENTS.md', sha: 'a3f9e1', lines: 212)]),
        ctx([file('AGENTS.md', sha: '71c2b0', lines: 180)]),
      );
      final c = d.changes.single;
      expect(c.kind, RunContextChangeKind.changed);
      expect(c.text, 'AGENTS.md: a3f9… → 71c2…, 212 → 180 linhas');
      expect(c.contentChanged, isTrue);
      expect(c.canShowFileDiff, isTrue);
      expect(d.summaryLine(), 'AGENTS.md');
    });

    test('item novo e item removido', () {
      final d = diffRunContexts(
        ctx([skill('flutter-dev'), file('AGENTS.md')]),
        ctx([file('AGENTS.md'), file('lib/AGENTS.md')]),
      );
      expect(d.changes.map((c) => (c.kind, c.key)), [
        (RunContextChangeKind.added, 'lib/AGENTS.md'),
        (RunContextChangeKind.removed, 'flutter-dev'),
      ]);
      expect(d.changes.first.text, 'lib/AGENTS.md: nova');
      expect(d.changes.last.text, 'flutter-dev: saiu');
      expect(d.byGroup.keys, [
        RunContextGroup.instructions,
        RunContextGroup.skills,
      ]);
      expect(d.summaryLine(), 'lib/AGENTS.md, flutter-dev saiu');
    });

    test('metadado mudou: skill desligada e modelo', () {
      final d = diffRunContexts(
        ctx([
          skill('flutter-dev'),
          exec(RunExecKeys.model, 'opus', 'modelo'),
          exec(RunExecKeys.effectiveModel, 'opus', 'modelo efetivo'),
        ]),
        ctx([
          skill('flutter-dev', on: false),
          exec(RunExecKeys.model, 'sonnet', 'modelo'),
          exec(RunExecKeys.effectiveModel, 'sonnet', 'modelo efetivo'),
        ]),
      );
      expect(d.changes, hasLength(3));
      expect(
        d.changes.firstWhere((c) => c.key == 'flutter-dev').text,
        'flutter-dev: desligada',
      );
      expect(
        d.changes.firstWhere((c) => c.key == RunExecKeys.model).text,
        'modelo: opus → sonnet',
      );
      // The effective model would repeat the requested one.
      expect(d.summaryLine(), 'flutter-dev desligada, modelo (opus → sonnet)');
    });

    test('o exemplo da spec: AGENTS.md, skill e modelo', () {
      final d = diffRunContexts(
        ctx([
          file('AGENTS.md', sha: 'a3f9e1', lines: 212),
          skill('flutter-dev'),
          exec(RunExecKeys.model, 'opus', 'modelo'),
          spec(),
        ]),
        ctx([
          file('AGENTS.md', sha: '71c2b0', lines: 180),
          exec(RunExecKeys.model, 'sonnet', 'modelo'),
          spec(head: 'c9'),
        ]),
      );
      expect(
        d.summaryLine(),
        'AGENTS.md, flutter-dev saiu, modelo (opus → sonnet)',
      );
      expect(d.unchangedGroups, [RunContextGroup.spec]);
    });

    test('resumo corta depois de max', () {
      final d = diffRunContexts(
        ctx([]),
        ctx([for (var i = 0; i < 6; i++) file('A$i.md')]),
      );
      expect(d.summaryLine(max: 2), 'A0.md, A1.md e mais 4');
    });
  });

  group('runContextFileDiff (R13)', () {
    late Directory dir;
    late GitService git;
    late String v1;
    late String v2;

    Future<String> sh(List<String> args) async {
      final r = await Process.run('git', ['-C', dir.path, ...args]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return '${r.stdout}'.trim();
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('rcdiff');
      await sh(['init', '-q']);
      await sh(['config', 'core.autocrlf', 'false']);
      final f = File('${dir.path}/AGENTS.md');
      await f.writeAsString(
        'rode flutter analyze antes de commitar\nuse logs\n',
      );
      v1 = await sh(['hash-object', '-w', 'AGENTS.md']);
      await f.writeAsString('use logs\n');
      v2 = await sh(['hash-object', '-w', 'AGENTS.md']);
      git = GitService(dir.path);
    });

    tearDown(() => dir.delete(recursive: true));

    test('dois blobs: o git diff', () async {
      final r = await runContextFileDiff(
        git,
        before: file('AGENTS.md', blob: v1),
        after: file('AGENTS.md', blob: v2),
      );
      expect(r, isA<RunContextFileDiffText>());
      expect(
        (r as RunContextFileDiffText).text,
        contains('-rode flutter analyze antes de commitar'),
      );
    });

    test('arquivo novo: o conteúdo inteiro como adicionado', () async {
      final r = await runContextFileDiff(
        git,
        after: file('AGENTS.md', blob: v2),
      );
      final text = (r as RunContextFileDiffText).text;
      expect(text, contains('--- /dev/null'));
      expect(text, contains('+use logs'));
    });

    test('sem blob: só o hash ficou registrado', () async {
      final r = await runContextFileDiff(
        git,
        before: file('AGENTS.md', blob: v1),
        after: file('AGENTS.md'),
      );
      expect(
        (r as RunContextFileDiffHashOnly).reason,
        RunContextDiffReasons.noBlob,
      );
    });

    test('blob que sumiu do repositório', () async {
      final r = await runContextFileDiff(
        git,
        before: file('AGENTS.md', blob: 'deadbeef' * 5),
        after: file('AGENTS.md', blob: v2),
      );
      expect(
        (r as RunContextFileDiffHashOnly).reason,
        RunContextDiffReasons.missingBlob,
      );
    });
  });

  group('runContextSinceLast (R12, R14)', () {
    late AppDatabase db;
    late RunContextsRepo repo;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = RunContextsRepo(db);
      await db.customStatement(
        "INSERT INTO workspaces (id, path, name) VALUES (1, '/r', 'r')",
      );
      await db.customStatement(
        "INSERT INTO specs (id, workspace_id, code, title, path) "
        "VALUES (1, 1, 'SPEC-140', 'x', 'specs/x.md')",
      );
    });

    tearDown(() => db.close());

    Future<void> attempt(RunContext c) async {
      final run = await db
          .into(db.stepRuns)
          .insert(
            StepRunsCompanion.insert(
              specId: 1,
              step: 'R3',
              model: 'opus',
              result: StepRunResult.failed,
            ),
          );
      await repo.linkStepRun(run, await repo.save(c));
    }

    const input = RunContextInput(root: '/r', provider: 'claude', model: 'x');

    test('compara a última tentativa com o contexto de agora', () async {
      await attempt(ctx([exec(RunExecKeys.model, 'haiku', 'modelo')], 8));
      await attempt(
        ctx([
          file('AGENTS.md', sha: 'a3f9e1', lines: 212),
          exec(RunExecKeys.model, 'sonnet', 'modelo'),
        ]),
      );
      final r = await runContextSinceLast(
        repo: repo,
        specId: 1,
        step: 'R3',
        inputFor: (_, _) async => input,
        collect: (_) async => ctx([
          file('AGENTS.md', sha: '71c2b0', lines: 180),
          exec(RunExecKeys.model, 'opus', 'modelo'),
        ], 10),
      );
      expect(r!.line, 'AGENTS.md, modelo (sonnet → opus)');
      expect(r.last.context.exec(RunExecKeys.model), 'sonnet');
    });

    test('nada mudou: sem linha', () async {
      final c = ctx([file('AGENTS.md')]);
      await attempt(c);
      final r = await runContextSinceLast(
        repo: repo,
        specId: 1,
        step: 'R3',
        inputFor: (_, _) async => input,
        collect: (_) async => c,
      );
      expect(r!.line, isNull);
    });

    test('sem registro, sem entrada ou falha: null', () async {
      Future<RunContextSinceLast?> run({
        RunContextInputFor? inputFor,
        RunContextCollect? collect,
      }) => runContextSinceLast(
        repo: repo,
        specId: 1,
        step: 'R3',
        inputFor: inputFor ?? (_, _) async => input,
        collect: collect ?? (_) async => ctx([]),
      );
      expect(await run(), isNull);
      await attempt(ctx([file('AGENTS.md')]));
      expect(await run(inputFor: (_, _) async => null), isNull);
      expect(await run(collect: (_) async => throw StateError('x')), isNull);
    });
  });
}
