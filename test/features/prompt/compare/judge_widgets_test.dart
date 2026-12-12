import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/prompt/compare/compare_controller.dart';
import 'package:promptorium/features/prompt/compare/compare_run.dart';
import 'package:promptorium/features/prompt/compare/widgets/compare_card.dart';
import 'package:promptorium/features/prompt/compare/widgets/judge_panel.dart';
import 'package:promptorium/features/sessions/timeline.dart';
import 'package:promptorium/features/sessions/widgets/session_style.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import 'judge_fixture.dart';

Finder key(String k) => find.byKey(ValueKey(k));

/// SPEC-124 T2 · The judge on screen: the badge, the tie, the panel, the
/// states of "Pedir parecer" and the folded card.
void main() {
  testWidgets('the badge sits over the recommended column; the choice '
      'buttons stay the same (R10, R15, D1)', (tester) async {
    final semantics = tester.ensureSemantics();
    final chosen = <String>[];
    await pumpJudgePanel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
      chosen: chosen,
    );
    expect(key('judge-badge-B'), findsOneWidget);
    expect(key('judge-badge-A'), findsNothing);
    expect(
      find.descendant(
        of: key('judge-badge-B'),
        matching: find.text('Juiz recomenda B · alta'),
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('Juiz recomenda a resposta B, confiança alta'),
      findsWidgets,
    );
    // D1: both buttons, same kind, nothing pre-selected.
    for (final l in ['A', 'B']) {
      expect(tester.widget(key('compare-choose-$l')).runtimeType, AmberButton);
    }
    expect(chosen, isEmpty);
    expect(key('judge-strip-verdict'), findsOneWidget);
    expect(
      find.textContaining('Juiz recomenda B, confiança alta.'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Sonnet · médio · 21,4 mil tokens · 41 s · o juiz recomenda',
      ),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('a tie shows only in the strip, never on the columns (D9); '
      'the panel shows the Leitura dupla (D5)', (tester) async {
    await pumpJudgePanel(
      tester,
      CompareView(
        run: freteRun(
          providerB: 'claude',
          verdict: freteVerdict(doubleRead: true),
        ),
      ),
    );
    expect(key('judge-badge-A'), findsNothing);
    expect(key('judge-badge-B'), findsNothing);
    expect(
      find.descendant(
        of: key('judge-tie'),
        matching: find.text('Juiz: empate · baixa'),
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('As duas leituras discordaram.'),
      findsOneWidget,
    );
    expect(find.textContaining('Leitura dupla ligada'), findsOneWidget);

    await tester.tap(key('judge-open'));
    await tester.pumpAndSettle();
    expect(key('judge-double-read'), findsOneWidget);
    expect(
      find.descendant(
        of: key('judge-reading-1'),
        matching: find.text('recomenda A · média'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: key('judge-reading-2'),
        matching: find.text('recomenda B · média'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: key('judge-reading-kept'),
        matching: find.text('empate · baixa'),
      ),
      findsOneWidget,
    );
    // Both sides on the judge's provider.
    expect(
      find.textContaining('O juiz é do mesmo provedor dos dois lados.'),
      findsOneWidget,
    );
  });

  testWidgets('"Ver parecer": the table per criterion with headers, the '
      'reason, the order, the judge, the tokens and the same-provider '
      'warning (R8, R10, R13, R15)', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpJudgePanel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict(partial: true))),
      size: const Size(1900, 1200),
    );
    await tester.tap(key('judge-open'));
    await tester.pumpAndSettle();
    expect(key('judge-panel'), findsOneWidget);
    expect(find.text('CRITÉRIO'), findsOneWidget);
    expect(find.text('A · CLAUDE'), findsOneWidget);
    expect(find.text('B · CODEX'), findsOneWidget);
    expect(find.text('MOTIVO'), findsOneWidget);
    expect(find.text('Correção'), findsOneWidget);
    expect(find.text('não atende'), findsOneWidget);
    expect(find.text('não dá para saber'), findsOneWidget);
    expect(find.text('medida'), findsOneWidget);
    expect(find.text('2 min 14 s · 48,2 mil'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Correção, lado A: não atende'),
      findsOneWidget,
    );
    expect(
      tester.getSemantics(find.text('CRITÉRIO')),
      matchesSemantics(label: 'CRITÉRIO', isHeader: true),
    );
    expect(
      tester.widget<Text>(key('judge-panel-reason')).data,
      startsWith('B cita só arquivos'),
    );
    final order = find.descendant(
      of: key('judge-order'),
      matching: find.text('1 = B · 2 = A'),
    );
    expect(order, findsOneWidget);
    expect(
      find.descendant(
        of: key('judge-who'),
        matching: find.text('Claude Code · Sonnet · médio'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: key('judge-spent'),
        matching: find.text('21,4 mil tokens · 41 s'),
      ),
      findsOneWidget,
    );
    expect(key('judge-partial'), findsOneWidget);
    expect(
      find.textContaining('lib/frete/frete_cache.dart (A)'),
      findsOneWidget,
    );
    expect(
      find.textContaining('O juiz é do mesmo provedor do lado A.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Em Claude × Codex não há provedor neutro'),
      findsOneWidget,
    );
    expect(key('judge-panel-again'), findsOneWidget);
    expect(find.textContaining('\$'), findsNothing);
    semantics.dispose();
  });

  testWidgets('a measure the judge contradicted shows the warning (R8)', (
    tester,
  ) async {
    const v = JudgeVerdict(
      context: JudgeContext.board,
      call: JudgeCall.a,
      confidence: JudgeConfidence.medium,
      order: JudgeOrder.ab,
      criteria: [
        JudgeCriterion(
          key: 'gate',
          label: 'Gate',
          kind: JudgeRowKind.gate,
          a: JudgeMark.meets,
          b: JudgeMark.meets,
          measure: JudgeMeasure(
            a: 'verde',
            b: 'vermelho',
            okA: true,
            okB: false,
          ),
          diverged: true,
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: JudgeVerdictPanel(
              verdict: v,
              sideLabels: {'A': 'A', 'B': 'B'},
              sideProviders: {'A': 'claude', 'B': 'codex'},
            ),
          ),
        ),
      ),
    );
    expect(key('judge-diverged-gate'), findsOneWidget);
    // The row shows the measure, not the judge's word.
    expect(find.text('não atende'), findsOneWidget);
    expect(find.text('vermelho'), findsOneWidget);
    // Nobody judged on a provider here: no warning.
    expect(key('judge-same-provider'), findsNothing);
  });

  testWidgets('"Pedir parecer" is off with the reason when a side was '
      'interrupted (R1)', (tester) async {
    await pumpJudgePanel(
      tester,
      CompareView(run: freteRun(stateB: CompareSideState.stopped)),
    );
    expect(key('judge-strip-blocked'), findsOneWidget);
    expect(find.text('O lado B foi interrompido.'), findsOneWidget);
    expect(tester.widget<SmallButton>(key('judge-ask')).onTap, isNull);
  });

  testWidgets('long answers suggest the judge in a strip with the estimate; '
      'short ones keep the button in the choice bar (R2, R12)', (tester) async {
    await pumpJudgePanel(tester, CompareView(run: freteRun()));
    expect(key('judge-strip-suggested'), findsOneWidget);
    expect(
      find.text('Respostas longas e parecidas: o juiz pode ajudar.'),
      findsOneWidget,
    );
    final label = tester.widget<SmallButton>(key('judge-ask')).label;
    expect(label, matches(RegExp(r'^Pedir parecer · ~\d+ mil tokens · ~')));

    await pumpJudgePanel(tester, CompareView(run: freteRun(long: false)));
    expect(key('judge-strip-suggested'), findsNothing);
    expect(
      find.descendant(
        of: key('compare-choose-bar'),
        matching: key('judge-ask'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('while the judge reads: the time, the estimate and Cancelar; '
      'no badge yet (R14)', (tester) async {
    final c = await pumpJudgePanel(
      tester,
      CompareView(
        run: freteRun(verdict: freteVerdict()),
        judging: judgingFor(const Duration(seconds: 32)),
      ),
    );
    expect(key('judge-strip-running'), findsOneWidget);
    expect(find.textContaining('0:32 · ~38 mil tokens'), findsOneWidget);
    expect(key('judge-cancel'), findsOneWidget);
    expect(key('judge-badge-B'), findsNothing);
    // The choice stays free.
    expect(key('compare-choose-A'), findsOneWidget);
    expect(c.read(compareControllerProvider), isEmpty);
  });

  testWidgets('a failure says why and offers to try again', (tester) async {
    await pumpJudgePanel(
      tester,
      CompareView(
        run: freteRun(),
        judgeError: 'a resposta não veio no formato pedido',
      ),
    );
    expect(key('judge-strip-failed'), findsOneWidget);
    expect(
      find.textContaining('a resposta não veio no formato pedido'),
      findsOneWidget,
    );
    expect(key('judge-retry'), findsOneWidget);
  });

  testWidgets('the Tab order: "Ver parecer" right before the choice buttons '
      '(R15)', (tester) async {
    await pumpJudgePanel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
    );
    final order = <String>[];
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final f = FocusManager.instance.primaryFocus?.context;
      final k = f == null
          ? null
          : f.findAncestorWidgetOfExactType<SmallButton>()?.key ??
                f.findAncestorWidgetOfExactType<AmberButton>()?.key;
      if (k is ValueKey<String>) order.add(k.value);
    }
    final open = order.indexOf('judge-open');
    final chooseA = order.indexOf('compare-choose-A');
    expect(open, isNot(-1));
    expect(chooseA, greaterThan(open));
  });

  testWidgets('the folded comparison: an old event without verdict opens as '
      'before; a new one brings the verdict back (R11)', (tester) async {
    Future<void> card(CompareRun run) => tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: CompareCard(
              item: CompareItem(
                jsonDecode(run.encode()) as Map<String, dynamic>,
                'Comparação · escolhida ${run.chosen}',
              ),
            ),
          ),
        ),
      ),
    );
    await card(freteRun(status: CompareStatus.chosen, chosen: 'B'));
    expect(key('compare-card'), findsOneWidget);
    expect(key('compare-card-verdict'), findsNothing);

    await card(
      freteRun(
        status: CompareStatus.chosen,
        chosen: 'B',
        verdict: freteVerdict().choose('B'),
      ),
    );
    expect(key('compare-card-verdict'), findsOneWidget);
    expect(find.textContaining('você escolheu B'), findsOneWidget);
    expect(find.textContaining('seguiu o parecer'), findsOneWidget);
    await tester.tap(key('compare-card-verdict-open'));
    await tester.pumpAndSettle();
    expect(key('judge-panel'), findsOneWidget);
    // Already chosen: nothing to ask again.
    expect(key('judge-panel-again'), findsNothing);
  });
}
