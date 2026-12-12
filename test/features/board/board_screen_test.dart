import 'package:drift/drift.dart' show Value;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/board_screen.dart';
import 'package:promptorium/features/board/spec_runner.dart'
    show SpecRunner, gateRunningProvider, specRunnerProvider;
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/sessions/session_manager.dart'
    show selectedSessionProvider;
import 'package:promptorium/features/project/spec_auto_planner.dart';
import 'package:promptorium/features/sessions/widgets/session_style.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

Future<void> pumpFor(WidgetTester tester, [int times = 10]) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<(ProviderContainer, AppDatabase)> pumpBoard(
  WidgetTester tester, {
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = memoryDatabase();
  final ws = await db
      .into(db.workspaces)
      .insertReturning(
        WorkspacesCompanion.insert(path: '/work/repo', name: 'repo'),
      );
  await db
      .into(db.appSettings)
      .insert(
        AppSettingsCompanion.insert(
          key: AppSettingKeys.activeWorkspace,
          value: '${ws.id}',
        ),
      );
  Future<Spec> spec(
    String code,
    String title, {
    SpecStage stage = SpecStage.backlog,
    SpecStatus status = SpecStatus.approved,
    int steps = 3,
    List<String> deps = const [],
  }) => db
      .into(db.specs)
      .insertReturning(
        SpecsCompanion.insert(
          workspaceId: ws.id,
          code: code,
          title: title,
          path: 'specs/$code.md',
          status: Value(status),
          stage: Value(stage),
          requirements: Value([
            for (var i = 1; i <= steps; i++) (id: 'R$i', text: 'Req $i'),
          ]),
          dependsOn: Value(deps),
        ),
      );
  final a = await spec('SPEC-001', 'Base', stage: SpecStage.done);
  final b = await spec('SPEC-002', 'Sessões', stage: SpecStage.running);
  await spec('SPEC-003', 'Agentes', deps: ['SPEC-001']);
  await spec('SPEC-004', 'Review', deps: ['SPEC-002']);
  await spec('SPEC-005', 'Rascunho', status: SpecStatus.draft);
  for (final s in ['R1', 'R2', 'R3']) {
    await db
        .into(db.specSteps)
        .insert(
          SpecStepsCompanion.insert(
            specId: a.id,
            step: s,
            status: const Value(StepStatus.done),
          ),
        );
  }
  await db
      .into(db.specSteps)
      .insert(
        SpecStepsCompanion.insert(
          specId: b.id,
          step: 'R1',
          status: const Value(StepStatus.done),
        ),
      );
  await db
      .into(db.specSteps)
      .insert(
        SpecStepsCompanion.insert(
          specId: b.id,
          step: 'R2',
          status: const Value(StepStatus.needsInput),
          sessionId: const Value('s-old'),
        ),
      );
  final c = ProviderContainer(overrides: [databaseOverride(db), ...overrides]);
  addTearDown(c.dispose);
  await c.read(appSettingsProvider.notifier).load();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: BoardScreen()),
      ),
    ),
  );
  await pumpFor(tester);
  return (c, db);
}

String text(WidgetTester t, String key) =>
    t.widget<Text>(find.byKey(ValueKey(key))).data!;

/// Records "Aceitar a redução" instead of running it.
class _AcceptRecorder extends SpecRunner {
  _AcceptRecorder(super.ref);

  final accepted = <int>[];

  @override
  Future<void> acceptTestDrop(int specId) async => accepted.add(specId);
}

/// Presses Tab until the focus is inside [target] (false = never reached).
Future<bool> tabTo(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 60; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) continue;
    final inside = find.descendant(
      of: target,
      matching: find.byWidgetPredicate((w) => identical(w, ctx.widget)),
    );
    if (inside.evaluate().isNotEmpty) return true;
  }
  return false;
}

void main() {
  testWidgets('SPEC-089: the spec header lists its dependencies and states', (
    tester,
  ) async {
    await pumpBoard(tester);
    Future<void> openCard(String code) async {
      final card = find.byKey(ValueKey('board-open-$code'));
      await tester.tapAt(tester.getTopLeft(card) + const Offset(8, 8));
      await pumpFor(tester);
    }

    await openCard('SPEC-004');
    final block = find.byKey(const ValueKey('spec-depends-on'));
    expect(block, findsOneWidget);
    expect(
      find.descendant(of: block, matching: find.text('Depende de')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: block,
        matching: find.text('Em execução · bloqueia a execução'),
      ),
      findsOneWidget,
    );
    // The block sits above the steps.
    expect(
      tester.getBottomLeft(block).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('step-status-R1'))).dy,
      ),
    );

    await openCard('SPEC-003');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('spec-depends-on-SPEC-001')),
        matching: find.text('Feito'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('bloqueia a execução'), findsNothing);

    await openCard('SPEC-002');
    expect(find.byKey(const ValueKey('spec-depends-on')), findsNothing);
  });

  testWidgets('SPEC-089: several dependencies stay legible in a narrow '
      'window, and the block follows a dependency reaching Feito', (
    tester,
  ) async {
    final (_, db) = await pumpBoard(tester);
    await (db.update(db.specs)..where((s) => s.code.equals('SPEC-004'))).write(
      const SpecsCompanion(
        dependsOn: Value(['SPEC-001', 'SPEC-002', 'SPEC-003']),
      ),
    );
    // What is left of a 1100×700 window for the screen.
    tester.view.physicalSize = const Size(1044, 628);
    await pumpFor(tester);
    final card = find.byKey(const ValueKey('board-open-SPEC-004'));
    await tester.tapAt(tester.getTopLeft(card) + const Offset(8, 8));
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    for (final code in ['SPEC-001', 'SPEC-002', 'SPEC-003']) {
      final line = find.byKey(ValueKey('spec-depends-on-$code'));
      expect(line, findsOneWidget, reason: code);
      expect(
        find.descendant(of: line, matching: find.text(code)),
        findsOneWidget,
        reason: code,
      );
    }
    final running = find.descendant(
      of: find.byKey(const ValueKey('spec-depends-on-SPEC-002')),
      matching: find.text('Em execução · bloqueia a execução'),
    );
    expect(running, findsOneWidget);

    // Live: SPEC-002 goes to Feito and the line says so.
    await (db.update(db.specs)..where((s) => s.code.equals('SPEC-002'))).write(
      const SpecsCompanion(stage: Value(SpecStage.done)),
    );
    await pumpFor(tester);
    expect(running, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('spec-depends-on-SPEC-002')),
        matching: find.text('Feito'),
      ),
      findsOneWidget,
    );
  });

  test('moveInColumn saves the move against the shown neighbour, keeping '
      'the cards hidden by a filter in place', () {
    // Column 1..5; shown (filtered / attention first): 4, 2, 5.
    expect(moveInColumn([1, 2, 3, 4, 5], 2, 4, -1), [1, 3, 2, 4, 5]);
    expect(moveInColumn([1, 2, 3, 4, 5], 2, 5, 1), [1, 3, 4, 5, 2]);
    expect(moveInColumn([1, 2, 3], 1, 9, 1), [1, 2, 3]);
  });

  testWidgets('one card per approved spec, in its column, with progress, '
      'blockers and the right action', (tester) async {
    await pumpBoard(tester);
    expect(text(tester, 'board-total'), '4'); // the draft stays out
    expect(find.byKey(const ValueKey('board-card-SPEC-005')), findsNothing);
    expect(text(tester, 'board-column-count-backlog'), '2');
    expect(text(tester, 'board-column-count-running'), '1');
    expect(text(tester, 'board-column-count-review'), '0');
    expect(text(tester, 'board-column-count-done'), '1');

    expect(text(tester, 'board-progress-SPEC-001'), '3/3');
    expect(text(tester, 'board-progress-SPEC-002'), '1/3');
    expect(text(tester, 'board-meta-SPEC-002'), 'R2 aguardando você');
    expect(find.byKey(const ValueKey('board-answer-SPEC-002')), findsOneWidget);

    // SPEC-003 depends on a finished spec; SPEC-004 on one still running.
    expect(text(tester, 'board-meta-SPEC-003'), 'pronta');
    expect(find.byKey(const ValueKey('board-run-SPEC-003')), findsOneWidget);
    expect(text(tester, 'board-meta-SPEC-004'), 'bloqueada por SPEC-002');
    expect(find.byKey(const ValueKey('board-run-SPEC-004')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the card menu moves the card; details list the steps and '
      'let the user mark one', (tester) async {
    final (c, _) = await pumpBoard(tester);
    // SPEC-071 R9: by hand only back to the Backlog; Em execução, Review
    // and Feito are the runner's and the merge's.
    await tester.tap(find.byKey(const ValueKey('board-menu-SPEC-003')));
    await pumpFor(tester, 20);
    // In the Backlog already: no column to move it to.
    expect(find.textContaining('Mover para '), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await pumpFor(tester, 20);
    await tester.tap(find.byKey(const ValueKey('board-menu-SPEC-002')));
    await pumpFor(tester, 20);
    expect(find.text('Mover para Review'), findsNothing);
    expect(find.text('Mover para Feito'), findsNothing);
    await tester.tap(find.text('Mover para Backlog'));
    await pumpFor(tester);
    expect(text(tester, 'board-column-count-backlog'), '3');
    expect(text(tester, 'board-column-count-running'), '0');

    // Clicking the card opens the side panel (UX v2, U8).
    await tester.tap(find.byKey(const ValueKey('board-open-SPEC-002')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-side-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('spec-detail-dialog')), findsNothing);
    expect(text(tester, 'steps-progress'), '1/3 etapas');
    expect(text(tester, 'step-status-R1'), 'concluída');
    expect(text(tester, 'step-status-R2'), 'aguardando você');
    expect(text(tester, 'step-status-R3'), 'pendente');
    await tester.tap(find.byKey(const ValueKey('step-menu-R2')));
    await pumpFor(tester, 20);
    await tester.tap(find.text('Marcar como concluída'));
    await pumpFor(tester);
    expect(text(tester, 'steps-progress'), '2/3 etapas');

    await tester.tap(find.byKey(const ValueKey('steps-auto-advance')));
    await pumpFor(tester);
    final spec = await c.read(specsRepoProvider).getByCode(1, 'SPEC-002');
    expect(spec!.autoAdvance, isFalse);
    await tester.tap(find.byKey(const ValueKey('board-side-close')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-side-panel')), findsNothing);
  });

  testWidgets('filters, backlog groups, attention first and segments '
      '(UX v2, U8)', (tester) async {
    await pumpBoard(tester);
    // Backlog: SPEC-003 is ready, SPEC-004 blocked by SPEC-002.
    expect(
      find.byKey(const ValueKey('board-group-Prontas · onda 2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('board-group-Bloqueadas · onda 2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('board-segments-SPEC-002')),
      findsOneWidget,
    );
    expect(
      text(tester, 'board-strip'),
      '1 em execução · onda 1 de 2 · \$0.00 hoje',
    );
    // "Precisam de mim": only SPEC-002 (R2 waits for the user).
    expect(find.text('Precisam de mim · 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-filter-attention')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-card-SPEC-002')), findsOneWidget);
    expect(find.byKey(const ValueKey('board-card-SPEC-003')), findsNothing);
    expect(find.byKey(const ValueKey('board-card-SPEC-001')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('board-filter-attention')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-card-SPEC-003')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dragging a card changes its stage; old tasks show a banner', (
    tester,
  ) async {
    final (c, db) = await pumpBoard(tester);
    expect(find.byKey(const ValueKey('board-legacy')), findsNothing);
    // SPEC-071 R9: by hand a card goes back to the Backlog.
    await tester.drag(
      find.byKey(const ValueKey('board-card-SPEC-002')),
      const Offset(-350, 0),
    );
    await pumpFor(tester);
    final moved = await c.read(specsRepoProvider).getByCode(1, 'SPEC-002');
    expect(moved!.stage, SpecStage.backlog);

    await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(workspaceId: 1, code: 'TASK-9', title: 'x'),
        );
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-legacy')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('board-legacy-open')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const ValueKey('legacy-drop-TASK-9')));
    await pumpFor(tester);
    expect(await db.select(db.tasks).get(), isEmpty);
  });

  testWidgets('a step refused by the gate shows its checks on the card and '
      'in the details, with the output and the gate actions', (tester) async {
    final (c, db) = await pumpBoard(tester);
    final report = GateReport(
      at: DateTime(2026, 10, 17, 9, 30),
      attempt: 1,
      checks: const [
        GateCheck(name: 'commit', ok: true),
        GateCheck(
          name: 'arvore',
          ok: false,
          output: 'Arquivos sem commit:\n?? sobrou.txt',
        ),
      ],
    );
    await c.read(specStepsRepoProvider).setGate(2, [
      'R2',
    ], report: report.encode());
    await pumpFor(tester);
    expect(text(tester, 'board-meta-SPEC-002'), 'R2 · verificação falhou');
    expect(
      find.byKey(const ValueKey('board-gate-fix-SPEC-002')),
      findsOneWidget,
    );
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel('Corrigir R2 e verificar de novo'), findsOne);
    semantics.dispose();
    expect(find.byKey(const ValueKey('board-run-SPEC-003')), findsOneWidget);
    // While a gate runs the card offers neither the fix nor a new session.
    c.read(gateRunningProvider.notifier)
      ..add(2)
      ..add(3);
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-gate-fix-SPEC-002')), findsNothing);
    expect(find.byKey(const ValueKey('board-run-SPEC-003')), findsNothing);
    c.read(gateRunningProvider.notifier)
      ..remove(2)
      ..remove(3);
    await pumpFor(tester);
    // Waiting for the person it opens the decision modal (SPEC-033 R1).
    await c.read(specStepsRepoProvider).set(2, 'R2', StepStatus.running);
    await pumpFor(tester);
    await tester.tap(find.byKey(const ValueKey('board-step-SPEC-002-R2')));
    await pumpFor(tester);
    expect(text(tester, 'step-live-status'), 'verificação falhou');
    expect(find.byKey(const ValueKey('step-live-fix')), findsOneWidget);
    expect(find.byKey(const ValueKey('step-live-gate-arvore')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('step-live-close')));
    await pumpFor(tester);
    expect(
      find.byKey(const ValueKey('board-gate-SPEC-002-arvore')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('board-gate-SPEC-002-arvore')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('gate-report-dialog')), findsOneWidget);
    expect(find.textContaining('sobrou.txt'), findsOneWidget);
    await tester.tap(find.text('Fechar'));
    await pumpFor(tester);

    await tester.tap(find.byKey(const ValueKey('board-open-SPEC-002')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-gate-R2-commit')), findsOneWidget);
    expect(find.byKey(const ValueKey('steps-recheck')), findsOneWidget);
    expect(find.byKey(const ValueKey('steps-gate-fix')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('steps-commit-leftovers')),
      findsOneWidget,
    );
    expect(db, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a step that went on with a failed lint shows the amber badge '
      'on the card and on its row in the details (SPEC-119 R9)', (
    tester,
  ) async {
    final (c, _) = await pumpBoard(tester);
    final report = GateReport(
      at: DateTime(2026, 12, 9),
      checks: const [
        GateCheck(name: 'commit', ok: true),
        GateCheck(name: 'lint', ok: false, output: 'info · prefer const'),
      ],
    );
    final repo = c.read(specStepsRepoProvider);
    await repo.setGate(2, ['R2'], report: report.encode());
    await repo.setWaived(2, ['R2'], report: report.encode());
    await repo.set(2, 'R2', StepStatus.done);
    await pumpFor(tester);
    expect(
      find.byKey(const ValueKey('board-gate-waived-SPEC-002')),
      findsOneWidget,
    );
    // Done: not a refused gate, so no "corrigir" on the card.
    expect(find.byKey(const ValueKey('board-gate-fix-SPEC-002')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('board-open-SPEC-002')));
    await pumpFor(tester);
    expect(
      find.byKey(const ValueKey('board-gate-waived-step-R2')),
      findsOneWidget,
    );
    expect(find.text('seguiu com falha · lint'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('only the test count failed: the details offer "Aceitar a '
      'redução", reachable by Tab and Enter; with another failure they do not '
      '(SPEC-023 R3, R14)', (tester) async {
    late _AcceptRecorder runner;
    final (c, _) = await pumpBoard(
      tester,
      overrides: [
        specRunnerProvider.overrideWith((ref) => runner = _AcceptRecorder(ref)),
      ],
    );
    GateReport report({bool lint = true}) => GateReport(
      at: DateTime(2026, 10, 24, 9),
      checks: [
        const GateCheck(name: 'commit', ok: true),
        const GateCheck(name: 'testes', ok: true),
        const GateCheck(
          name: 'contagem',
          ok: false,
          output:
              'antes: 10 passaram, 0 pulados · depois: 9 passaram, 0 pulados',
        ),
        GateCheck(name: 'lint', ok: lint, output: lint ? '' : 'erro'),
      ],
    );
    await c.read(specStepsRepoProvider).setGate(2, [
      'R2',
    ], report: report().encode());
    c.read(boardSelectedSpecProvider.notifier).select(2);
    await pumpFor(tester);
    final accept = find.byKey(const ValueKey('steps-accept-test-drop'));
    expect(accept, findsOneWidget);
    expect(find.text('Aceitar a redução'), findsOneWidget);
    expect(find.byKey(const ValueKey('steps-commit-leftovers')), findsNothing);
    final semantics = tester.ensureSemantics();
    expect(
      find.bySemanticsLabel(
        'Aceitar a redução da contagem de testes e aprovar a etapa',
      ),
      findsOneWidget,
    );
    semantics.dispose();
    expect(await tabTo(tester, accept), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await pumpFor(tester);
    expect(runner.accepted, [2]);

    await c.read(specStepsRepoProvider).setGate(2, [
      'R2',
    ], report: report(lint: false).encode());
    await pumpFor(tester);
    expect(accept, findsNothing);
    expect(find.byKey(const ValueKey('steps-recheck')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a segment waiting for the person opens the decision modal; '
      'any other opens the step followed live; "Abrir sessão" goes to its '
      'session; a step without session says so', (tester) async {
    final (c, _) = await pumpBoard(tester);
    await tester.tap(find.byKey(const ValueKey('board-step-SPEC-002-R2')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-decision-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('step-live-dialog')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-decision-dialog')), findsNothing);

    await c.read(specStepsRepoProvider).set(2, 'R2', StepStatus.running);
    await pumpFor(tester);
    await tester.tap(find.byKey(const ValueKey('board-step-SPEC-002-R2')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-live-dialog')), findsOneWidget);
    expect(text(tester, 'step-live-status'), 'rodando');
    expect(find.byKey(const ValueKey('timeline-s-old')), findsOneWidget);
    // No live process: no message field, only the way to the session.
    expect(find.byKey(const ValueKey('step-live-input')), findsNothing);
    expect(find.byKey(const ValueKey('step-live-fix')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('step-live-open')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-live-dialog')), findsNothing);
    expect(c.read(selectedSessionProvider), 's-old');
    expect(c.read(navigationProvider), AppSection.sessions);
    c.read(navigationProvider.notifier).go(AppSection.tasks);
    await pumpFor(tester);

    await tester.tap(find.byKey(const ValueKey('board-step-SPEC-002-R3')));
    await pumpFor(tester);
    expect(find.text('Esta etapa ainda não teve sessão.'), findsOneWidget);
    expect(find.byKey(const ValueKey('step-live-open')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('step-live-close')));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('step-live-dialog')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a Board shorter than its columns scrolls vertically to the '
      'last spec', (tester) async {
    await pumpBoard(tester);
    tester.view.physicalSize = const Size(1440, 300);
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    final scroll = find.byKey(const ValueKey('board-vertical-scroll'));
    expect(scroll, findsOneWidget);
    final pos = tester
        .state<ScrollableState>(
          find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
        )
        .position;
    expect(pos.maxScrollExtent, greaterThan(0));
    pos.jumpTo(pos.maxScrollExtent);
    await pumpFor(tester, 2);
    final bottom = tester.getBottomLeft(
      find.byKey(const ValueKey('board-column-done')),
    );
    expect(bottom.dy, lessThanOrEqualTo(300));
  });

  testWidgets('a Board shorter than its columns shows a vertical scroll bar', (
    tester,
  ) async {
    await pumpBoard(tester);
    tester.view.physicalSize = const Size(1440, 300);
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    final bar = find.ancestor(
      of: find.byKey(const ValueKey('board-vertical-scroll')),
      matching: find.byType(Scrollbar),
    );
    expect(bar, findsOneWidget);
    expect(tester.widget<Scrollbar>(bar).thumbVisibility, isTrue);
  });

  testWidgets('a Board that fits shows no scroll bar and keeps its layout', (
    tester,
  ) async {
    await pumpBoard(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('board-vertical-scroll')), findsNothing);
    expect(find.byType(Scrollbar), findsNothing);
    final column = find.byKey(const ValueKey('board-column-done'));
    final columnScrollable = find.descendant(
      of: column,
      matching: find.byType(Scrollable),
    );
    expect(
      tester
          .state<ScrollableState>(columnScrollable.first)
          .position
          .maxScrollExtent,
      0,
    );
    // The Board fills the visible area exactly, as before.
    final box = tester.getRect(
      find.ancestor(of: column, matching: find.byType(SizedBox)).first,
    );
    expect(box.top, greaterThanOrEqualTo(0));
    expect(box.bottom, lessThanOrEqualTo(900));
  });

  testWidgets('Grafo view scrolls vertically to the last row of a tall wave '
      'and keeps scrolling horizontally', (tester) async {
    final (_, db) = await pumpBoard(tester);
    {
      for (var i = 0; i < 10; i++) {
        await db
            .into(db.specs)
            .insert(
              SpecsCompanion.insert(
                workspaceId: 1,
                code: 'SPEC-1${i.toString().padLeft(2, '0')}',
                title: 'Extra $i',
                path: 'specs/extra$i.md',
                dependsOn: const Value(['SPEC-004']),
                status: const Value(SpecStatus.approved),
              ),
            );
      }
    }
    for (final (code, dep) in [
      ('SPEC-200', 'SPEC-100'),
      ('SPEC-201', 'SPEC-200'),
    ]) {
      await db
          .into(db.specs)
          .insert(
            SpecsCompanion.insert(
              workspaceId: 1,
              code: code,
              title: code,
              path: 'specs/$code.md',
              dependsOn: Value([dep]),
              status: const Value(SpecStatus.approved),
            ),
          );
    }
    await tester.tap(find.byKey(const ValueKey('board-view-graph')));
    await pumpFor(tester, 20);
    tester.view.physicalSize = const Size(1440, 500);
    await pumpFor(tester);
    expect(tester.takeException(), isNull);
    final viewer = tester.widget<InteractiveViewer>(
      find.byKey(const ValueKey('board-graph')),
    );
    expect(viewer.minScale, .5);
    expect(viewer.maxScale, 1.5);
    final transform = viewer.transformationController!;
    final before = transform.value.clone();
    final topLeft = tester.getTopLeft(
      find.byKey(const ValueKey('board-graph')),
    );
    await tester.dragFrom(
      topLeft + const Offset(600, 180),
      const Offset(-250, -400),
    );
    await pumpFor(tester, 2);
    expect(transform.value, isNot(before));
    expect(find.text('Extra 9'), findsOneWidget);
    expect(find.byKey(const ValueKey('board-wave-3')), findsOneWidget);
  });

  testWidgets('the mouse wheel over a spec card scrolls the Board', (
    tester,
  ) async {
    await pumpBoard(tester);
    tester.view.physicalSize = const Size(1440, 300);
    await pumpFor(tester);
    final scroll = find.byKey(const ValueKey('board-vertical-scroll'));
    final pos = tester
        .state<ScrollableState>(
          find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
        )
        .position;
    expect(pos.pixels, 0);
    final card = find.byType(SpecCard).first;
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(card)));
    // The column under the card takes the wheel until its end, then the
    // gesture reaches the Board.
    for (var i = 0; i < 3; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    }
    await pumpFor(tester, 2);
    expect(pos.pixels, greaterThan(0));
  });

  testWidgets('a column with more cards than fit scrolls alone', (
    tester,
  ) async {
    final (_, db) = await pumpBoard(tester);
    for (final stage in [SpecStage.backlog, SpecStage.running]) {
      for (var i = 0; i < 12; i++) {
        await db
            .into(db.specs)
            .insert(
              SpecsCompanion.insert(
                workspaceId: 1,
                code: 'SPEC-${stage.name}-$i',
                title: 'Col ${stage.name} $i',
                path: 'specs/${stage.name}$i.md',
                stage: Value(stage),
                status: const Value(SpecStatus.approved),
              ),
            );
      }
    }
    await pumpFor(tester, 20);
    ScrollPosition columnPos(String stage) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byKey(ValueKey('board-column-$stage')),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    final backlog = columnPos('backlog');
    final running = columnPos('running');
    final done = columnPos('done');
    expect(backlog.maxScrollExtent, greaterThan(0));
    expect(running.maxScrollExtent, greaterThan(0));
    final card = find.descendant(
      of: find.byKey(const ValueKey('board-column-backlog')),
      matching: find.byType(SpecCard),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(card.first)),
    );
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await pumpFor(tester, 2);
    expect(backlog.pixels, greaterThan(0));
    expect(running.pixels, 0);
    expect(done.pixels, 0);
  });

  testWidgets('dragging a card still changes its stage while the Board '
      'scrolls vertically', (tester) async {
    final (c, _) = await pumpBoard(tester);
    tester.view.physicalSize = const Size(1440, 300);
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('board-vertical-scroll')), findsOneWidget);
    final card = find.byKey(const ValueKey('board-card-SPEC-002'));
    await tester.ensureVisible(card);
    await pumpFor(tester);
    await tester.drag(card, const Offset(-350, 0));
    await pumpFor(tester);
    final moved = await c.read(specsRepoProvider).getByCode(1, 'SPEC-002');
    expect(moved!.stage, SpecStage.backlog);
    expect(tester.takeException(), isNull);
  });

  group('SPEC-037 R13: planning again', () {
    testWidgets('during the round Executar waits, with the reason', (
      tester,
    ) async {
      final (c, db) = await pumpBoard(
        tester,
        overrides: [specAutoPlannerProvider.overrideWith(SeededPlanner.new)],
      );
      final spec = await (db.select(
        db.specs,
      )..where((t) => t.code.equals('SPEC-003'))).getSingle();
      expect(find.text(autoPlanUpdateReason), findsNothing);
      (c.read(specAutoPlannerProvider.notifier) as SeededPlanner).seed(
        AutoPlanState(replanning: {spec.id}),
      );
      await pumpFor(tester);
      expect(
        find.byKey(const ValueKey('board-plan-lock-SPEC-003')),
        findsOneWidget,
      );
      expect(find.text(autoPlanUpdateReason), findsOneWidget);
      final run = tester.widget<SmallButton>(
        find.descendant(
          of: find.byKey(const ValueKey('board-run-SPEC-003')),
          matching: find.byType(SmallButton),
        ),
      );
      expect(run.onTap, isNull);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(Duration.zero);
    });

    testWidgets('a failed round: the warning, "Plano anterior" on the card, '
        'Executar free, and "Tentar de novo"', (tester) async {
      final (c, db) = await pumpBoard(
        tester,
        overrides: [specAutoPlannerProvider.overrideWith(SeededPlanner.new)],
      );
      final spec = await (db.select(
        db.specs,
      )..where((t) => t.code.equals('SPEC-003'))).getSingle();
      final planner = c.read(specAutoPlannerProvider.notifier) as SeededPlanner;
      planner.seed(
        AutoPlanState(
          failures: {
            spec.id: ReplanFailure(
              workspaceId: spec.workspaceId,
              specId: spec.id,
              code: 'SPEC-003',
              cause: 'Sem saldo.',
            ),
          },
        ),
      );
      await pumpFor(tester);
      expect(find.text('Plano anterior'), findsOneWidget);
      expect(
        find.text(
          'Não foi possível atualizar o plano de SPEC-003. A spec manteve o '
          'plano anterior e pode ser executada.',
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('board-replan-retry-SPEC-003')),
        findsOneWidget,
      );
      final run = tester.widget<SmallButton>(
        find.descendant(
          of: find.byKey(const ValueKey('board-run-SPEC-003')),
          matching: find.byType(SmallButton),
        ),
      );
      expect(run.onTap, isNotNull);

      // A commit that failed: no "Plano anterior", no second round.
      planner.seed(
        AutoPlanState(
          failures: {
            spec.id: ReplanFailure(
              workspaceId: spec.workspaceId,
              specId: spec.id,
              code: 'SPEC-003',
              cause: 'Sem identidade.',
              commitFailed: true,
            ),
          },
        ),
      );
      await pumpFor(tester);
      expect(find.text('Plano anterior'), findsNothing);
      expect(
        find.byKey(const ValueKey('board-replan-retry-SPEC-003')),
        findsNothing,
      );
      expect(find.textContaining('o commit falhou'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(Duration.zero);
    });
  });
  testWidgets('SPEC-101 R15: a card running on the Codex shows the Codex '
      'badge beside the robot; a Claude-only spec has none', (tester) async {
    final (_, db) = await pumpBoard(tester);
    final specs = await db.select(db.specs).get();
    final running = specs.firstWhere((s) => s.code == 'SPEC-002');
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's-codex',
            workspaceId: running.workspaceId,
            worktreePath: '/work/wt',
            branch: 'b',
            model: 'gpt-6.1-terra',
            provider: const Value('codex'),
            specId: Value(running.id),
            steps: const Value('R2'),
            status: const Value(SessionStatus.running),
          ),
        );
    await pumpFor(tester, 20);
    expect(
      find.byKey(const ValueKey('board-provider-badge-SPEC-002')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('board-provider-badge-SPEC-003')),
      findsNothing,
    );
    expect(cardProviderBadge(running, null), isNull);
  });
}

/// [SpecAutoPlanner] with a state the test sets.
class SeededPlanner extends SpecAutoPlanner {
  void seed(AutoPlanState value) => state = value;
}
