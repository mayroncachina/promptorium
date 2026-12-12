// SPEC-123 T3 · The box of the canvas (docs/mockups/spec-123/1-caixa.png):
// nine items in two workspaces, one of each kind the box shows differently,
// and a pump of the Início over them. The widget tests and the prints of
// the PR share it.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/process/process_runner.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/board_rules.dart' show StepView;
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/home/home_screen.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../helpers/test_db.dart';
import '../activities/activity_test.dart' show spec;

/// Saturday, 12/12/2026, 16:10: "amanhã às 9h" is a Sunday.
final boxNow = DateTime(2026, 12, 12, 16, 10);
DateTime _ago(int minutes) => boxNow.subtract(Duration(minutes: minutes));

const wsE2e = 1;
const wsCalc = 2;

PendingApproval wgetApproval() => PendingApproval(
  sessionId: 'vibe-002',
  sessionTitle: 'Vibe',
  request:
      ClaudeEvent.parseLine(
            jsonEncode({
              'type': 'control_request',
              'request_id': 'r-wget',
              'request': {
                'subtype': 'can_use_tool',
                'tool_name': 'Bash',
                'input': {
                  'command':
                      'wget https://dl.calc.dev/fixtures.zip -O '
                      'test/fixtures/fixtures.zip',
                },
              },
            }),
          ).single
          as PermissionRequest,
  receivedAt: _ago(14),
);

BugFinding _finding() => BugFinding(
  id: 31,
  scanId: 4,
  fingerprint: 'a1b2c3d4e5',
  title: 'Divisão por zero não tratada',
  focus: BugFocus.logic,
  file: 'lib/calc/parser.dart',
  startLine: 88,
  endLine: 90,
  snippet: '',
  snippetStart: 88,
  whatHappens:
      'Com o divisor zero, parse("1/0") devolve infinito e a tela mostra '
      '"Infinity" em vez de erro.',
  howToReproduce: const [],
  severity: BugSeverity.critical,
  confidence: BugConfidence.high,
  foundAt: _ago(120),
);

DebtLink debtSuggestionLink(int id) => DebtLink(
  id: id,
  repoRoot: '/home/ana/calculadora',
  kind: 'debito',
  suggestionState: 'pendente',
  suggestionBody: jsonEncode({
    'titulo': 'Parser sem testes de precedência',
    'onde': '2 + 3 * 4 ^ 2  →  sem teste',
  }),
  createdAt: boxNow.subtract(const Duration(days: 1)),
);

/// The nine items of the canvas, in the order of the box.
List<NeedItem> canvasItems({int debtLinkId = 1}) {
  final s2 = spec(2, 'SPEC-002');
  return sortNeeds([
    NeedItem(
      key: NeedKey.step(2, 'R3'),
      kind: NeedKind.step,
      workspaceId: wsE2e,
      workspaceName: 'e2e118',
      ref: 'SPEC-002 · etapa 3',
      title: 'Teto com falha variável',
      reason:
          'Gate recusou a etapa: 3 testes falharam · escolha o próximo passo',
      since: _ago(22),
      target: const AlertTarget(
        workspaceId: wsE2e,
        kind: AlertKind.needsInput,
        specId: 2,
      ),
      seed: 'spec:1:SPEC-002',
      boosted: true,
      badges: const [NeedBadge('crítica grave', tone: NeedBadgeTone.critical)],
      specId: 2,
      specCode: 'SPEC-002',
      spec: s2,
      step: StepView(
        id: 'R3',
        text: 'Teto com falha variável',
        status: StepStatus.needsInput,
        gate: GateReport(
          checks: const [
            GateCheck(
              name: 'testes',
              ok: false,
              command: 'flutter test',
              output: '3 de 42 falharam',
            ),
            GateCheck(name: 'analyze', ok: true),
            GateCheck(name: 'format', ok: true),
          ],
          at: _ago(22),
        ),
      ),
    ),
    NeedItem(
      key: NeedKey.request(NeedKind.approval, 'session:vibe-002:r-wget'),
      kind: NeedKind.approval,
      workspaceId: wsCalc,
      workspaceName: 'calculadora',
      ref: 'VIBE-002',
      title: 'wget https://dl.calc.dev/fixtures.zip',
      reason: 'ASK · Rede que executa ou envia',
      since: _ago(14),
      target: const AlertTarget(
        workspaceId: wsCalc,
        kind: AlertKind.approval,
        sessionId: 'vibe-002',
        requestId: 'r-wget',
      ),
      seed: 'session:vibe-002',
      sessionId: 'vibe-002',
      specCode: 'VIBE-002',
      approval: wgetApproval(),
    ),
    NeedItem(
      key: NeedKey.duel(7),
      kind: NeedKind.duel,
      workspaceId: wsCalc,
      workspaceName: 'calculadora',
      ref: 'SPEC-004 · etapa 2',
      title: 'Histórico de operações',
      reason: 'Comparar A/B: as duas tentativas terminaram · escolha uma',
      since: _ago(6),
      target: const AlertTarget(
        workspaceId: wsCalc,
        kind: AlertKind.needsInput,
        specId: 4,
      ),
      seed: 'spec:2:SPEC-004',
      badges: const [NeedBadge('duelo')],
      specId: 4,
      specCode: 'SPEC-004',
    ),
    NeedItem(
      key: NeedKey.pr(wsE2e, 41, 's5'),
      kind: NeedKind.pr,
      workspaceId: wsE2e,
      workspaceName: 'e2e118',
      ref: 'PR #41',
      title: 'SPEC-005 · Modo científico',
      reason: 'PR com conflito com a main',
      since: _ago(60),
      target: const AlertTarget(
        workspaceId: wsE2e,
        kind: AlertKind.pr,
        sessionId: 's5',
      ),
      sessionId: 's5',
      prNumber: 41,
    ),
    NeedItem(
      key: NeedKey.bug(wsCalc, 'a1b2c3d4e5'),
      kind: NeedKind.bug,
      workspaceId: wsCalc,
      workspaceName: 'calculadora',
      ref: 'bug a1b2c3',
      title: 'Divisão por zero não tratada',
      reason: 'Bug finder · lib/calc/parser.dart:88 · confiança alta',
      since: _ago(120),
      target: const AlertTarget(
        workspaceId: wsCalc,
        kind: AlertKind.bug,
        ref: 'a1b2c3d4e5',
      ),
      boosted: true,
      badges: const [NeedBadge('crítico', tone: NeedBadgeTone.critical)],
      stamp: 'critical',
      finding: _finding(),
    ),
    NeedItem(
      key: NeedKey.issue(wsE2e, 12),
      kind: NeedKind.issue,
      workspaceId: wsE2e,
      workspaceName: 'e2e118',
      ref: '#12',
      title: 'Exportar histórico em CSV',
      reason: 'A issue foi cancelada e a SPEC-006 ainda está em execução',
      since: _ago(180),
      target: const AlertTarget(
        workspaceId: wsE2e,
        kind: AlertKind.issue,
        specId: 6,
        ref: '12',
      ),
      badges: const [NeedBadge('cancelada')],
      issueNumber: 12,
      specId: 6,
      specCode: 'SPEC-006',
    ),
    NeedItem(
      key: NeedKey.questions(9),
      kind: NeedKind.questions,
      workspaceId: wsE2e,
      workspaceName: 'e2e118',
      ref: 'SPEC-009',
      title: 'Atalhos de teclado',
      reason: '2 perguntas em aberto · na fila do Autopilot das 18h',
      since: _ago(40),
      target: const AlertTarget(
        workspaceId: wsE2e,
        kind: AlertKind.questions,
        specId: 9,
      ),
      stamp: 'Q1,Q2',
      specId: 9,
      specCode: 'SPEC-009',
    ),
    NeedItem(
      key: NeedKey.debtSuggestion(debtLinkId),
      kind: NeedKind.debtSuggestion,
      workspaceId: wsCalc,
      workspaceName: 'calculadora',
      ref: 'DT sugerido',
      title: 'Parser sem testes de precedência',
      reason: 'O agente sugeriu na sessão de ontem da VIBE-002',
      since: boxNow.subtract(const Duration(days: 1)),
      target: AlertTarget(
        workspaceId: wsCalc,
        kind: AlertKind.debt,
        ref: '$debtLinkId',
      ),
      debtLink: debtSuggestionLink(debtLinkId),
    ),
    NeedItem(
      key: NeedKey.decision(wsCalc, 'DP-03'),
      kind: NeedKind.decision,
      workspaceId: wsCalc,
      workspaceName: 'calculadora',
      ref: 'DP-03',
      title: 'Arredondar com o método do banqueiro?',
      reason: 'Decisão pendente ligada à SPEC-004, em andamento',
      since: boxNow.subtract(const Duration(days: 2)),
      target: const AlertTarget(
        workspaceId: wsCalc,
        kind: AlertKind.debt,
        ref: 'DP-03',
      ),
      specId: 4,
      specCode: 'SPEC-004',
    ),
  ]);
}

/// The items the registry gives: a test changes them (an answered request
/// leaves).
class BoxItems extends Notifier<List<NeedItem>> {
  BoxItems([this._initial = const []]);

  final List<NeedItem> _initial;

  @override
  List<NeedItem> build() => _initial;

  void set(List<NeedItem> items) => state = items;

  void remove(String key) => state = [
    for (final i in state)
      if (i.key != key) i,
  ];
}

final boxItemsProvider = NotifierProvider<BoxItems, List<NeedItem>>(
  BoxItems.new,
);

class IdleJanitor extends NeedSnoozeJanitor {
  @override
  int build() => 0;
}

/// Two workspaces (e2e118, calculadora), calculadora active, and a
/// pending debt suggestion in `debt_links`.
Future<AppDatabase> boxDatabase() async {
  final db = memoryDatabase();
  for (final (path, name) in [
    ('/home/ana/e2e118', 'e2e118'),
    ('/home/ana/calculadora', 'calculadora'),
  ]) {
    await db
        .into(db.workspaces)
        .insert(WorkspacesCompanion.insert(path: path, name: name));
  }
  await db
      .into(db.appSettings)
      .insert(
        AppSettingsCompanion.insert(
          key: AppSettingKeys.activeWorkspace,
          value: '$wsCalc',
        ),
      );
  await db
      .into(db.debtLinks)
      .insert(
        DebtLinksCompanion.insert(
          repoRoot: '/home/ana/calculadora',
          kind: 'debito',
          suggestionState: const Value('pendente'),
          suggestionBody: Value(
            jsonEncode({'titulo': 'Parser sem testes de precedência'}),
          ),
        ),
      );
  return db;
}

/// Lets the streams of the database flow and the frames settle.
Future<void> settle(WidgetTester tester, [int times = 4]) async {
  for (var i = 0; i < times; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The Início over [items], 1290 wide (the content area of the canvas).
/// Returns the container.
Future<ProviderContainer> pumpBox(
  WidgetTester tester, {
  List<NeedItem>? items,
  AppDatabase? db,
  Size size = const Size(1290, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final database = db ?? (await tester.runAsync(boxDatabase))!;
  // A ProviderScope in the tree: the container (and the timer of the
  // snoozes) goes with the tree at the end of the test.
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseOverride(database),
        processRunnerProvider.overrideWithValue(
          (exe, args) async => ProcessResult(0, 1, '', 'no git in this test'),
        ),
        projectConfigProvider.overrideWith(
          (ref, path) async => const ProjectConfig(),
        ),
        boxItemsProvider.overrideWith(() => BoxItems(items ?? canvasItems())),
        needClockProvider.overrideWithValue(() => boxNow),
        needSnoozeJanitorProvider.overrideWith(IdleJanitor.new),
        needsMeAllProvider.overrideWith((ref) => ref.watch(boxItemsProvider)),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        // The robots stand still: the frames settle.
        // The robots stand still: the frames settle. The print takes the
        // dialogs and menus too.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: RepaintBoundary(key: const ValueKey('shot'), child: child),
        ),
        home: const Scaffold(
          backgroundColor: AppColors.backgroundSolid,
          body: ColoredBox(
            color: AppColors.backgroundSolid,
            child: HomeScreen(),
          ),
        ),
      ),
    ),
  );
  final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
  await tester.runAsync(() => c.read(appSettingsProvider.notifier).load());
  await settle(tester);
  return c;
}

/// Takes the Início away inside the test, so the timers of the snoozes and
/// of the database end before the test does.
Future<void> closeBox(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump(const Duration(seconds: 1));
}

/// A widget test over the box, closed at the end.
void boxTest(
  String description,
  Future<void> Function(WidgetTester tester) body, {
  bool? skip,
}) => testWidgets(description, (tester) async {
  await body(tester);
  await closeBox(tester);
}, skip: skip);
