import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_cli.dart';
import 'package:promptorium/core/claude/readonly_run.dart'
    show PlannerException;
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/workspace_assets.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/app_settings_repo.dart';
import 'package:promptorium/features/ideas/idea_import.dart' show ideaMaxChars;
import 'package:promptorium/features/project/environment_check.dart'
    show environmentProbeProvider;
import 'package:promptorium/features/project/cost_estimate.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/project/project_plan.dart';
import 'package:promptorium/features/project/project_templates.dart';
import 'package:promptorium/features/board/widgets/run_spec_dialog.dart';
import 'package:promptorium/features/project/project_screen.dart';
import 'package:promptorium/features/project/spec_auto_planner.dart';
import 'package:promptorium/features/project/widgets/first_run_host.dart';
import 'package:promptorium/features/specs/spec_action.dart';
import 'package:promptorium/features/specs/spec_design.dart';
import 'package:promptorium/features/specs/spec_file.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';
import 'environment_check_test.dart' show FakeProbe;
import '../../ui/preferences_test.dart' show unmount;
import '../sessions/session_test_utils.dart' show FakeCli;
import 'spec_auto_planner_test.dart' show answerFor;
import '../../helpers/temp_dir.dart';

const vision = VisionPlan(
  name: 'Receitas da família',
  summary: 'App de receitas.',
  audience: 'Seis pessoas.',
  mvp: ['Cadastro de receitas', 'Lista de compras'],
  outOfScope: ['Modo offline'],
  openQuestions: ['Como entram no app?'],
);

const stack = StackPlan(
  decisions: [
    StackDecision(
      area: 'Banco',
      choice: 'PostgreSQL',
      why: 'Relações simples.',
      alternatives: ['SQLite'],
    ),
    StackDecision(
      area: 'Deploy',
      choice: StackDecision.undecided,
      alternatives: ['VPS'],
    ),
  ],
  claudeMd: '# Receitas',
);

const roadmap = Roadmap(
  specs: [
    RoadmapSpec(
      code: 'S1',
      title: 'Esqueleto',
      phase: RoadmapPhase.foundation,
      requirements: [(id: 'R1', text: 'Criar o projeto')],
    ),
    RoadmapSpec(
      code: 'S2',
      title: 'Receitas',
      phase: RoadmapPhase.mvp,
      requirements: [(id: 'R1', text: 'CRUD'), (id: 'R2', text: 'Fotos')],
      dependsOn: ['S1'],
    ),
    RoadmapSpec(
      code: 'S3',
      title: 'Busca',
      phase: RoadmapPhase.mvp,
      requirements: [(id: 'R1', text: 'Por ingrediente')],
      dependsOn: ['S1', 'S2'],
    ),
  ],
  later: ['App nativo'],
);

/// Projeto screen on workspace `/r` with [data] at [step] (no plan when
/// [data] is null).
Future<(ProviderContainer, AppDatabase)> pumpProject(
  WidgetTester tester, {
  ProjectPlanData? data,
  ProjectStep step = ProjectStep.vision,
  bool materialized = false,
  bool withWorkspace = true,
  Size size = const Size(1440, 900),
  String path = '/r',
  String? subscription = 'max',
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = memoryDatabase();
  addTearDown(db.close);
  final cli = FakeCli();
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      currentBranchProvider.overrideWith((ref, root) async => 'main'),
      claudeProcessStarterProvider.overrideWithValue(cli.start),
      // The Começar "Ambiente" (SPEC-072): no real git or claude.
      environmentProbeProvider.overrideWithValue(FakeProbe()),
      providerAvailabilityProvider.overrideWith(
        (ref, id) async => ProviderAvailability(
          ProviderStatus.ready,
          '',
          subscriptionType: subscription,
        ),
      ),
    ],
  );
  if (withWorkspace) {
    final ws = await db
        .into(db.workspaces)
        .insertReturning(
          WorkspacesCompanion.insert(
            path: path,
            name: path.split(RegExp(r'[\\/]')).last,
          ),
        );
    await AppSettingsRepo(db).setInt(AppSettingKeys.activeWorkspace, ws.id);
    if (data != null) {
      await db
          .into(db.projectPlans)
          .insert(
            ProjectPlansCompanion.insert(
              workspaceId: Value(ws.id),
              step: Value(step.name),
              data: Value(data.encode()),
              materializedAt: Value(materialized ? DateTime(2026) : null),
            ),
          );
    }
  }
  await c.read(appSettingsProvider.notifier).load();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: ProjectScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (c, db);
}

/// The agent of the queue, whose rounds a test can hold or fail.
class QueueDesigner extends SpecDesigner {
  QueueDesigner(super.ref);

  final calls = <String>[];
  final gates = <String, Completer<void>>{};
  final failures = <String>{};

  /// Requirements and questions a round adds, by code.
  final extras = <String, ({int requirements, int questions})>{};

  @override
  Future<AutoPlanAnswer> refineAndPlan(
    Workspace ws,
    String specText, {
    Map<String, String> dependencyPlans = const {},
    Future<void>? cancelled,
  }) async {
    final code = SpecDocument.parse(specText).id!;
    calls.add(code);
    var stopped = false;
    final gate = gates[code];
    if (gate != null) {
      await Future.any([
        gate.future,
        if (cancelled != null) cancelled.then((_) => stopped = true),
      ]);
    }
    if (stopped) throw const SpecActionCancelled();
    if (failures.contains(code)) {
      throw const PlannerException(
        'A resposta removeu o requisito R3. A spec ficou como estava.',
      );
    }
    final extra = extras[code];
    return applyAutoPlanAnswer(
      specText,
      answerFor(
        specText,
        extra: extra?.requirements ?? 0,
        questions: extra?.questions ?? 0,
      ),
    );
  }
}

/// "Revisar e criar" on a real repository [tmp], with the queue on and
/// without animations (the spinner would never settle).
class QueueScreen {
  QueueScreen(this.tester, this.tmp);

  final WidgetTester tester;
  final Directory tmp;
  late ProviderContainer c;
  late QueueDesigner designer;
  final visible = ValueNotifier(true);

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> pump({
    Size size = const Size(1440, 900),
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    addTearDown(db.close);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        currentBranchProvider.overrideWith((ref, root) async => 'main'),
        claudeProcessStarterProvider.overrideWithValue(FakeCli().start),
        environmentProbeProvider.overrideWithValue(FakeProbe()),
        providerAvailabilityProvider.overrideWith(
          (ref, id) async =>
              const ProviderAvailability(ProviderStatus.ready, ''),
        ),
        specDesignerProvider.overrideWith(
          (ref) => designer = QueueDesigner(ref),
        ),
        ...overrides,
      ],
    );
    c.read(specDesignerProvider);
    await tester.runAsync(() async {
      for (final args in [
        ['init', '-q'],
        ['config', 'user.email', 't@t'],
        ['config', 'user.name', 't'],
        ['commit', '-q', '--allow-empty', '-m', 'inicio'],
      ]) {
        await Process.run('git', args, workingDirectory: tmp.path);
      }
      final ws = await db
          .into(db.workspaces)
          .insertReturning(
            WorkspacesCompanion.insert(path: tmp.path, name: 'r'),
          );
      await AppSettingsRepo(db).setInt(AppSettingKeys.activeWorkspace, ws.id);
      await db
          .into(db.projectPlans)
          .insert(
            ProjectPlansCompanion.insert(
              workspaceId: Value(ws.id),
              step: Value(ProjectStep.create.name),
              data: Value(
                const ProjectPlanData(
                  vision: vision,
                  stack: stack,
                  roadmap: roadmap,
                ).encode(),
              ),
            ),
          );
      await c.read(appSettingsProvider.notifier).load();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                ValueListenableBuilder(
                  valueListenable: visible,
                  builder: (_, shown, _) =>
                      shown ? const ProjectScreen() : const SizedBox(),
                ),
                const FirstRunHost(),
              ],
            ),
          ),
        ),
      ),
    );
    await until(() => key('project-create').evaluate().isNotEmpty);
    addTearDown(() => unmount(tester, c));
  }

  /// Real IO does not run under FakeAsync: lets it run until [cond].
  Future<void> until(bool Function() cond) async {
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    for (var i = 0; DateTime.now().isBefore(deadline); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 4)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (i >= 2 && cond()) return;
    }
    fail('condição não atingida');
  }

  Future<void> create() async {
    await tester.ensureVisible(key('project-create'));
    await tester.tap(key('project-create'));
    await tester.pump();
  }

  AutoPlanQueue? get queue =>
      c.read(specAutoPlannerProvider).queues.values.firstOrNull;

  Future<void> finished() =>
      until(() => queue?.phase == AutoPlanPhase.finished);

  String headline() =>
      tester.widget<Text>(key('project-queue-headline')).data ?? '';

  String status(String code) =>
      tester.widget<Text>(key('project-queue-status-$code')).data ?? '';
}

Future<ProjectPlanData> stored(AppDatabase db) async {
  final row = await db.select(db.projectPlans).getSingle();
  return ProjectPlanData.decode(row.data);
}

void main() {
  testWidgets('without a workspace offers a new project; without a plan '
      'starts one', (tester) async {
    var (c, _) = await pumpProject(tester, withWorkspace: false);
    // No workspace: the "Começar" screen (UX v2, U7).
    expect(find.byKey(const ValueKey('start-screen')), findsOneWidget);
    expect(find.byKey(const ValueKey('start-back')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('start-origin-clone')));
    await tester.pump();
    expect(find.byKey(const ValueKey('start-clone-url')), findsOneWidget);
    await unmount(tester, c);

    (c, _) = await pumpProject(tester);
    expect(find.text('Planejar r'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-start')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('project-step-vision')), findsOneWidget);
    expect(find.text('Conte a ideia'), findsOneWidget);
    // Only Visão can be opened while the plan is empty.
    await tester.tap(find.byKey(const ValueKey('project-stepper-roadmap')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('project-step-vision')), findsOneWidget);
    await unmount(tester, c);
  });

  testWidgets('Visão shows the conversation, the plan and the quick replies '
      'of the last answer; Próximo opens Stack', (tester) async {
    final (c, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(
        messages: [
          PlanMessage(fromUser: true, text: 'Quero um app de receitas'),
          PlanMessage(
            fromUser: false,
            text: 'Como as pessoas entram?',
            note: 'Plano atualizado · MVP +2',
            suggestions: ['Link mágico', 'Google'],
          ),
        ],
        vision: vision,
        stack: stack,
      ),
    );
    expect(find.text('Quero um app de receitas'), findsOneWidget);
    expect(find.text('Plano atualizado · MVP +2'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('project-suggestion-Link mágico')),
      findsOneWidget,
    );
    expect(find.text('Receitas da família'), findsOneWidget);
    expect(find.text('Lista de compras'), findsOneWidget);
    expect(find.text('Em aberto · 1'), findsOneWidget);
    expect(find.text('MVP com 2 funcionalidades'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('project-vision-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('project-step-stack')), findsOneWidget);
    final row = await db.select(db.projectPlans).getSingle();
    expect(row.step, 'stack');
    await unmount(tester, c);
  });

  testWidgets('the stepper shows the branch of the Começar screen '
      '(SPEC-072 R6)', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-stepper-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/.promptorium/config.yml')
      ..createSync(recursive: true)
      ..writeAsStringSync('branch-base: trunk\n');
    final (c, _) = await pumpProject(
      tester,
      data: const ProjectPlanData(vision: vision),
      path: tmp.path,
    );
    expect(find.text('git init · trunk · commit inicial'), findsOneWidget);
    await unmount(tester, c);
  });

  testWidgets('Revisar e criar shows Custo e tempo and the queue time; the '
      'stepper counts calls on a subscription plan and dollars with an API '
      'key (SPEC-072 R8, R10)', (tester) async {
    const data = ProjectPlanData(
      vision: vision,
      stack: stack,
      roadmap: roadmap,
    );
    var (c, db) = await pumpProject(
      tester,
      data: data,
      step: ProjectStep.create,
    );
    final ws = (await db.select(db.workspaces).get()).single;
    await c
        .read(appSettingsProvider.notifier)
        .set(
          AppSettingKeys.plannerCalls(ws.id),
          const PlannerCalls({'visao': 2, 'stack': 1, 'roadmap': 1}).encode(),
        );
    await c
        .read(appSettingsProvider.notifier)
        .set(AppSettingKeys.refineRounds, '[110,120,130]');
    await tester.pumpAndSettle();
    expect(find.text('Planner · 4 chamadas'), findsOneWidget);
    expect(find.byKey(const ValueKey('project-cost')), findsOneWidget);
    expect(
      find.text('4 chamadas feitas (visão 2, stack 1, roadmap 1)'),
      findsOneWidget,
    );
    expect(
      find.text('3 specs × ~2 min ≈ 6 min · mediana de 3 rodadas'),
      findsOneWidget,
    );
    expect(find.text('Refina e planeja as 3 specs · ~6 min'), findsOneWidget);
    expect(find.byKey(const ValueKey('usage-quota-note')), findsOneWidget);
    await unmount(tester, c);

    // API key: dollars, and the ceiling in "Uso".
    (c, db) = await pumpProject(
      tester,
      data: data,
      step: ProjectStep.create,
      subscription: null,
    );
    final ws2 = (await db.select(db.workspaces).get()).single;
    await (db.update(db.projectPlans)
          ..where((p) => p.workspaceId.equals(ws2.id)))
        .write(const ProjectPlansCompanion(costUsd: Value(0.42)));
    await tester.pumpAndSettle();
    expect(find.text('Planner · \$0.42'), findsOneWidget);
    expect(find.byKey(const ValueKey('usage-api')), findsOneWidget);
    await unmount(tester, c);
  });

  testWidgets('Stack: the Comandos block shows each config.yml key, locks '
      'what the config.yml has, and editing marks the CLAUDE.md stale; '
      '"Detectar do repositório" fills only the empty lines (SPEC-072 R12, '
      'R14)', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-cmds-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/.promptorium/config.yml')
      ..createSync(recursive: true)
      ..writeAsStringSync('testes: flutter test\nbranch-base: main\n');
    File('${tmp.path}/pubspec.yaml').writeAsStringSync(
      'name: loja\ndependencies:\n  flutter:\n    sdk: flutter\n',
    );
    final (c, db) = await pumpProject(
      tester,
      path: tmp.path,
      data: const ProjectPlanData(
        vision: vision,
        stack: StackPlan(
          decisions: [StackDecision(area: 'App', choice: 'Flutter')],
          claudeMd: '# Loja',
          commands: StackCommands(run: 'flutter run -d linux', test: 'x'),
        ),
      ),
      step: ProjectStep.stack,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('commands-card')), findsOneWidget);
    expect(find.text('worktree.preparar'), findsOneWidget);
    expect(find.text('executar'), findsOneWidget);
    String badge(String k) =>
        tester.widget<Text>(find.byKey(ValueKey('commands-$k-badge'))).data!;
    expect(badge('test'), 'já existe');
    expect(badge('run'), 'novo');
    expect(badge('dev'), 'não se aplica');
    // The existing value, read-only.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('commands-test')),
        matching: find.text('flutter test'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('project-claudemd-refresh')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('commands-run')),
      'flutter run -d macos',
    );
    await tester.pumpAndSettle();
    var s = (await stored(db)).stack;
    expect(s.commands.run, 'flutter run -d macos');
    expect(s.claudeMdStale, isTrue);
    expect(find.byKey(const ValueKey('project-claudemd-refresh')), findsOne);

    // pubspec.yaml: the detection fills install, lint and format only.
    await tester.tap(find.byKey(const ValueKey('commands-detect')));
    await tester.pumpAndSettle();
    s = (await stored(db)).stack;
    expect(s.commands.install, 'flutter pub get');
    expect(s.commands.lint, 'flutter analyze');
    expect(s.commands.run, 'flutter run -d macos');
    expect(find.textContaining('lido de pubspec.yaml'), findsOneWidget);

    // "Saúde do projeto" opens the Saúde with "Analisar repositório".
    await tester.tap(find.byKey(const ValueKey('project-health-open')));
    await tester.pumpAndSettle();
    expect(find.text('Analisar repositório'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await unmount(tester, c);
  });

  testWidgets('Revisar e criar lists the config.yml; it opens to show + and = '
      '(SPEC-072 R13)', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-cfgrow-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/.promptorium/config.yml')
      ..createSync(recursive: true)
      ..writeAsStringSync('testes: flutter test\nbranch-base: main\n');
    final (c, _) = await pumpProject(
      tester,
      path: tmp.path,
      data: ProjectPlanData(
        vision: vision,
        stack: stack.copyWith(
          commands: const StackCommands(
            run: 'flutter run -d linux',
            format: 'dart format',
          ),
        ),
        roadmap: roadmap,
      ),
      step: ProjectStep.create,
    );
    expect(find.byKey(const ValueKey('project-config-row')), findsOneWidget);
    expect(find.text('M  '), findsOneWidget);
    expect(find.text('2 linhas novas · 2 mantidas'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-config-row')));
    await tester.pumpAndSettle();
    expect(find.text('+  executar: flutter run -d linux'), findsOneWidget);
    expect(find.text('+  formatar: dart format {arquivo}'), findsOneWidget);
    expect(find.text('=  testes: flutter test'), findsOneWidget);
    expect(find.text('da stack ({arquivo} acrescentado)'), findsOneWidget);
    await unmount(tester, c);
  });

  testWidgets('Stack: an alternative becomes the choice and marks the '
      'CLAUDE.md as stale', (tester) async {
    final (c, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(vision: vision, stack: stack),
      step: ProjectStep.stack,
    );
    expect(find.text('decidir'), findsOneWidget);
    expect(find.text('# Receitas'), findsOneWidget);
    // An alternative is a chip with its label's width, not a whole row.
    expect(
      tester
          .getSize(find.byKey(const ValueKey('project-stack-alt-Banco-SQLite')))
          .width,
      lessThan(160),
    );
    await tester.tap(
      find.byKey(const ValueKey('project-stack-alt-Banco-SQLite')),
    );
    await tester.pumpAndSettle();
    expect(find.text('sua escolha'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('project-stack-alt-Banco-PostgreSQL')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('project-claudemd-refresh')), findsOne);
    final s = (await stored(db)).stack;
    expect(s.decisions.first.choice, 'SQLite');
    expect(s.claudeMdStale, isTrue);
    await unmount(tester, c);
  });

  testWidgets('Roadmap shows the phases and the order; Revisar e criar lists '
      'what will be written; a created project shows the summary', (
    tester,
  ) async {
    var (c, _) = await pumpProject(
      tester,
      data: const ProjectPlanData(
        vision: vision,
        stack: stack,
        roadmap: roadmap,
      ),
      step: ProjectStep.roadmap,
    );
    expect(find.textContaining('3 specs · 4 etapas'), findsWidgets);
    expect(find.byKey(const ValueKey('roadmap-spec-2')), findsOne);
    expect(find.text('R2 · Fotos'), findsOneWidget); // the steps of a card
    expect(find.text('App nativo'), findsOneWidget);
    expect(find.text('S1 sozinha · Esqueleto'), findsOneWidget);
    expect(find.text('S2 sozinha · Receitas'), findsOneWidget);
    expect(find.text('S3 sozinha · Busca'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('project-roadmap-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('project-step-create')), findsOneWidget);
    expect(find.text('A  CLAUDE.md'), findsOneWidget);
    expect(find.text('A  specs/SPEC-…-esqueleto.md'), findsOneWidget);
    expect(find.byKey(const ValueKey('project-create')), findsOneWidget);
    expect(find.byKey(const ValueKey('project-run-first')), findsOneWidget);
    await unmount(tester, c);

    (c, _) = await pumpProject(
      tester,
      data: const ProjectPlanData(
        vision: vision,
        stack: stack,
        roadmap: roadmap,
      ),
      step: ProjectStep.create,
      materialized: true,
    );
    expect(find.text('Projeto criado'), findsOneWidget);
    expect(find.byKey(const ValueKey('project-create')), findsNothing);
    expect(find.text('Ver quadro'), findsOneWidget);
    await unmount(tester, c);
  });

  testWidgets('Roadmap edits: a spec and its dependencies; new spec; delete '
      'a spec; regenerating asks after edits', (tester) async {
    final (c, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(
        vision: vision,
        stack: stack,
        roadmap: roadmap,
      ),
      step: ProjectStep.roadmap,
    );
    Future<Roadmap> saved() async => (await stored(db)).roadmap;
    Finder inCard(int i, String key) => find.descendant(
      of: find.byKey(ValueKey('roadmap-spec-$i')),
      matching: find.byKey(ValueKey(key)),
    );

    // Edit S3: new title, drops S2 as a dependency.
    await tester.tap(inCard(2, 'roadmap-spec-edit'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('roadmap-spec-editor')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('roadmap-spec-title')),
      'Busca e filtros',
    );
    await tester.tap(find.byKey(const ValueKey('roadmap-spec-dep-S2')));
    await tester.tap(find.byKey(const ValueKey('roadmap-editor-save')));
    await tester.pumpAndSettle();
    var r = await saved();
    expect(r.edited, isTrue);
    expect(r.specs[2].title, 'Busca e filtros');
    expect(r.specs[2].dependsOn, ['S1']);
    expect(find.text('Busca e filtros'), findsOneWidget);
    expect(find.textContaining('editado por você'), findsWidgets);

    // New spec of the MVP ("+ Spec do MVP"): needs a title; waits for the
    // foundation; the editor warns when it has too many steps.
    await tester.tap(find.byKey(const ValueKey('roadmap-add-MVP')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('roadmap-editor-save')));
    await tester.pumpAndSettle();
    expect(find.text('Informe o título da spec.'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('roadmap-spec-title')),
      'Lista de compras',
    );
    await tester.enterText(
      find.byKey(const ValueKey('roadmap-spec-requirements')),
      [for (var i = 1; i <= 7; i++) 'R$i · Passo $i'].join('\n'),
    );
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('roadmap-spec-steps-hint')))
          .data,
      contains('7 etapas: grande demais para um PR'),
    );
    await tester.tap(find.byKey(const ValueKey('roadmap-editor-save')));
    await tester.pumpAndSettle();
    r = await saved();
    expect(r.specs.last.code, 'S4');
    expect(r.specs.last.requirements, hasLength(7));
    expect(r.specs.last.dependsOn, ['S1']); // MVP: waits for the foundation
    expect(find.textContaining('S4 tem mais de 6 requisitos'), findsOneWidget);

    // Rename the foundation spec + requirements.
    await tester.tap(inCard(0, 'roadmap-spec-edit'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('roadmap-spec-title')),
      'Esqueleto do app',
    );
    await tester.enterText(
      find.byKey(const ValueKey('roadmap-spec-requirements')),
      'R1 · Projeto roda\nTestes rodam',
    );
    await tester.tap(find.byKey(const ValueKey('roadmap-editor-save')));
    await tester.pumpAndSettle();
    r = await saved();
    expect(r.specs[0].title, 'Esqueleto do app');
    expect(r.specs[0].requirements.map((q) => q.id), ['R1', 'R2']);

    // Delete S2: gone, and removed from the others' dependencies.
    await tester.tap(inCard(1, 'roadmap-spec-edit'));
    await tester.pumpAndSettle();
    expect(find.text('Excluir spec'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('roadmap-editor-delete')));
    await tester.pumpAndSettle();
    r = await saved();
    expect(r.specs.map((s) => s.code), ['S1', 'S3', 'S4']);

    // Regenerate after edits: asks first (cancel keeps everything).
    await tester.tap(find.byKey(const ValueKey('project-roadmap-again')));
    await tester.pumpAndSettle();
    expect(find.text('Regerar o roadmap?'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect((await saved()).specs, hasLength(3));
    await unmount(tester, c);
  });

  testWidgets('Depois: an idea opens its actions; empty spec and removal', (
    tester,
  ) async {
    final (c, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(
        vision: vision,
        stack: stack,
        roadmap: Roadmap(
          specs: [
            RoadmapSpec(
              code: 'S1',
              title: 'Esqueleto',
              phase: RoadmapPhase.foundation,
              requirements: [(id: 'R1', text: 'Criar o projeto')],
            ),
          ],
          later: ['App nativo', 'Modo offline'],
        ),
      ),
      step: ProjectStep.roadmap,
    );
    await tester.tap(find.byKey(const ValueKey('roadmap-idea-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('roadmap-idea-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('roadmap-idea-plan')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('roadmap-idea-empty')));
    await tester.pumpAndSettle();
    var r = (await stored(db)).roadmap;
    expect(r.specs.last.title, 'App nativo');
    expect(r.specs.last.phase, RoadmapPhase.mvp);
    expect(r.later, ['Modo offline']);
    expect(find.byKey(const ValueKey('roadmap-idea-dialog')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('roadmap-idea-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('roadmap-idea-remove')));
    await tester.pumpAndSettle();
    r = (await stored(db)).roadmap;
    expect(r.later, isEmpty);
    expect(find.text('Modo offline'), findsNothing);
    await unmount(tester, c);
  });

  testWidgets('repository with code: Saúde tab, "Analisar repositório" '
      'fills the empty config (UX v2, U6)', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-health-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/pubspec.yaml').writeAsStringSync(
      'name: x\ndependencies:\n  flutter:\n    sdk: flutter\n',
    );
    final (c, _) = await pumpProject(tester, path: tmp.path);
    // Real file IO (code detection, config, memory) does not run under
    // FakeAsync: let it run, then pump, until the tab shows.
    Future<void> settleIo(bool Function() until) async {
      // Bounded by real time, not by turns: with the full suite running
      // files in parallel each turn takes longer than its 20 ms.
      final deadline = DateTime.now().add(const Duration(seconds: 45));
      for (var i = 0; DateTime.now().isBefore(deadline); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (i >= 2 && until()) return;
      }
    }

    await settleIo(
      () => find.byKey(const ValueKey('project-health')).evaluate().isNotEmpty,
    );
    expect(find.byKey(const ValueKey('project-tab-health')), findsOneWidget);
    expect(find.byKey(const ValueKey('project-health')), findsOneWidget);
    await settleIo(
      () => find.text('Nenhuma spec executada ainda.').evaluate().isNotEmpty,
    );
    expect(find.text('Nenhuma spec executada ainda.'), findsOneWidget);
    await settleIo(
      () => find.byKey(const ValueKey('health-config')).evaluate().isNotEmpty,
    );
    expect(
      find.text('sem gate: "Analisar repositório" sugere'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('health-analyze')));
    await settleIo(
      () => find.byKey(const ValueKey('analyze-dialog')).evaluate().isNotEmpty,
    );
    expect(find.byKey(const ValueKey('analyze-dialog')), findsOneWidget);
    expect(find.text('Stack: Flutter'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('analyze-apply')));
    await settleIo(() => find.text('gate ligado').evaluate().isNotEmpty);
    expect(ProjectConfig.loadSync(tmp.path).testCommand, 'flutter test');
    expect(find.text('gate ligado'), findsOneWidget);
    expect(find.textContaining('Stack detectada: Flutter'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmount(tester, c);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('SPEC-057: Visão imports a file into "Conte a ideia"', (
    tester,
  ) async {
    final (c, _) = await pumpProject(tester, data: const ProjectPlanData());
    expect(find.byKey(const ValueKey('idea-import')), findsOneWidget);
    expect(
      find.textContaining('Já tem uma proposta escrita? Importe o texto dela.'),
      findsOneWidget,
    );
    final tmp = Directory.systemTemp.createTempSync('project-idea-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final f = File('${tmp.path}/proposta-escola.md')
      ..writeAsStringSync('## Público\nDonos de escolas pequenas.\n');
    tester
        .widget<DropTarget>(find.byKey(const ValueKey('idea-drop')))
        .onDragDone!(
      DropDoneDetails(
        files: [DropItemFile(f.path)],
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (find.byKey(const ValueKey('idea-source')).evaluate().isNotEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('project-idea')),
    );
    expect(field.controller!.text, '## Público\nDonos de escolas pequenas.');
    expect(
      find.text('Markdown · 37 caracteres carregados no campo'),
      findsOneWidget,
    );
    expect(find.text('37 / 40.000'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('project-idea')),
      'a' * (ideaMaxChars + 1),
    );
    await tester.pump();
    expect(field.controller!.text.length, ideaMaxChars);
    await unmount(tester, c);
  });

  testWidgets('SPEC-057: in the minimum window the choice scrolls into view', (
    tester,
  ) async {
    final (c, _) = await pumpProject(
      tester,
      data: const ProjectPlanData(),
      size: const Size(1100 - 56, 700 - 72),
    );
    final idea = find.byKey(const ValueKey('project-idea'));
    await tester.enterText(idea, 'App para escola de dança.');
    await tester.pump();
    final tmp = Directory.systemTemp.createTempSync('project-idea-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final f = File('${tmp.path}/proposta.txt')..writeAsStringSync('Pix.');
    tester
        .widget<DropTarget>(find.byKey(const ValueKey('idea-drop')))
        .onDragDone!(
      DropDoneDetails(
        files: [DropItemFile(f.path)],
        localPosition: Offset.zero,
        globalPosition: Offset.zero,
      ),
    );
    final confirm = find.byKey(const ValueKey('idea-choice-confirm'));
    for (var i = 0; i < 20 && confirm.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // No ensureVisible: the field scrolled the choice into the window.
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(idea).controller!.text,
      'App para escola de dança.\n\nPix.',
    );
    await unmount(tester, c);
  });

  testWidgets('every step fits the minimum window (1100×700)', (tester) async {
    for (final step in ProjectStep.values) {
      final (c, _) = await pumpProject(
        tester,
        data: const ProjectPlanData(
          messages: [
            PlanMessage(fromUser: true, text: 'Quero um app de receitas'),
            PlanMessage(
              fromUser: false,
              text: 'Como as pessoas entram?',
              suggestions: ['Link mágico', 'Google', 'Senha da família'],
            ),
          ],
          vision: vision,
          stack: stack,
          roadmap: roadmap,
        ),
        step: step,
        size: const Size(1100 - 56, 700 - 72),
      );
      expect(find.byKey(ValueKey('project-step-${step.name}')), findsOne);
      expect(tester.takeException(), isNull, reason: step.name);
      await unmount(tester, c);
    }
  });

  testWidgets('Apagar projeto lists what goes away and needs the project '
      'name', (tester) async {
    final (c, _) = await pumpProject(
      tester,
      data: const ProjectPlanData(vision: vision),
    );
    await tester.tap(find.byKey(const ValueKey('project-delete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('delete-project-dialog')), findsOneWidget);
    expect(find.text('Apagar o projeto r?'), findsOneWidget);
    // /r is too close to the root: refused before any typing.
    expect(find.textContaining('não pode ser apagada pelo app'), findsOne);
    FilledButton confirm() => tester.widget<FilledButton>(
      find.byKey(const ValueKey('delete-project-confirm')),
    );
    expect(confirm().onPressed, isNull);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await unmount(tester, c);

    // A normal path: the name must be typed exactly.
    final (c2, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(vision: vision),
      // A path with a drive on Windows: one without is refused there.
      path: Platform.isWindows
          ? r'D:\workspace\receitas'
          : '/home/x/workspace/receitas',
    );
    await tester.tap(find.byKey(const ValueKey('project-delete')));
    await tester.pumpAndSettle();
    expect(confirm().onPressed, isNull);
    await tester.enterText(
      find.byKey(const ValueKey('delete-project-name')),
      'receita',
    );
    await tester.pump();
    expect(confirm().onPressed, isNull);
    await tester.enterText(
      find.byKey(const ValueKey('delete-project-name')),
      'receitas',
    );
    await tester.pump();
    expect(confirm().onPressed, isNotNull);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(await db.select(db.workspaces).get(), hasLength(1));
    await unmount(tester, c2);
  });

  testWidgets('Descartar plano asks first and removes only the draft', (
    tester,
  ) async {
    final (c, db) = await pumpProject(
      tester,
      data: const ProjectPlanData(vision: vision),
    );
    await tester.tap(find.byKey(const ValueKey('project-discard')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('project-discard-confirm')));
    await tester.pumpAndSettle();
    expect(await db.select(db.projectPlans).get(), isEmpty);
    expect(find.text('Planejar r'), findsOneWidget);
    await unmount(tester, c);
  });

  group('SPEC-037: the queue of "Criar projeto"', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('promptorium-queue-');
    });
    tearDown(() => deleteTempDir(tmp));

    testWidgets('R5: the option comes on; off, the creation works as before '
        'and no spec is planned', (tester) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      expect(
        find.text('Refinar e planejar as specs automaticamente'),
        findsOneWidget,
      );
      expect(find.text('Commit “Plano das specs”'), findsOneWidget);
      expect(
        tester
            .widget<CheckboxListTile>(
              find.descendant(
                of: q.key('project-auto-plan'),
                matching: find.byType(CheckboxListTile),
              ),
            )
            .value,
        isTrue,
      );
      await tester.tap(q.key('project-auto-plan'));
      await tester.pump();
      expect(find.text('Commit “Plano das specs”'), findsNothing);
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      await q.create();
      await q.until(() => find.text('Ver quadro').evaluate().isNotEmpty);
      expect(q.queue, isNull);
      expect(q.designer.calls, isEmpty);
    });

    testWidgets('SPEC-071 R23 / SPEC-113 R2: the template\'s minimal '
        'instructions are replaced; a file of the person\'s is kept, with no '
        'option to overwrite it', (tester) async {
      bool writeInstructions(QueueScreen q) => tester
          .widget<CheckboxListTile>(
            find.descendant(
              of: q.key('project-write-claudemd'),
              matching: find.byType(CheckboxListTile),
            ),
          )
          .value!;

      File('${tmp.path}/AGENTS.md')
          .writeAsStringSync(templateById('flutter').claudeMd!);
      File('${tmp.path}/CLAUDE.md').writeAsStringSync('@AGENTS.md\n');
      var q = QueueScreen(tester, tmp);
      await q.pump();
      expect(writeInstructions(q), isTrue);
      expect(
        find.text('Substituir as instruções mínimas do modelo'),
        findsOneWidget,
      );
      expect(find.text('M  AGENTS.md'), findsOneWidget);
      expect(find.text('M  CLAUDE.md'), findsOneWidget);
      await unmount(tester, q.c);

      File('${tmp.path}/AGENTS.md').writeAsStringSync('# Meu projeto\n');
      q = QueueScreen(tester, tmp);
      await q.pump();
      expect(q.key('project-write-claudemd'), findsNothing);
      expect(q.key('project-instructions-kept'), findsOneWidget);
      expect(
        find.textContaining('AGENTS.md já existe e não é sobrescrito'),
        findsOneWidget,
      );
      expect(find.text('M  AGENTS.md'), findsNothing);
      await tester.tap(q.key('project-auto-plan'));
      await tester.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      await q.create();
      await q.until(() => find.text('Ver quadro').evaluate().isNotEmpty);
      expect(
        File('${tmp.path}/AGENTS.md').readAsStringSync(),
        '# Meu projeto\n',
      );
    });

    testWidgets('SPEC-113 R2: a new folder gets the text in the AGENTS.md '
        'and the import in the CLAUDE.md, with no generated copy', (
      tester,
    ) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      expect(q.key('project-write-agentsmd'), findsNothing);
      expect(find.text('Gravar as instruções no AGENTS.md'), findsOneWidget);
      expect(find.text('A  AGENTS.md'), findsOneWidget);
      expect(find.text('A  CLAUDE.md'), findsOneWidget);
      await tester.tap(q.key('project-auto-plan'));
      await tester.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      await q.create();
      await q.until(() => find.text('Ver quadro').evaluate().isNotEmpty);
      final agents = File('${tmp.path}/AGENTS.md').readAsStringSync();
      expect(agentsMdMarker(agents), isNull);
      expect(agents.trim(), isNotEmpty);
      expect(File('${tmp.path}/CLAUDE.md').readAsStringSync(), '@AGENTS.md\n');
    });

    testWidgets('R8: the progress stays right after leaving the screen and '
        'coming back', (tester) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      final gate = Completer<void>();
      q.designer.gates['SPEC-002'] = gate;
      await q.create();
      await q.until(() => q.designer.calls.contains('SPEC-002'));
      expect(q.headline(), 'Planejando 2 de 3 · SPEC-002');
      expect(
        find.text('Pode sair desta tela: a fila continua'),
        findsOneWidget,
      );
      expect(q.status('SPEC-001'), 'Pronta');
      expect(q.status('SPEC-002'), 'Refinando e planejando');
      expect(q.status('SPEC-003'), 'Na fila');
      expect(find.text('EM ANDAMENTO'), findsOneWidget);
      expect(find.text('Projeto criado'), findsOneWidget);
      expect(q.key('project-queue-stop'), findsOneWidget);

      q.visible.value = false;
      await tester.pump();
      expect(q.key('project-queue-headline'), findsNothing);
      q.visible.value = true;
      await q.until(
        () => q.key('project-queue-headline').evaluate().isNotEmpty,
      );
      expect(q.headline(), 'Planejando 2 de 3 · SPEC-002');

      q.visible.value = false;
      await tester.pump();
      gate.complete();
      await q.finished();
      q.visible.value = true;
      await q.until(
        () => q.key('project-queue-headline').evaluate().isNotEmpty,
      );
      expect(q.headline(), '3 de 3 planejadas');
      expect(q.status('SPEC-003'), 'Pronta');
      expect(find.text('FEITO'), findsOneWidget);
      expect(find.text('Refina e planeja as 3 specs'), findsOneWidget);
      expect(q.key('project-queue-stop'), findsNothing);
    });

    testWidgets('R8: "Parar a fila", the end of it and "Retomar a fila"', (
      tester,
    ) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      q.designer.gates['SPEC-002'] = Completer<void>();
      await q.create();
      await q.until(() => q.designer.calls.contains('SPEC-002'));
      await tester.tap(q.key('project-queue-stop'));
      await q.until(() => q.queue?.phase == AutoPlanPhase.stopped);
      expect(find.text('Fila parada'), findsOneWidget);
      expect(find.text('FILA PARADA'), findsOneWidget);
      expect(q.headline(), '1 de 3 planejadas · fila parada');
      expect(q.status('SPEC-002'), 'Sem plano');
      expect(q.status('SPEC-003'), 'Sem plano');
      expect(find.text('Refina e planeja: 1 de 3'), findsOneWidget);
      expect(q.key('project-queue-step-2-pending'), findsOneWidget);

      q.designer.gates.clear();
      await tester.tap(q.key('project-queue-resume'));
      await q.finished();
      await tester.pump();
      expect(q.headline(), '3 de 3 planejadas');
    });

    testWidgets('R9: a spec without its dependency plan is "Plano parcial", '
        'and the panel shows N de M with an alert', (tester) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      q.designer.failures.add('SPEC-002');
      q.designer.extras['SPEC-003'] = (requirements: 1, questions: 1);
      await q.create();
      await q.finished();
      await tester.pump();
      expect(find.text('Concluído com pendências'), findsOneWidget);
      expect(find.text('COM PENDÊNCIAS'), findsOneWidget);
      expect(q.headline(), '2 de 3 planejadas');
      expect(q.status('SPEC-002'), 'Falhou');
      expect(
        find.text(
          'A resposta removeu o requisito R3. A spec ficou como estava.',
        ),
        findsOneWidget,
      );
      expect(q.status('SPEC-003'), 'Plano parcial');
      expect(find.text('Planejada sem o plano de SPEC-002'), findsOneWidget);
      expect(find.text('+1 requisito'), findsOneWidget);
      expect(find.text('1 pergunta'), findsOneWidget);
      expect(find.text('1 pergunta em aberto nas specs'), findsOneWidget);
      expect(find.text('Refina e planeja: 2 de 3'), findsOneWidget);
      expect(q.key('project-queue-step-2-alert'), findsOneWidget);
      expect(q.key('project-queue-step-2-done'), findsNothing);
      expect(q.key('project-queue-retry-SPEC-002'), findsOneWidget);
      expect(q.key('project-queue-retry-all'), findsOneWidget);

      q.designer.failures.clear();
      q.designer.calls.clear();
      await tester.tap(q.key('project-queue-retry-SPEC-002'));
      await q.until(
        () =>
            q.designer.calls.length == 2 &&
            q.queue?.phase == AutoPlanPhase.finished,
      );
      await tester.pump();
      expect(q.status('SPEC-002'), 'Pronta');
      expect(q.status('SPEC-003'), 'Pronta');
      expect(find.text('Projeto criado'), findsOneWidget);
    });

    testWidgets('R10: the first session opens only after the queue, and the '
        'specs are held until then', (tester) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      final gate = Completer<void>();
      q.designer.gates['SPEC-002'] = gate;
      await q.create();
      await q.until(() => q.designer.calls.contains('SPEC-002'));
      expect(find.byType(RunSpecDialog), findsNothing);
      final queue = q.queue!;
      for (final i in queue.items) {
        expect(
          q.c.read(specAutoPlannerProvider).lockOf(i.specId)?.reason,
          autoPlanQueueReason,
        );
      }
      gate.complete();
      await q.until(() => find.byType(RunSpecDialog).evaluate().isNotEmpty);
      expect(q.queue?.phase, AutoPlanPhase.finished);
      expect(
        q.c.read(specAutoPlannerProvider).lockOf(queue.items.first.specId),
        isNull,
      );
      // The dialog's probe of the CLI.
      await tester.pump(const Duration(seconds: 9));
    });

    testWidgets('R10: with the queue stopped the session does not open; with '
        'failures it does', (tester) async {
      final q = QueueScreen(tester, tmp);
      await q.pump();
      q.designer.gates['SPEC-002'] = Completer<void>();
      await q.create();
      await q.until(() => q.designer.calls.contains('SPEC-002'));
      await tester.tap(q.key('project-queue-stop'));
      await q.until(() => q.queue?.phase == AutoPlanPhase.stopped);
      await tester.pump();
      expect(find.byType(RunSpecDialog), findsNothing);
      q.designer.gates.clear();
      await tester.tap(q.key('project-queue-resume'));
      await q.finished();
      await tester.pump();
      expect(find.byType(RunSpecDialog), findsNothing);
      await unmount(tester, q.c);

      final other = Directory.systemTemp.createTempSync('promptorium-queue-');
      addTearDown(() => other.deleteSync(recursive: true));
      final f = QueueScreen(tester, other);
      await f.pump();
      f.designer.failures.add('SPEC-002');
      await f.create();
      await f.until(() => find.byType(RunSpecDialog).evaluate().isNotEmpty);
      expect(f.queue?.withPending, isTrue);
      // The dialog's probe of the CLI.
      await tester.pump(const Duration(seconds: 9));
    });

    testWidgets('R11: nothing overflows at 1100×700, before and during the '
        'queue and with the worst line', (tester) async {
      final q = QueueScreen(tester, tmp);
      // 1100×700 less the shell (sidebar, title bar and footer).
      await q.pump(size: const Size(1048, 640));
      expect(tester.takeException(), isNull);
      await tester.drag(find.text('Repositório'), const Offset(0, -500));
      await tester.pump();
      await tester.tap(q.key('project-run-first'));
      await tester.pump();
      q.designer.gates['SPEC-002'] = Completer<void>();
      await q.create();
      await q.until(() => q.designer.calls.contains('SPEC-002'));
      expect(tester.takeException(), isNull);
      q.designer.failures.add('SPEC-002');
      q.designer.extras['SPEC-003'] = (requirements: 2, questions: 2);
      q.designer.gates['SPEC-002']!.complete();
      await q.finished();
      await tester.pump();
      expect(find.text('Concluído com pendências'), findsOneWidget);
      expect(q.status('SPEC-003'), 'Plano parcial');
      expect(tester.takeException(), isNull);
      // Every new text fits: none of them is cut.
      final texts = find.descendant(
        of: find
            .ancestor(
              of: q.key('project-queue-progress'),
              matching: find.byType(ListView),
            )
            .first,
        matching: find.byType(RichText),
      );
      expect(texts, findsWidgets);
      for (final e in texts.evaluate()) {
        final p = e.renderObject! as RenderParagraph;
        expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
      }
    });
  });
}
