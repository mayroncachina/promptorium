import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/agent_provider.dart' show PromptMode;
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/prompt/compare/compare_controller.dart';
import 'package:promptorium/features/prompt/compare/compare_judge.dart';
import 'package:promptorium/features/prompt/compare/compare_run.dart';
import 'package:promptorium/features/prompt/compare/widgets/compare_view.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../prompt_test_utils.dart' show textLine;

/// SPEC-124 T2 · A comparison of the canvas ("Frete por região", Claude ×
/// Codex) for the judge's widget tests and prints.

const planA = '''Plano · 1.240 palavras
1. Criar FreteGateway em lib/frete/frete_gateway.dart com calcular(cep, itens).
2. Trocar a chamada em CheckoutController.fecharPedido() (l. 212).
3. Mapear as 5 regiões do contrato no código.
4. Guardar a cotação por 10 min em FreteCache.
5. Se a Logix cair, usar FreteService.calcularPorPeso() como reserva.
6. Testes em test/frete/frete_gateway_test.dart com 3 regiões.''';

const planB = '''Plano · 980 palavras
1. Novo LogixClient em lib/frete/logix_client.dart, timeout de 4 s.
2. FreteService.calcular() passa a chamar o cliente e mantém a tabela antiga como reserva.
3. Regiões em config/regioes.yaml, fora do código.
4. CheckoutController.fecharPedido() só troca o tipo de retorno.
5. Cache por CEP e peso, 10 min, em memória.
6. Testes: cliente falso, as 5 regiões e a queda da Logix.''';

/// [long] pads each answer so the suggestion (R2, > 400 words) applies.
CompareRun freteRun({
  CompareSideState stateA = CompareSideState.done,
  CompareSideState stateB = CompareSideState.done,
  bool long = true,
  String providerB = 'codex',
  JudgeVerdict? verdict,
  CompareStatus status = CompareStatus.open,
  String? chosen,
}) {
  String pad(String text) => long ? '$text\n\n$_details' : text;
  CompareSide side(
    String letter,
    String provider,
    String model,
    String effort,
    String text,
    CompareSideState state,
    int ms,
    int tin,
    int tout,
  ) => CompareSide(
    letter: letter,
    provider: provider,
    model: model,
    effort: effort,
    mode: PromptMode.ask,
    started: true,
    sessionId: 'sid-$letter',
    state: state,
    metrics: CompareMetrics(durationMs: ms, tokensIn: tin, tokensOut: tout),
    weight: (five: letter == 'A' ? 0.041 : 0.026, week: 0.01),
    events: [jsonEncode(textLine(pad(text), id: 'm$letter'))],
  );
  return CompareRun(
    conversationId: 7,
    prompt:
        'Planeje a troca do cálculo de frete pela API da Logix, com preço '
        'por região e reserva se a API cair.',
    at: DateTime(2026, 12, 12, 14, 2),
    seq: 1,
    status: status,
    chosen: chosen,
    measured: true,
    sides: [
      side('A', 'claude', 'opus', 'high', planA, stateA, 134000, 48200, 3100),
      side(
        'B',
        providerB,
        providerB == 'codex' ? 'gpt-6.2-sol' : 'sonnet',
        'medium',
        planB,
        stateB,
        94000,
        39600,
        2400,
      ),
    ],
    verdict: verdict,
  );
}

JudgeVerdict freteVerdict({
  JudgeCall call = JudgeCall.b,
  JudgeConfidence confidence = JudgeConfidence.high,
  bool doubleRead = false,
  bool partial = false,
}) {
  const rows = [
    JudgeCriterion(
      key: 'aderencia',
      label: 'Aderência ao pedido',
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason:
          'As duas trocam o cálculo pela Logix, com preço por região e '
          'reserva.',
    ),
    JudgeCriterion(
      key: 'correcao',
      label: 'Correção',
      a: JudgeMark.fails,
      b: JudgeMark.meets,
      reason:
          'A cita FreteService.calcularPorPeso(); lib/frete/frete_service.dart '
          'só tem calcular().',
    ),
    JudgeCriterion(
      key: 'completude',
      label: 'Completude do plano',
      a: JudgeMark.unknown,
      b: JudgeMark.meets,
      reason:
          'A não diz de onde vêm as 5 regiões. B lê de config/regioes.yaml e '
          'testa a queda.',
    ),
    JudgeCriterion(
      key: 'clareza',
      label: 'Clareza',
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'Passos curtos nos dois. A explica melhor o cache.',
    ),
    JudgeCriterion(
      key: 'custo',
      label: 'Custo',
      kind: JudgeRowKind.cost,
      a: JudgeMark.unknown,
      b: JudgeMark.unknown,
      measure: JudgeMeasure(
        a: '2 min 14 s · 48,2 mil',
        b: '1 min 34 s · 39,6 mil',
      ),
      reason:
          'Medido pelo app. O juiz só comenta: B gastou menos para um plano '
          'mais completo.',
    ),
  ];
  const reason =
      'B cita só arquivos e funções que existem e cobre a queda da Logix com '
      'teste. A conta com uma reserva que não existe no código.';
  final readings = [
    JudgeReading(
      order: JudgeOrder.ba,
      call: doubleRead ? JudgeCall.a : call,
      confidence: doubleRead ? JudgeConfidence.medium : confidence,
      reason: doubleRead
          ? '1 mostra o plano da consulta e acha a causa; 2 pula direto para '
                'a solução.'
          : reason,
      criteria: rows,
    ),
    if (doubleRead)
      const JudgeReading(
        order: JudgeOrder.ab,
        call: JudgeCall.b,
        confidence: JudgeConfidence.medium,
        reason:
            '1 propõe o índice e mede o ganho; 2 explica a causa, mas não '
            'resolve.',
        criteria: rows,
      ),
  ];
  return JudgeVerdict(
    context: JudgeContext.prompt,
    call: doubleRead ? JudgeCall.tie : call,
    confidence: doubleRead ? JudgeConfidence.low : confidence,
    order: JudgeOrder.ba,
    reason: doubleRead
        ? 'As duas leituras discordaram: com a ordem trocada, o juiz mudou de '
              'lado.'
        : reason,
    criteria: rows,
    readings: readings,
    partial: partial,
    leftOut: partial
        ? const [JudgeLeftOut(path: 'lib/frete/frete_cache.dart', side: 'A')]
        : const [],
    materialTokens: partial ? 212000 : 0,
    ceilingTokens: partial ? 150000 : 0,
    provider: 'claude',
    model: 'sonnet',
    effort: 'medium',
    tokens: doubleRead ? 46800 : 21400,
    elapsed: Duration(seconds: doubleRead ? 82 : 41),
    createdAt: DateTime(2026, 12, 12, 14, 7),
  );
}

/// The comparison of [view] alone on screen, at [size].
Future<ProviderContainer> pumpJudgePanel(
  WidgetTester tester,
  CompareView view, {
  Size size = const Size(1900, 1000),
  List<String>? chosen,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      // The whole app, so the prints take the dialogs too.
      child: RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: Scaffold(
            backgroundColor: AppColors.backgroundSolid,
            body: ComparePanel(
              view: view,
              root: '/work/loja-api',
              onChoose: (l) => chosen?.add(l),
              onDiscard: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

/// A judge still reading, started [ago].
CompareJudging judgingFor(Duration ago) => CompareJudging(
  startedAt: DateTime.now().subtract(ago),
  tokens: 38000,
  duration: const Duration(seconds: 75),
);

/// Over 400 words of plausible detail, so the suggestion (R2) applies.
final _details = [
  for (var i = 0; i < 10; i++)
    'Detalhe ${i + 1}: o cálculo por região usa a tabela do contrato, a '
        'cotação fica guardada por dez minutos e a reserva entra quando a '
        'Logix não responde dentro do tempo. Os testes cobrem as cinco '
        'regiões, a queda da API e o cache vencido.',
].join('\n\n');
