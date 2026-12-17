import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/managed_hooks.dart';
import 'package:promptorium/core/permissions/action_category.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';

import 'permission_corpus.dart';
import '../../helpers/platform_tools.dart';

/// SPEC-118 R4: the Dart classifier and the Python of the hook read the
/// same data (`permissoes` of hooks-config.json) and give the same parts,
/// levels and messages on a corpus.
void main() {
  if (python3 == null) {
    test('script dos hooks', () {}, skip: noPython);
    return;
  }
  late Directory tmp;
  late String script;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('promptorium-perm-parity-');
    script = '${tmp.path}/promptorium_hook.py';
    await File(script).writeAsString(hookScript);
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  final commands = [
    for (final (c, _, _, _) in commandCorpus) c,
    ...codexFixtureCommands(),
    // odd shapes: the classifier must not break on them
    '',
    '   ',
    'echo "aberto',
    "echo 'aberto",
    r'echo $((1+2)) && echo $(',
    'a |',
    'FOO=1',
    'cd && cat .ssh/config',
    'cd - && ls',
    'git push origin :main',
    'git push origin refs/heads/main',
    'git -c user.name=x push origin main',
    r'echo "ação \"citada\"" > ç.txt',
    'tee /etc/hosts < /dev/null',
    'bash -e -c "npm ci"',
    'env',
  ];
  final tools = [for (final (t, i, _, _, _) in toolCorpus) (t, i)];

  final settings = {
    'equilibrado': const PermissionSettings(),
    'cuidadoso': const PermissionSettings(profile: PermissionProfile.cuidadoso),
    'livre': const PermissionSettings(profile: PermissionProfile.livre),
    'ajustado': const PermissionSettings()
        .withLevel(ActionCategory.leitura, PermissionLevel.ask)
        .withLevel(
          ActionCategory.instalarDependencias,
          PermissionLevel.humanOnly,
        )
        .withLevel(ActionCategory.publicarFora, PermissionLevel.auto)
        .withLevel(ActionCategory.segredosDoProjeto, PermissionLevel.checked),
  };

  for (final MapEntry(key: name, value: s) in settings.entries) {
    test('same decisions: $name', () async {
      expect(commands.length, greaterThanOrEqualTo(80));
      final c = classifier(
        settings: s,
        appRules: [
          AppPermissionRule(
            projectPath: root,
            pattern: 'docker compose up*',
            createdAt: DateTime(2026),
          ),
        ],
      );
      final cfg = File('${tmp.path}/permissoes.json');
      await cfg.writeAsString(jsonEncode(c.hookJson()));
      final dart = [
        for (final cmd in commands) c.classifyCommand(cmd).toJson(),
        for (final (t, i) in tools) c.classifyTool(t, i).toJson(),
      ];
      final p = await Process.start(python3!.first, [
        ...python3!.skip(1),
        script,
        '--classify',
        cfg.path,
      ]);
      p.stdin.add(
        utf8.encode(
          jsonEncode([
            for (final cmd in commands) {'comando': cmd},
            for (final (t, i) in tools) {'ferramenta': t, 'entrada': i},
          ]),
        ),
      );
      await p.stdin.close();
      final out = await p.stdout.transform(utf8.decoder).join();
      final err = await p.stderr.transform(utf8.decoder).join();
      expect(await p.exitCode, 0, reason: err);
      final py = jsonDecode(out) as List;
      expect(py, hasLength(dart.length));
      final inputs = [...commands, for (final (t, i) in tools) '$t $i'];
      for (var i = 0; i < dart.length; i++) {
        expect(py[i], dart[i], reason: inputs[i]);
      }
    });
  }

  test('hooks-config.json carries the data when given', () {
    final plan = ManagedHooks(runBase: tmp.path).plan(
      's',
      enabled: {ManagedHook.block},
      rules: builtinBlockRules,
      permissions: classifier().hookJson(),
    );
    final j = plan.configJson();
    expect((j['permissoes']! as Map)['pasta'], wt);
    expect(
      ManagedHooks(runBase: tmp.path)
          .plan('s', enabled: {ManagedHook.block}, rules: builtinBlockRules)
          .configJson()
          .containsKey('permissoes'),
      isFalse,
    );
  });
}
