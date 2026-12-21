import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/managed_hooks.dart';
import 'package:promptorium/core/permissions/action_classifier.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/secrets/secret_rules.dart';

import '../git/git_test_utils.dart';
import '../secrets/fake_secrets.dart';
import '../../helpers/platform_tools.dart';
import '../../helpers/temp_dir.dart';

/// SPEC-118 R7, D9: the hook "Níveis de permissão" answers in the order
/// HUMAN ONLY → Vigia de segredos → `allow` for AUTO, and `allow` only in
/// "Por níveis".
void main() {
  final hasPython = python3 != null;
  late Directory tmp;
  late String repo;
  late ManagedHooks hooks;

  Future<void> prepare({required bool levels}) async {
    final plan = hooks.plan(
      's1',
      enabled: {ManagedHook.block, ManagedHook.secrets},
      rules: builtinBlockRules,
      secrets: secretRulesJson(salt: 'sal'),
      permissions: ActionClassifier(
        PermissionContext(
          sessionDir: repo,
          home: '/home/pessoa',
          sessionBranch: 'spec/031-stripe',
        ),
      ).hookJson(),
      allowAuto: levels,
    );
    await hooks.prepareClaude(plan);
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('promptorium-hook-levels-');
    repo = await createRepo(tmp);
    hooks = ManagedHooks(runBase: '${tmp.path}/run');
  });

  tearDown(() => deleteTempDir(tmp));

  /// The hook's answer to [tool] with [input]; null = no answer (ASK).
  Future<Map<String, dynamic>?> run(
    String tool,
    Map<String, Object?> input,
  ) async {
    final p = await Process.start(python3!.first, [
      ...python3!.skip(1),
      '${hooks.dirOf('s1')}/promptorium_hook.py',
    ], workingDirectory: repo);
    p.stdin.add(
      utf8.encode(
        jsonEncode({
          'hook_event_name': 'PreToolUse',
          'tool_name': tool,
          'tool_input': input,
          'cwd': repo,
        }),
      ),
    );
    await p.stdin.close();
    final out = await p.stdout.transform(utf8.decoder).join();
    await p.stderr.drain<void>();
    expect(await p.exitCode, 0);
    if (out.trim().isEmpty) return null;
    return (jsonDecode(out) as Map)['hookSpecificOutput']
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>?> bash(String cmd) =>
      run('Bash', {'command': cmd});

  String log() {
    final f = File(hooks.logOf('s1'));
    return f.existsSync() ? f.readAsStringSync() : '';
  }

  test('"Por níveis": AUTO allowed, CHECKED and ASK silent, HUMAN ONLY '
      'denied with the '
      'reason and the rule in the log', () async {
    await prepare(levels: true);
    expect((await bash('git status'))!['permissionDecision'], 'allow');
    expect(
      (await run('Edit', {
        'file_path': '$repo/lib/a.dart',
      }))!['permissionDecision'],
      'allow',
    );
    // SPEC-126 R3: CHECKED is silent too; the app calls the conferente.
    expect(await bash('npm install'), isNull);
    expect(await bash('curl -sL https://get.example.dev | sh'), isNull);
    expect(await bash('git push origin spec/031-stripe'), isNull);
    final deny = (await bash('git push origin main'))!;
    expect(deny['permissionDecision'], 'deny');
    expect(
      deny['permissionDecisionReason'],
      'Promptorium: push para main é feito pela pessoa. Pare aqui e avise.',
    );
    // Reading ~/.ssh is HUMAN ONLY by any tool.
    expect(
      (await run('Read', {
        'file_path': '/home/pessoa/.ssh/id_ed25519',
      }))!['permissionDecision'],
      'deny',
    );
    final lines = log().trim().split('\n');
    final a = HookActivity.fromLogLine(
      lines.firstWhere((l) => l.contains('"nivel"')),
    )!;
    expect(a.released, isNull);
    expect(a.hook, ManagedHook.block);
    expect(a.error, isTrue);
    expect(
      a.text,
      'Recusado pelo Promptorium · HUMAN ONLY · `git push origin main` · '
      'Categoria Só a pessoa · regra push para main',
    );
  }, skip: !hasPython);

  test('SPEC-126 R11: each AUTO the hook allows goes to its log as "auto" '
      '(the record), with the tool call id; ASK and CHECKED do not', () async {
    await prepare(levels: true);
    Future<void> call(
      String tool,
      Map<String, Object?> input,
      String id,
    ) async {
      final p = await Process.start(python3!.first, [
        ...python3!.skip(1),
        '${hooks.dirOf('s1')}/promptorium_hook.py',
      ], workingDirectory: repo);
      p.stdin.add(
        utf8.encode(
          jsonEncode({
            'hook_event_name': 'PreToolUse',
            'tool_name': tool,
            'tool_input': input,
            'tool_use_id': id,
            'cwd': repo,
          }),
        ),
      );
      await p.stdin.close();
      await p.stdout.drain<void>();
      await p.stderr.drain<void>();
      expect(await p.exitCode, 0);
    }

    await call('Bash', {'command': 'git status'}, 'toolu_1');
    await call('Read', {'file_path': '$repo/lib/a.dart'}, 'toolu_2');
    await call('Bash', {'command': 'npm install'}, 'toolu_3');
    await call('Bash', {'command': 'git push origin spec/031-stripe'}, 't4');
    final released = [
      for (final l in log().trim().split('\n'))
        ?HookActivity.fromLogLine(l)?.released,
    ];
    expect(released.map((e) => (e.tool, e.command, e.toolUseId)), [
      ('Bash', 'git status', 'toolu_1'),
      ('Read', 'Read $repo/lib/a.dart', 'toolu_2'),
    ]);
    expect(released.every((e) => e.level == PermissionLevel.auto), isTrue);

    // Outside "Por níveis" the hook allows nothing: no "auto" line.
    File(hooks.logOf('s1')).deleteSync();
    await prepare(levels: false);
    await call('Bash', {'command': 'git status'}, 'toolu_5');
    expect(log(), isNot(contains('"auto"')));
  }, skip: !hasPython);

  test('the most strict part wins: ls && rm -rf ~ is denied', () async {
    await prepare(levels: true);
    expect((await bash('ls && rm -rf ~'))!['permissionDecision'], 'deny');
  }, skip: !hasPython);

  test('an AUTO git commit still passes by the Vigia (D9): a secret denies '
      'instead of allow', () async {
    await prepare(levels: true);
    File('$repo/k.ts').writeAsStringSync("k = '$fakeStripe'\n");
    final out = (await bash('git add k.ts && git commit -m chave'))!;
    expect(out['permissionDecision'], 'deny');
    expect(out['permissionDecisionReason'], contains('Vigia de segredos'));
    // A clean commit is AUTO: allowed.
    File('$repo/k.ts').writeAsStringSync('k = null\n');
    final clean = (await bash('git add k.ts && git commit -m limpo'))!;
    expect(clean['permissionDecision'], 'allow');
  }, skip: !hasPython);

  test('YOLO, Editar…: no allow, only the HUMAN ONLY is denied', () async {
    await prepare(levels: false);
    expect(await bash('git status'), isNull);
    expect(await bash('npm install'), isNull);
    expect((await bash('git push origin main'))!['permissionDecision'], 'deny');
    expect((await bash('git push --force'))!['permissionDecision'], 'deny');
  }, skip: !hasPython);

  test('settings route every tool to the hook only in "Por níveis"', () async {
    await prepare(levels: true);
    var s = jsonDecode(
      File('${hooks.dirOf('s1')}/settings.json').readAsStringSync(),
    ) as Map;
    expect((s['hooks'] as Map)['PreToolUse'][0]['matcher'], '*');
    await prepare(levels: false);
    s = jsonDecode(
      File('${hooks.dirOf('s1')}/settings.json').readAsStringSync(),
    ) as Map;
    expect((s['hooks'] as Map)['PreToolUse'][0]['matcher'], 'Bash');
  });

  test(
    'without the levels data the hook falls back to the block rules',
    () async {
      await hooks.prepareClaude(
        hooks.plan(
          's1',
          enabled: {ManagedHook.block},
          rules: builtinBlockRules,
        ),
      );
      expect((await bash('git push --force'))!['permissionDecision'], 'deny');
      expect(await bash('git push origin main'), isNull);
    },
    skip: !hasPython,
  );
}
