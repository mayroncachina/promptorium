import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/board/widgets/gate_reaction_chip.dart';
import 'package:promptorium/features/board/gate_policy.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/project/widgets/gate_policy_section.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

/// SPEC-119 R14, R15: the section "Quando a verificação falha", its ladder
/// editor and the policy line of the previews.
void main() {
  Future<VerificationConfig Function()> pumpSection(
    WidgetTester tester, {
    VerificationConfig initial = const VerificationConfig(),
  }) async {
    var value = initial;
    await tester.binding.setSurfaceSize(const Size(1100, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: SizedBox(
                width: 640,
                child: GatePolicySection(
                  value: value,
                  testCommand: 'flutter test',
                  lintCommand: 'flutter analyze',
                  buildCommand: 'flutter build linux',
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return () => value;
  }

  String presetHint(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('gate-policy-preset-hint')))
      .data!;

  testWidgets('trocar de preset troca a política', (tester) async {
    final value = await pumpSection(tester);
    expect(value().preset, GatePreset.standard);
    expect(find.byKey(const ValueKey('gate-preset-custom')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('gate-preset-cautious')));
    await tester.pump();
    expect(value().preset, GatePreset.cautious);
    expect(value().ladderFor(GateKeys.tests), const [
      GateRung(GateReaction.rerun),
      GateRung(GateReaction.stop),
    ]);
    expect(presetHint(tester), 'Só roda o teste de novo e para.');

    await tester.tap(find.byKey(const ValueKey('gate-preset-autonomous')));
    await tester.pump();
    expect(value().onFailure, GatePolicy.autonomous);
  });

  testWidgets('editar uma escada vira Personalizado', (tester) async {
    final value = await pumpSection(
      tester,
      initial: const VerificationConfig(onFailure: GatePolicy.autonomous),
    );
    await tester.tap(find.byKey(const ValueKey('gate-policy-edit-lint')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-ladder-editor')), findsOneWidget);
    // lint: [corrigir 1, seguir] → remove seguir, add parar.
    await tester.tap(find.byKey(const ValueKey('gate-ladder-remove-1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('gate-ladder-endless')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gate-ladder-add-escalar')));
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('gate-ladder-yaml'))).data,
      contains('lint: [corrigir 1, escalar, parar]'),
    );
    await tester.tap(find.byKey(const ValueKey('gate-ladder-save')));
    await tester.pumpAndSettle();
    expect(value().ladderFor(GateKeys.lint), const [
      GateRung(GateReaction.fix),
      GateRung(GateReaction.escalate),
      GateRung(GateReaction.stop),
    ]);
    expect(value().preset, GatePreset.custom);
    expect(find.byKey(const ValueKey('gate-preset-custom')), findsOneWidget);
    expect(presetHint(tester), contains('Personalizado'));
  });

  testWidgets('commit · árvore edita as duas chaves', (tester) async {
    final value = await pumpSection(tester);
    await tester.tap(find.byKey(const ValueKey('gate-policy-edit-commit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gate-ladder-remove-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('gate-ladder-save')));
    await tester.pumpAndSettle();
    final want = [
      const GateRung(GateReaction.fix),
      const GateRung(GateReaction.stop),
    ];
    expect(value().ladderFor(GateKeys.commit), want);
    expect(value().ladderFor(GateKeys.tree), want);
  });

  testWidgets('"+ seguir" desabilitado em testes; vale em lint', (
    tester,
  ) async {
    final value = await pumpSection(tester);
    await tester.tap(find.byKey(const ValueKey('gate-policy-edit-testes')));
    await tester.pumpAndSettle();
    final add = tester.widget<InkWell>(
      find.byKey(const ValueKey('gate-ladder-add-seguir')),
    );
    expect(add.onTap, isNull);
    expect(
      tester
          .widget<InkWell>(
            find.byKey(const ValueKey('gate-ladder-add-rerodar')),
          )
          .onTap,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('gate-ladder-cancel')));
    await tester.pumpAndSettle();
    expect(value().preset, GatePreset.standard);

    await tester.tap(find.byKey(const ValueKey('gate-policy-edit-lint')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<InkWell>(find.byKey(const ValueKey('gate-ladder-add-seguir')))
          .onTap,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('gate-ladder-cancel')));
    await tester.pumpAndSettle();

    // Conflito: só corrigir, refazer e parar.
    await tester.tap(find.byKey(const ValueKey('gate-policy-edit-conflito')));
    await tester.pumpAndSettle();
    for (final r in ['rerodar', 'escalar', 'seguir']) {
      expect(
        tester
            .widget<InkWell>(find.byKey(ValueKey('gate-ladder-add-$r')))
            .onTap,
        isNull,
        reason: r,
      );
    }
  });

  testWidgets('erro de leitura aparece na linha e usa o padrão (R17)', (
    tester,
  ) async {
    final config = ProjectConfig.parse('''
testes: flutter test
verificacao:
  quando-falhar:
    testes: [rerodar 1, corrigir 2, seguir]
    build: [corrigir 1]
''');
    await pumpSection(tester, initial: config.gate);
    expect(
      find.byKey(const ValueKey('gate-policy-error-testes')),
      findsOneWidget,
    );
    expect(
      find.textContaining('seguir` só vale em lint, build, contagem'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('gate-policy-warning-build')),
      findsOneWidget,
    );
    // The row shows the ladder in force: the default of today.
    final chips = find.descendant(
      of: find.byKey(const ValueKey('gate-policy-ladder-testes')),
      matching: find.byType(GateReactionChip),
    );
    expect(
      [for (final c in tester.widgetList<GateReactionChip>(chips)) c.label],
      ['corrigir 1', 'escalar', 'parar'],
    );
  });

  testWidgets('teto e cota editáveis', (tester) async {
    final value = await pumpSection(tester);
    await tester.enterText(
      find.byKey(const ValueKey('gate-policy-cap')),
      '250000',
    );
    await tester.enterText(
      find.byKey(const ValueKey('gate-policy-quota')),
      '80',
    );
    await tester.pump();
    expect(value().stepTokenCap, 250000);
    expect(value().quotaMax, 80);
    // Above 100 is ignored.
    await tester.enterText(
      find.byKey(const ValueKey('gate-policy-quota')),
      '150',
    );
    await tester.pump();
    expect(value().quotaMax, 80);
  });

  test('linha da política (R15)', () {
    expect(
      gatePolicyLine(
        const VerificationConfig(onFailure: GatePolicy.autonomous),
      ),
      'Se a verificação falhar: Autônomo · até 400 mil tokens por etapa · '
      'para com a janela de 5 h em 90%',
    );
    expect(
      gatePolicyLine(const VerificationConfig(stepTokenCap: 0, quotaMax: 0)),
      'Se a verificação falhar: Padrão · sem teto de tokens por etapa · '
      'não olha a cota',
    );
  });

  testWidgets('resumo da prévia: preset, limites, escadas e ajustar', (
    tester,
  ) async {
    var adjusted = false;
    final config = ProjectConfig.parse('''
testes: flutter test
lint: flutter analyze
build: flutter build linux
verificacao:
  quando-falhar:
    testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]
    lint: [corrigir 1, seguir]
    build: [corrigir 1, seguir]
''');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: SizedBox(
            width: 470,
            child: GatePolicySummary(
              config: config,
              onAdjust: () => adjusted = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Se a verificação falhar: Personalizado'), findsOneWidget);
    expect(find.textContaining('até 400 mil tokens por etapa'), findsOneWidget);
    expect(find.text('testes'), findsOneWidget);
    expect(find.text('lint, build'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gate-policy-adjust')));
    expect(adjusted, isTrue);
  });
}
