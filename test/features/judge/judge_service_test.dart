import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/run_prefs.dart';
import 'package:promptorium/core/providers/structured_run.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/judge/judge_schema.dart';
import 'package:promptorium/features/judge/judge_service.dart';

import '../../core/secrets/fake_secrets.dart';
import 'judge_test_helpers.dart';

JudgeInput boardInput({bool gateB = true}) => JudgeInput(
  context: JudgeContext.board,
  criteria: const ['Cupom expirado é recusado', 'Mensagem em português'],
  a: JudgeSide(
    diff: diffOf({'lib/a.dart': 2}),
    gate: const JudgeGate(checks: [JudgeGateCheck(name: 'testes', ok: true)]),
    durationMs: 130000,
    tokens: 41000,
  ),
  b: JudgeSide(
    diff: diffOf({'lib/b.dart': 4}),
    gate: JudgeGate(
      checks: [JudgeGateCheck(name: 'testes', ok: gateB)],
    ),
  ),
);

void main() {
  test('a execução leva o schema, as instruções e é somente leitura', () async {
    final fake = FakeJudge((r) => answerFor(r, letter: 'A'));
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    final v = await c
        .read(judgeServiceProvider)
        .judge(JudgeRequest(input: promptInput(), cwd: '/ws'));
    final run = fake.runs.single;
    expect(run.schema, same(judgeSchema));
    expect(run.instructions, contains('Nunca grave'));
    expect(run.instructions, contains('não sabe quem os escreveu'));
    expect(v.call, JudgeCall.a);
    expect(v.provider, 'claude');
    expect(v.effort, 'medium');
    expect(v.tokens, 20000);
  });

  test('o material não leva nomes nem segredos (R4)', () async {
    final fake = FakeJudge((r) => answerFor(r, letter: 'A'));
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    await c
        .read(judgeServiceProvider)
        .judge(
          JudgeRequest(
            cwd: '/ws',
            input: promptInput(
              textA: 'Eu, Claude Opus, sugiro $fakeAnthropic',
              textB: 'O Codex (gpt-6.2-sol) sugere $fakeOpenai',
              hidden: const JudgeHidden(
                providers: ['claude', 'codex'],
                models: ['opus', 'gpt-6.2-sol'],
              ),
            ),
          ),
        );
    final p = fake.runs.single.prompt.toLowerCase();
    for (final s in ['claude', 'codex', 'opus', 'gpt-6.2-sol']) {
      expect(p, isNot(contains(s)), reason: s);
    }
    expect(p, isNot(contains(fakeAnthropic.toLowerCase())));
    expect(p, isNot(contains(fakeOpenai.toLowerCase())));
  });

  test('a ordem é sorteada e guardada; 1 e 2 voltam como A e B', () async {
    final fake = FakeJudge(
      (r) => {
        'call': '1',
        'confidence': 'media',
        'reason': 'O lado 1 é mais curto que o lado 2.',
        'criteria': [
          for (final row in r.material.rows)
            {
              'key': row.key,
              'one': 'atende',
              'two': 'nao_atende',
              'reason': 'lado 2 falha',
            },
        ],
      },
    );
    final c = judgeContainer(fake, random: FixedRandom([false, true]));
    addTearDown(c.dispose);
    final service = c.read(judgeServiceProvider);
    final req = JudgeRequest(input: promptInput(), cwd: '/ws');
    final first = await service.judge(req);
    final second = await service.judge(req);
    expect(fake.runs.map((r) => r.material.order), [
      JudgeOrder.ba,
      JudgeOrder.ab,
    ]);
    // BA: "1" is B.
    expect(first.order, JudgeOrder.ba);
    expect(first.call, JudgeCall.b);
    expect(first.criteria.first.b, JudgeMark.meets);
    expect(first.criteria.first.a, JudgeMark.fails);
    expect(first.reason, 'O lado B é mais curto que o lado A.');
    expect(first.criteria.first.reason, 'lado A falha');
    expect(second.order, JudgeOrder.ab);
    expect(second.call, JudgeCall.a);
    // Stored with the verdict and back the same.
    final back = JudgeVerdict.fromJson(first.toJson())!;
    expect(back.order, JudgeOrder.ba);
    expect(back.criteria, first.criteria);
    expect(back.call, JudgeCall.b);
  });

  group('M1 do E2E: critérios pelo número, não pela key', () {
    test('o motivo cita "critérios 1 e 2", não "c1 e c2"', () async {
      final fake = FakeJudge(
        (r) => answerFor(
          r,
          letter: 'A',
          reason: 'Os dois lados atendem a c1 e c2; o lado 1 é menor.',
        ),
      );
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(JudgeRequest(input: boardInput(), cwd: '/ws'));
      expect(
        v.reason,
        'Os dois lados atendem a critérios 1 e 2; o lado A é '
        'menor.',
      );
      expect(fake.runs.single.instructions, contains('"critério 1"'));
    });

    test('translateCriteria: listas, um só e keys que não existem', () {
      const keys = {'c1', 'c2', 'c3'};
      expect(
        translateCriteria('Atendem a c1, c2 e c3.', keys),
        'Atendem a critérios 1, 2 e 3.',
      );
      expect(translateCriteria('Falha em [c2].', keys), 'Falha em critério 2.');
      expect(translateCriteria('c2 ou c3', keys), 'critérios 2 ou 3');
      // Not a criterion of this material: stays.
      expect(translateCriteria('veja c9 e abc1', keys), 'veja c9 e abc1');
    });
  });

  group('confiança (R9)', () {
    test('alta sem critério que separe vira média', () async {
      final fake = FakeJudge(
        (r) => answerFor(r, letter: 'A', confidence: 'alta'),
      );
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(JudgeRequest(input: promptInput(), cwd: '/ws'));
      expect(v.confidence, JudgeConfidence.medium);
      expect(v.downgraded, isTrue);
    });

    test('alta com um critério que só um lado atende fica alta', () async {
      final fake = FakeJudge(
        (r) => answerFor(
          r,
          letter: 'A',
          confidence: 'alta',
          marks: {'correcao': ('atende', 'nao_atende')},
        ),
      );
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(JudgeRequest(input: promptInput(), cwd: '/ws'));
      expect(v.confidence, JudgeConfidence.high);
      expect(v.downgraded, isFalse);
    });

    test('a medida do gate conta como critério que separa', () async {
      final fake = FakeJudge(
        (r) => answerFor(r, letter: 'A', confidence: 'alta'),
      );
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(JudgeRequest(input: boardInput(gateB: false), cwd: '/wt'));
      expect(v.confidence, JudgeConfidence.high);
    });
  });

  test('o juiz que contradiz a medida fica marcado (R8)', () async {
    // The judge says B passes the gate; the app measured red.
    final fake = FakeJudge(
      (r) => answerFor(
        r,
        letter: 'A',
        marks: {
          'gate': ('atende', 'atende'),
          'seguranca': ('atende', 'nao_sei'),
        },
      ),
    );
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    final v = await c
        .read(judgeServiceProvider)
        .judge(JudgeRequest(input: boardInput(gateB: false), cwd: '/wt'));
    final gate = v.criteria.firstWhere((r) => r.key == 'gate');
    expect(gate.diverged, isTrue);
    expect(gate.b, JudgeMark.meets);
    expect(gate.effective('B'), JudgeMark.fails);
    expect(gate.measure!.b, 'vermelho · testes');
    expect(v.criteria.firstWhere((r) => r.key == 'seguranca').diverged, false);
    expect(v.diverged, isTrue);
    expect(v.criteria.map((r) => r.key), [
      'c1',
      'c2',
      'gate',
      'diff',
      'seguranca',
      'custo',
    ]);
  });

  test('critério que o juiz pulou vira "não dá para saber"', () async {
    final fake = FakeJudge(
      (r) => {
        ...answerFor(r, letter: 'A'),
        'criteria': [
          {'key': 'c1', 'one': 'atende', 'two': 'atende', 'reason': 'ok'},
          {'key': 'inventado', 'one': 'atende', 'two': 'atende', 'reason': ''},
        ],
      },
    );
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    final v = await c
        .read(judgeServiceProvider)
        .judge(JudgeRequest(input: boardInput(), cwd: '/wt'));
    expect(v.criteria.map((r) => r.key), isNot(contains('inventado')));
    final c2 = v.criteria.firstWhere((r) => r.key == 'c2');
    expect((c2.a, c2.b), (JudgeMark.unknown, JudgeMark.unknown));
  });

  test('resposta fora do formato é falha', () async {
    final fake = FakeJudge((r) => {'call': '1'});
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    expect(
      c
          .read(judgeServiceProvider)
          .judge(JudgeRequest(input: promptInput(), cwd: '/ws')),
      throwsA(isA<JudgeFailure>()),
    );
  });

  group('cancelamento (R14)', () {
    test('cancelar no meio não deixa parecer', () async {
      final fake = FakeJudge((r) => answerFor(r, letter: 'A'))
        ..gate = Completer<void>();
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final cancel = Completer<void>();
      final running = c
          .read(judgeServiceProvider)
          .judge(
            JudgeRequest(input: promptInput(), cwd: '/ws'),
            cancelled: cancel.future,
          );
      await pumpEventQueue();
      expect(fake.runs, hasLength(1));
      cancel.complete();
      await expectLater(running, throwsA(isA<JudgeCancelled>()));
      fake.gate!.complete();
    });

    test('na leitura dupla, cancelar depois da primeira não roda a '
        'segunda', () async {
      final cancel = Completer<void>();
      late final FakeJudge fake;
      fake = FakeJudge((r) {
        cancel.complete();
        return answerFor(r, letter: 'A');
      });
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      await expectLater(
        c
            .read(judgeServiceProvider)
            .judge(
              JudgeRequest(input: promptInput(), cwd: '/ws', doubleRead: true),
              cancelled: cancel.future,
            ),
        throwsA(isA<JudgeCancelled>()),
      );
      expect(fake.runs, hasLength(1));
    });

    test('o StructuredCancelled do provedor vira JudgeCancelled', () async {
      final c = judgeContainer(
        FakeJudge((_) => throw const StructuredCancelled()),
      );
      addTearDown(c.dispose);
      await expectLater(
        c
            .read(judgeServiceProvider)
            .judge(JudgeRequest(input: promptInput(), cwd: '/ws')),
        throwsA(isA<JudgeCancelled>()),
      );
    });
  });

  group('leitura dupla (D5)', () {
    test('as leituras discordam: empate com confiança baixa', () async {
      // Position bias: always recommends "1".
      final fake = FakeJudge(
        (r) => {...answerFor(r, letter: 'A', confidence: 'media'), 'call': '1'},
      );
      final c = judgeContainer(fake, random: FixedRandom([true]));
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(
            JudgeRequest(input: promptInput(), cwd: '/ws', doubleRead: true),
          );
      expect(fake.runs.map((r) => r.material.order), [
        JudgeOrder.ab,
        JudgeOrder.ba,
      ]);
      expect(fake.runs.map((r) => r.reading), [1, 2]);
      expect(v.readings.map((r) => r.call), [JudgeCall.a, JudgeCall.b]);
      expect(v.call, JudgeCall.tie);
      expect(v.confidence, JudgeConfidence.low);
      expect(v.readingsDisagree, isTrue);
      expect(v.reason, contains('discordaram'));
      expect(v.tokens, 40000);
      expect(v.elapsed, const Duration(minutes: 1));
      final back = JudgeVerdict.fromJson(v.toJson())!;
      expect(back.readings, hasLength(2));
      expect(back.call, JudgeCall.tie);
    });

    test('as leituras concordam: o lado comum com a menor confiança', () async {
      var n = 0;
      final fake = FakeJudge(
        (r) => answerFor(
          r,
          letter: 'B',
          confidence: n++ == 0 ? 'alta' : 'media',
          marks: {'correcao': ('nao_atende', 'atende')},
        ),
      );
      final c = judgeContainer(fake);
      addTearDown(c.dispose);
      final v = await c
          .read(judgeServiceProvider)
          .judge(
            JudgeRequest(input: promptInput(), cwd: '/ws', doubleRead: true),
          );
      expect(v.call, JudgeCall.b);
      expect(v.confidence, JudgeConfidence.medium);
    });
  });

  test('o parecer cortado sai parcial, com o que ficou de fora (R7)', () async {
    final fake = FakeJudge((r) => answerFor(r, letter: 'A'));
    final c = judgeContainer(fake);
    addTearDown(c.dispose);
    final input = JudgeInput(
      context: JudgeContext.board,
      a: JudgeSide(diff: diffOf({'lib/a.dart': 2000})),
      b: JudgeSide(diff: diffOf({'lib/b.dart': 10})),
    );
    final req = JudgeRequest(
      input: input,
      cwd: '/wt',
      ceilingTokens: judgeReserveTokens + 3000,
    );
    final est = JudgeService.estimate(req);
    expect(est.partial, isTrue);
    final v = await c.read(judgeServiceProvider).judge(req);
    expect(v.partial, isTrue);
    expect(v.leftOut, const [JudgeLeftOut(path: 'lib/a.dart', side: 'A')]);
    expect(v.materialTokens, greaterThan(v.ceilingTokens));
  });

  test('estimativa (R12): dobra com a leitura dupla', () {
    final one = JudgeService.estimate(
      JudgeRequest(input: promptInput(), cwd: '/ws'),
    );
    final two = JudgeService.estimate(
      JudgeRequest(input: promptInput(), cwd: '/ws', doubleRead: true),
    );
    expect(one.tokens, greaterThan(judgeReserveTokens));
    expect(two.tokens, one.tokens * 2);
    expect(two.duration, one.duration * 2);
    expect(one.partial, isFalse);
  });

  test('followed: escolher o lado recomendado; empate nunca segue', () {
    const v = JudgeVerdict(
      context: JudgeContext.board,
      call: JudgeCall.a,
      confidence: JudgeConfidence.medium,
      order: JudgeOrder.ab,
    );
    expect(v.choose('A').followed, isTrue);
    expect(v.choose('B').followed, isFalse);
    expect(JudgeVerdict.fromJson(v.choose('B').toJson())!.followed, isFalse);
    const tie = JudgeVerdict(
      context: JudgeContext.prompt,
      call: JudgeCall.tie,
      confidence: JudgeConfidence.low,
      order: JudgeOrder.ab,
    );
    expect(tie.choose('A').followed, isFalse);
    expect(JudgeVerdict.fromJson(null), isNull);
    expect(JudgeVerdict.fromJson({'x': 1}), isNull);
  });

  test('opções por workspace (R3, R12, D5)', () {
    expect(JudgeOptions.of(const {}, 1).ceilingTokens, 150000);
    final o = JudgeOptions.of({
      judgeCeilingKey: '90000',
      judgeSettingKey(judgeDoubleReadKey, 1): '1',
      judgeSettingKey(judgeAutoKey, 2): 'so-quadro',
    }, 1);
    expect(o.ceilingTokens, 90000);
    expect(o.doubleRead, isTrue);
    expect(o.auto, JudgeAuto.off);
    expect(
      JudgeOptions.of({judgeSettingKey(judgeAutoKey, 2): 'so-quadro'}, 2).auto,
      JudgeAuto.board,
    );
  });

  test('linha própria em Provedores e no ledger (R12, R13, D7)', () {
    expect(providerKindOf(AppFlow.judge), ProviderKind.judge);
    expect(ProviderKind.editable, contains(ProviderKind.judge));
    expect(ProviderFlows.defaults.allows('codex', AppFlow.judge), isTrue);
    expect(ProviderFlows.defaults.allows('claude', AppFlow.judge), isTrue);
    expect(RunPrefs.defaultModels[RunKind.judge], 'sonnet');
    expect(RunPrefs.defaultEfforts[RunKind.judge], 'medium');
    expect(judgeUsageStep, 'juiz');
    expect(judgeBudgetUsd(150000), greaterThan(0));
  });
}
