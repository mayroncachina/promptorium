import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/spec_duels_repo.dart';
import 'package:promptorium/features/board/autopilot.dart';
import 'package:promptorium/features/board/duel_judge.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/judge/judge_service.dart';

import '../../core/secrets/fake_secrets.dart';
import '../../helpers/test_db.dart';
import '../judge/judge_test_helpers.dart';
import '../../helpers/temp_dir.dart';

const _gateGreen = JudgeGate(
  checks: [JudgeGateCheck(name: 'testes', ok: true)],
);
const _gateRed = JudgeGate(checks: [JudgeGateCheck(name: 'testes', ok: false)]);

JudgeInput _input({
  JudgeGate? gateA = _gateGreen,
  JudgeGate? gateB = _gateGreen,
  int linesA = 100,
  int linesB = 170,
}) => JudgeInput(
  context: JudgeContext.board,
  a: JudgeSide(diff: diffOf({'lib/a.dart': linesA}), gate: gateA),
  b: JudgeSide(diff: diffOf({'lib/b.dart': linesB}), gate: gateB),
);

const _specText = '''
# Cupons expirados

## Requisitos

- R1 · Recusar cupom expirado.
- R3 · Mensagem de erro em português.

## Critérios de aceite

- [ ] Cupom expirado é recusado no checkout
- [ ] Mensagem de erro em português
''';

GateReport _report(bool ok) => GateReport(
  at: DateTime(2026, 12, 12),
  checks: [
    GateCheck(
      name: 'testes',
      ok: ok,
      command: 'flutter test',
      output: ok ? '' : 'Expected: true\n  Actual: false',
    ),
  ],
);

/// The autopilot of workspace 1, on (D8).
class _AutopilotOn extends Autopilot {
  @override
  Set<int> build() => {1};
}

void main() {
  group('sugestão (R2)', () {
    test('gates verdes e diffs parecidos: sugere o juiz', () {
      final i = _input();
      expect(duelSuggestionOf(i), DuelSuggestion.similar);
      expect(duelDiffRatio(i), 'o diff de B é 1,7× o de A');
    });

    test('um gate vermelho e o outro verde: avisa, sem sugerir', () {
      expect(
        duelSuggestionOf(_input(gateB: _gateRed)),
        DuelSuggestion.gateSplit,
      );
      expect(
        duelSuggestionOf(_input(gateA: _gateRed)),
        DuelSuggestion.gateSplit,
      );
    });

    test('um diff passa do dobro do outro: sem sugestão', () {
      expect(
        duelSuggestionOf(_input(linesA: 50, linesB: 101)),
        DuelSuggestion.none,
      );
      expect(
        duelSuggestionOf(_input(linesA: 50, linesB: 100)),
        DuelSuggestion.similar,
      );
    });

    test('os dois vermelhos: sem sugestão; sem gate conta como verde', () {
      expect(
        duelSuggestionOf(_input(gateA: _gateRed, gateB: _gateRed)),
        DuelSuggestion.none,
      );
      expect(
        duelSuggestionOf(_input(gateA: null, gateB: null)),
        DuelSuggestion.similar,
      );
    });
  });

  group('material, parecer e Autopilot', () {
    late Directory dir;
    late AppDatabase db;
    late FakeJudge fake;
    late int duelId;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('duel-judge');
      File('${dir.path}/docs/specs/SPEC-131.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(_specText);
      db = memoryDatabase();
      final ws = await db
          .into(db.workspaces)
          .insertReturning(
            WorkspacesCompanion.insert(path: dir.path, name: 'loja-api'),
          );
      final spec = await db
          .into(db.specs)
          .insertReturning(
            SpecsCompanion.insert(
              workspaceId: ws.id,
              code: 'SPEC-131',
              title: 'Cupons expirados',
              path: 'docs/specs/SPEC-131.md',
              worktreePath: Value('${dir.path}/.worktrees/spec-131'),
            ),
          );
      duelId =
          (await db
                  .into(db.specDuels)
                  .insertReturning(
                    SpecDuelsCompanion.insert(
                      specId: spec.id,
                      steps: 'R3',
                      baseSha: '4f2a9c1',
                      worktreeA: '/wt/spec-131-a-x1',
                      worktreeB: '/wt/spec-131-b-x2',
                      branchA: 'spec-131-a-x1',
                      branchB: 'spec-131-b-x2',
                      reportA: Value(_report(true).encode()),
                      reportB: Value(_report(true).encode()),
                      state: const Value('pronto'),
                    ),
                  ))
              .id;
      fake = FakeJudge(
        (r) =>
            answerFor(r, letter: 'A', marks: {'c2': ('atende', 'nao_atende')}),
      );
    });

    tearDown(() => deleteTempDir(dir));

    ProviderContainer container({
      String? auto,
      bool autopilot = false,
      Map<String, String>? diffs,
    }) {
      final c = ProviderContainer(
        overrides: [
          databaseOverride(db),
          // No neutral provider here: the judge goes on the row (T4).
          providerAvailabilityProvider.overrideWith(
            (ref, id) async =>
                const ProviderAvailability(ProviderStatus.missing, ''),
          ),
          judgeRunnerProvider.overrideWithValue(fake.call),
          judgeRandomProvider.overrideWithValue(FixedRandom([false])),
          duelDiffReaderProvider.overrideWithValue(
            (wt, base) async =>
                (diffs ??
                    {
                      '/wt/spec-131-a-x1': diffOf({'lib/cupom.dart': 10}),
                      '/wt/spec-131-b-x2': diffOf({'lib/cupom_b.dart': 14}),
                    })[wt] ??
                '',
          ),
          if (autopilot) autopilotProvider.overrideWith(_AutopilotOn.new),
        ],
      );
      if (auto != null) {
        c.read(appSettingsProvider.notifier).set(judgeAutoKey, auto);
      }
      return c;
    }

    test('o material do duelo (R6): critérios, etapa, diff, gate, '
        'segredos e nomes a esconder', () async {
      final c = container(
        diffs: {
          '/wt/spec-131-a-x1': diffOf({'lib/cupom.dart': 3}),
          '/wt/spec-131-b-x2': [
            'diff --git a/.env.example b/.env.example',
            '--- a/.env.example',
            '+++ b/.env.example',
            '@@ -0,0 +1,1 @@',
            '+ANTHROPIC_API_KEY=$fakeAnthropic',
          ].join('\n'),
        },
      );
      addTearDown(c.dispose);
      final duel = (await db.select(db.specDuels).getSingle());
      final r = (await c.read(duelJudgeRequestBuilderProvider)(duel))!;
      expect(r.input.context, JudgeContext.board);
      expect(r.input.criteria, [
        'Cupom expirado é recusado no checkout',
        'Mensagem de erro em português',
      ]);
      expect(r.input.steps, '- R3 · Mensagem de erro em português.');
      expect(r.input.title, 'R3 · Cupons expirados');
      expect(r.input.a.diff, contains('lib/cupom.dart'));
      expect(r.input.a.gate!.ok, isTrue);
      expect(r.input.a.secrets, isEmpty);
      expect(r.input.b.secrets, isNotEmpty);
      expect(r.input.hidden.branches, ['spec-131-a-x1', 'spec-131-b-x2']);
      expect(r.input.hidden.worktrees, contains('/wt/spec-131-b-x2'));
      expect(r.cwd, '${dir.path}/.worktrees/spec-131');
      expect(r.specCode, 'SPEC-131');
      expect(r.ceilingTokens, judgeDefaultCeilingTokens);
    });

    test('Pedir parecer guarda o parecer na coluna verdict (R11)', () async {
      final c = container();
      addTearDown(c.dispose);
      final v = await c.read(duelJudgeProvider.notifier).ask(duelId);
      expect(v!.call, JudgeCall.a);
      expect(v.order, JudgeOrder.ba);
      final stored = duelVerdictOf(
        (await db.select(db.specDuels).getSingle()),
      )!;
      expect(stored.call, JudgeCall.a);
      expect(stored.order, JudgeOrder.ba);
      expect(
        [for (final r in stored.criteria) r.key],
        ['c1', 'c2', 'gate', 'diff', 'seguranca', 'custo'],
      );
      expect(stored.criteria[1].separates, isTrue);
      expect(c.read(duelJudgeProvider).running, isEmpty);
    });

    test('Cancelar não deixa parecer (R14)', () async {
      fake.gate = Completer<void>();
      final c = container();
      addTearDown(c.dispose);
      final ctl = c.read(duelJudgeProvider.notifier);
      final asking = ctl.ask(duelId);
      await pumpEventQueue();
      expect(ctl.isRunning(duelId), isTrue);
      ctl.cancel(duelId);
      expect(await asking, isNull);
      expect((await db.select(db.specDuels).getSingle()).verdict, isNull);
      expect(ctl.isRunning(duelId), isFalse);
    });

    test('Autopilot com "Pedir parecer sozinho" desligado: não chama o '
        'juiz (D8)', () async {
      final c = container(autopilot: true);
      addTearDown(c.dispose);
      await c.read(duelJudgeProvider.notifier).onDuelReady(duelId);
      expect(fake.runs, isEmpty);
      expect((await db.select(db.specDuels).getSingle()).verdict, isNull);
      expect(await db.select(db.notifications).get(), isEmpty);
    });

    test('Autopilot com a opção ligada: chama o juiz, continua parado e '
        'avisa que o parecer está pronto (D8)', () async {
      final c = container(auto: JudgeAuto.board.key, autopilot: true);
      addTearDown(c.dispose);
      await c.read(duelJudgeProvider.notifier).onDuelReady(duelId);
      expect(fake.runs, hasLength(1));
      final duel = await db.select(db.specDuels).getSingle();
      // D1: nothing chosen.
      expect(duel.state, 'pronto');
      expect(duel.chosen, isNull);
      expect(duelVerdictOf(duel)!.call, JudgeCall.a);
      await pumpEventQueue();
      final n = (await db.select(db.notifications).get()).single;
      expect(n.title, 'Autopilot parado');
      expect(
        n.body,
        'SPEC-131 · R3: o parecer está pronto (Juiz recomenda A · média). '
        'Escolha uma tentativa para continuar.',
      );
    });

    test('"sempre que sugerido" só chama com a sugestão (R3)', () async {
      await (db.update(db.specDuels)..where((d) => d.id.equals(duelId))).write(
        SpecDuelsCompanion(reportB: Value(_report(false).encode())),
      );
      final c = container(auto: JudgeAuto.suggested.key);
      addTearDown(c.dispose);
      await c.read(duelJudgeProvider.notifier).onDuelReady(duelId);
      expect(fake.runs, isEmpty);

      await (db.update(db.specDuels)..where((d) => d.id.equals(duelId))).write(
        SpecDuelsCompanion(reportB: Value(_report(true).encode())),
      );
      await c.read(duelJudgeProvider.notifier).onDuelReady(duelId);
      expect(fake.runs, hasLength(1));
      await pumpEventQueue();
      expect(
        (await db.select(db.notifications).get()).single.title,
        'Comparar A/B',
      );
    });

    test('o parecer guardado volta igual (R11)', () async {
      final v = JudgeVerdict(
        context: JudgeContext.board,
        call: JudgeCall.b,
        confidence: JudgeConfidence.high,
        order: JudgeOrder.ab,
        reason: 'B atende ao critério 2.',
      );
      await SpecDuelsRepo(db).setVerdict(duelId, jsonEncode(v.toJson()));
      final back = duelVerdictOf(await db.select(db.specDuels).getSingle())!;
      expect(back.call, JudgeCall.b);
      expect(back.reason, 'B atende ao critério 2.');
      expect(back.choose('B').followed, isTrue);
    });
  });
}
