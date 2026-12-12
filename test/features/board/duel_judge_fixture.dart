import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/duel_judge.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/board/widgets/duel_dialog.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/judge/judge_service.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';
import '../judge/judge_test_helpers.dart';

/// The duel of the canvas (SPEC-124 telas 4–6): R3 of "Cupons expirados".
const duelWtA = '/home/ana/loja-api/.worktrees/spec-131-a-k3';
const duelWtB = '/home/ana/loja-api/.worktrees/spec-131-b-p8';

GateReport duelGate(bool ok) => GateReport(
  at: DateTime(2026, 12, 12, 16, 12),
  checks: [
    const GateCheck(name: 'testes', ok: true, command: 'flutter test'),
    const GateCheck(name: 'lint', ok: true, command: 'flutter analyze'),
    GateCheck(
      name: 'testes novos',
      ok: ok,
      command: 'flutter test test/relatorio',
      output: ok ? '' : '2 testes falharam',
    ),
    const GateCheck(name: 'commit', ok: true),
  ],
);

/// A diff in the shape of the attempts of the canvas.
String duelDiff(Map<String, (int, int)> files) => [
  for (final e in files.entries) ...[
    'diff --git a/${e.key} b/${e.key}',
    '--- a/${e.key}',
    '+++ b/${e.key}',
    '@@ -12,${e.value.$2} +12,${e.value.$1} @@ class CupomErro {',
    for (var i = 0; i < e.value.$2; i++)
      "-    return 'coupon.\${motivo.name}';",
    for (var i = 0; i < e.value.$1; i++)
      "+    CupomMotivo.expirado => 'Este cupom expirou.', // $i",
  ],
].join('\n');

final duelDiffA = duelDiff({
  'lib/cupons/validar_cupom.dart': (40, 10),
  'lib/cupons/cupom_erro.dart': (9, 2),
  'lib/l10n/pt_BR.arb': (6, 0),
  'test/cupons/validar_cupom_test.dart': (27, 8),
});
final duelDiffB = duelDiff({
  'lib/cupons/validar_cupom.dart': (58, 14),
  'lib/cupons/cupom_erro.dart': (12, 6),
  'lib/db/migrations/0042_idx.sql': (8, 0),
  'lib/db/pedidos_repo.dart': (21, 5),
  'test/cupons/validar_cupom_test.dart': (34, 10),
  'test/cupons/primeira_compra_test.dart': (8, 0),
});

const duelCriteria = [
  'Cupom expirado é recusado no checkout',
  'Primeira compra recusa cliente antigo',
  'Mensagem de erro em português',
  'Testes cobrem expirado e primeira compra',
];

/// The request of the duel, built without git nor files.
JudgeRequest duelRequest({bool gateB = true}) => JudgeRequest(
  input: JudgeInput(
    context: JudgeContext.board,
    title: 'R3 · Cupons expirados',
    criteria: duelCriteria,
    a: JudgeSide(
      diff: duelDiffA,
      gate: JudgeGate.fromReport(duelGate(true)),
      durationMs: 130000,
      tokens: 44200,
    ),
    b: JudgeSide(
      diff: duelDiffB,
      gate: JudgeGate.fromReport(duelGate(gateB)),
      durationMs: 92000,
      tokens: 31300,
    ),
  ),
  cwd: '/home/ana/loja-api/.worktrees/spec-131',
  specCode: 'SPEC-131',
);

JudgeMeasure _m(String a, String b, {bool? okA, bool? okB}) =>
    JudgeMeasure(a: a, b: b, okA: okA, okB: okB);

/// The verdict of tela 5: A, média.
JudgeVerdict verdictByCriterion() => JudgeVerdict(
  context: JudgeContext.board,
  call: JudgeCall.a,
  confidence: JudgeConfidence.medium,
  order: JudgeOrder.ba,
  reason:
      'Atende ao critério 3; B resolve com mais código e um índice fora do '
      'pedido.',
  provider: 'claude',
  model: 'sonnet',
  effort: 'medium',
  tokens: 37200,
  elapsed: const Duration(seconds: 52),
  criteria: [
    const JudgeCriterion(
      key: 'c1',
      label: 'Cupom expirado é recusado no checkout',
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'As duas checam validoAte antes do desconto.',
    ),
    const JudgeCriterion(
      key: 'c2',
      label: 'Primeira compra recusa cliente antigo',
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'As duas consultam PedidosRepo.existeDoCliente().',
    ),
    const JudgeCriterion(
      key: 'c3',
      label: 'Mensagem de erro em português',
      a: JudgeMark.meets,
      b: JudgeMark.fails,
      reason:
          'B devolve coupon.not_eligible sem tradução (cupom_erro.dart:17).',
    ),
    const JudgeCriterion(
      key: 'c4',
      label: 'Testes cobrem expirado e primeira compra',
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'A com 4 testes novos, B com 5.',
    ),
    JudgeCriterion(
      key: 'gate',
      label: 'Gate',
      kind: JudgeRowKind.gate,
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'testes, lint, árvore limpa e commit nas duas.',
      measure: _m('verde · 4/4', 'verde · 4/4', okA: true, okB: true),
    ),
    JudgeCriterion(
      key: 'diff',
      label: 'Diff',
      kind: JudgeRowKind.diff,
      a: JudgeMark.meets,
      b: JudgeMark.fails,
      reason: 'A é menor; B cria um índice que a spec não pediu.',
      measure: _m('4 · +82 −20', '6 · +141 −35'),
    ),
    JudgeCriterion(
      key: 'seguranca',
      label: 'Segurança',
      kind: JudgeRowKind.security,
      a: JudgeMark.meets,
      b: JudgeMark.meets,
      reason: 'Vigia de segredos: nada nos dois lados.',
      measure: _m('0 achados', '0 achados', okA: true, okB: true),
    ),
    JudgeCriterion(
      key: 'custo',
      label: 'Custo',
      kind: JudgeRowKind.cost,
      a: JudgeMark.unknown,
      b: JudgeMark.unknown,
      reason: 'B foi mais rápido; isso não compensa o critério 3.',
      measure: _m('2min10s · 44 mil', '1min32s · 31 mil'),
    ),
  ],
);

/// Tela 6: partial, with the gate row where the judge diverged.
JudgeVerdict verdictPartial() {
  final base = verdictByCriterion();
  return JudgeVerdict(
    context: JudgeContext.board,
    call: JudgeCall.a,
    confidence: JudgeConfidence.medium,
    order: JudgeOrder.ab,
    reason: 'A atende aos três critérios; B não passou nos testes novos.',
    provider: 'codex',
    model: 'gpt-6.2-sol',
    effort: 'medium',
    tokens: 148600,
    elapsed: const Duration(seconds: 100),
    partial: true,
    materialTokens: 212000,
    ceilingTokens: 150000,
    leftOut: const [
      JudgeLeftOut(path: 'test/fixtures/relatorio_grande.csv'),
      JudgeLeftOut(path: 'lib/gen/relatorio.g.dart'),
      JudgeLeftOut(path: 'lib/gen/relatorio.freezed.dart'),
      JudgeLeftOut(path: 'test/relatorio/csv_writer_test.dart'),
      JudgeLeftOut(path: 'lib/relatorio/formato_data.dart', side: 'B'),
      JudgeLeftOut(path: 'test/relatorio/datas_test.dart', side: 'B'),
      JudgeLeftOut(path: 'lib/gen/l10n.g.dart'),
      JudgeLeftOut(path: 'pubspec.lock'),
      JudgeLeftOut(path: 'test/fixtures/clientes.csv'),
    ],
    criteria: [
      for (final c in base.criteria)
        if (c.key == 'c2')
          c.copyWith(
            b: JudgeMark.unknown,
            reason: 'O formatador de B ficou fora do material (parcial).',
          )
        else if (c.key == 'gate')
          JudgeCriterion(
            key: 'gate',
            label: 'Gate',
            kind: JudgeRowKind.gate,
            a: JudgeMark.meets,
            b: JudgeMark.meets,
            reason: '2 testes falharam em B (csv_writer_test.dart).',
            measure: _m(
              'verde · 4/4',
              'vermelho · testes novos',
              okA: true,
              okB: false,
            ),
            diverged: true,
          )
        else
          c,
    ],
  );
}

/// Tela 7: the two readings disagreed: a tie, low, only in the strip.
JudgeVerdict verdictTie() {
  final base = verdictByCriterion();
  final r1 = JudgeReading(
    order: JudgeOrder.ab,
    call: JudgeCall.a,
    confidence: JudgeConfidence.medium,
    criteria: base.criteria,
  );
  final r2 = JudgeReading(
    order: JudgeOrder.ba,
    call: JudgeCall.b,
    confidence: JudgeConfidence.medium,
    criteria: base.criteria,
  );
  return JudgeVerdict(
    context: JudgeContext.board,
    call: JudgeCall.tie,
    confidence: JudgeConfidence.low,
    order: JudgeOrder.ab,
    reason:
        'As duas leituras discordaram: com a ordem trocada, o juiz mudou de '
        'lado. Ele pode estar preferindo a posição, não a resposta.',
    provider: 'claude',
    model: 'sonnet',
    tokens: 74400,
    elapsed: const Duration(seconds: 104),
    readings: [r1, r2],
    criteria: base.criteria,
  );
}

/// A database with the duel of the canvas; [verdict] already stored.
Future<(AppDatabase, SpecDuel)> duelDb({
  JudgeVerdict? verdict,
  bool gateB = true,
  String state = 'pronto',
}) async {
  final db = memoryDatabase();
  final ws = await db
      .into(db.workspaces)
      .insertReturning(
        WorkspacesCompanion.insert(path: '/home/ana/loja-api', name: 'loja'),
      );
  final spec = await db
      .into(db.specs)
      .insertReturning(
        SpecsCompanion.insert(
          workspaceId: ws.id,
          code: 'SPEC-131',
          title: 'Cupons expirados',
          path: 'docs/specs/SPEC-131.md',
          worktreePath: const Value('/home/ana/loja-api/.worktrees/spec-131'),
        ),
      );
  final duel = await db
      .into(db.specDuels)
      .insertReturning(
        SpecDuelsCompanion.insert(
          specId: spec.id,
          steps: 'R3',
          baseSha: '4f2a9c1',
          worktreeA: duelWtA,
          worktreeB: duelWtB,
          branchA: 'spec-131-a-k3',
          branchB: 'spec-131-b-p8',
          reportA: Value(duelGate(true).encode()),
          reportB: state == 'pronto'
              ? Value(duelGate(gateB).encode())
              : const Value.absent(),
          state: Value(state),
          verdict: Value(verdict == null ? null : jsonEncode(verdict.toJson())),
        ),
      );
  return (db, duel);
}

List<Override> duelOverrides(
  AppDatabase db, {
  FakeJudge? fake,
  bool gateB = true,
}) => [
  databaseOverride(db),
  providerAvailabilityProvider.overrideWith(
    (ref, id) async => const ProviderAvailability(ProviderStatus.missing, ''),
  ),
  duelDiffReaderProvider.overrideWithValue(
    (wt, base) async => wt == duelWtA ? duelDiffA : duelDiffB,
  ),
  duelJudgeRequestBuilderProvider.overrideWithValue(
    (duel) async => duelRequest(gateB: gateB),
  ),
  if (fake != null) judgeRunnerProvider.overrideWithValue(fake.call),
  judgeRandomProvider.overrideWithValue(FixedRandom([false])),
];

/// A screen with a button that opens the dialog of [duel].
Widget duelHost(List<Override> overrides, SpecDuel duel, {Key? shotKey}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        // The dialog is a route: the boundary takes the whole navigator.
        builder: (context, child) =>
            RepaintBoundary(key: shotKey, child: child),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                key: const ValueKey('open'),
                onPressed: () => showDuelDialog(context, duel),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
