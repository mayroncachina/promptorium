import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/claude/managed_hooks.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/features/sessions/timeline.dart';

import '../../core/git/git_test_utils.dart';
import '../../core/secrets/fake_secrets.dart';
import '../../helpers/test_db.dart';
import 'session_test_utils.dart';
import '../../helpers/temp_dir.dart';

/// SPEC-126 R11 (decisão final): o AUTO liberado pelo hook de níveis do
/// Claude Code entra no registro da sessão, mascarado e uma vez por ação;
/// não vira nota na timeline.
void main() {
  late Directory tmp;
  late String repo;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('promptorium-hook-auto-');
    repo = await createRepo(tmp);
  });

  tearDown(() => deleteTempDir(tmp));

  test('as linhas "auto" do hook vão para o registro da sessão', () async {
    final hooks = ManagedHooks(runBase: '${tmp.path}/run');
    final cli = FakeCli();
    final c = sessionContainer([
      ...sessionOverrides(
        db: memoryDatabase(),
        cli: cli,
        notifier: FakeNotifier(),
        worktreesBase: '${tmp.path}/wt',
      ),
      managedHooksProvider.overrideWithValue(hooks),
    ]);
    addTearDown(c.dispose);
    await c.read(appSettingsProvider.notifier).load();
    final ws = await c.read(workspacesRepoProvider).add(path: repo, name: 'r');
    final m = c.read(sessionManagerProvider.notifier);
    final id = await m.create(
      NewSessionRequest(
        workspace: ws,
        title: 'Níveis',
        prompt: 'oi',
        permissionMode: ClaudePermissionMode.levels,
      ),
    );
    if (!await pythonAvailable()) return; // no python3: no hooks

    String auto(String tool, String command, String id) => jsonEncode({
      'evento': 'auto',
      'ferramenta': tool,
      'comando': command,
      'categoria': 'leitura',
      'tool_use_id': id,
    });
    File(hooks.logOf(id)).writeAsStringSync(
      '${[
        auto('Read', 'Read $repo/a.dart', 'toolu_1'),
        // The same read again: recorded once.
        auto('Read', 'Read $repo/a.dart', 'toolu_2'),
        auto('Bash', 'GITHUB_TOKEN=$fakeGithub git status', 'toolu_3'),
        // The agent's own tools never flood the record.
        auto('TodoWrite', 'TodoWrite', 'toolu_4'),
      ].join('\n')}\n',
    );
    cli.last.emit(
      jsonEncode({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'toolu_3', 'content': 'ok'},
          ],
        },
        'session_id': id,
      }),
    );
    final repoLog = c.read(permissionDecisionsRepoProvider);
    await until(() async => (await repoLog.recent()).length >= 2);
    await settle();
    final log = await repoLog.recent();
    expect(log, hasLength(2));
    expect(log.map((e) => e.toolUseId).toSet(), {'toolu_1', 'toolu_3'});
    for (final e in log) {
      expect(e.sessionId, id);
      expect(e.projectPath, repo);
      expect(e.level, PermissionLevel.auto);
      expect(e.decidedBy, DecidedBy.rule);
      expect(e.outcome, DecisionOutcome.released);
      expect(e.command, isNot(contains(fakeGithub)));
    }
    // No timeline note for an AUTO.
    final events = await c.read(sessionsRepoProvider).events(id);
    expect(
      events.where(
        (e) => e.type == AppEventTypes.note && e.json.contains('git status'),
      ),
      isEmpty,
    );
    await m.shutdown();
  });
}
