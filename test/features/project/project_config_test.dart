import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/project/widgets/project_config_view.dart';
import 'package:promptorium/features/sessions/agent_names.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/sessions_repo.dart';
import 'package:promptorium/data/repos/specs_repo.dart';
import 'package:promptorium/features/board/spec_runner.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/specs/spec_service.dart';

import '../../helpers/test_db.dart';

void main() {
  test('merge and self-hosted GitLab configuration round trips', () {
    const config = ProjectConfig(
      mergeMethod: 'squash',
      host: 'git.exemplo.com',
      hostType: 'gitlab',
      testCommand: 'flutter test',
    );
    final parsed = ProjectConfig.parse(config.toYaml());
    expect(parsed.mergeMethod, 'squash');
    expect(parsed.host, 'git.exemplo.com');
    expect(parsed.hostType, 'gitlab');
    expect(parsed.testCommand, 'flutter test');
  });

  test('without merge.metodo the default is merge (--no-ff) and it is not '
      'written', () {
    expect(ProjectConfig.parse('').mergeMethod, 'merge');
    expect(const ProjectConfig().toYaml(), isNot(contains('metodo')));
    expect(
      ProjectConfig.parse('merge:\n  metodo: rebase\n').mergeMethod,
      'rebase',
    );
  });

  test('issues (SPEC-074): Closes on, the comment off, closed issues '
      'checked by default; the file keeps what differs', () {
    const d = ProjectConfig();
    expect(d.issues.closesInPr, isTrue);
    expect(d.issues.commentProgress, isFalse);
    expect(d.issues.checkClosed, isTrue);
    expect(d.toYaml(), isNot(contains('issues:')));
    final c = ProjectConfig.parse(
      'issues:\n  closes-no-pr: false\n  comentar-andamento: sim\n'
      '  conferir-fechadas: nao\n',
    );
    expect(c.issues.closesInPr, isFalse);
    expect(c.issues.commentProgress, isTrue);
    expect(c.issues.checkClosed, isFalse);
    expect(
      c.toYaml(),
      contains(
        'issues:\n  closes-no-pr: false\n  comentar-andamento: true\n'
        '  conferir-fechadas: false\n',
      ),
    );
    expect(ProjectConfig.parse(c.toYaml()), c);
  });

  test('issues (SPEC-116): perguntar, milestone, [enhancement], telas e '
      'commit ligados, corpo desligado por padrão; tudo faz round trip', () {
    const d = IssuesConfig();
    expect(d.createOnNewSpec, IssueCreateMode.ask);
    expect(d.milestoneFromVersion, isTrue);
    expect(d.labels, ['enhancement']);
    expect(d.screens, isTrue);
    expect(d.commitScreens, isTrue);
    expect(d.updateBody, isFalse);
    expect(d.cancelledLabels, contains('wontfix'));
    final c = ProjectConfig.parse(
      'issues:\n  criar-ao-criar-spec: automatico\n'
      '  milestone-da-versao: nao\n  labels: [enhancement, spec]\n'
      '  labels-por-tipo:\n    Correcao: [bug]\n  telas: false\n'
      '  commitar-telas: false\n  atualizar-corpo: true\n'
      '  labels-cancelada: [wontfix]\n',
    );
    final i = c.issues;
    expect(i.createOnNewSpec, IssueCreateMode.automatic);
    expect(i.milestoneFromVersion, isFalse);
    expect(i.labels, ['enhancement', 'spec']);
    expect(i.labelsFor('correcao'), ['bug']);
    expect(i.labelsFor('recurso'), ['enhancement', 'spec']);
    expect(i.labelsFor(null), ['enhancement', 'spec']);
    expect(i.screens, isFalse);
    expect(i.commitScreens, isFalse);
    expect(i.updateBody, isTrue);
    expect(i.cancelledLabels, ['wontfix']);
    expect(ProjectConfig.parse(c.toYaml()), c);
    expect(
      ProjectConfig.parse('issues:\n  criar-ao-criar-spec: talvez\n')
          .issues
          .createOnNewSpec,
      IssueCreateMode.ask,
    );
    expect(
      ProjectConfig.parse('issues:\n  labels: []\n').issues.labels,
      isEmpty,
    );
  });

  test('bugs (SPEC-117): ignorar, teto, focos e agendar com padrão; o '
      'arquivo guarda o que difere e faz round trip', () {
    const d = BugsConfig();
    expect(d.ignore, containsAll(['*.g.dart', '*.freezed.dart', 'build/']));
    expect(d.ignore, containsAll(['vendor/', 'node_modules/']));
    expect(d.tokenCap, 300000);
    expect(d.focuses, BugFocus.defaults);
    expect(d.schedule, BugSchedule.off);
    expect(const ProjectConfig().toYaml(), isNot(contains('bugs:')));
    final c = ProjectConfig.parse(
      'bugs:\n  ignorar: [gen/, "*.pb.go"]\n  teto-tokens: 120000\n'
      '  focos: [seguranca, desempenho, inventado]\n  agendar: semanal\n',
    );
    expect(c.bugs.ignore, ['gen/', '*.pb.go']);
    expect(c.bugs.tokenCap, 120000);
    expect(c.bugs.focuses, [BugFocus.security, BugFocus.performance]);
    expect(c.bugs.schedule, BugSchedule.weekly);
    expect(c.toYaml(), contains('bugs:\n  ignorar: ["gen/","*.pb.go"]\n'));
    expect(c.toYaml(), contains('  agendar: semanal\n'));
    expect(ProjectConfig.parse(c.toYaml()), c);
    final only = const ProjectConfig().copyWith(
      bugs: const BugsConfig(schedule: BugSchedule.afterMerge),
    );
    expect(only.toYaml(), contains('bugs:\n  agendar: apos-merge\n'));
    expect(only.toYaml(), isNot(contains('teto-tokens')));
    expect(ProjectConfig.parse(only.toYaml()), only);
    final bad = ProjectConfig.parse(
      'bugs:\n  teto-tokens: muito\n  agendar: sempre\n',
    );
    expect(bad.bugs, const BugsConfig());
  });

  test('issues.labels-bug (SPEC-117 R14): padrão [bug], lê, grava e faz '
      'round trip', () {
    expect(const IssuesConfig().bugLabels, ['bug']);
    expect(ProjectConfig.parse('issues:\n  telas: false\n').issues.bugLabels, [
      'bug',
    ]);
    final c = ProjectConfig.parse('issues:\n  labels-bug: [bug, defeito]\n');
    expect(c.issues.bugLabels, ['bug', 'defeito']);
    expect(c.issues.isDefault, isFalse);
    expect(c.toYaml(), contains('labels-bug: ["bug","defeito"]'));
    expect(ProjectConfig.parse(c.toYaml()), c);
    expect(
      ProjectConfig.parse('issues:\n  labels-bug: []\n').issues.bugLabels,
      isEmpty,
    );
  });

  test('git: marcar-commits-de-agente (SPEC-048 R1): off by default, '
      'round trip, other keys kept', () {
    expect(const ProjectConfig().git.markAgentCommits, isFalse);
    expect(
      ProjectConfig.parse('specs: docs/specs\n').git.markAgentCommits,
      isFalse,
    );
    final on = ProjectConfig.parse(
      'specs: docs/specs\ngit:\n  marcar-commits-de-agente: sim\n',
    );
    expect(on.git.markAgentCommits, isTrue);
    expect(on.specsDir, 'docs/specs');
    expect(on.toYaml(), contains('git:\n  marcar-commits-de-agente: true\n'));
    expect(ProjectConfig.parse(on.toYaml()), on);
    expect(const ProjectConfig().toYaml(), isNot(contains('git:')));
    expect(
      const ProjectConfig(git: GitConfig(markAgentCommits: true)).isDefault,
      isFalse,
    );
  });

  test('dev: (SPEC-051 R1): short and long forms, round trip, absent = '
      'null', () {
    expect(ProjectConfig.parse('specs: docs/specs\n').dev, isNull);
    expect(const ProjectConfig().toYaml(), isNot(contains('dev:')));

    final short = ProjectConfig.parse(
      r'dev: npm run dev -- --port $PROMPTORIUM_PORT'
      '\n',
    );
    expect(
      short.dev,
      const DevServerConfig(
        command: r'npm run dev -- --port $PROMPTORIUM_PORT',
      ),
    );
    expect(short.dev!.readyText, isNull);
    expect(short.dev!.path, '/');
    expect(short.toYaml(), contains('dev: "npm run dev -- --port'));
    expect(ProjectConfig.parse(short.toYaml()), short);

    final long = ProjectConfig.parse(
      'dev:\n  comando: vite\n  pronto: ready in\n  caminho: login\n',
    );
    expect(long.dev!.command, 'vite');
    expect(long.dev!.readyText, 'ready in');
    expect(long.dev!.path, '/login');
    expect(long.toYaml(), contains('dev:\n  comando: vite\n'));
    expect(ProjectConfig.parse(long.toYaml()), long);

    final port = ProjectConfig.parse(
      'dev:\n  comando: vite\n  pronto: porta\n',
    );
    expect(port.dev!.readyText, isNull);
    expect(port.dev!.isShort, isTrue);
    expect(ProjectConfig.parse('dev:\n  pronto: porta\n').dev, isNull);
    expect(long.copyWith(dev: () => null).toYaml(), isNot(contains('dev:')));
  });

  test('validateSpecsDir', () {
    expect(ProjectConfig.validateSpecsDir('specs'), isNull);
    expect(ProjectConfig.validateSpecsDir('docs/specs'), isNull);
    for (final bad in [
      '',
      '../x',
      '/abs',
      'a/../b',
      '.git/x',
      '.promptorium',
      'com espaço',
      './a',
    ]) {
      expect(ProjectConfig.validateSpecsDir(bad), isNotNull, reason: bad);
    }
  });

  test('relativeDir: subfolder of the workspace only', () {
    expect(
      ProjectConfig.relativeDir('/r/app', '/r/app/docs/specs'),
      'docs/specs',
    );
    expect(ProjectConfig.relativeDir('/r/app/', '/r/app/docs/'), 'docs');
    expect(ProjectConfig.relativeDir('/r/app', '/r/app'), isNull);
    expect(ProjectConfig.relativeDir('/r/app', '/r/outro/docs'), isNull);
    expect(ProjectConfig.relativeDir('/r/app', '/r/application/x'), isNull);
  });

  test('round trip: only non-default values are written', () {
    expect(const ProjectConfig().isDefault, isTrue);
    const c = ProjectConfig(
      specsDir: 'docs/specs',
      testCommand: 'pytest -q && ruff check',
      baseBranch: 'develop',
      agent: 'implementer',
      subagents: [
        SpecSubagent(
          agent: 'spec-reviewer',
          when: SubagentWhen.specEnd,
          instruction: 'foco em testes',
        ),
      ],
    );
    final back = ProjectConfig.parse(c.toYaml());
    expect(back, c);
    expect(back.subagents.single.instruction, 'foco em testes');
    final onlyTests = ProjectConfig.parse(
      const ProjectConfig(testCommand: 'make test').toYaml(),
    );
    expect(onlyTests.specsDir, 'specs');
    expect(onlyTests.testCommand, 'make test');
    // Garbage falls back to the defaults.
    expect(ProjectConfig.parse('specs: ../fora'), const ProjectConfig());
    expect(ProjectConfig.parse(': : :'), const ProjectConfig());
  });

  test('round trip of the gate, hooks, worktree, reviewer and autopilot '
      'keys; invalid values fall back', () {
    const c = ProjectConfig(
      testCommand: 'flutter test',
      lintCommand: 'flutter analyze',
      buildCommand: 'flutter build linux',
      formatCommand: 'dart format {arquivo}',
      verification: VerificationConfig(
        attempts: 2,
        timeoutSeconds: 300,
        requireCleanTree: false,
      ),
      blockedCommands: ['git push --force*', 'rm -rf "x"'],
      worktree: WorktreeConfig(
        copy: ['.env', '.env.local'],
        prepare: 'flutter pub get',
        basePort: 4000,
      ),
      reviewer: ReviewerConfig(enabled: true, budgetUsd: 0.5, rounds: 3),
      autopilot: AutopilotConfig(parallel: 3, dailyBudgetUsd: 10),
    );
    final back = ProjectConfig.parse(c.toYaml());
    expect(back, c);
    expect(back.gate.attempts, 2);
    expect(back.gate.requireCommit, isTrue);
    expect(back.blockedCommands.last, 'rm -rf "x"');
    expect(back.worktree.copy, ['.env', '.env.local']);
    expect(back.reviewer.model, 'haiku');
    expect(back.autopilot.dailyBudgetUsd, 10);
    final odd = ProjectConfig.parse('''
verificacao:
  tentativas: muitas
  timeout: 0
  exigir-commit: nao
worktree:
  copiar: [../fora, /etc/passwd, .env]
  porta-base: -1
revisor: sim
autopilot:
  paralelo: 0
''');
    expect(odd.gate.attempts, 1);
    expect(odd.gate.timeoutSeconds, 600);
    expect(odd.gate.requireCommit, isFalse);
    expect(odd.worktree.copy, ['.env']);
    expect(odd.worktree.basePort, isNull);
    expect(odd.reviewer.enabled, isFalse);
    expect(odd.autopilot.parallel, isNull);
    // Only the specs folder differs: still not "default" for saving.
    expect(const ProjectConfig(specsDir: 'docs').isDefault, isFalse);
  });

  test('revisor: provedor e modelo-codex são lidos e gravados; sem eles, '
      'execucao (SPEC-102 R1, R4)', () {
    final old = ProjectConfig.parse(
      'revisor:\n  ligado: true\n  modelo: haiku\n  orcamento: 0.3\n'
      '  rodadas: 2\n',
    );
    expect(old.reviewer.provider, ReviewerProvider.execution);
    expect(old.reviewer.explicitProvider, isFalse);
    expect(old.reviewer.codexModel, isNull);
    // An old config is written back without the new keys.
    expect(old.toYaml(), isNot(contains('provedor')));
    expect(old.toYaml(), isNot(contains('modelo-codex')));

    const c = ProjectConfig(
      reviewer: ReviewerConfig(
        enabled: true,
        provider: ReviewerProvider.other,
        codexModel: 'gpt-6.1-terra',
      ),
    );
    final yaml = c.toYaml();
    expect(yaml, contains('  provedor: outro\n'));
    expect(yaml, contains('  modelo-codex: "gpt-6.1-terra"\n'));
    final back = ProjectConfig.parse(yaml);
    expect(back, c);
    expect(back.reviewer.explicitProvider, isTrue);
    for (final v in ReviewerProvider.values) {
      expect(
        ProjectConfig.parse('revisor:\n  provedor: $v\n').reviewer.provider,
        v,
      );
    }
    expect(
      ProjectConfig.parse('revisor:\n  provedor: gemini\n').reviewer.provider,
      ReviewerProvider.execution,
    );
  });

  test('contar-testes (SPEC-023 R5): on by default, "nao" turns it off and '
      'toYaml keeps it', () {
    expect(const ProjectConfig().gate.countTests, isTrue);
    expect(
      ProjectConfig.parse('verificacao:\n  tentativas: 2\n').gate.countTests,
      isTrue,
    );
    final off = ProjectConfig.parse(
      'testes: flutter test\nverificacao:\n  contar-testes: nao\n',
    );
    expect(off.gate.countTests, isFalse);
    expect(off.gate.attempts, 1);
    expect(off.toYaml(), contains('  contar-testes: nao'));
    expect(ProjectConfig.parse(off.toYaml()), off);
    expect(
      const ProjectConfig(verification: VerificationConfig(attempts: 2))
          .toYaml(),
      isNot(contains('contar-testes')),
    );
  });

  test('save / load / remove when back to the defaults', () async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-config-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    expect(ProjectConfig.loadSync(tmp.path).isDefault, isTrue);
    await ProjectConfig.save(
      tmp.path,
      const ProjectConfig(testCommand: 'npm test'),
    );
    expect(File('${tmp.path}/.promptorium/config.yml').existsSync(), isTrue);
    expect(ProjectConfig.loadSync(tmp.path).testCommand, 'npm test');
    await ProjectConfig.save(tmp.path, const ProjectConfig());
    expect(File('${tmp.path}/.promptorium/config.yml').existsSync(), isFalse);
  });

  test(
    'specs go to the configured folder; older ones stay reachable',
    () async {
      final tmp = Directory.systemTemp.createTempSync('promptorium-config-');
      final db = memoryDatabase();
      addTearDown(() async {
        await db.close();
        tmp.deleteSync(recursive: true);
      });
      final ws = await db
          .into(db.workspaces)
          .insertReturning(
            WorkspacesCompanion.insert(path: tmp.path, name: 'w'),
          );
      final service = SpecService(SpecsRepo(db), sessions: SessionsRepo(db));
      final first = await service.create(ws, title: 'Antiga');
      expect(first.path, startsWith('specs/SPEC-001'));
      await ProjectConfig.save(
        tmp.path,
        const ProjectConfig(specsDir: 'docs/specs'),
      );
      final second = await service.create(ws, title: 'Nova');
      expect(second.path, startsWith('docs/specs/SPEC-002'));
      expect(File('${tmp.path}/${second.path}').existsSync(), isTrue);
      // The old one is still readable and `sync` of the new folder keeps it.
      await service.sync(ws);
      expect(await service.read(ws, first), isNotNull);
      expect((await SpecsRepo(db).getByCode(ws.id, 'SPEC-001')), isNotNull);
    },
  );

  test('mergeSubagents adds the project defaults once', () {
    const own = [SpecSubagent(agent: 'a', when: SubagentWhen.specEnd)];
    const defaults = [
      SpecSubagent(agent: 'a', when: SubagentWhen.specEnd),
      SpecSubagent(agent: 'b', when: SubagentWhen.afterEach),
    ];
    expect(mergeSubagents(own, defaults).map((s) => s.agent), ['a', 'b']);
  });

  testWidgets('the form edits and saves .promptorium/config.yml', (
    tester,
  ) async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-config-');
    final db = memoryDatabase();
    addTearDown(() => tmp.deleteSync(recursive: true));
    final ws = (await tester.runAsync(
      () => db
          .into(db.workspaces)
          .insertReturning(
            WorkspacesCompanion.insert(path: tmp.path, name: 'meu-app'),
          ),
    ))!;
    String? picked;
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          agentListProvider.overrideWith((ref, path) async => const []),
          directoryPickerProvider.overrideWithValue(
            ({initialDirectory}) async =>
                picked ?? '${tmp.path}/docs/especificacoes',
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: ProjectConfigView(workspace: ws)),
        ),
      ),
    );
    expect(find.text('Configuração de meu-app'), findsOneWidget);

    // Folder chooser: a subfolder fills the field; one outside is refused.
    await tester.tap(find.byKey(const ValueKey('config-specs-pick')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('config-specs')))
          .controller!
          .text,
      'docs/especificacoes',
    );
    picked = '/outro/lugar';
    await tester.tap(find.byKey(const ValueKey('config-specs-pick')));
    await tester.pump();
    expect(find.byKey(const ValueKey('config-error')), findsOneWidget);
    picked = null;
    await tester.enterText(
      find.byKey(const ValueKey('config-specs')),
      'docs/specs',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('config-specs-warning')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('config-tests')),
      'make test',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('config-save')));
    await tester.tap(find.byKey(const ValueKey('config-save')));
    // Real file IO (several awaits): alternate real time and the fake clock
    // until it is saved and shown (the suite may run under load).
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    for (var i = 0; DateTime.now().isBefore(deadline); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (i >= 12 &&
          ProjectConfig.loadSync(tmp.path).specsDir == 'docs/specs' &&
          find
              .byKey(const ValueKey('config-specs-warning'))
              .evaluate()
              .isEmpty) {
        break;
      }
    }
    final saved = ProjectConfig.loadSync(tmp.path);
    expect(saved.specsDir, 'docs/specs');
    expect(saved.testCommand, 'make test');
    // Saved: the "specs already existing stay" warning is gone.
    expect(find.byKey(const ValueKey('config-specs-warning')), findsNothing);

    // The "saved" toast sits over the bottom of the form: out of the way.
    ScaffoldMessenger.of(
      tester.element(find.byKey(const ValueKey('config-save'))),
    ).removeCurrentSnackBar();
    await tester.pump();

    // Invalid folder: error, nothing written.
    await tester.enterText(
      find.byKey(const ValueKey('config-specs')),
      '../fora',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('config-save')));
    await tester.tap(find.byKey(const ValueKey('config-save')));
    await tester.pump();
    expect(find.byKey(const ValueKey('config-error')), findsOneWidget);
    expect(ProjectConfig.loadSync(tmp.path).specsDir, 'docs/specs');
  });

  test('review: corrigir-ci: automatico (SPEC-073 R13, P1)', () {
    final c = ProjectConfig.parse('review:\n  corrigir-ci: automatico\n');
    expect(c.autoFixCi, isTrue);
    expect(c.autoResolveConflicts, isFalse);
    expect(c.toYaml(), contains('review:\n  corrigir-ci: automatico\n'));
    expect(ProjectConfig.parse(c.toYaml()), c);
    expect(
      ProjectConfig.parse('review:\n  corrigir-ci: manual\n').autoFixCi,
      isFalse,
    );
    expect(const ProjectConfig().autoFixCi, isFalse);
  });

  // SPEC-085 R4, R15.
  test('segredos.ignorar round-trips', () {
    const c = ProjectConfig(
      secretIgnore: ['test/fixtures/**', 'docs/exemplos/*.env.example'],
    );
    final yaml = c.toYaml();
    expect(yaml, contains('segredos:\n  ignorar:\n    - "test/fixtures/**"'));
    expect(ProjectConfig.parse(yaml).secretIgnore, c.secretIgnore);
    expect(
      ProjectConfig.parse('segredos:\n  ignorar: ["a/**"]\n').secretIgnore,
      ['a/**'],
    );
    expect(const ProjectConfig().secretIgnore, isEmpty);
  });

  group('permissoes: (SPEC-118 R5)', () {
    test('map, list and arrow forms; level as written', () {
      final c = ProjectConfig.parse('''
permissoes:
  "supabase db push*": HUMAN ONLY
  "git push*": auto
''');
      expect(c.permissionRules, const [
        ProjectPermissionRule('supabase db push*', 'HUMAN ONLY'),
        ProjectPermissionRule('git push*', 'auto'),
      ]);
      expect(c.permissionRules.first.level, PermissionLevel.humanOnly);
      expect(c.permissionRules.last.level, PermissionLevel.auto);

      final l = ProjectConfig.parse('''
permissoes:
  - "terraform apply*": HUMAN ONLY
  - padrao: "make deploy*"
    nivel: ask
  - "npm publish* → HUMAN ONLY"
  - "sem nível"
''');
      expect(
        [for (final r in l.permissionRules) r.pattern],
        ['terraform apply*', 'make deploy*', 'npm publish*'],
      );
      expect(l.permissionRules[1].level, PermissionLevel.ask);
      expect(l.permissionRules[2].level, PermissionLevel.humanOnly);
    });

    test('unknown level is kept (shown as ignored) and round trips', () {
      final c = ProjectConfig.parse(
        'permissoes:\n  "x*": TALVEZ\n  "y*": HUMAN ONLY\n',
      );
      expect(c.permissionRules.first.level, isNull);
      final back = ProjectConfig.parse(c.toYaml());
      expect(back.permissionRules, c.permissionRules);
      expect(back, c);
      expect(const ProjectConfig().permissionRules, isEmpty);
      expect(
        ProjectConfig.parse('testes: x').toYaml(),
        isNot(contains('permissoes')),
      );
    });
  });
}
