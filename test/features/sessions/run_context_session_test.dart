import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/agent_event.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/run_contexts_repo.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/context/run_context_collector.dart';
import 'package:promptorium/features/sessions/run_context_capture.dart';
import 'package:promptorium/features/sessions/session_manager.dart';

import '../../core/git/git_test_utils.dart';
import '../../helpers/test_db.dart';
import 'session_test_utils.dart';
import '../../helpers/temp_dir.dart';

String init({
  String model = 'claude-sonnet-5-5',
  List<Map<String, String>> mcp = const [],
  List<String> skills = const [],
}) => jsonEncode({
  'type': 'system',
  'subtype': 'init',
  'session_id': 'sid',
  'model': model,
  'tools': <String>[],
  'mcp_servers': mcp,
  'skills': skills,
  'claude_code_version': '2.9.1',
});

/// Waits (real time) until [id] has [n] records: the record is saved
/// beside the start, never waited for.
Future<List<SavedRunContext>> recordsOf(
  RunContextsRepo repo,
  String id,
  int n,
) async {
  for (var i = 0; i < 1000; i++) {
    final saved = await repo.bySession(id);
    if (saved.length >= n) return saved;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return repo.bySession(id);
}

void main() {
  late Directory tmp;
  late String repo;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('promptorium-runctx-');
    repo = await createRepo(tmp);
    File('$repo/AGENTS.md').writeAsStringSync('# Regras\nrode os testes\n');
    await Process.run('git', ['-C', repo, 'add', 'AGENTS.md']);
    await Process.run('git', [
      '-C',
      repo,
      '-c',
      'user.email=t@t',
      '-c',
      'user.name=t',
      'commit',
      '-qm',
      'agents',
    ]);
  });

  tearDown(() => deleteTempDir(tmp));

  test(
    'SPEC-121 R1, D2, D3: one record per start, linked to the run event, '
    'completed by the first system/init; turns add none; resume adds one',
    () async {
      final cli = FakeCli();
      final c = sessionContainer(
        sessionOverrides(
          db: memoryDatabase(),
          cli: cli,
          notifier: FakeNotifier(),
          worktreesBase: '${tmp.path}/wt',
        ),
      );
      addTearDown(c.dispose);
      await c.read(appSettingsProvider.notifier).load();
      final ws = await c
          .read(workspacesRepoProvider)
          .add(path: repo, name: 'r');
      final m = c.read(sessionManagerProvider.notifier);
      final id = await m.create(
        NewSessionRequest(
          workspace: ws,
          title: 'Contexto',
          prompt: 'Oi',
          model: 'sonnet',
          runContext: const RunContextExtras(
            stepKind: 'implement',
            additions: [
              RunAddition('texto livre do Executar', 'segredo nunca'),
            ],
          ),
        ),
      );
      await settle();
      final repoCtx = c.read(runContextsRepoProvider);
      var saved = await recordsOf(repoCtx, id, 1);
      expect(saved, hasLength(1));
      final first = saved.single;

      // The run event points to the record, and the record to the event.
      final events = await c.read(sessionsRepoProvider).events(id);
      final run = events.firstWhere((e) => e.type == 'promptorium_run');
      // The record always points to the event; the event carries the id
      // when the record was ready before it (no wait, R1).
      expect(first.eventSeq, run.seq);
      expect(jsonDecode(run.json)['contextId'], anyOf(isNull, first.id));

      // Planned items: the AGENTS.md of the worktree, the execution, the
      // labelled addition (never its text).
      final ctx = first.context;
      expect(ctx.item(RunContextGroup.instructions, 'AGENTS.md'), isNotNull);
      expect(ctx.exec(RunExecKeys.provider), 'claude');
      expect(ctx.exec(RunExecKeys.model), 'sonnet');
      expect(ctx.exec(RunExecKeys.stepKind), 'implement');
      expect(ctx.of(RunContextGroup.additions), hasLength(1));
      expect(ctx.encode(), isNot(contains('segredo nunca')));
      expect(ctx.of(RunContextGroup.mcp).where((i) => i.loaded), isEmpty);

      // First init = the proof (D2).
      cli.last.emit(
        init(
          mcp: [
            {'name': 'promptorium', 'status': 'connected'},
          ],
          skills: ['flutter-dev'],
        ),
      );
      await settle();
      saved = await repoCtx.bySession(id);
      expect(saved, hasLength(1));
      final proved = saved.single.context;
      expect(proved.item(RunContextGroup.mcp, 'promptorium')!.loaded, isTrue);
      expect(
        proved.item(RunContextGroup.skills, 'flutter-dev')!.loaded,
        isTrue,
      );
      expect(proved.exec(RunExecKeys.effectiveModel), 'claude-sonnet-5-5');
      expect(proved.exec(RunExecKeys.cliVersion), isNotNull);

      // The rest of the turn and a new turn's init: no new record (D3), and a
      // later init does not rewrite the proof.
      for (final l in fixtureLines()) {
        cli.last.emit(l);
      }
      await settle();
      await m.send(id, 'De novo');
      cli.last.emit(init(model: 'outro-modelo'));
      await settle();
      saved = await repoCtx.bySession(id);
      expect(saved, hasLength(1));
      expect(
        saved.single.context.exec(RunExecKeys.effectiveModel),
        'claude-sonnet-5-5',
      );
      expect(await m.runContextOf(id), saved.single.id);

      // A new process (resume) = a new record.
      for (final l in fixtureLines()) {
        cli.last.emit(l);
      }
      await settle();
      await m.closeIdle(now: DateTime.now().add(const Duration(hours: 1)));
      await settle();
      expect(m.isAlive(id), isFalse);
      expect(await m.runContextOf(id), saved.single.id, reason: 'last saved');
      await m.resume(id);
      saved = await recordsOf(repoCtx, id, 2);
      expect(saved, hasLength(2));
      // The extras of the session are kept for its later starts.
      expect(saved.last.context.exec(RunExecKeys.stepKind), 'implement');
    },
  );

  test(
    'achado 9 (SPEC-121 R6): os servidores MCP conhecidos entram no '
    'registro, e os desligados na execução aparecem como desligados',
    () async {
      final cli = FakeCli();
      final c = sessionContainer(
        sessionOverrides(
          db: memoryDatabase(),
          cli: cli,
          notifier: FakeNotifier(),
          worktreesBase: '${tmp.path}/wt',
        ),
      );
      addTearDown(c.dispose);
      final settings = c.read(appSettingsProvider.notifier);
      await settings.load();
      await settings.set(
        AppSettingKeys.knownExtensions,
        jsonEncode({
          'plugins': <Object>[],
          'servers': [
            {'name': 'github', 'source': 'user'},
            {'name': 'linear', 'source': 'project'},
          ],
        }),
      );
      await settings.set(
        AppSettingKeys.disabledMcpServers,
        jsonEncode(['github']),
      );
      final ws = await c
          .read(workspacesRepoProvider)
          .add(path: repo, name: 'r');
      final id = await c
          .read(sessionManagerProvider.notifier)
          .create(
            NewSessionRequest(
              workspace: ws,
              title: 'MCP',
              prompt: 'Oi',
              model: 'sonnet',
            ),
          );
      await settle();
      final saved = await recordsOf(c.read(runContextsRepoProvider), id, 1);
      final ctx = saved.single.context;
      final github = ctx.item(RunContextGroup.mcp, 'github')!;
      expect(github.summary, 'desligado nesta execução');
      expect(ctx.item(RunContextGroup.mcp, 'linear'), isNotNull);
      expect(ctx.item(RunContextGroup.mcp, 'linear')!.summary, isNull);
    },
  );

  test(
    'achado 6 (SPEC-121 R8): a retomada guarda o que o app mandou nela, '
    'e leva os acréscimos do processo anterior, mesmo depois de reiniciar',
    () async {
      // A file: the restart opens it again (the container closes its own).
      final file = File('${tmp.path}/app.sqlite');
      Future<(ProviderContainer, FakeCli)> app() async {
        final cli = FakeCli();
        final c = sessionContainer(
          sessionOverrides(
            db: AppDatabase(NativeDatabase(file)),
            cli: cli,
            notifier: FakeNotifier(),
            worktreesBase: '${tmp.path}/wt',
          ),
        );
        await c.read(appSettingsProvider.notifier).load();
        return (c, cli);
      }

      var (c, cli) = await app();
      final ws = await c
          .read(workspacesRepoProvider)
          .add(path: repo, name: 'r');
      var m = c.read(sessionManagerProvider.notifier);
      final id = await m.create(
        NewSessionRequest(
          workspace: ws,
          title: 'Contexto',
          prompt: 'Oi',
          model: 'sonnet',
          runContext: const RunContextExtras(
            stepKind: 'implement',
            additions: [RunAddition('modelo do prompt da etapa', 'prompt')],
          ),
        ),
      );
      await settle();
      final repoCtx = c.read(runContextsRepoProvider);
      await recordsOf(repoCtx, id, 1);
      for (final l in fixtureLines()) {
        cli.last.emit(l);
      }
      await settle();
      await m.closeIdle(now: DateTime.now().add(const Duration(hours: 1)));
      await settle();

      // A message to a closed session resumes it: that start records the
      // message it was sent, besides what its history already had.
      await m.send(id, 'Corrija a falha de testes');
      var saved = await recordsOf(repoCtx, id, 2);
      var adds = saved.last.context.of(RunContextGroup.additions);
      expect(adds.map((i) => i.label), [
        'mensagem ao retomar',
        'modelo do prompt da etapa',
      ]);
      expect(saved.last.context.encode(), isNot(contains('Corrija a falha')));
      expect(saved.last.context.exec(RunExecKeys.stepKind), 'implement');
      for (final l in fixtureLines()) {
        cli.last.emit(l);
      }
      await settle();
      await m.closeIdle(now: DateTime.now().add(const Duration(hours: 2)));
      await settle();

      // The app restarts: the extras are gone from memory, the record is not.
      c.dispose();
      (c, cli) = await app();
      addTearDown(c.dispose);
      m = c.read(sessionManagerProvider.notifier);
      await m.resume(id);
      saved = await recordsOf(c.read(runContextsRepoProvider), id, 3);
      adds = saved.last.context.of(RunContextGroup.additions);
      expect(adds.map((i) => i.label), contains('modelo do prompt da etapa'));
      expect(saved.last.context.exec(RunExecKeys.stepKind), 'implement');
    },
  );

  test(
    'SPEC-121 R1: collection time, and the start does not wait for it',
    () async {
      final cli = FakeCli();
      final c = sessionContainer(
        sessionOverrides(
          db: memoryDatabase(),
          cli: cli,
          notifier: FakeNotifier(),
          worktreesBase: '${tmp.path}/wt',
        ),
      );
      addTearDown(c.dispose);
      await c.read(appSettingsProvider.notifier).load();
      final ws = await c
          .read(workspacesRepoProvider)
          .add(path: repo, name: 'r');
      final watch = Stopwatch()..start();
      final input = RunContextInput(root: repo, provider: 'claude', model: 's');
      await collectRunContext(input); // warm-up
      watch.reset();
      final ctx = await collectRunContext(input);
      final ms = watch.elapsedMilliseconds;
      // ignore: avoid_print
      print('coleta: $ms ms');
      expect(ctx.items, isNotEmpty);
      expect(ms, lessThan(600)); // 200 ms on a dev machine; slack for CI.
      final id = await c
          .read(sessionManagerProvider.notifier)
          .create(NewSessionRequest(workspace: ws, title: 'T', prompt: 'Oi'));
      await settle();
      expect(
        await recordsOf(c.read(runContextsRepoProvider), id, 1),
        hasLength(1),
      );
    },
  );

  test('compactLimitOf and withSystemInit', () {
    expect(compactLimitOf('200k'), 200000);
    expect(compactLimitOf('1m'), 1000000);
    expect(compactLimitOf('auto'), isNull);
    expect(compactLimitOf(null), isNull);
    final base = RunContext(items: const [], at: DateTime(2026));
    final e = AgentEvent.fromJson(
      jsonDecode(init(skills: ['a'])) as Map<String, dynamic>,
    );
    final out = withSystemInit(base, e as SystemInit);
    expect(out.item(RunContextGroup.skills, 'a')!.loaded, isTrue);
    expect(out.exec(RunExecKeys.effectiveModel), 'claude-sonnet-5-5');
    expect(out.exec(RunExecKeys.cliVersion), '2.9.1');
  });
}
