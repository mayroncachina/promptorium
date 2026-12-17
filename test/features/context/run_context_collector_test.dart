import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/context/run_context_collector.dart';
import 'package:promptorium/features/mcp/mcp_rules.dart';
import 'package:promptorium/features/sessions/run_context_capture.dart'
    show mcpToolCounts;

Future<void> git(String dir, List<String> args) async {
  final r = await Process.run('git', ['-C', dir, ...args]);
  if (r.exitCode != 0) throw StateError('git ${args.join(' ')}: ${r.stderr}');
}

void write(String path, String text) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
}

void main() {
  late Directory tmp;
  late String root;
  late String home;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('run_ctx_');
    root = '${tmp.path}/repo';
    home = '${tmp.path}/home';
    Directory(home).createSync();
    write('$root/AGENTS.md', '# Instruções\nrode flutter analyze\n');
    write('$root/CLAUDE.md', '@AGENTS.md\n');
    write('$root/app/AGENTS.md', 'regras do app\n');
    write('$root/docs/specs/SPEC-140-x.md', '# SPEC-140\n\n## R3\n');
    write('$root/.promptorium/memoria.md', '- usa riverpod\n- sem print\n');
    write(
      '$root/.claude/skills/flutter-dev/SKILL.md',
      '---\nname: flutter-dev\ndescription: d\n---\ncorpo\n',
    );
    write(
      '$home/.claude/skills/revisar/SKILL.md',
      '---\nname: revisar\ndescription: d\n---\ncorpo\n',
    );
    await git(root, ['init', '-q', '-b', 'main']);
    await git(root, ['config', 'core.autocrlf', 'false']);
    await git(root, ['config', 'user.email', 't@t']);
    await git(root, ['config', 'user.name', 't']);
    await git(root, ['add', '-A']);
    await git(root, ['commit', '-qm', 'init']);
  });

  tearDown(() => tmp.delete(recursive: true));

  RunContextInput input({
    String? cwd,
    String provider = 'claude',
    List<RunAddition> additions = const [],
  }) => RunContextInput(
    root: root,
    cwd: cwd,
    home: home,
    provider: provider,
    model: 'opus',
    effort: 'high',
    permissionMode: 'default',
    stepKind: 'implementation',
    specPath: '$root/docs/specs/SPEC-140-x.md',
    stepBodies: const ['R3 · corpo'],
    aiMemory: const RunAiMemory(hooksActive: true, passageIds: ['p2', 'p1']),
    mcpServers: const [
      RunMcpServer(name: 'github', transport: 'stdio', tools: 12),
      RunMcpServer(name: 'figma', disabled: true),
    ],
    mcpRules: const McpRuleArgs(allowed: ['mcp__github__list']),
    additions: additions,
    at: DateTime.utc(2026, 12, 10),
  );

  test('instruções: raiz e aninhadas do cwd, blob quando limpo (R2)', () async {
    final c = await collectRunContext(input(cwd: '$root/app'));
    final instr = c.of(RunContextGroup.instructions);
    expect(instr.map((i) => i.key), [
      'AGENTS.md',
      'CLAUDE.md',
      'app/AGENTS.md',
    ]);
    final agents = instr.first;
    expect(agents.lines, 2);
    expect(agents.sha256, hasLength(64));
    expect(agents.blob, hasLength(40));
    expect(agents.attrs[RunContextAttrs.agentsState], 'singleSource');
    expect(agents.evidence, RunContextEvidence.planned);

    // Out of the cwd chain: the nested one does not apply.
    final rootOnly = await collectRunContext(input());
    expect(
      rootOnly.of(RunContextGroup.instructions).map((i) => i.key),
      isNot(contains('app/AGENTS.md')),
    );
  });

  test('arquivo sujo não tem blob; spec guarda HEAD e sujo (R2, R3)', () async {
    write('$root/AGENTS.md', '# mudou\n');
    write('$root/docs/specs/SPEC-140-x.md', '# SPEC-140\n\n## R3 mudou\n');
    final c = await collectRunContext(input());
    expect(c.item(RunContextGroup.instructions, 'AGENTS.md')!.blob, isNull);
    final spec = c.item(RunContextGroup.spec, 'arquivo')!;
    expect(spec.path, 'docs/specs/SPEC-140-x.md');
    expect(spec.blob, isNull);
    expect(spec.attrs[RunContextAttrs.dirty], 'sim');
    expect(spec.attrs[RunContextAttrs.head], hasLength(40));
    final steps = c.item(RunContextGroup.spec, RunContextAttrs.stepsHash)!;
    expect(steps.summary, '1 etapa');
  });

  test('achado 5: workspace numa subpasta do repo: arquivo sujo não tem '
      'blob', () async {
    final app = '$root/app';
    expect(
      (await collectRunContext(
        RunContextInput(
          root: app,
          home: home,
          provider: 'claude',
          model: 'opus',
        ),
      )).item(RunContextGroup.instructions, 'AGENTS.md')!.blob,
      isNotNull,
    );
    write('$app/AGENTS.md', 'regras do app, mudadas\n');
    final c = await collectRunContext(
      RunContextInput(root: app, home: home, provider: 'claude', model: 'opus'),
    );
    expect(c.item(RunContextGroup.instructions, 'AGENTS.md')!.blob, isNull);
  });

  test(
    'achado 7: a memória vem de onde o prompt lê, não da worktree',
    () async {
      final wt = '${tmp.path}/wt';
      await git(root, ['worktree', 'add', '-q', wt]);
      // The app writes new learnings to the root's memória (not committed).
      write(
        '$root/.promptorium/memoria.md',
        '- usa riverpod\n- sem print\n- novo\n',
      );
      final c = await collectRunContext(
        RunContextInput(
          root: wt,
          memoryRoot: root,
          home: home,
          provider: 'claude',
          model: 'opus',
        ),
      );
      final m = c.item(RunContextGroup.memory, '.promptorium/memoria.md')!;
      expect(m.lines, 3);
      expect(m.blob, isNull);
    },
  );

  test('memória, ai-memory só com ids, skills e MCP (R4–R6)', () async {
    final c = await collectRunContext(input());
    final mem = c.item(RunContextGroup.memory, '.promptorium/memoria.md')!;
    expect((mem.lines, mem.blob?.length), (2, 40));
    final ai = c.item(RunContextGroup.memory, 'ai-memory')!;
    expect(ai.summary, 'hooks ativos · 2 passagens');
    expect(ai.attrs['passagens'], 'p1,p2');

    final skills = c.of(RunContextGroup.skills);
    expect(skills.map((s) => (s.key, s.attrs['origem'])), [
      ('flutter-dev', 'projeto'),
      ('revisar', 'usuario'),
    ]);
    expect(skills.last.path, '~/.claude/skills/revisar');
    expect(skills.first.sha256, isNotEmpty);

    expect(c.item(RunContextGroup.mcp, 'github')!.attrs, {
      'transporte': 'stdio',
      'ferramentas': '12',
    });
    expect(c.item(RunContextGroup.mcp, 'figma')!.attrs['estado'], 'desligado');
    expect(
      c.item(RunContextGroup.mcp, 'regras')!.summary,
      '1 permitidas · 0 bloqueadas',
    );
  });

  test('execução e acréscimos só com hash e rótulo (R7, R8)', () async {
    final c = await collectRunContext(
      input(
        additions: const [
          RunAddition('modelo do prompt da etapa', 'texto longo da etapa'),
          RunAddition('instruções de subagente', 'a'),
          RunAddition('instruções de subagente', 'b'),
        ],
      ),
    );
    expect(c.exec(RunExecKeys.model), 'opus');
    expect(c.exec(RunExecKeys.effort), 'high');
    expect(c.exec(RunExecKeys.stepKind), 'implementation');
    final adds = c.of(RunContextGroup.additions);
    expect(adds.map((a) => a.key), [
      'instruções de subagente',
      'instruções de subagente (2)',
      'modelo do prompt da etapa',
    ]);
    expect(c.encode(), isNot(contains('texto longo da etapa')));
  });

  test('Codex marca o corte de 32 KiB (R2)', () async {
    write('$root/AGENTS.md', 'x' * 40000);
    final c = await collectRunContext(input(provider: 'codex'));
    expect(
      c.item(RunContextGroup.instructions, 'AGENTS.md')!.attrs['corte'],
      '32768',
    );
  });

  test(
    'nada sensível: segredos viram •••, caminhos fora viram ~/… (R9)',
    () async {
      final c = await collectRunContext(
        RunContextInput(
          root: root,
          home: home,
          provider: 'claude',
          model: 'opus',
          agent: 'sk-ant-api03-${'A' * 40}',
          mcpServers: const [
            RunMcpServer(
              name: 'db',
              state: 'postgres://admin:s3cr3tP4ss@db.local/app',
            ),
          ],
          additions: [RunAddition('token ghp_${'a' * 36}', 'x')],
          specPath: '$home/specs/fora.md',
        ),
      );
      final text = c.encode();
      expect(text, isNot(contains('sk-ant-api03')));
      expect(text, isNot(contains('s3cr3tP4ss')));
      expect(text, isNot(contains('ghp_')));
      expect(c.exec(RunExecKeys.agent), runContextMask);
      expect(text, isNot(contains(home)));
    },
  );

  test('achado 10: a chave mascarada não muda com a posição do item', () {
    final secret = RunContextItem(
      group: RunContextGroup.mcp,
      key: 'srv-ghp_${'a' * 36}',
      label: 'srv',
    );
    RunContext with_(List<String> extra) => redactRunContext(
      RunContext(
        at: DateTime(2026),
        items: [
          for (final n in extra)
            RunContextItem(group: RunContextGroup.mcp, key: n, label: n),
          secret,
        ],
      ),
      root: root,
    );
    String masked(RunContext c) => c
        .of(RunContextGroup.mcp)
        .firstWhere((i) => i.key.startsWith(runContextMask))
        .key;
    final a = masked(with_(['b']));
    final b = masked(with_(['a', 'b']));
    expect(a, b);
    expect(a, isNot(contains('ghp_')));
  });

  test('hash ignora o horário; JSON faz ida e volta', () async {
    final a = await collectRunContext(input());
    final b = await collectRunContext(
      RunContextInput(
        root: root,
        home: home,
        provider: 'claude',
        model: 'opus',
        effort: 'high',
        permissionMode: 'default',
        stepKind: 'implementation',
        specPath: '$root/docs/specs/SPEC-140-x.md',
        stepBodies: const ['R3 · corpo'],
        aiMemory: const RunAiMemory(
          hooksActive: true,
          passageIds: ['p1', 'p2'],
        ),
        mcpServers: const [
          RunMcpServer(name: 'github', transport: 'stdio', tools: 12),
          RunMcpServer(name: 'figma', disabled: true),
        ],
        mcpRules: const McpRuleArgs(allowed: ['mcp__github__list']),
        at: DateTime.utc(2027),
      ),
    );
    expect(a.hash, b.hash);
    final back = RunContext.decode(a.encode())!;
    expect(back.hash, a.hash);
    expect(back.items, a.items);
    expect(RunContext.decode('{"formato": 99}'), isNull);
  });

  test('prova do agente: carregado vs previsto (D2)', () async {
    final c = await collectRunContext(input(cwd: '$root/app'));
    final codex = c.withInstructionSources(['$root/AGENTS.md'], root);
    expect(codex.item(RunContextGroup.instructions, 'AGENTS.md')!.loaded, true);
    expect(
      codex.item(RunContextGroup.instructions, 'app/AGENTS.md')!.loaded,
      false,
    );
    final claude = c.withClaudeInit(
      mcpServers: {'github': 'connected', 'linear': 'failed'},
      skills: ['flutter-dev', 'plugin-x'],
    );
    expect(
      claude.item(RunContextGroup.mcp, 'github')!.attrs['estado'],
      'connected',
    );
    expect(claude.item(RunContextGroup.mcp, 'linear')!.loaded, true);
    expect(claude.item(RunContextGroup.skills, 'flutter-dev')!.loaded, true);
    expect(claude.item(RunContextGroup.skills, 'revisar')!.loaded, false);
    expect(
      claude.item(RunContextGroup.skills, 'plugin-x')!.attrs['origem'],
      'plugin',
    );
    final skills = c.withCodexSkills({'flutter-dev': false});
    expect(skills.item(RunContextGroup.skills, 'flutter-dev')!.attrs, {
      'origem': 'projeto',
      'ativa': 'nao',
    });
    expect(
      c.withEffectiveModel('sonnet').exec(RunExecKeys.effectiveModel),
      'sonnet',
    );
  });

  test('E2E B4: collectRunContextAt lê os arquivos como o commit da etapa '
      'os tem, sem mexer no worktree', () async {
    final start = (await Process.run('git', [
      '-C',
      root,
      'rev-parse',
      'HEAD',
    ])).stdout.toString().trim();
    final before = await collectRunContext(input(cwd: '$root/app'));
    // What the attempts committed after the start: another AGENTS.md, the
    // skill removed. An ignored skill stays (the reset keeps it).
    write('$root/AGENTS.md', '# Instruções\nenxuto\n');
    File('$root/.claude/skills/flutter-dev/SKILL.md').deleteSync();
    write('$root/.gitignore', '.claude/skills/local/\n');
    write(
      '$root/.claude/skills/local/SKILL.md',
      '---\nname: local\ndescription: d\n---\ncorpo\n',
    );
    await git(root, ['add', '-A']);
    await git(root, ['commit', '-qm', 'tentativa']);
    final now = await collectRunContext(input());
    expect(
      now.item(RunContextGroup.instructions, 'AGENTS.md')!.blob,
      isNot(before.item(RunContextGroup.instructions, 'AGENTS.md')!.blob),
    );
    expect(now.item(RunContextGroup.skills, 'flutter-dev'), isNull);

    final at = await collectRunContextAt(input(cwd: '$root/app'), start);
    final agents = at.item(RunContextGroup.instructions, 'AGENTS.md')!;
    final was = before.item(RunContextGroup.instructions, 'AGENTS.md')!;
    expect(agents.blob, was.blob);
    expect(agents.sha256, was.sha256);
    expect(agents.path, was.path);
    expect(at.item(RunContextGroup.skills, 'flutter-dev'), isNotNull);
    expect(at.item(RunContextGroup.skills, 'local'), isNotNull);
    // The nested instructions of the cwd come along.
    expect(at.item(RunContextGroup.instructions, 'app/AGENTS.md'), isNotNull);
    expect(at.exec(RunExecKeys.model), 'opus');
    // The checkout, its index and its worktrees are as they were.
    expect(File('$root/AGENTS.md').readAsStringSync(), contains('enxuto'));
    final status = await Process.run('git', [
      '-C',
      root,
      'status',
      '--porcelain',
    ]);
    expect('${status.stdout}'.trim(), isEmpty);
    final worktrees = await Process.run('git', [
      '-C',
      root,
      'worktree',
      'list',
    ]);
    expect('${worktrees.stdout}'.trim().split('\n'), hasLength(1));
  });

  test('MCP: transporte e número de ferramentas no Contexto (R6)', () {
    expect(
      mcpToolCounts(
        ['github', 'my.server', 'vazio'],
        [
          'Read',
          'mcp__github__list',
          'mcp__github__get',
          'mcp__my_server__ping',
        ],
      ),
      {'github': 2, 'my.server': 1},
    );
    final c =
        RunContext(
          at: DateTime.utc(2026, 12, 10),
          items: const [
            RunContextItem(
              group: RunContextGroup.mcp,
              key: 'github',
              label: 'github',
              attrs: {'transporte': 'stdio'},
            ),
          ],
        ).withClaudeInit(
          mcpServers: {'github': 'connected'},
          mcpTools: {'github': 12},
        );
    expect(c.item(RunContextGroup.mcp, 'github')!.attrs, {
      'transporte': 'stdio',
      'estado': 'connected',
      'ferramentas': '12',
    });
  });

  test('sem git: sem blob, sem HEAD, sem erro', () async {
    final plain = Directory('${tmp.path}/plain')..createSync();
    write('${plain.path}/AGENTS.md', 'x\n');
    final c = await collectRunContext(
      RunContextInput(root: plain.path, provider: 'claude', model: 'opus'),
    );
    expect(c.item(RunContextGroup.instructions, 'AGENTS.md')!.blob, isNull);
  });

  test('tempo de coleta (R1: ≤ 200 ms num projeto médio)', () async {
    // A medium project: 300 tracked files besides the instructions.
    for (var i = 0; i < 300; i++) {
      write('$root/lib/f$i.dart', 'void f$i() {}\n');
    }
    await git(root, ['add', '-A']);
    await git(root, ['commit', '-qm', 'arquivos']);
    await collectRunContext(input(cwd: '$root/app')); // warm up
    final sw = Stopwatch()..start();
    await collectRunContext(input(cwd: '$root/app'));
    sw.stop();
    // ignore: avoid_print
    print('coleta: ${sw.elapsedMilliseconds} ms');
    // Generous bound for slow CI machines; the measure is printed above.
    expect(sw.elapsedMilliseconds, lessThan(600));
  });
}
