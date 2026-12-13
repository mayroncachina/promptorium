import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/codex/codex_cli.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/prompt/conversation_manager.dart';
import 'package:promptorium/features/sessions/widgets/levels_mode_panel.dart'
    show levelsDefaultKey;
import 'package:promptorium/features/vibe/vibe_service.dart';

import '../../core/codex/fake_codex.dart';
import '../../core/git/git_test_utils.dart';
import '../../core/secrets/fake_secrets.dart';
import '../../helpers/test_db.dart';
import '../prompt/prompt_test_utils.dart';
import '../sessions/session_test_utils.dart' show settle;

/// SPEC-126 R11 (decisão final): o AUTO que o próprio Codex libera numa
/// VIBE em "Por níveis", sem cartão, entra no registro da conversa,
/// mascarado e uma vez por ação; nada na timeline.
void main() {
  late Directory tmp;
  late String repo;
  late List<FakeCodex> servers;
  late ProviderContainer c;
  late AppDatabase db;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('vibe-codex-auto-');
    repo = await createRepo(tmp);
    servers = [];
    db = memoryDatabase();
    c = ProviderContainer(
      overrides: [
        databaseOverride(db),
        gitServiceFactoryProvider.overrideWithValue(
          (root) => GitService(root, worktreesBase: '${tmp.path}/wt'),
        ),
        commandCheckerProvider.overrideWithValue(
          const UnavailableCommandChecker(),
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
          final f = FakeCodex();
          servers.add(f);
          return f;
        }),
      ],
    );
    c.listen(conversationManagerProvider, (_, _) {});
    await c.read(appSettingsProvider.notifier).load();
  });

  tearDown(() async {
    await c.read(conversationManagerProvider.notifier).shutdown();
    for (final s in servers) {
      await s.finish();
    }
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('o AUTO do Codex vai para o registro da VIBE', () async {
    final ws = await addWorkspace(db, repo);
    await c.read(appSettingsProvider.notifier).set(levelsDefaultKey, '1');
    final r = await c
        .read(vibeServiceProvider)
        .start(ws, 'Botão verde', providerId: 'codex');
    await settle();
    final f = servers.last;
    void ask(int rpcId, String command) => f.emit(
      jsonEncode({
        'method': 'item/commandExecution/requestApproval',
        'id': rpcId,
        'params': {
          'threadId': 'thread-codex',
          'turnId': 'turn-1',
          'itemId': 'exec-$rpcId',
          'command': "/usr/bin/zsh -lc '$command'",
        },
      }),
    );
    ask(10, 'git status');
    // The same command again: recorded once.
    ask(11, 'git status');
    ask(12, 'GITHUB_TOKEN=$fakeGithub git status');
    await settle();
    for (final rpcId in [10, 11, 12]) {
      expect(f.writtenJson.lastWhere((x) => x['id'] == rpcId)['result'], {
        'decision': 'accept',
      });
    }
    expect(
      c.read(conversationManagerProvider).approvalsOf(r.conversationId),
      isEmpty,
    );

    final log = [
      for (final e in await c.read(permissionDecisionsRepoProvider).recent())
        if (e.level == PermissionLevel.auto) e,
    ];
    expect(log.map((e) => e.toolUseId).toSet(), {'exec-10', 'exec-12'});
    for (final e in log) {
      expect(e.conversationId, r.conversationId);
      expect(e.projectPath, ws.path);
      expect(e.decidedBy, DecidedBy.rule);
      expect(e.outcome, DecisionOutcome.released);
      expect(e.command, isNot(contains(fakeGithub)));
    }
    final events = [
      for (final e
          in await c.read(conversationsRepoProvider).events(r.conversationId))
        e.json,
    ];
    expect(events.where((j) => j.contains('codex_level_auto')), isEmpty);
    expect(events.where((j) => j.contains('git status')), isEmpty);
  });
}
