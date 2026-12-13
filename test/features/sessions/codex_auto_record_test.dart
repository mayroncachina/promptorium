import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/codex/codex_cli.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/core/providers/agent_registry.dart'
    show providerFlowsProvider, ProviderFlows, AppFlow;
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/provider_preferences.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/sessions/session_manager.dart';

import '../../core/codex/fake_codex.dart';
import '../../core/git/git_test_utils.dart';
import '../../core/secrets/fake_secrets.dart';
import '../../helpers/test_db.dart';
import 'session_test_utils.dart';

/// SPEC-126 R11 (decisão final): o AUTO que o próprio Codex libera em "Por
/// níveis", sem cartão, entra no registro da sessão, mascarado e uma vez
/// por ação; nada na timeline.
void main() {
  late Directory tmp;
  late String repo;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('promptorium-codex-auto-');
    repo = await createRepo(tmp);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('o AUTO do Codex vai para o registro da sessão', () async {
    final servers = <FakeCodex>[];
    final c = sessionContainer([
      providerFlowsProvider.overrideWithValue(
        ProviderFlows.defaults.copyWith('codex', {...AppFlow.values}),
      ),
      commandCheckerProvider.overrideWithValue(
        const UnavailableCommandChecker(),
      ),
      ...sessionOverrides(
        db: memoryDatabase(),
        cli: FakeCli(),
        notifier: FakeNotifier(),
        worktreesBase: '${tmp.path}/wt',
      ),
      providerAvailabilityProvider.overrideWith(
        (ref, id) async =>
            const ProviderAvailability(ProviderStatus.ready, 'ok'),
      ),
      codexProcessStarterProvider.overrideWithValue((
        exe,
        args, {
        workingDirectory,
        environment,
      }) async {
        final fake = FakeCodex(threadId: 'external-${servers.length}');
        servers.add(fake);
        return fake;
      }),
    ]);
    addTearDown(c.dispose);
    await c.read(appSettingsProvider.notifier).load();
    final ws = await c.read(workspacesRepoProvider).add(path: repo, name: 'r');
    await c
        .read(appSettingsProvider.notifier)
        .set(providerPreferenceKey(ws.id), 'codex');
    final m = c.read(sessionManagerProvider.notifier);
    final id = await m.create(
      NewSessionRequest(
        workspace: ws,
        title: 'Codex níveis',
        prompt: 'Faça',
        permissionMode: ClaudePermissionMode.levels,
      ),
    );
    await settle();
    final fake = servers.last;
    final row = (await c.read(sessionsRepoProvider).getById(id))!;
    void ask(int rpcId, String command) => fake.emit(
      jsonEncode({
        'method': 'item/commandExecution/requestApproval',
        'id': rpcId,
        'params': {
          'threadId': 'external-0',
          'turnId': 'turn-1',
          'itemId': 'exec-$rpcId',
          'command': "/usr/bin/zsh -lc '$command'",
          'cwd': row.worktreePath,
        },
      }),
    );
    ask(10, 'git status');
    // The same command again: recorded once.
    ask(11, 'git status');
    ask(12, 'GITHUB_TOKEN=$fakeGithub git status');
    // HUMAN ONLY: recorded by its refusal, not as AUTO.
    ask(13, 'git push origin main');
    await settle();
    Map<String, dynamic>? answer(int rpcId) => fake.writtenAll
        .where((j) => j['id'] == rpcId && j['method'] == null)
        .firstOrNull;
    for (final rpcId in [10, 11, 12]) {
      expect(answer(rpcId)!['result'], {'decision': 'accept'});
    }
    expect(c.read(sessionManagerProvider).approvals, isEmpty);

    final repoLog = c.read(permissionDecisionsRepoProvider);
    await until(() async => (await repoLog.recent()).length >= 3);
    await settle();
    final log = await repoLog.recent();
    final autos = [
      for (final e in log)
        if (e.level == PermissionLevel.auto) e,
    ];
    expect(autos.map((e) => e.toolUseId).toSet(), {'exec-10', 'exec-12'});
    for (final e in autos) {
      expect(e.sessionId, id);
      expect(e.projectPath, repo);
      expect(e.tool, 'Bash');
      expect(e.decidedBy, DecidedBy.rule);
      expect(e.outcome, DecisionOutcome.released);
      expect(e.command, isNot(contains(fakeGithub)));
      expect(e.command, isNot(contains('zsh -lc')));
    }
    expect(
      log.where((e) => e.outcome == DecisionOutcome.refused),
      hasLength(1),
    );

    // Nothing in the timeline (no note, no stored event) for an AUTO.
    final events = [
      for (final e in await c.read(sessionsRepoProvider).events(id)) e.json,
    ];
    expect(events.where((j) => j.contains('codex_level_auto')), isEmpty);
    expect(
      events.where(
        (j) => j.contains('Promptorium') && j.contains('git status'),
      ),
      isEmpty,
    );
    await m.shutdown();
  });
}
