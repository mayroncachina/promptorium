// SPEC-120 T5 · Telas (R13–R16): a aba, o editor com a prévia, o histórico,
// o pedido do modo perguntar, a recuperação, a regra nova e a alterada, a
// conversão e o "Rodar sozinho" da aba Bugs.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_engine.dart'
    show AutomationWaiting;
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_preview.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_switches.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/automations/automations_backend.dart';
import 'package:promptorium/features/automations/widgets/automation_activities.dart';
import 'package:promptorium/features/automations/widgets/automation_history.dart';
import 'package:promptorium/features/automations/widgets/automations_tab.dart';
import 'package:promptorium/features/automations/widgets/bug_run_alone.dart';
import 'package:promptorium/features/automations/widgets/automation_links_nav.dart';
import 'package:promptorium/features/automations/widgets/automation_request_card.dart';
import 'package:promptorium/features/bugs/widgets/bug_screen_providers.dart'
    show bugsOpenScanProvider;
import 'package:promptorium/features/sessions/session_manager.dart'
    show selectedSessionProvider;
import 'package:promptorium/features/specs/spec_service.dart'
    show selectedSpecProvider;
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/shell/notification_center.dart';

import 'automation_fixture.dart';

void main() {
  Future<FakeAutomationsBackend> pumpTab(
    WidgetTester tester,
    AutomationsView view, {
    AutomationPreview? preview,
  }) async {
    tester.view.physicalSize = const Size(1366, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = FakeAutomationsBackend(view, previewResult: preview);
    await tester.pumpWidget(
      automationsHarness(
        backend,
        AutomationsTab(workspace: fixtureWs, now: fixtureNow),
      ),
    );
    await tester.pumpAndSettle();
    return backend;
  }

  testWidgets('lista vazia oferece os modelos prontos (R13)', (tester) async {
    await pumpTab(tester, const AutomationsView());
    expect(find.byKey(const ValueKey('automations-empty')), findsOneWidget);
    expect(find.text('Nenhuma regra neste projeto.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('automations-empty-bugs-apos-merge')),
      findsOneWidget,
    );
    // The side: the three templates, none in use.
    expect(find.text('Modelos prontos'.toUpperCase()), findsOneWidget);
    expect(find.text('em uso'), findsNothing);
  });

  testWidgets('com regras: frase, modo, gasto, última e interruptor (R13)', (
    tester,
  ) async {
    final backend = await pumpTab(tester, fixtureView());
    expect(find.text('Bugs depois do merge'), findsWidgets);
    expect(find.text('merge na main'), findsWidgets);
    expect(find.text('lib/**'), findsWidgets);
    expect(find.text('bug finder · rápida'), findsWidgets);
    expect(find.text('toda segunda, 09:00'), findsWidgets);
    expect(find.textContaining('41 mil de 200 mil'), findsOneWidget);
    expect(find.text('hoje 09:12'), findsOneWidget);
    // The ask rule shows its pending request.
    expect(find.textContaining('esperando você'), findsOneWidget);
    // The invalid rule: its error, off.
    expect(find.textContaining('Erro no config.yml, linha'), findsOneWidget);
    expect(find.text('Com erro'), findsOneWidget);
    // The side: today and the request.
    expect(find.textContaining('81 mil'), findsOneWidget);
    expect(find.byKey(const ValueKey('automations-needs-you')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('automation-switch-bugs-apos-merge')),
    );
    await tester.pumpAndSettle();
    expect(backend.calls, contains('off:bugs-apos-merge'));
  });

  testWidgets('editor com a prévia dos últimos 7 dias (R14)', (tester) async {
    final backend = await pumpTab(tester, fixtureView());
    await tester.tap(find.byKey(const ValueKey('automations-new')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-templates')), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('automation-template-avisar-nova-tag')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('automation-template-avisar-nova-tag')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('automation-templates-use')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('automation-editor')), findsOneWidget);
    expect(find.text('Nova regra'), findsOneWidget);
    expect(find.text('Teria rodado 3 vezes'), findsOneWidget);
    expect(find.text('fora do se'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && (w.data ?? '').contains('faca: avisar'),
      ),
      findsOneWidget,
    );
    // Critique needs "spec criada" (R4, D12).
    expect(find.text('pede spec criada'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('automation-editor-save')));
    await tester.pumpAndSettle();
    expect(backend.saved.single.id, 'avisar-nova-tag');
    expect(backend.saved.single.action, AutomationAction.notify);
    expect(find.byKey(const ValueKey('automation-editor')), findsNothing);
  });

  test('histórico: a contagem de eventos não se repete (M4)', () {
    AutomationRunRecord run(int events, String summary) => fixtureRun(
      'x',
      'bugs-apos-merge',
      'Bugs depois do merge',
      AutomationEvent.merge,
      AutomationAction.bugFinder,
      fixtureNow,
      events: events,
      summary: summary,
    );
    // The engine's summary of a recovered group already has the count.
    expect(
      automationRunEventsLine(run(2, '2 eventos · 241b14c · Merge x')),
      '2 eventos · 241b14c · Merge x',
    );
    expect(automationRunEventsLine(run(2, 'tag v2')), '2 eventos · tag v2');
    expect(automationRunEventsLine(run(1, 'tag v2')), 'tag v2');
  });

  testWidgets('modelo em Nova regra guarda o id do modelo (M2)', (
    tester,
  ) async {
    final backend = await pumpTab(
      tester,
      fixtureView(
        statuses: [
          for (final s in fixtureStatuses())
            if (s.entry.id != 'bugs-apos-merge') s,
        ],
      ),
    );
    await tester.tap(find.byKey(const ValueKey('automations-new')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('automation-template-bugs-apos-merge')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('automation-templates-use')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('automation-editor-save')));
    await tester.pumpAndSettle();
    // Not `bugs-depois-do-merge`: the box of the Bugs tab finds it.
    expect(backend.saved.single.id, 'bugs-apos-merge');
  });

  testWidgets('editor: trocar o evento troca a ação inválida (R4)', (
    tester,
  ) async {
    final backend = await pumpTab(tester, fixtureView());
    await tester.tap(
      find.byKey(const ValueKey('automation-rule-ci-falhou-corrigir')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Editar regra'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('automation-editor-event')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('automation-event-nova-tag')).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('automation-editor-save')));
    await tester.pumpAndSettle();
    // M3: the rule is on here; another event says what it drops first.
    expect(
      find.byKey(const ValueKey('automation-editor-event-change')),
      findsOneWidget,
    );
    expect(find.textContaining('recomeça'), findsOneWidget);
    expect(backend.saved, isEmpty);
    await tester.tap(
      find.byKey(const ValueKey('automation-editor-event-change-go')),
    );
    await tester.pumpAndSettle();
    final saved = backend.saved.single;
    expect(saved.id, 'ci-falhou-corrigir');
    expect(saved.event, AutomationEvent.newTag);
    expect(saved.action, AutomationAction.bugFinder);
    expect(saved.mode, AutomationMode.automatic);
  });

  testWidgets('prévia indisponível para eventos sem passado', (tester) async {
    await pumpTab(
      tester,
      fixtureView(),
      preview: const AutomationPreview.unavailable('só daqui em diante'),
    );
    await tester.tap(
      find.byKey(const ValueKey('automation-rule-ci-falhou-corrigir')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('automation-preview-none')),
      findsOneWidget,
    );
  });

  testWidgets('histórico: resultado, origem, tokens e o que produziu (R15)', (
    tester,
  ) async {
    await pumpTab(tester, fixtureView());
    await tester.tap(find.byKey(const ValueKey('automations-history')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-history')), findsOneWidget);
    expect(find.text('Crítica da SPEC-046'), findsOneWidget);
    expect(find.text('Varredura de hoje'), findsOneWidget);
    expect(find.text('Correção do CI'), findsOneWidget);
    expect(find.text('não rodou'), findsOneWidget);
    expect(find.text('perdida · mais de 7 dias'), findsOneWidget);
    expect(find.text('recuperada'), findsWidgets);

    // Filter: only the failures.
    await tester.tap(
      find.byKey(const ValueKey('automation-history-result-falhou')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-run-r7')), findsOneWidget);
    expect(find.byKey(const ValueKey('automation-run-r3')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('automation-history-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-history')), findsNothing);
  });

  testWidgets('"Produziu" abre o que a regra produziu (R15)', (tester) async {
    await pumpTab(tester, fixtureView());
    await tester.tap(find.byKey(const ValueKey('automations-history')));
    await tester.pumpAndSettle();
    final c = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('automation-history'))),
    );

    // The scan: Projeto › Bugs opens it.
    await tester.tap(find.text('Varredura de hoje'));
    await tester.pumpAndSettle();
    expect(c.read(bugsOpenScanProvider), 12);
    expect(c.read(navigationProvider), AppSection.project);

    // The critique: the spec.
    await tester.tap(find.text('Crítica da SPEC-046'));
    await tester.pumpAndSettle();
    expect(c.read(selectedSpecProvider), 46);
    expect(c.read(navigationProvider), AppSection.specs);

    // The CI fix: its session.
    await tester.tap(find.text('Correção do CI'));
    await tester.pumpAndSettle();
    expect(c.read(selectedSessionProvider), 's29');
    expect(c.read(navigationProvider), AppSection.sessions);

    // Nothing to open: no link.
    expect(automationLinkOpens(null), isFalse);
    expect(automationLinkOpens('outra:1'), isFalse);
  });

  testWidgets('pedido aberto pelo sino troca para o workspace dele (R16)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(480, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final other = Workspace(
      id: 2,
      path: '/tmp/loja',
      name: 'loja',
      createdAt: DateTime(2026),
    );
    final actions = _FakeWorkspaceActions();
    var closed = 0;
    await tester.pumpWidget(
      automationsHarness(
        FakeAutomationsBackend(fixtureView()),
        AutomationRequestCard(
          workspace: other,
          request: fixtureRequest,
          compact: true,
          onOpen: () => closed++,
        ),
        overrides: [workspaceActionsProvider.overrideWith(actions.bind)],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('loja · Regra'), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey('automation-request-open-${fixtureRequest.id}')),
    );
    await tester.pumpAndSettle();
    final c = ProviderScope.containerOf(
      tester.element(find.byType(AutomationRequestCard)),
    );
    expect(actions.selected, [2]);
    expect(closed, 1);
    expect(c.read(automationsRequestProvider), AutomationsPage.rules);
    expect(c.read(navigationProvider), AppSection.project);
  });

  test('o histórico lê os links da T4', () {
    expect(
      automationProducedText(fixtureRuns[2], fixtureNow),
      'Varredura de hoje',
    );
    expect(automationProducedText(fixtureRuns[4], fixtureNow), '—');
  });

  testWidgets(
    'pedido do modo perguntar em Atividades: Corrigir e Ignorar (R5)',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final backend = FakeAutomationsBackend(fixtureView());
      await tester.pumpWidget(
        automationsHarness(backend, const AutomationActivitiesStrip()),
      );
      await tester.pumpAndSettle();
      expect(find.text('CI falhou na SPEC-031 · Corrigir CI?'), findsOneWidget);
      expect(find.text('por regra · CI falhou → corrigir'), findsOneWidget);
      expect(find.text('expira em 24 h'), findsNothing);
      expect(
        find.textContaining('≈ 18 mil tokens · teto 80 mil'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('automation-request-run-pedido-1')),
      );
      await tester.pumpAndSettle();
      expect(backend.calls, ['approve:pedido-1']);
      await tester.tap(
        find.byKey(const ValueKey('automation-request-ignore-pedido-1')),
      );
      await tester.pumpAndSettle();
      expect(backend.calls.last, 'ignore:pedido-1');
    },
  );

  testWidgets('eventos esperando a pausa: Rodar agora e Descartar (R11)', (
    tester,
  ) async {
    final backend = FakeAutomationsBackend(
      fixtureView(
        requests: false,
        waiting: [AutomationWaiting('bugs-apos-merge', 2, fixtureNow)],
      ),
    );
    await tester.pumpWidget(
      automationsHarness(backend, const AutomationActivitiesStrip()),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 eventos esperando'), findsOneWidget);
    expect(
      find.text('Cada regra roda uma vez pelo que esperou.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('automations-waiting-run')));
    await tester.pumpAndSettle();
    expect(backend.calls, ['run-waiting:bugs-apos-merge']);
  });

  testWidgets(
    'durante a pausa os eventos esperando aparecem, sem rodar (R11)',
    (tester) async {
      final backend = FakeAutomationsBackend(
        fixtureView(
          requests: false,
          waiting: [AutomationWaiting('bugs-apos-merge', 2, fixtureNow)],
        ),
      );
      await tester.pumpWidget(
        automationsHarness(
          backend,
          const AutomationActivitiesStrip(),
          paused: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 eventos esperando'), findsOneWidget);
      expect(find.text('Retome os automáticos para rodar.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('automations-waiting-run')));
      await tester.pumpAndSettle();
      expect(backend.calls, isEmpty);
    },
  );

  test('recuperação: o aviso único abre o histórico (R8)', () {
    expect(
      isAutomationRecovery('2 eventos enquanto o app estava fechado'),
      isTrue,
    );
    expect(isAutomationRecovery('CI falhou'), isFalse);
  });

  testWidgets('regra nova do projeto chega desligada: ver e ligar (R18)', (
    tester,
  ) async {
    final backend = await pumpTab(tester, fixtureView());
    expect(
      find.textContaining('Regra nova do projeto: ligar?'),
      findsOneWidget,
    );
    expect(find.text('nova do projeto'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('automation-banner-see-revisar-apos-comentario'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-review')), findsOneWidget);
    expect(find.text('Ligar nesta máquina?'), findsOneWidget);
    expect(find.text('Teria rodado 3 vezes'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('automation-review-on')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('automation-review-on')));
    await tester.pumpAndSettle();
    expect(backend.calls, ['on:revisar-apos-comentario']);
  });

  testWidgets('regra alterada no projeto mostra o que mudou (R18b)', (
    tester,
  ) async {
    await pumpTab(
      tester,
      fixtureView(
        statuses: fixtureStatuses(reviewState: AutomationLocalState.changed),
      ),
    );
    expect(
      find.textContaining('Regra alterada no projeto: revisar e ligar?'),
      findsOneWidget,
    );
    expect(find.textContaining('(ação, modo)'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('automation-banner-see-revisar-apos-comentario'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('O que mudou: ação, modo.'), findsOneWidget);
  });

  testWidgets('converter os automáticos antigos; CI fica automático (D14)', (
    tester,
  ) async {
    final backend = await pumpTab(
      tester,
      fixtureView(
        statuses: const [],
        legacy: [
          LegacyAutomation(
            LegacyAutomationKind.bugSchedule,
            AutomationTemplates.bugsAfterMerge(),
          ),
          LegacyAutomation(
            LegacyAutomationKind.ciFix,
            AutomationTemplates.ciFix(mode: AutomationMode.automatic),
          ),
        ],
      ),
    );
    expect(
      find.textContaining('2 automáticos no formato antigo'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('automation-legacy-convert')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('automation-convert')), findsOneWidget);
    expect(find.text('-  agendar: apos-merge'), findsOneWidget);
    expect(find.text('-  corrigir-ci: automatico'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('automation-convert-go')));
    await tester.pumpAndSettle();
    expect(backend.calls, ['convert:automatico']);
  });

  testWidgets('Bugs › Rodar sozinho: cada caixa liga a sua regra (D15)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = FakeAutomationsBackend(
      fixtureView(
        statuses: [
          for (final s in fixtureStatuses())
            if (s.entry.id == 'bugs-apos-merge') s,
        ],
      ),
    );
    await tester.pumpWidget(
      automationsHarness(
        backend,
        SingleChildScrollView(
          child: BugRunAloneBox(workspace: fixtureWs, now: fixtureNow),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Depois do merge'), findsOneWidget);
    expect(find.text('Toda semana'), findsOneWidget);
    // Unchecking the existing rule turns it off here.
    await tester.tap(
      find.byKey(const ValueKey('bug-run-alone-check-bugs-apos-merge')),
    );
    await tester.pumpAndSettle();
    expect(backend.calls, ['off:bugs-apos-merge']);
    // Checking the missing one creates it from the template.
    await tester.tap(
      find.byKey(const ValueKey('bug-run-alone-check-bugs-toda-semana')),
    );
    await tester.pumpAndSettle();
    expect(backend.calls.last, 'save:bugs-toda-semana');
  });

  testWidgets('Rodar sozinho reconhece a regra pelo conteúdo, não só pelo id '
      '(M2)', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Created in "Nova regra" before the fix: the id came from the name.
    const yaml = '''
automacoes:
  - id: bugs-depois-do-merge
    nome: Bugs depois do merge
    quando: merge-na-main
    faca: bug-finder
    com: { profundidade: rapida }
    modo: automatico
''';
    final backend = FakeAutomationsBackend(
      fixtureView(statuses: fixtureStatuses(yaml: yaml)),
    );
    await tester.pumpWidget(
      automationsHarness(
        backend,
        SingleChildScrollView(
          child: BugRunAloneBox(workspace: fixtureWs, now: fixtureNow),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final box = find.byKey(
      const ValueKey('bug-run-alone-check-bugs-apos-merge'),
    );
    expect(tester.widget<Checkbox>(box).value, isTrue);
    // Unchecking turns the existing rule off: no second rule.
    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(backend.calls, ['off:bugs-depois-do-merge']);
  });
}

class _FakeWorkspaceActions {
  final selected = <int>[];

  WorkspaceActions bind(Ref ref) => _Actions(ref, selected);
}

class _Actions extends WorkspaceActions {
  _Actions(super.ref, this.selected);

  final List<int> selected;

  @override
  Future<void> select(int id) async => selected.add(id);
}
