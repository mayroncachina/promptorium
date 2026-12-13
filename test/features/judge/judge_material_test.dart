import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/secrets/secret_rules.dart';
import 'package:promptorium/core/secrets/secret_scanner.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_service.dart'
    show judgeInstructions;
import 'package:promptorium/features/judge/judge_models.dart';

import '../../core/secrets/fake_secrets.dart';
import 'judge_test_helpers.dart';

void main() {
  group('cegamento (R4, D3)', () {
    test('tira provedor, modelo, esforço, branches, worktrees e '
        'assinaturas', () {
      const hidden = JudgeHidden(
        providers: ['claude', 'codex'],
        models: ['opus', 'gpt-6.2-sol'],
        efforts: ['high'],
        branches: ['promptorium/spec-131-r3-a', 'promptorium/spec-131-r3-b'],
        worktrees: ['/home/u/.promptorium/worktrees/spec-131-r3-a'],
      );
      final input = JudgeInput(
        context: JudgeContext.board,
        title: 'R3 · Cupons expirados',
        criteria: const ['Mensagem de erro em português'],
        steps: 'R3: recusar cupom expirado.',
        a: JudgeSide(
          diff: [
            'diff --git a/lib/cupom.dart b/lib/cupom.dart',
            '+++ b/lib/cupom.dart',
            '+// Feito pelo Claude Code com Opus, esforço alto',
            '+// branch promptorium/spec-131-r3-a',
            '+// em /home/u/.promptorium/worktrees/spec-131-r3-a/lib',
            '+// Co-Authored-By: Claude Opus <noreply@anthropic.com>',
            '+// 🤖 Generated with [Claude Code](https://claude.com)',
            '+final modelo = "claude-sonnet-4-5"; // effort: high',
          ].join('\n'),
          gate: JudgeGate.fromReport(
            GateReport(
              at: DateTime(2026),
              checks: const [GateCheck(name: 'testes', ok: true)],
            ),
          ),
        ),
        b: JudgeSide(
          diff: [
            'diff --git a/lib/cupom.dart b/lib/cupom.dart',
            '+++ b/lib/cupom.dart',
            '+// OpenAI Codex v0.40 · gpt-6.2-sol',
            '+const token = "$fakeGithub";',
            '+// Codex escreveu isto',
          ].join('\n'),
        ),
        hidden: hidden,
      );
      final p = buildJudgeMaterial(input, order: JudgeOrder.ba).prompt;
      final lower = p.toLowerCase();
      for (final name in [
        'claude',
        'codex',
        'opus',
        'sonnet',
        'gpt-',
        'openai',
        'anthropic',
        'spec-131-r3-a',
        'co-authored-by',
        'generated with',
        'effort: high',
      ]) {
        expect(lower, isNot(contains(name)), reason: name);
      }
      expect(p, isNot(contains(fakeGithub)));
      expect(p, contains('[branch da tentativa]'));
      expect(p, contains('[agente]'));
      expect(p, contains('## Lado 1'));
      expect(p, contains('## Lado 2'));
      expect(p, isNot(contains('Lado A')));
    });

    test('o Prompt cega o texto, o plano, os arquivos lidos e o contexto', () {
      final input = JudgeInput(
        context: JudgeContext.prompt,
        prompt: 'Pergunta ao Claude',
        handoff: 'Contexto com $fakeStripe',
        a: const JudgeSide(
          text: 'Sou o Claude Opus e acho que...',
          plan: '1. Pedir ao Codex',
          filesRead: ['lib/a.dart'],
        ),
        b: JudgeSide(text: 'Chave $fakeAws aqui'),
      );
      final m = buildJudgeMaterial(input, order: JudgeOrder.ab);
      expect(m.prompt.toLowerCase(), isNot(contains('claude')));
      expect(m.prompt.toLowerCase(), isNot(contains('codex')));
      expect(m.prompt, isNot(contains(fakeStripe)));
      expect(m.prompt, isNot(contains(fakeAws)));
      expect(m.prompt, contains('lib/a.dart'));
      expect(m.prompt, contains('### Plano'));
      expect(m.prompt, contains('## Contexto de partida'));
    });

    test(
      'nome no meio de um identificador fica (ClaudeEvent, claude_args)',
      () {
        final out = blindText(
          'ClaudeEvent em lib/core/claude_args.dart',
          const JudgeHidden(),
        );
        expect(out, 'ClaudeEvent em lib/core/claude_args.dart');
      },
    );

    test('B2 do E2E: a máscara não engole a crase nem o ponto, e as '
        'instruções dizem que [redigido] é do app', () {
      final out = blindText(
        'O `.env.example` tem `API_KEY=nao-e-segredo-de-verdade`. O nome '
        'mostra que é exemplo.',
        const JudgeHidden(),
      );
      expect(
        out,
        'O `.env.example` tem `API_KEY=[redigido]`. O nome mostra que é '
        'exemplo.',
      );
      expect(judgeInstructions, contains('[redigido]'));
      expect(judgeInstructions, contains('foram postas pelo app'));
      expect(judgeInstructions, contains('Não julgue'));
    });
  });

  group('ordem (R4)', () {
    test('os lados seguem a ordem: BA põe B como lado 1', () {
      final input = promptInput();
      final ba = buildJudgeMaterial(input, order: JudgeOrder.ba).prompt;
      final ab = buildJudgeMaterial(input, order: JudgeOrder.ab).prompt;
      int at(String p, String s) => p.indexOf(s);
      expect(at(ab, 'Resposta A'), lessThan(at(ab, 'Resposta B')));
      expect(at(ba, 'Resposta B'), lessThan(at(ba, 'Resposta A')));
      expect(JudgeOrder.ba.label, '1 = B · 2 = A');
      expect(JudgeOrder.ba.numberOf('A'), '2');
    });
  });

  group('medidas (R6, D2)', () {
    test('gate, diff, segurança e custo saem do app', () {
      final finding = SecretFinding(
        path: '.env.example',
        line: 3,
        ruleId: 'x',
        ruleName: 'token',
        kind: SecretRuleKind.pattern,
        masked: 'tok_••••',
        fingerprint: 'f',
      );
      final input = JudgeInput(
        context: JudgeContext.board,
        criteria: const ['Critério um', 'Critério dois'],
        a: JudgeSide(
          diff: diffOf({'lib/a.dart': 3, 'lib/b.dart': 2}),
          gate: const JudgeGate(
            checks: [JudgeGateCheck(name: 'testes', ok: true)],
          ),
          durationMs: 130000,
          tokens: 41000,
        ),
        b: JudgeSide(
          diff: diffOf({'lib/a.dart': 1}),
          gate: const JudgeGate(
            checks: [
              JudgeGateCheck(name: 'testes', ok: false, tail: '2 falharam'),
            ],
          ),
          secrets: [finding],
        ),
      );
      final rows = judgeRows(input);
      expect(rows.map((r) => r.key), [
        'c1',
        'c2',
        'gate',
        'diff',
        'seguranca',
        'custo',
      ]);
      final gate = rows.firstWhere((r) => r.key == 'gate').measure!;
      expect((gate.okA, gate.okB), (true, false));
      expect(gate.b, 'vermelho · testes');
      expect(rows.firstWhere((r) => r.key == 'diff').measure!.a, '2 · +5 −0');
      final sec = rows.firstWhere((r) => r.key == 'seguranca').measure!;
      expect((sec.a, sec.b, sec.okB), ('0 achados', '1 achado', false));
      expect(rows.last.measure!.a, '2min10s · 41 mil');
      final p = buildJudgeMaterial(input, order: JudgeOrder.ab).prompt;
      expect(p, contains('2 falharam'));
      expect(p, contains('.env.example:3: token (tok_••••)'));
    });

    test('o Prompt tem completude só com plano', () {
      expect(judgeRows(promptInput()).map((r) => r.key), [
        'aderencia',
        'correcao',
        'clareza',
        'custo',
      ]);
      expect(
        judgeRows(promptInput(planA: '1. passo')).map((r) => r.key),
        contains('completude'),
      );
    });
  });

  group('corte pelo teto (R7)', () {
    test('mantém os citados, depois o código, por fim testes e gerados', () {
      final input = JudgeInput(
        context: JudgeContext.board,
        criteria: const ['O validar_cupom recusa cupom expirado'],
        a: JudgeSide(
          diff: diffOf({
            'test/cupom_test.dart': 300,
            'lib/gen/cupom.g.dart': 300,
            'lib/outro.dart': 300,
            'lib/validar_cupom.dart': 300,
          }),
        ),
        b: JudgeSide(diff: diffOf({'lib/b.dart': 10})),
      );
      final full = buildJudgeMaterial(
        input,
        order: JudgeOrder.ab,
        ceilingTokens: 1000000,
      );
      expect(full.partial, isFalse);
      // Room for everything but the test and the generated file.
      final sizes = {
        for (final f in splitDiff(input.a.diff)) f.path: judgeTokensOf(f.patch),
      };
      final ceiling =
          judgeReserveTokens +
          full.fullTokens -
          sizes['test/cupom_test.dart']! -
          sizes['lib/gen/cupom.g.dart']! +
          10;
      final m = buildJudgeMaterial(
        input,
        order: JudgeOrder.ab,
        ceilingTokens: ceiling,
      );
      expect(m.partial, isTrue);
      expect(m.leftOut, const [
        JudgeLeftOut(path: 'test/cupom_test.dart', side: 'A'),
        JudgeLeftOut(path: 'lib/gen/cupom.g.dart', side: 'A'),
      ]);
      expect(m.prompt, contains('lib/validar_cupom.dart'));
      expect(m.prompt, contains('lib/outro.dart'));
      expect(m.prompt, contains('## Fora do material'));
      expect(m.prompt, contains('- test/cupom_test.dart (lado 1)'));
      expect(m.fullTokens, full.fullTokens);
    });

    test('prioridade por arquivo', () {
      const cites = 'Usar validar_cupom e cupom_erro.dart';
      expect(judgeFilePriority('lib/validar_cupom.dart', cites), 0);
      expect(judgeFilePriority('lib/cupom_erro.dart', cites), 0);
      expect(judgeFilePriority('lib/frete.dart', cites), 1);
      expect(judgeFilePriority('test/frete_test.dart', cites), 2);
      expect(judgeFilePriority('lib/x.freezed.dart', cites), 2);
      expect(judgeFilePriority('pubspec.lock', cites), 2);
    });

    test('no Prompt, os textos são encurtados, não tirados', () {
      final input = promptInput(textA: 'a' * 80000, textB: 'b' * 8000);
      final m = buildJudgeMaterial(
        input,
        order: JudgeOrder.ab,
        ceilingTokens: judgeReserveTokens + 8000,
      );
      expect(m.partial, isTrue);
      expect(m.leftOut, const [
        JudgeLeftOut(path: 'texto final (cortado)', side: 'A'),
      ]);
      expect(m.prompt, contains('b' * 8000));
      expect(m.prompt, contains('[… cortado pelo teto]'));
    });
  });

  test('splitDiff conta arquivos e linhas', () {
    final files = splitDiff(diffOf({'a.dart': 2, 'b.dart': 3}));
    expect(files.map((f) => (f.path, f.added)), [('a.dart', 2), ('b.dart', 3)]);
    expect(splitDiff(''), isEmpty);
  });
}
