import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/board/duel_judge.dart';
import 'package:promptorium/features/board/widgets/duel_judge_panel.dart';

import '../judge/judge_test_helpers.dart';
import 'duel_judge_fixture.dart';

Future<void> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 860);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.tap(find.byKey(const ValueKey('open')));
  await tester.pumpAndSettle();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(Duration.zero);
}

void main() {
  testWidgets('gates verdes e diffs parecidos: a faixa sugere o juiz com a '
      'estimativa (R2, R12)', (tester) async {
    final (db, duel) = await duelDb();
    await tester.pumpWidget(duelHost(duelOverrides(db), duel));
    await _open(tester);
    expect(find.byKey(const ValueKey('duel-judge-suggest')), findsOneWidget);
    expect(
      find.textContaining('Tentativas parecidas: o juiz pode ajudar · ~'),
      findsOneWidget,
    );
    expect(find.textContaining('o diff de B é 1,7× o de A'), findsOneWidget);
    expect(find.textContaining('Pedir parecer · ~'), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsNothing);
    await _close(tester);
  });

  testWidgets('gate vermelho × verde: avisa e o botão continua (R2)', (
    tester,
  ) async {
    final (db, duel) = await duelDb(gateB: false);
    await tester.pumpWidget(duelHost(duelOverrides(db, gateB: false), duel));
    await _open(tester);
    expect(find.byKey(const ValueKey('duel-judge-gate-split')), findsOneWidget);
    expect(
      find.textContaining('Uma tentativa não passou no gate'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('duel-judge-ask')), findsOneWidget);
    await _close(tester);
  });

  testWidgets('uma tentativa rodando: o botão fica desabilitado com o '
      'motivo (R1)', (tester) async {
    final (db, duel) = await duelDb(state: 'rodando');
    await tester.pumpWidget(duelHost(duelOverrides(db), duel));
    await _open(tester);
    expect(find.text('A tentativa B ainda não terminou.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('duel-judge-ask')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('duel-judge-reading')), findsNothing);
    await _close(tester);
  });

  testWidgets('Pedir parecer: lê, guarda e mostra o selo e o painel; os '
      'botões de escolha não mudam (R10, D1)', (tester) async {
    final (db, duel) = await duelDb();
    final fake = FakeJudge(
      (r) => answerFor(r, letter: 'A', marks: {'c3': ('atende', 'nao_atende')}),
    )..gate = Completer<void>();
    await tester.pumpWidget(duelHost(duelOverrides(db, fake: fake), duel));
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('duel-judge-ask')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('duel-judge-reading')), findsOneWidget);
    fake.gate!.complete();
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-badge-B')), findsNothing);
    expect(find.textContaining('Juiz recomenda A, confiança'), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-panel')), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-row-c3')), findsOneWidget);
    expect(find.text('Escolher A'), findsOneWidget);
    expect(find.text('Escolher B'), findsOneWidget);
    final stored = duelVerdictOf(
      (await tester.runAsync(() => db.select(db.specDuels).getSingle()))!,
    );
    expect(stored!.call.side, 'A');
    expect(stored.followed, isNull);
    await _close(tester);
  });

  testWidgets('M6 do E2E: "Pedir de novo" mantém o parecer anterior até o '
      'novo chegar', (tester) async {
    final (db, duel) = await duelDb(verdict: verdictByCriterion());
    final fake = FakeJudge((r) => answerFor(r, letter: 'B'))
      ..gate = Completer<void>();
    await tester.pumpWidget(duelHost(duelOverrides(db, fake: fake), duel));
    await _open(tester);
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsOneWidget);
    await tester.tap(find.text('Pedir de novo'));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('duel-judge-reading')), findsOneWidget);
    // The old verdict stays: badge and strip, without a second "Pedir de
    // novo".
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-previous')), findsOneWidget);
    expect(find.text('Pedir de novo'), findsNothing);
    fake.gate!.complete();
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('duel-judge-previous')), findsNothing);
    expect(find.byKey(const ValueKey('duel-judge-badge-B')), findsOneWidget);
    await _close(tester);
  });

  testWidgets('parecer por critério reaberto: critérios, medidas do app e '
      'ordem sorteada (R8, R10, R11)', (tester) async {
    final (db, duel) = await duelDb(verdict: verdictByCriterion());
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(duelHost(duelOverrides(db), duel));
    await _open(tester);
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsOneWidget);
    expect(
      tester.getSemantics(find.byType(DuelJudgeBadge)).label,
      'Juiz recomenda a tentativa A, confiança média',
    );
    expect(find.textContaining('Ordem sorteada 1 = B · 2 = A'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('duel-judge-view')));
    await tester.pumpAndSettle();
    for (final k in ['c1', 'c2', 'c3', 'c4', 'gate', 'diff', 'seguranca']) {
      expect(find.byKey(ValueKey('duel-judge-row-$k')), findsOneWidget);
    }
    expect(find.text('3 · Mensagem de erro em português'), findsOneWidget);
    expect(find.text('✓ verde'), findsNWidgets(2));
    expect(find.text('4 · +82 −20'), findsOneWidget);
    expect(find.text('medida'), findsNWidgets(4));
    expect(find.textContaining('divergiu'), findsNothing);
    await _close(tester);
    semantics.dispose();
  });

  testWidgets('parecer parcial com o que ficou de fora e a linha em que o '
      'juiz divergiu da medida (R7, R8)', (tester) async {
    final (db, duel) = await duelDb(verdict: verdictPartial(), gateB: false);
    await tester.pumpWidget(duelHost(duelOverrides(db, gateB: false), duel));
    await _open(tester);
    expect(find.textContaining('Juiz recomenda A · média · parcial'), findsOne);
    expect(
      find.byKey(const ValueKey('duel-judge-gate-split-note')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('duel-judge-view')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('duel-judge-partial')), findsOneWidget);
    // M2 do E2E: the message counts the fixed reserve of the answer.
    expect(
      find.textContaining(
        'O material tinha ~212 mil tokens. Do teto de 150 mil, 18 mil ficam '
        'para a resposta e a leitura do código; sobraram ~132 mil para o '
        'material.',
      ),
      findsOne,
    );
    expect(find.textContaining('Fora (9):'), findsOneWidget);
    expect(find.textContaining('formato_data.dart (B) · +4'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('duel-judge-left-out-all')));
    await tester.pumpAndSettle();
    expect(find.textContaining('test/fixtures/clientes.csv'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('duel-judge-diverged-gate')),
      findsOneWidget,
    );
    expect(find.text('o juiz divergiu da medida'), findsOneWidget);
    // The row shows the measure, not the judge's word.
    expect(find.text('× vermelho'), findsOneWidget);
    expect(find.text('? não dá p/ saber'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('empate: só na faixa, sem selo nas colunas (D9)', (tester) async {
    final (db, duel) = await duelDb(verdict: verdictTie());
    await tester.pumpWidget(duelHost(duelOverrides(db), duel));
    await _open(tester);
    expect(find.textContaining('Juiz: empate · baixa.'), findsOneWidget);
    expect(find.byKey(const ValueKey('duel-judge-badge-A')), findsNothing);
    expect(find.byKey(const ValueKey('duel-judge-badge-B')), findsNothing);
    expect(find.textContaining('leitura dupla'), findsOneWidget);
    await _close(tester);
  });
}
