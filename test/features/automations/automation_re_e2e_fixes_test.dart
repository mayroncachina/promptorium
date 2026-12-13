import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/automations/automation_templates.dart';
import 'package:promptorium/features/automations/automations_backend.dart';
import 'package:promptorium/features/automations/widgets/automation_history.dart';

import '../../helpers/test_db.dart';
import 'automation_fixture.dart';

/// SPEC-120 · achados N1–N6 do re-E2E da build 22f4fffd.
void main() {
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  group('N1/N3: as telas releem quando uma execução ou um pedido muda', () {
    late FakeAutomationsBackend backend;
    late ProviderContainer c;

    setUp(() {
      backend = FakeAutomationsBackend(fixtureView());
      c = ProviderContainer(
        overrides: [
          automationsBackendProvider.overrideWithValue(backend),
          workspacesProvider.overrideWith((ref) => Stream.value([fixtureWs])),
        ],
      );
    });
    tearDown(() => c.dispose());

    test('a aba relê no fim de uma execução do workspace (N1)', () async {
      final sub = c.listen(automationsViewProvider(fixtureWs), (_, _) {});
      addTearDown(sub.close);
      await c.read(automationsViewProvider(fixtureWs).future);
      expect(backend.loads, 1);

      backend.changed.add(fixtureWs.id + 1);
      await flush();
      await c.read(automationsViewProvider(fixtureWs).future);
      expect(backend.loads, 1, reason: 'outro workspace não relê');

      backend.changed.add(fixtureWs.id);
      await flush();
      await c.read(automationsViewProvider(fixtureWs).future);
      expect(backend.loads, 2);
    });

    test('Atividades e "Para você" releem na hora, sem esperar o minuto '
        '(N3)', () async {
      final sub = c.listen(automationAllViewsProvider, (_, _) {});
      addTearDown(sub.close);
      await c.read(workspacesProvider.future);
      await c.read(automationAllViewsProvider.future);
      final before = backend.loads;

      backend.changed.add(fixtureWs.id);
      await flush();
      await c.read(automationAllViewsProvider.future);
      expect(backend.loads, greaterThan(before));
    });
  });

  group('N1/N3: o registro e os pedidos avisam a mudança', () {
    late ProviderContainer c;

    setUp(
      () => c = ProviderContainer(
        overrides: [databaseOverride(memoryDatabase())],
      ),
    );
    tearDown(() => c.dispose());

    test('gravar uma execução emite o workspace', () async {
      final log = AutomationRunLog(c.read(appSettingsRepoProvider));
      final seen = <int>[];
      final sub = log.changes.listen(seen.add);
      addTearDown(sub.cancel);
      await log.add(
        fixtureRun(
          'n1',
          'ci-vermelho',
          'CI vermelho',
          AutomationEvent.ciFailed,
          AutomationAction.fixCi,
          fixtureNow,
          result: AutomationRunResult.capped,
          tokens: 34275,
        ),
      );
      await flush();
      expect(seen, [fixtureWs.id]);
    });

    test('deixar e tirar um pedido emite o workspace', () async {
      final store = AutomationRequestStore(c.read(appSettingsRepoProvider));
      final seen = <int>[];
      final sub = store.changes.listen(seen.add);
      addTearDown(sub.cancel);
      final req = AutomationRequest(
        id: 'p1',
        workspaceId: 5,
        ruleId: 'ci',
        ruleName: 'CI',
        action: AutomationAction.fixCi,
        groupKey: 'pr-30',
        target: const AutomationTarget(
          kind: AutomationTargetKind.pullRequest,
          prNumber: 30,
        ),
        createdAt: fixtureNow,
        expiresAt: fixtureNow.add(const Duration(hours: 24)),
      );
      await store.upsert(req, fixtureNow);
      await store.take(5, 'p1');
      await flush();
      expect(seen, [5, 5]);
    });
  });

  group('N4: o modelo diz o modo da regra que o usa', () {
    final ask = automationTemplates.firstWhere(
      (t) => t.rule.action == AutomationAction.fixCi,
    );

    test('a regra automática não aparece como o modelo "perguntar"', () {
      final converted = AutomationTemplates.ciFix(
        mode: AutomationMode.automatic,
      );
      expect(ask.rule.mode, AutomationMode.ask);
      expect(automationTemplateRule(ask, [converted], (r) => r), converted);
      expect(automationTemplateUseLabel(ask, converted), 'em uso · automático');
      expect(
        automationTemplateUseTip(ask, converted),
        contains('no modo Automático'),
      );
    });

    test('o mesmo modo continua só "em uso"', () {
      expect(automationTemplateUseLabel(ask, ask.rule), 'em uso');
    });
  });

  group('N5: a execução cortada no teto diz "parou no teto"', () {
    AutomationRunRecord capped(String? detail) => fixtureRun(
      'c1',
      'ci-vermelho',
      'CI vermelho',
      AutomationEvent.ciFailed,
      AutomationAction.fixCi,
      fixtureNow,
      result: AutomationRunResult.capped,
      tokens: 34275,
      detail: detail,
    );

    test('o resultado próprio, sem repetir o motivo', () {
      expect(
        automationResultText(
          capped('parou no teto de 30000 tokens: a sessão foi parada'),
        ),
        'parou no teto de 30000 tokens: a sessão foi parada',
      );
      expect(automationResultText(capped(null)), 'parou no teto');
      expect(
        automationResultText(capped('rápida · 0 achados')),
        'parou no teto · rápida · 0 achados',
      );
    });

    test('conta no gasto do dia e volta do JSON', () {
      expect(AutomationRunResult.capped.spends, isTrue);
      final r = capped('x');
      expect(
        AutomationRunRecord.fromJson(r.toJson())!.result,
        AutomationRunResult.capped,
      );
      expect(AutomationRunResult.fromKey('parou-no-teto'), r.result);
    });
  });

  group('N6: a espera que já rodou não diz "roda depois"', () {
    AutomationRunRecord run(
      String id,
      DateTime at,
      AutomationRunResult result, {
      String rule = 'bugs-depois-do-merge',
    }) => fixtureRun(
      id,
      rule,
      'Bugs depois do merge',
      AutomationEvent.merge,
      AutomationAction.bugFinder,
      at,
      result: result,
    );

    final held = run(
      'h',
      DateTime(2026, 12, 13, 2, 39),
      AutomationRunResult.held,
    );

    test('uma execução mais nova da mesma regra rodou', () {
      final later = run(
        'l',
        DateTime(2026, 12, 13, 8, 23),
        AutomationRunResult.ran,
      );
      final runs = [later, held];
      expect(automationHeldRanLater(held, runs), isTrue);
      expect(
        automationProducedText(held, fixtureNow, ranLater: true),
        'rodou depois',
      );
    });

    test('sem execução depois, ou de outra regra, ainda "roda depois"', () {
      final other = run(
        'o',
        DateTime(2026, 12, 13, 8, 23),
        AutomationRunResult.ran,
        rule: 'outra',
      );
      final ignored = run(
        'i',
        DateTime(2026, 12, 13, 8, 0),
        AutomationRunResult.ignored,
      );
      expect(automationHeldRanLater(held, [other, ignored, held]), isFalse);
      expect(automationProducedText(held, fixtureNow), 'roda depois');
    });
  });
}
