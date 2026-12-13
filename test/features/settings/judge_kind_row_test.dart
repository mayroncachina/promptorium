import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/structured_run.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/agents/widgets/agent_style.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_service.dart';
import 'package:promptorium/features/settings/provider_kind_card.dart';
import 'package:promptorium/features/settings/settings_screen.dart';
import 'package:promptorium/features/settings/settings_sections.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

final _ws = Workspace(
  id: 4,
  path: '/home/ana/loja-api',
  name: 'loja-api',
  createdAt: DateTime(2026),
);

Future<ProviderContainer> pumpCard(
  WidgetTester tester, {
  Map<String, String> settings = const {},
  ProviderStatus codex = ProviderStatus.ready,
  Workspace? workspace,
  double width = 1100,
}) async {
  tester.view.physicalSize = Size(width, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = ProviderContainer(
    overrides: [
      databaseOverride(memoryDatabase()),
      activeWorkspaceProvider.overrideWithValue(workspace),
      providerAvailabilityProvider.overrideWith(
        (ref, id) async => ProviderAvailability(
          id == 'codex' ? codex : ProviderStatus.ready,
          '',
        ),
      ),
    ],
  );
  addTearDown(c.dispose);
  await tester.runAsync(() async {
    await c.read(appSettingsProvider.notifier).load();
    for (final MapEntry(:key, :value) in settings.entries) {
      await c.read(appSettingsProvider.notifier).set(key, value);
    }
    await c.read(providerAvailabilityProvider('codex').future);
  });
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: ProviderKindCard(judgeDetails: true),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('a linha mostra quem julga, os pares e as opções no padrão '
      '(R3, R12, R13, D7)', (tester) async {
    await pumpCard(tester, workspace: _ws);
    expect(find.byKey(const ValueKey('kind-row-judge')), findsOneWidget);
    expect(find.text('Juiz da comparação'), findsOneWidget);
    expect(find.text('novo'), findsOneWidget);
    expect(find.text('Claude × Claude'), findsOneWidget);
    expect(find.text('Codex × Codex'), findsOneWidget);
    expect(find.text('Claude × Codex'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('kind-judge-model'))).data,
      'Padrão: o provedor que não está nos lados. Agora: Claude Code · '
      'sonnet · médio.',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('judge-model')))
          .controller!
          .text,
      'sonnet',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('judge-ceiling')))
          .controller!
          .text,
      '150 mil',
    );
    expect(find.textContaining('workspace loja-api'), findsOneWidget);
    expect(
      tester
          .widget<ToggleBox>(find.byKey(const ValueKey('judge-auto-desligado')))
          .on,
      isTrue,
    );
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('judge-double-read')))
          .value,
      isFalse,
    );
  });

  testWidgets('as opções ficam salvas no workspace ativo', (tester) async {
    final c = await pumpCard(tester, workspace: _ws);
    await tester.tap(find.byKey(const ValueKey('judge-auto-so-quadro')));
    await tester.tap(find.byKey(const ValueKey('judge-double-read')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('judge-ceiling')),
      '80 mil',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final s = c.read(appSettingsProvider);
    expect(s[judgeSettingKey(judgeAutoKey, 4)], 'so-quadro');
    expect(s[judgeSettingKey(judgeDoubleReadKey, 4)], '1');
    expect(s['comparar.juiz.teto-tokens.workspace.4'], '80000');
    // The global ones stay untouched.
    expect(s[judgeAutoKey], isNull);
    final o = JudgeOptions.of(s, 4);
    expect(o.auto, JudgeAuto.board);
    expect(o.doubleRead, isTrue);
    expect(o.ceilingTokens, 80000);
    expect(JudgeOptions.of(s, 9).auto, JudgeAuto.off);
  });

  testWidgets('sem workspace, as opções vão para o global', (tester) async {
    final c = await pumpCard(tester);
    expect(find.textContaining('todos os workspaces'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('judge-auto-sugerido')));
    await tester.pumpAndSettle();
    expect(c.read(appSettingsProvider)[judgeAutoKey], 'sugerido');
  });

  testWidgets('teto inválido avisa e não salva', (tester) async {
    final c = await pumpCard(tester, workspace: _ws);
    await tester.enterText(find.byKey(const ValueKey('judge-ceiling')), 'x');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('judge-ceiling-error')), findsOneWidget);
    expect(
      c.read(appSettingsProvider)['comparar.juiz.teto-tokens.workspace.4'],
      isNull,
    );
  });

  testWidgets('M2 do E2E: teto abaixo da reserva de 18 mil avisa e não '
      'salva', (tester) async {
    final c = await pumpCard(tester, workspace: _ws);
    await tester.enterText(find.byKey(const ValueKey('judge-ceiling')), '500');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('judge-ceiling-error')), findsOneWidget);
    expect(find.textContaining('pelo menos 20 mil'), findsOneWidget);
    expect(find.textContaining('18 mil ficam para a resposta'), findsOne);
    expect(
      c.read(appSettingsProvider)['comparar.juiz.teto-tokens.workspace.4'],
      isNull,
    );
  });

  testWidgets('provedor, modelo e esforço da linha; Restaurar padrão volta '
      'ao Claude Code · Sonnet · médio', (tester) async {
    final c = await pumpCard(tester, workspace: _ws);
    await tester.tap(find.byKey(const ValueKey('kind-judge-codex')));
    await tester.pumpAndSettle();
    expect(c.read(appSettingsProvider)[ProviderKind.judge.settingKey], 'codex');
    // The model field follows the Codex keys now.
    await tester.enterText(
      find.byKey(const ValueKey('judge-model')),
      'gpt-6.1-terra',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.read(appSettingsProvider)['codex.model.judge'], 'gpt-6.1-terra');
    await tester.tap(find.byKey(const ValueKey('judge-effort')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('judge-effort-high')).last);
    await tester.pumpAndSettle();
    expect(c.read(appSettingsProvider)['codex.effort.judge'], 'high');
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('kind-judge-model'))).data,
      contains('Codex · gpt-6.1-terra · alto'),
    );
    await tester.tap(find.byKey(const ValueKey('judge-reset')));
    await tester.pumpAndSettle();
    final s = c.read(appSettingsProvider);
    expect(s[ProviderKind.judge.settingKey], isNull);
    expect(s['codex.model.judge'], isNull);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('kind-judge-model'))).data,
      contains('Claude Code · sonnet · médio'),
    );
  });

  testWidgets('o Codex indisponível não aparece como opção nova', (
    tester,
  ) async {
    await pumpCard(tester, codex: ProviderStatus.missing);
    expect(find.byKey(const ValueKey('kind-judge-codex')), findsNothing);
    expect(find.byKey(const ValueKey('kind-judge-claude')), findsOneWidget);
  });

  testWidgets('estreito: as duas colunas empilham sem estourar', (
    tester,
  ) async {
    await pumpCard(tester, width: 720, workspace: _ws);
    expect(tester.takeException(), isNull);
    final who = tester.getTopLeft(find.byKey(const ValueKey('judge-who')));
    final opts = tester.getTopLeft(find.byKey(const ValueKey('judge-options')));
    expect(opts.dy, greaterThan(who.dy));
  });

  test('"alterado" de Provedores acende com uma opção fora do padrão', () {
    expect(sectionChanged(SettingsSection.providers, const {}, null), isFalse);
    expect(
      sectionChanged(SettingsSection.providers, {
        judgeSettingKey(judgeAutoKey, 4): 'desligado',
        judgeCeilingKey: '150000',
      }, null),
      isFalse,
    );
    expect(
      sectionChanged(SettingsSection.providers, {
        judgeSettingKey(judgeDoubleReadKey, 4): '1',
      }, null),
      isTrue,
    );
  });

  testWidgets('Configurações › Provedores abre a linha do juiz com as opções; '
      'Modelo e consumo mantém a linha simples (D10)', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        databaseOverride(memoryDatabase()),
        providerAvailabilityProvider.overrideWith(
          (ref, id) async =>
              const ProviderAvailability(ProviderStatus.ready, ''),
        ),
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() => c.read(appSettingsProvider.notifier).load());
    c
        .read(selectedSettingsSectionProvider.notifier)
        .select(SettingsSection.providers);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: SettingsScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('judge-options')), findsOneWidget);
    c
        .read(selectedSettingsSectionProvider.notifier)
        .select(SettingsSection.consumption);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('judge-options')), findsNothing);
    expect(find.byKey(const ValueKey('kind-row-judge')), findsOneWidget);
  });
}
