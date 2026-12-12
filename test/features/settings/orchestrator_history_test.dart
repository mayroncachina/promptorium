import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/settings/orchestrator_history.dart';
import 'package:promptorium/features/settings/orchestrator_view.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../helpers/test_db.dart';
import '../board/orchestrator/orchestrator_fixture.dart' show codexCatalog;

var _id = 0;

StepRun _run(
  String step,
  StepKind? kind,
  StepRunResult result, {
  int spec = 1,
  String model = 'sonnet',
  double cost = 0.1,
  String provider = 'claude',
  int? tokensIn,
  int? tokensOut,
  String? diverted,
  String? reaction,
  String? fingerprint,
  required DateTime at,
}) => StepRun(
  id: ++_id,
  specId: spec,
  step: step,
  kind: kind?.name,
  model: model,
  result: result,
  costUsd: cost,
  provider: provider,
  tokensIn: tokensIn,
  tokensOut: tokensOut,
  diverted: diverted,
  reaction: reaction,
  fingerprint: fingerprint,
  createdAt: at,
);

void main() {
  final t0 = DateTime(2026, 11, 1, 10);
  DateTime at(int minutes) => t0.add(Duration(minutes: minutes));
  const passed = StepRunResult.passed;
  const escalated = StepRunResult.escalated;
  const failed = StepRunResult.failed;

  test('soma por tipo e período, e a sugestão só aparece com 5 etapas e 20% '
      'de escaladas [R17] [R18]', () {
    const impl = StepKind.implementacao;
    const mec = StepKind.mecanica;
    final runs = [
      // Implementação: 4 steps, one escalated (Sonnet → Opus).
      _run('R1', impl, escalated, at: at(0)),
      _run('R1', impl, passed, model: 'opus', cost: 0.5, at: at(5)),
      _run('R2', impl, passed, at: at(10)),
      _run('R3', impl, passed, at: at(20)),
      // Same step id in another spec counts apart.
      _run('R1', impl, passed, spec: 2, at: at(30)),
      // Mecânica: failed at first, passed later = not "de primeira".
      _run('R4', mec, failed, model: 'haiku', cost: 0.02, at: at(40)),
      _run('R4', mec, passed, model: 'haiku', cost: 0.02, at: at(50)),
      // Manual: no kind, left out.
      _run('R5', null, passed, at: at(60)),
    ];
    final h = orchestratorHistory(runs.reversed);
    expect(h.map((e) => e.kind), [mec, impl]);
    final i = h[1];
    expect((i.steps, i.firstPass, i.escalated), (4, 3, 1));
    expect(i.models, ['sonnet', 'opus']);
    expect(i.costUsd, closeTo(0.1 + 0.5 + 0.1 + 0.1 + 0.1, 1e-9));
    expect(i.lastEscalation, at(0));
    final m = h[0];
    expect((m.steps, m.firstPass, m.escalated), (1, 0, 0));
    expect(m.costUsd, closeTo(0.04, 1e-9));

    // 4 steps, 1 escalated (25%): fewer than 5 steps, no suggestion.
    expect(i.needsStrongerRule, isFalse);
    expect(showHistorySuggestion(i, null), isFalse);

    // 5 steps, 1 escalated: exactly 20%.
    final five = orchestratorHistory([
      ...runs,
      _run('R6', impl, passed, at: at(70)),
    ])[1];
    expect((five.steps, five.escalated), (5, 1));
    expect(five.needsStrongerRule, isTrue);
    expect(showHistorySuggestion(five, null), isTrue);

    // 6 steps, 1 escalated (17%): under 20%.
    final six = orchestratorHistory([
      ...runs,
      _run('R6', impl, passed, at: at(70)),
      _run('R7', impl, passed, at: at(80)),
    ])[1];
    expect(six.needsStrongerRule, isFalse);

    // "Ignorar" lasts until a newer escalation in the period.
    expect(showHistorySuggestion(five, at(0)), isFalse);
    final newer = orchestratorHistory([
      ...runs,
      _run('R6', impl, escalated, at: at(90)),
    ])[1];
    expect(newer.lastEscalation, at(90));
    expect(showHistorySuggestion(newer, at(0)), isTrue);
    expect(showHistorySuggestion(newer, at(90)), isFalse);

    expect(historyUsd(6.2), 'US\$ 6,20');
    expect(
      historySuggestionText(five, 30, const StepRule('sonnet', 'medium')),
      '1 de 5 etapas escalaram nos últimos 30 dias. Suba o modelo para Opus '
      'ou o esforço para high.',
    );
    expect(
      historySuggestionText(five, 7, const StepRule('opus', 'max')),
      endsWith('A regra já está no topo (Opus · max).'),
    );
    expect(
      historySuggestionText(five, 7, const StepRule('opus', 'high')),
      endsWith('Suba o esforço para xhigh.'),
    );
  });

  test('SPEC-109 R13: por tipo e provedor/modelo, com desvios e tokens; a '
      'tentativa cortada pela cota não é reprovação nem escalada', () {
    const impl = StepKind.implementacao;
    const diverted = StepRunResult.diverted;
    StepRun codex(
      String step,
      StepRunResult r,
      int m, {
      String? why,
      int? tin,
      int? tout,
    }) => _run(
      step,
      impl,
      r,
      provider: 'codex',
      model: 'gpt-6.2-sol',
      cost: 0,
      diverted: why,
      tokensIn: tin,
      tokensOut: tout,
      at: at(m),
    );
    final runs = [
      _run('R1', impl, passed, tokensIn: 1000, tokensOut: 10, at: at(0)),
      // R2: cut by the quota on the Claude, passed on the Codex.
      _run('R2', impl, diverted, diverted: 'quota', at: at(1)),
      codex('R2', passed, 2, why: 'quota', tin: 900000, tout: 40000),
      // R3: left before starting.
      _run('R3', impl, diverted, diverted: 'threshold', at: at(3)),
      codex('R3', passed, 4, why: 'threshold', tin: 300000),
      // R4: Sonnet → Opus on the Claude.
      _run('R4', impl, escalated, tokensIn: 500, tokensOut: 5, at: at(5)),
      _run('R4', impl, passed, model: 'opus', cost: 0.5, at: at(6)),
    ];
    final rows = orchestratorHistory(runs, byModel: true);
    expect(rows.map((h) => (h.provider, h.models.single)), [
      ('claude', 'sonnet'),
      ('claude', 'opus'),
      ('codex', 'gpt-6.2-sol'),
    ]);
    final sonnet = rows[0], opus = rows[1], sol = rows[2];
    expect(
      (sonnet.steps, sonnet.firstPass, sonnet.escalated, sonnet.diverted),
      (3, 1, 1, 2),
    );
    expect((sonnet.tokensIn, sonnet.tokensOut), (1500, 15));
    expect((opus.steps, opus.firstPass, opus.diverted), (1, 0, 0));
    expect((opus.tokensIn, opus.costUsd), (null, 0.5));
    expect(
      (sol.steps, sol.firstPass, sol.escalated, sol.diverted),
      (2, 2, 0, 0),
    );
    expect((sol.tokensIn, sol.tokensOut), (1200000, 40000));
    expect(sol.costUsd, isNull, reason: 'never US\$ on the Codex');
    expect(historyTokens(1200000), '1,2 M');
    expect(historyTokens(48000), '48 mil');
    expect(historyTokens(950), '950');

    // R18 by kind and provider.
    final kinds = orchestratorHistory([
      ...runs,
      for (final s in ['A', 'B', 'C']) codex(s, passed, 20),
      codex('D', escalated, 21),
    ]);
    expect(kinds.map((h) => h.id), ['implementacao', 'implementacao.codex']);
    expect(kinds.first.needsStrongerRule, isFalse);
    expect(kinds.last.needsStrongerRule, isFalse, reason: '1 de 6');
    final more = orchestratorHistory([
      ...runs,
      for (final s in ['A', 'B']) codex(s, escalated, 20),
      codex('C', passed, 21),
    ]).last;
    expect((more.steps, more.escalated), (5, 2));
    expect(more.needsStrongerRule, isTrue);
    final prefs = OrchestratorPrefs(codexCatalog());
    expect(
      historySuggestionText(more, 30, historyRule(more, prefs), prefs),
      '2 de 5 etapas escalaram nos últimos 30 dias. Suba o esforço para high.',
    );
  });

  testWidgets('the Histórico reads step_runs of the period; "Ver regra" marks '
      'the rule and "Ignorar" hides the suggestion', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [databaseOverride(memoryDatabase())],
      retry: (_, _) => null,
    );
    addTearDown(c.dispose);
    final now = DateTime.now();
    await tester.runAsync(() async {
      await c.read(appSettingsProvider.notifier).load();
      final ws = await c
          .read(workspacesRepoProvider)
          .add(path: '/r', name: 'r');
      final spec = await c
          .read(specsRepoProvider)
          .insert(
            workspaceId: ws.id,
            code: 'SPEC-001',
            title: 'x',
            path: 'specs/x.md',
          );
      final repo = c.read(stepRunsRepoProvider);
      Future<void> add(String step, StepRunResult r, int daysAgo) => repo
          .add(
            specId: spec.id,
            step: step,
            kind: StepKind.altoRisco.name,
            model: 'opus',
            effort: 'high',
            result: r,
            costUsd: 1,
            at: now.subtract(Duration(days: daysAgo)),
          )
          .then((_) {});
      // Last 7 days: 5 steps, 2 escalated.
      await add('R1', StepRunResult.escalated, 1);
      await add('R2', StepRunResult.escalated, 2);
      for (final s in ['R3', 'R4', 'R5']) {
        await add(s, StepRunResult.passed, 3);
      }
      // Only in 30 days.
      await add('R6', StepRunResult.passed, 20);
      // SPEC-109 R13: one on the Codex.
      await repo.add(
        specId: spec.id,
        step: 'R7',
        kind: StepKind.mecanica.name,
        model: 'gpt-6-luna',
        effort: 'low',
        provider: 'codex',
        tokensIn: 1200000,
        tokensOut: 48000,
        result: StepRunResult.passed,
        at: now.subtract(const Duration(days: 1)),
      );
    });
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: SingleChildScrollView(child: OrchestratorView()),
          ),
        ),
      ),
    );
    await settle();
    Finder key(String k) => find.byKey(ValueKey(k));
    Finder inRow(String text) => find.descendant(
      of: key('orchestrator-history-altoRisco-claude-opus'),
      matching: find.text(text),
    );
    // 30 days by default: 6 steps, 2 escalated (33%).
    for (final h in [
      'Tipo de etapa',
      'Provedor · modelo',
      'Passou de primeira',
      'Escalou',
      'Desviou',
      'Tokens',
      'Estimativa',
    ]) {
      expect(
        find.descendant(
          of: key('orchestrator-history'),
          matching: find.text(h),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('Etapas'), findsNothing);
    // SPEC-119 R12: how the steps ended, per kind (the escalated ones that
    // did not end yet are not counted).
    final outcomes = key('orchestrator-history-outcomes-altoRisco');
    expect(
      find.descendant(
        of: key('orchestrator-history-outcomes'),
        matching: find.text('Após escalar'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: outcomes, matching: find.text('4')),
      findsOneWidget,
    );
    final codexRow = key('orchestrator-history-mecanica-codex-gpt-6-luna');
    expect(
      find.descendant(of: codexRow, matching: find.text('Codex')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: codexRow, matching: find.text('1,2 M → 48 mil')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: codexRow, matching: find.textContaining('US')),
      findsNothing,
    );
    expect(inRow('4 de 6'), findsOneWidget);
    expect(inRow('2'), findsOneWidget);
    expect(inRow('US\$ 6,00'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(
            key('orchestrator-history-bar-altoRisco-claude-opus'),
          )
          .value,
      closeTo(4 / 6, 1e-9),
    );
    expect(find.text('Sugestão para a regra Alto risco'), findsOneWidget);
    expect(
      find.text(
        '2 de 6 etapas escalaram nos últimos 30 dias. Suba o esforço para '
        'xhigh.',
      ),
      findsOneWidget,
    );
    expect(key('orchestrator-history-suggestion-altoRisco'), findsOneWidget);
    expect(find.textContaining('não é cobrança'), findsOneWidget);

    await tester.tap(key('orchestrator-history-days-7'));
    await settle();
    expect(inRow('3 de 5'), findsOneWidget);
    expect(inRow('2'), findsOneWidget);
    expect(find.textContaining('nos últimos 7 dias'), findsOneWidget);

    await tester.tap(key('orchestrator-history-show-altoRisco'));
    await tester.pumpAndSettle();
    final rule = tester.widget<Container>(
      find
          .ancestor(
            of: key('orchestrator-rule-altoRisco'),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(
      (rule.decoration! as BoxDecoration).border!.top.color,
      AppColors.amber,
    );

    await tester.tap(key('orchestrator-history-ignore-altoRisco'));
    await settle();
    expect(key('orchestrator-history-suggestion-altoRisco'), findsNothing);
    expect(
      c.read(appSettingsProvider)[AppSettingKeys.orchestratorHistoryIgnored(
        'altoRisco',
      )],
      isNotNull,
    );
  });

  group('SPEC-119 R12: como as etapas terminaram', () {
    const impl = StepKind.implementacao;
    StepRun attempt(String step, StepRunResult r, String reaction, int m) =>
        _run(step, impl, r, cost: 0, reaction: reaction, at: at(m));

    test('stepOutcome lê a última linha e as reações', () {
      expect(
        stepOutcome([_run('R1', impl, passed, at: at(0))]),
        StepOutcome.firstPass,
      );
      expect(
        stepOutcome([
          attempt('R1', StepRunResult.rerun, 'rerodar', 0),
          _run('R1', impl, passed, at: at(1)),
        ]),
        StepOutcome.firstPass,
      );
      expect(
        stepOutcome([
          attempt('R1', StepRunResult.retried, 'corrigir', 0),
          _run('R1', impl, passed, at: at(1)),
        ]),
        StepOutcome.afterFix,
      );
      expect(
        stepOutcome([
          attempt('R1', StepRunResult.retried, 'corrigir', 0),
          attempt('R1', StepRunResult.redone, 'refazer', 1),
          _run('R1', impl, StepRunResult.redone, at: at(2)),
          _run('R1', impl, passed, at: at(3)),
        ]),
        StepOutcome.afterRedo,
      );
      expect(
        stepOutcome([
          attempt('R1', StepRunResult.escalated, 'escalar', 0),
          _run('R1', impl, escalated, at: at(1)),
          _run('R1', impl, passed, model: 'opus', at: at(2)),
        ]),
        StepOutcome.afterEscalate,
      );
      expect(
        stepOutcome([_run('R1', impl, StepRunResult.waived, at: at(0))]),
        StepOutcome.waived,
      );
      expect(
        stepOutcome([_run('R1', impl, failed, at: at(0))]),
        StepOutcome.stopped,
      );
      // Still running: an attempt is open.
      expect(
        stepOutcome([attempt('R1', StepRunResult.retried, 'corrigir', 0)]),
        isNull,
      );
    });

    test('orchestratorHistory conta os desfechos e as tentativas não contam '
        'como passou de primeira', () {
      final h = orchestratorHistory([
        _run('R1', impl, passed, at: at(0)),
        attempt('R2', StepRunResult.retried, 'corrigir', 1),
        _run('R2', impl, passed, at: at(2)),
        attempt('R3', StepRunResult.rerun, 'rerodar', 3),
        _run('R3', impl, passed, at: at(4)),
        _run('R4', impl, StepRunResult.waived, at: at(5)),
        _run('R5', impl, failed, at: at(6)),
      ]).single;
      expect(h.steps, 5);
      expect(h.firstPass, 2);
      expect(h.outcome(StepOutcome.firstPass), 2);
      expect(h.outcome(StepOutcome.afterFix), 1);
      expect(h.outcome(StepOutcome.waived), 1);
      expect(h.outcome(StepOutcome.stopped), 1);
    });
  });
}
