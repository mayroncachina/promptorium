import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/board/gate_policy.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/project/project_config.dart';

GateReport fail(String check, [String output = 'erro']) => GateReport(
  at: DateTime(2026, 12, 9),
  checks: [
    const GateCheck(name: 'commit', ok: true),
    GateCheck(name: check, ok: false, output: output),
  ],
);

GateAttempt done(GateReaction r, String key, GateReport report) => GateAttempt(
  reaction: r,
  key: key,
  fingerprint: failureFingerprint(report.failures.first),
);

GatePolicy parse(String yaml) =>
    ProjectConfig.parse('verificacao:\n$yaml').gate.onFailure;

void main() {
  group('GatePolicy.parse', () {
    test('lê escadas e N', () {
      final p = parse('''
  quando-falhar:
    testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]
    lint: [corrigir 1, seguir]
''');
      expect(p.errors, isEmpty);
      expect(p.ladders['testes'], const [
        GateRung(GateReaction.rerun),
        GateRung(GateReaction.fix, 2),
        GateRung(GateReaction.redo),
        GateRung(GateReaction.escalate),
        GateRung(GateReaction.stop),
      ]);
      expect(p.ladders['lint'], const [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.proceed),
      ]);
    });

    test('chave inválida cai no padrão com o erro (R17)', () {
      final p = parse('''
  quando-falhar:
    testes: [corrigir 1, seguir]
    lint: [pular]
    build: [corrigir 9, parar]
    commit: [rerodar 1, parar]
    conflito: [escalar]
    padrao: [parar 2]
    nada: [parar]
''');
      expect(p.ladders, isEmpty);
      expect(p.errors.keys, {
        'testes',
        'lint',
        'build',
        'commit',
        'conflito',
        'padrao',
        'nada',
      });
      expect(p.errors['testes'], contains('seguir'));
      expect(
        p.ladderFor('testes', attempts: 1),
        GatePolicy.defaultLadder('padrao', attempts: 1),
      );
    });

    test('escada sem fim ganha parar; degraus depois do fim saem (R3)', () {
      final p = parse('''
  quando-falhar:
    testes: [corrigir 2]
    lint: [seguir, corrigir 1]
''');
      expect(p.ladders['testes']!.last, const GateRung(GateReaction.stop));
      expect(p.ladders['lint'], const [GateRung(GateReaction.proceed)]);
      expect(p.warnings.keys, {'testes', 'lint'});
    });

    test('degrau inválido depois do fim é cortado, não derruba a escada', () {
      final p = parse('''
  quando-falhar:
    testes: [rerodar 1, corrigir 2, parar, seguir]
''');
      expect(p.errors, isEmpty);
      expect(p.ladders['testes'], const [
        GateRung(GateReaction.rerun),
        GateRung(GateReaction.fix, 2),
        GateRung(GateReaction.stop),
      ]);
      expect(p.warnings['testes'], contains('nunca rodam'));
    });

    test('linhas inválidas sobrevivem à gravação, com o erro', () {
      const yaml =
          'verificacao:\n'
          '  timeout: 300\n'
          '  quando-falhar:\n'
          '    testes: [rerodar 1, parar]\n'
          '    lint: [corrigir 9, seguir]\n'
          '    nada: parar\n';
      final c = ProjectConfig.parse(yaml);
      expect(c.gate.onFailure.errors.keys, {'lint', 'nada'});
      final saved = c.toYaml();
      expect(saved, contains('    lint: [corrigir 9, seguir]'));
      expect(saved, contains('    nada: parar'));
      final back = ProjectConfig.parse(saved);
      expect(back, c);
      expect(back.gate.onFailure.errors['lint'], contains('1 a 5'));
      // Fixing the line in the Configuration drops the raw text.
      final fixed = back.gate.onFailure.withLadder(
        ['lint'],
        const [GateRung(GateReaction.fix), GateRung(GateReaction.proceed)],
      );
      expect(fixed.errors.keys, {'nada'});
      expect(fixed.raw.keys, {'nada'});
    });

    test('padrão igual a hoje sem quando-falhar (R4)', () {
      final gate = ProjectConfig.parse('verificacao:\n  tentativas: 3\n').gate;
      expect(gate.ladderFor('testes'), const [
        GateRung(GateReaction.fix, 3),
        GateRung(GateReaction.escalate),
        GateRung(GateReaction.stop),
      ]);
      expect(gate.ladderFor('conflito'), const [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.stop),
      ]);
      expect(gate.preset, GatePreset.standard);
    });

    test('padrao vale só onde é válido', () {
      final p = parse('  quando-falhar:\n    padrao: [rerodar 1, parar]\n');
      expect(p.errors.keys, {'padrao'});
      final q = parse('  quando-falhar:\n    padrao: [corrigir 2, parar]\n');
      expect(q.ladderFor('lint', attempts: 1), const [
        GateRung(GateReaction.fix, 2),
        GateRung(GateReaction.stop),
      ]);
      expect(
        q.ladderFor('conflito', attempts: 1),
        GatePolicy.defaultLadder('conflito', attempts: 1),
      );
    });
  });

  group('config.yml', () {
    test('ida e volta com política, teto e cota', () {
      const c = ProjectConfig(
        verification: VerificationConfig(
          onFailure: GatePolicy.autonomous,
          stepTokenCap: 250000,
          quotaMax: 80,
        ),
      );
      final yaml = c.toYaml();
      expect(yaml, contains('  quando-falhar:'));
      expect(
        yaml,
        contains(
          '    testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]',
        ),
      );
      expect(yaml, contains('  teto-tokens-etapa: 250000'));
      expect(yaml, contains('  cota-maxima: 80'));
      expect(ProjectConfig.parse(yaml), c);
    });

    test('padrões não são escritos', () {
      final yaml = const ProjectConfig(verification: VerificationConfig())
          .toYaml();
      expect(yaml, isNot(contains('quando-falhar')));
      expect(yaml, isNot(contains('teto-tokens-etapa')));
      expect(yaml, isNot(contains('cota-maxima')));
    });

    test('cota fora de 0–100 cai no padrão', () {
      final g = ProjectConfig.parse(
        'verificacao:\n  cota-maxima: 150\n  teto-tokens-etapa: -1\n',
      ).gate;
      expect(g.quotaMax, 90);
      expect(g.stepTokenCap, 400000);
    });
  });

  group('presets', () {
    test('reconhece cada preset', () {
      expect(GatePolicy.cautious.presetOf(attempts: 1), GatePreset.cautious);
      expect(
        GatePolicy.autonomous.presetOf(attempts: 1),
        GatePreset.autonomous,
      );
      expect(
        parse('  quando-falhar:\n    lint: [parar]\n').presetOf(attempts: 1),
        GatePreset.custom,
      );
      expect(GatePolicy.cautious.ladderFor('lint', attempts: 1), const [
        GateRung(GateReaction.stop),
      ]);
    });

    test('presets passam na validação', () {
      for (final p in [GatePolicy.cautious, GatePolicy.autonomous]) {
        for (final MapEntry(:key, :value) in p.ladders.entries) {
          expect(GatePolicy.validate(key, value), isNull, reason: key);
        }
      }
    });
  });

  group('nextReaction', () {
    const auto = GatePolicy.autonomous;

    test('segue a escada degrau a degrau', () {
      final r = fail('testes', 'expected 1, got 2');
      final h = <GateAttempt>[];
      final seen = <String>[];
      for (var i = 0; i < 6; i++) {
        // Different output each time: no same-failure skip.
        final report = fail('testes', 'falha $i');
        final d = nextReaction(
          policy: auto,
          report: report,
          attempts: 1,
          history: h,
        );
        seen.add(d.label);
        if (d.reaction.terminal) break;
        h.add(done(d.reaction, d.key, report));
      }
      expect(seen, [
        'rerodar 1 de 1',
        'corrigir 1 de 2',
        'corrigir 2 de 2',
        'refazer 1 de 1',
        'escalar',
        'parar',
      ]);
      expect(r.failures.single.name, 'testes');
    });

    test('mesma falha pula os corrigir que restam (R5)', () {
      final report = fail('testes', 'expected 1, got 2');
      final h = [
        done(GateReaction.rerun, 'testes', report),
        done(GateReaction.fix, 'testes', report),
      ];
      final d = nextReaction(
        policy: auto,
        report: report,
        attempts: 1,
        history: h,
      );
      expect(d.reaction, GateReaction.redo);
      expect(d.sameFailure, isTrue);
      expect(d.skipped, [GateReaction.fix]);
    });

    test('rerodar com a mesma falha não pula o corrigir (R5)', () {
      final report = fail('testes', 'expected 1, got 2');
      final d = nextReaction(
        policy: auto,
        report: report,
        attempts: 1,
        history: [done(GateReaction.rerun, 'testes', report)],
      );
      expect(d.label, 'corrigir 1 de 2');
      expect(d.sameFailure, isFalse);
      expect(d.skipped, isEmpty);
    });

    test('sem modelo para subir, escalar é pulado', () {
      final h = <GateAttempt>[];
      for (final (i, r) in const [
        GateReaction.rerun,
        GateReaction.fix,
        GateReaction.fix,
        GateReaction.redo,
      ].indexed) {
        h.add(done(r, 'testes', fail('testes', 'falha $i')));
      }
      final d = nextReaction(
        policy: auto,
        report: fail('testes', 'outra'),
        attempts: 1,
        history: h,
        canEscalate: false,
      );
      expect(d.reaction, GateReaction.stop);
      expect(d.skipped, [GateReaction.escalate]);
    });

    test('horários e caminhos temporários não mudam a impressão', () {
      final a = failureFingerprint(
        const GateCheck(
          name: 'testes',
          ok: false,
          output: '00:12 +3 -1: /tmp/abc123/x_test.dart falhou em 1.2s',
        ),
      );
      final b = failureFingerprint(
        const GateCheck(
          name: 'testes',
          ok: false,
          output: '00:47 +3 -1: /tmp/zz99/x_test.dart falhou em 3.4s',
        ),
      );
      expect(a, b);
      expect(
        a,
        isNot(
          failureFingerprint(
            const GateCheck(name: 'lint', ok: false, output: 'outra'),
          ),
        ),
      );
    });

    test('padrão de hoje: corrigir N, escalar, parar', () {
      const p = GatePolicy();
      final r1 = fail('lint', 'a');
      expect(
        nextReaction(policy: p, report: r1, attempts: 1).label,
        'corrigir 1 de 1',
      );
      final h = [done(GateReaction.fix, 'lint', r1)];
      expect(
        nextReaction(
          policy: p,
          report: fail('lint', 'b'),
          attempts: 1,
          history: h,
        ).reaction,
        GateReaction.escalate,
      );
      expect(
        nextReaction(
          policy: p,
          report: fail('lint', 'b'),
          attempts: 1,
          history: h,
          manual: true,
        ).reaction,
        GateReaction.stop,
      );
    });

    test('tentativas 0: sem reenvio, como hoje', () {
      final d = nextReaction(
        policy: const GatePolicy(),
        report: fail('testes'),
        attempts: 0,
        manual: true,
      );
      expect(d.reaction, GateReaction.stop);
      expect(d.skipped, [GateReaction.escalate]);
    });

    test('Manual pula refazer, seguir e escalar (R6a)', () {
      final report = fail('testes', 'x');
      final h = [
        done(GateReaction.rerun, 'testes', report),
        done(GateReaction.fix, 'testes', fail('testes', 'y')),
        done(GateReaction.fix, 'testes', fail('testes', 'z')),
      ];
      final d = nextReaction(
        policy: auto,
        report: report,
        attempts: 1,
        history: h,
        manual: true,
      );
      expect(d.reaction, GateReaction.stop);
      expect(d.skipped, [GateReaction.redo, GateReaction.escalate]);

      final lint = nextReaction(
        policy: auto,
        report: fail('lint'),
        attempts: 1,
        history: [done(GateReaction.fix, 'lint', fail('lint', 'k'))],
        manual: true,
      );
      expect(lint.reaction, GateReaction.stop);
    });

    test('sem próximo modelo, escalar é pulado', () {
      final d = nextReaction(
        policy: const GatePolicy(),
        report: fail('build', 'b'),
        attempts: 1,
        history: [done(GateReaction.fix, 'build', fail('build', 'a'))],
        canEscalate: false,
      );
      expect(d.reaction, GateReaction.stop);
    });

    test('cada verificação tem a sua escada', () {
      final h = [done(GateReaction.fix, 'lint', fail('lint', 'a'))];
      final d = nextReaction(
        policy: auto,
        report: fail('lint', 'b'),
        attempts: 1,
        history: [...h, done(GateReaction.rerun, 'testes', fail('testes'))],
      );
      expect(d.reaction, GateReaction.proceed);
    });

    test('conflito usa a escada conflito', () {
      final report = GateReport(
        at: DateTime(2026),
        checks: const [GateCheck(name: 'marcadores', ok: false, output: '<<<')],
      );
      final d = nextReaction(
        policy: auto,
        report: report,
        attempts: 1,
        conflict: true,
        history: [done(GateReaction.fix, 'conflito', fail('base', 'q'))],
      );
      expect(d.key, 'conflito');
      expect(d.reaction, GateReaction.redo);
    });

    test('verificação desconhecida usa padrao', () {
      final d = nextReaction(
        policy: parse('  quando-falhar:\n    padrao: [parar]\n'),
        report: fail('marcadores'),
        attempts: 1,
      );
      expect(d.key, 'padrao');
      expect(d.reaction, GateReaction.stop);
    });
  });

  group('T2', () {
    test('padrão (não escrito) não pula corrigir na mesma falha (R4)', () {
      final report = fail('testes', 'igual');
      final d = nextReaction(
        policy: const GatePolicy(),
        report: report,
        attempts: 2,
        history: [done(GateReaction.fix, 'testes', report)],
      );
      expect(d.label, 'corrigir 2 de 2');
      expect(d.sameFailure, isFalse);
    });

    test('gateTrailSummary conta cada reação (R13)', () {
      final r = fail('testes');
      final tried = [
        done(GateReaction.rerun, 'testes', r),
        done(GateReaction.fix, 'testes', r),
        done(GateReaction.fix, 'testes', r),
        done(GateReaction.redo, 'testes', r),
      ];
      expect(
        gateTrailSummary(tried, r, sameFailure: true),
        'rerodou 1×, corrigiu 2×, refez 1×; a falha de `testes` não mudou',
      );
      expect(
        gateTrailSummary(tried.take(1).toList(), r),
        'rerodou 1×; última falha: `testes`',
      );
      expect(gateTrailSummary(const [], r), isEmpty);
    });
  });

  group('gateBudgetStop', () {
    test('teto e cota só antes de chamar o agente (R7, R8)', () {
      expect(
        gateBudgetStop(
          next: GateReaction.fix,
          spentTokens: 412000,
          stepTokenCap: 400000,
          quotaMax: 90,
        ),
        'teto de 400 mil tokens da etapa (412 mil gastos)',
      );
      expect(
        gateBudgetStop(
          next: GateReaction.rerun,
          spentTokens: 999999,
          stepTokenCap: 400000,
          quotaMax: 90,
          quotaPercent: 99,
        ),
        isNull,
      );
      expect(
        gateBudgetStop(
          next: GateReaction.redo,
          spentTokens: 0,
          stepTokenCap: 400000,
          quotaMax: 90,
          quotaPercent: 91,
        ),
        'janela de 5 h em 91% (limite 90%)',
      );
      expect(
        gateBudgetStop(
          next: GateReaction.escalate,
          spentTokens: 0,
          stepTokenCap: 0,
          quotaMax: 0,
          quotaPercent: 100,
        ),
        isNull,
      );
    });
  });
}
