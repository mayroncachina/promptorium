import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/features/board/board_rules.dart';
import 'package:promptorium/features/board/gate_policy.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/board/widgets/gate_reaction_chip.dart';
import 'package:promptorium/features/board/widgets/gate_waived_badge.dart';
import 'package:promptorium/features/review/merge_readiness.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

GateReport lint([String output = "info · Unnecessary 'this.' qualifier"]) =>
    GateReport(
      at: DateTime(2026, 12, 9),
      checks: [
        const GateCheck(name: 'testes', ok: true),
        GateCheck(name: 'lint', ok: false, output: output),
      ],
    );

StepView step(
  String id, {
  GateReport? waived,
  bool ack = false,
  StepStatus status = StepStatus.done,
}) => StepView(
  id: id,
  text: 'etapa $id',
  status: status,
  waived: waived,
  waivedAck: ack,
);

Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: AppTheme.dark(),
    home: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  group('texts', () {
    test('label, tooltip and item detail name the failed checks', () {
      final steps = [
        step('R5', waived: lint()),
        step(
          'R7',
          waived: GateReport(
            at: DateTime(2026),
            checks: const [GateCheck(name: 'build', ok: false)],
          ),
          ack: true,
        ),
        step('R8'),
      ];
      expect(waivedLabel(steps), 'seguiu com falha · lint, build');
      expect(waivedLabel(steps, short: true), 'seguiu · 2 verificações');
      expect(waivedLabel(steps.take(1), short: true), 'seguiu · lint');
      final tip = waivedTooltip(steps);
      expect(tip, contains('R5 · lint · pendente no "Pronto para merge?"'));
      expect(tip, contains("Unnecessary 'this.' qualifier"));
      expect(tip, contains('R7 · build · aceito'));
      expect(tip, isNot(contains('R8')));
      expect(waivedItemDetail(steps.take(1)), 'R5 · lint reprovou');
    });

    test('waivedPending: done, waived and not accepted', () {
      expect(step('R1', waived: lint()).waivedPending, isTrue);
      expect(step('R1', waived: lint(), ack: true).waivedPending, isFalse);
      expect(step('R1').waivedPending, isFalse);
      expect(
        step('R1', waived: lint(), status: StepStatus.needsInput).waivedPending,
        isFalse,
      );
    });
  });

  group('GateWaivedBadge', () {
    testWidgets('shows the amber badge with the checks and the report on '
        'hover; compact is only the icon', (tester) async {
      await pump(
        tester,
        GateWaivedBadge(
          steps: [step('R5', waived: lint())],
          keyId: 'x',
        ),
      );
      expect(find.byKey(const ValueKey('board-gate-waived-x')), findsOne);
      expect(find.text('seguiu com falha · lint'), findsOne);
      final tip = tester.widget<Tooltip>(find.byType(Tooltip));
      expect(tip.message, contains("Unnecessary 'this.' qualifier"));

      await pump(
        tester,
        GateWaivedBadge(
          steps: [step('R5', waived: lint())],
          compact: true,
          keyId: 'x',
        ),
      );
      expect(find.byIcon(Icons.warning_amber_rounded), findsOne);
      expect(find.text('seguiu com falha · lint'), findsNothing);
    });

    testWidgets('nothing without a step that went on', (tester) async {
      await pump(
        tester,
        GateWaivedBadge(
          steps: [
            step('R1'),
            // A failed report on a step still waiting is not "seguiu".
            step('R2', waived: lint(), status: StepStatus.needsInput),
          ],
          keyId: 'x',
        ),
      );
      expect(find.byKey(const ValueKey('board-gate-waived-x')), findsNothing);
    });
  });

  group('GateReactionChip', () {
    testWidgets('one chip for the section, the attempts and the badge: '
        'seguir is dashed, invalid red, dim faded', (tester) async {
      await pump(
        tester,
        const Wrap(
          children: [
            GateReactionChip(GateReaction.rerun),
            GateReactionChip(GateReaction.fix, label: 'corrigir 1 de 2'),
            GateReactionChip(GateReaction.proceed),
            GateReactionChip(
              GateReaction.proceed,
              label: '+ seguir',
              dim: true,
            ),
            GateReactionChip(GateReaction.stop, invalid: true),
          ],
        ),
      );
      expect(find.text('rerodar'), findsOne);
      expect(find.text('corrigir 1 de 2'), findsOne);
      expect(
        find.descendant(
          of: find.widgetWithText(GateReactionChip, 'seguir'),
          matching: find.byType(CustomPaint),
        ),
        findsWidgets,
      );
      expect(
        tester
            .widget<Opacity>(
              find.descendant(
                of: find.widgetWithText(GateReactionChip, '+ seguir'),
                matching: find.byType(Opacity),
              ),
            )
            .opacity,
        lessThan(1),
      );
      expect(
        reactionColors(GateReaction.stop, invalid: true).fg,
        isNot(reactionColors(GateReaction.stop).fg),
      );
    });
  });

  group('Pronto para merge?', () {
    test('pending steps are a warning with their targets; none, no item', () {
      final r = evaluateReadiness(
        const ReadinessInputs(
          hasSpec: true,
          waivedSteps: ['R5'],
          waivedDetail: 'R5 · lint reprovou',
        ),
      );
      final item = r.items.singleWhere((i) => i.id == 'seguiram');
      expect(item.label, 'Etapas que seguiram com falha · 1');
      expect(item.effective, ReadinessLevel.aviso);
      expect(
        item.detail,
        'R5 · lint reprovou · pendente até você abrir e decidir',
      );
      expect(item.targets, ['R5']);
      expect(r.summary, 'Com avisos · 1');
      expect(r.blockers, isEmpty);

      final none = evaluateReadiness(const ReadinessInputs(hasSpec: true));
      expect(none.items.where((i) => i.id == 'seguiram'), isEmpty);
    });
  });
}
