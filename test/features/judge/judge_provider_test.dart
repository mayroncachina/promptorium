import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/structured_run.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_provider.dart';
import 'package:promptorium/features/judge/judge_service.dart';

import '../../helpers/test_db.dart';
import 'judge_test_helpers.dart';

bool _all(String _) => true;
bool _none(String _) => false;

void main() {
  group('R13: o provedor que não está nos lados', () {
    test('Claude × Claude: o Codex, se disponível', () {
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'claude',
        settings: const {},
        available: _all,
      );
      expect(c.providerId, 'codex');
      expect(c.pick, JudgePick.neutral);
      expect(c.sameSides, isEmpty);
      expect(c.warning, isNull);
    });

    test('Codex × Codex: o Claude Code, com Sonnet e esforço médio (D7)', () {
      final c = chooseJudgeProvider(
        sideA: 'codex',
        sideB: 'codex',
        settings: const {},
        available: _all,
      );
      expect(c.providerId, 'claude');
      expect(c.neutral, isTrue);
      expect(c.model, 'sonnet');
      expect(c.effort, 'medium');
      expect(c.warning, isNull);
    });

    test('Claude × Codex: sem neutro, a linha "Juiz" (D6) e o aviso', () {
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'codex',
        settings: const {},
        available: _all,
      );
      expect(c.providerId, 'claude');
      expect(c.pick, JudgePick.row);
      expect(c.sameSides, ['A']);
      expect(
        c.warning,
        'O juiz é do mesmo provedor do lado A. Ele não sabe qual é qual, mas '
        'pode preferir o estilo da própria família.',
      );
      // The row on the Codex: the warning names side B.
      final codex = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'codex',
        settings: {ProviderKind.judge.settingKey: 'codex'},
        available: _all,
      );
      expect(codex.providerId, 'codex');
      expect(codex.warning, contains('do lado B.'));
    });

    test('mesmo provedor sem o outro disponível: a linha, com o aviso dos '
        'dois lados', () {
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'claude',
        settings: const {},
        available: _none,
      );
      expect(c.providerId, 'claude');
      expect(c.pick, JudgePick.row);
      expect(c.sameSides, ['A', 'B']);
      expect(c.warning, contains('dos lados A e B.'));
    });

    test('o Codex desligado em Configurações não é neutro', () {
      final flows = ProviderFlows.defaults.copyWith('codex', const {});
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'claude',
        settings: const {},
        available: _all,
        flows: flows,
      );
      expect(c.providerId, 'claude');
      expect(c.pick, JudgePick.row);
    });

    test('o neutro usa o modelo e o esforço da linha para aquele provedor', () {
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'claude',
        settings: const {
          'codex.model.judge': 'gpt-6.1-terra',
          'codex.effort.judge': 'high',
        },
        available: _all,
      );
      expect(c.providerId, 'codex');
      expect(c.model, 'gpt-6.1-terra');
      expect(c.effort, 'high');
    });

    test('applyTo preenche só o provedor do pedido', () {
      final req = JudgeRequest(
        input: promptInput(),
        cwd: '/w',
        workspaceId: 3,
        ceilingTokens: 90000,
        doubleRead: true,
        slot: 's',
      );
      final out = chooseJudgeProvider(
        sideA: 'codex',
        sideB: 'codex',
        settings: const {},
        available: _all,
      ).applyTo(req);
      expect(out.providerId, 'claude');
      expect(out.modelOverride, isNull);
      expect(out.cwd, '/w');
      expect(out.workspaceId, 3);
      expect(out.ceilingTokens, 90000);
      expect(out.doubleRead, isTrue);
      expect(out.slot, 's');
    });
  });

  group('prepareJudgeRequest: opções do workspace e provedor', () {
    test('lê a disponibilidade só do neutro e aplica as opções', () async {
      final probed = <String>[];
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          providerAvailabilityProvider.overrideWith((ref, id) async {
            probed.add(id);
            return ProviderAvailability(
              id == 'codex' ? ProviderStatus.missing : ProviderStatus.ready,
              '',
            );
          }),
        ],
      );
      addTearDown(c.dispose);
      final settings = c.read(appSettingsProvider.notifier);
      await settings.load();
      await saveJudgeCeiling(settings, 7, 60000);
      await saveJudgeDoubleRead(settings, null, true);
      final r = await c.read(
        FutureProvider(
          (ref) => prepareJudgeRequest(
            ref,
            JudgeRequest(input: promptInput(), cwd: '/w', workspaceId: 7),
            sideA: 'claude',
            sideB: 'claude',
          ),
        ).future,
      );
      final (req, choice) = r;
      expect(probed, ['codex']);
      // The Codex is missing: the row (Claude Code), with the warning.
      expect(choice.providerId, 'claude');
      expect(choice.warning, contains('dos lados A e B'));
      expect(req.providerId, 'claude');
      expect(req.ceilingTokens, 60000);
      expect(req.doubleRead, isTrue);
    });
  });

  group('B1 do E2E: Codex sem sandbox e falha do neutro', () {
    ProviderContainer container({
      String? sandboxWarning,
      Set<String> failing = const {},
      List<String>? ran,
    }) => ProviderContainer(
      overrides: [
        databaseOverride(memoryDatabase()),
        providerAvailabilityProvider.overrideWith(
          (ref, id) async => ProviderAvailability(
            ProviderStatus.ready,
            '',
            sandboxWarning: id == 'codex' ? sandboxWarning : null,
          ),
        ),
        judgeRandomProvider.overrideWithValue(FixedRandom([true])),
        judgeRunnerProvider.overrideWithValue((run) async {
          final id = run.request.providerId ?? 'claude';
          ran?.add(id);
          if (failing.contains(id)) {
            throw const PlannerException('Falha ao iniciar: sem sandbox');
          }
          return (
            data: answerFor(run, letter: 'A'),
            provider: id,
            model: null,
            effort: null,
            tokens: 1000,
            elapsed: const Duration(seconds: 1),
          );
        }),
      ],
    );

    Future<(JudgeRequest, JudgeProviderChoice)> prepare(
      ProviderContainer c,
    ) async {
      await c.read(appSettingsProvider.notifier).load();
      return c.read(
        FutureProvider(
          (ref) => prepareJudgeRequest(
            ref,
            JudgeRequest(input: promptInput(), cwd: '/w'),
            sideA: 'claude',
            sideB: 'claude',
          ),
        ).future,
      );
    }

    test('Claude × Claude com o Codex sem sandbox: a linha, com o aviso de '
        'mesmo provedor', () async {
      final c = container(sandboxWarning: 'Sandbox do Codex indisponível');
      addTearDown(c.dispose);
      final (req, choice) = await prepare(c);
      expect(choice.providerId, 'claude');
      expect(choice.pick, JudgePick.row);
      expect(choice.warning, contains('dos lados A e B'));
      expect(req.providerId, 'claude');
    });

    test('com o sandbox, o Codex segue neutro', () async {
      final c = container();
      addTearDown(c.dispose);
      final (_, choice) = await prepare(c);
      expect(choice.providerId, 'codex');
      expect(choice.neutral, isTrue);
    });

    test('o neutro falhou: a leitura vai para outro provedor', () async {
      final ran = <String>[];
      final c = container(failing: {'codex'}, ran: ran);
      addTearDown(c.dispose);
      final (req, choice) = await prepare(c);
      expect(choice.providerId, 'codex');
      JudgeProviderChoice? fallback;
      final verdict = await c.read(
        FutureProvider(
          (ref) => judgeWithFallback(
            ref,
            req,
            choice,
            sideA: 'claude',
            sideB: 'claude',
            onFallback: (_, other) => fallback = other,
          ),
        ).future,
      );
      expect(ran, ['codex', 'claude']);
      expect(verdict.provider, 'claude');
      expect(fallback?.providerId, 'claude');
      expect(fallback?.warning, contains('dos lados A e B'));
    });

    test('os dois falharam: o erro cita os dois', () async {
      final c = container(failing: {'codex', 'claude'});
      addTearDown(c.dispose);
      final (req, choice) = await prepare(c);
      // A plain Provider hands the Ref over: a failing FutureProvider would
      // be retried by Riverpod.
      final ref = c.read(Provider<Ref>((ref) => ref));
      await expectLater(
        judgeWithFallback(ref, req, choice, sideA: 'claude', sideB: 'claude'),
        throwsA(
          isA<JudgeFailure>().having(
            (e) => e.reason,
            'reason',
            allOf(contains('Codex'), contains('Claude')),
          ),
        ),
      );
    });

    test('exclude: a linha no provedor que falhou vai para o dos lados', () {
      final c = chooseJudgeProvider(
        sideA: 'claude',
        sideB: 'claude',
        settings: {ProviderKind.judge.settingKey: 'codex'},
        available: _all,
        exclude: const {'codex'},
      );
      expect(c.providerId, 'claude');
      expect(c.pick, JudgePick.row);
    });
  });

  group('M2 do E2E: teto e reserva', () {
    test('um teto salvo abaixo da reserva vale o mínimo', () {
      final o = JudgeOptions.of(const {judgeCeilingKey: '500'}, null);
      expect(o.ceilingTokens, judgeMinCeilingTokens);
      expect(judgeMinCeilingTokens, greaterThan(judgeReserveTokens));
    });

    test('a mensagem de parcial conta a reserva', () {
      expect(
        judgePartialBudgetText(materialTokens: 479, ceilingTokens: 500),
        'O material tinha ~479 tokens. Do teto de 500, 18 mil ficam para a '
        'resposta e a leitura do código; não sobrou nada para o material.',
      );
    });
  });

  group('R3, R12, D5: opções por workspace com reserva global', () {
    test(
      'salva no workspace e lê o global quando o workspace não tem',
      () async {
        final c = ProviderContainer(
          overrides: [databaseOverride(memoryDatabase())],
        );
        addTearDown(c.dispose);
        final n = c.read(appSettingsProvider.notifier);
        await n.load();
        expect(
          JudgeOptions.of(c.read(appSettingsProvider), 1).ceilingTokens,
          judgeDefaultCeilingTokens,
        );
        await saveJudgeAuto(n, null, JudgeAuto.suggested);
        await saveJudgeCeiling(n, null, 200000);
        await saveJudgeAuto(n, 1, JudgeAuto.board);
        await saveJudgeDoubleRead(n, 1, true);
        final s = c.read(appSettingsProvider);
        expect(s['comparar.juiz.automatico.workspace.1'], 'so-quadro');
        final one = JudgeOptions.of(s, 1);
        expect(one.auto, JudgeAuto.board);
        expect(one.doubleRead, isTrue);
        expect(one.ceilingTokens, 200000); // global fallback
        final two = JudgeOptions.of(s, 2);
        expect(two.auto, JudgeAuto.suggested);
        expect(two.doubleRead, isFalse);
        // "Restaurar padrão" of workspace 1: back to the global values.
        await n.set(ProviderKind.judge.settingKey, 'codex');
        await resetJudgeRow(n, 1);
        final after = c.read(appSettingsProvider);
        expect(JudgeOptions.of(after, 1).auto, JudgeAuto.suggested);
        expect(JudgeOptions.of(after, 1).doubleRead, isFalse);
        expect(after[ProviderKind.judge.settingKey], isNull);
      },
    );

    test('o teto aceita "150 mil", "150k", "150000" e "1,5 mi"', () {
      expect(parseJudgeCeiling('150 mil'), 150000);
      expect(parseJudgeCeiling('150k'), 150000);
      expect(parseJudgeCeiling('150000'), 150000);
      expect(parseJudgeCeiling('150.000'), 150000);
      expect(parseJudgeCeiling('1,5 mi'), 1500000);
      expect(parseJudgeCeiling('80 mil tokens'), 80000);
      expect(parseJudgeCeiling('0'), isNull);
      expect(parseJudgeCeiling('muito'), isNull);
      expect(parseJudgeCeiling(''), isNull);
    });
  });
}
