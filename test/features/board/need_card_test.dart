import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/attention_shake.dart';
import 'package:promptorium/features/board/board_screen.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/ui/theme/motion.dart';

import 'canvas_fixture.dart';

/// SPEC-123 R17, D7: the card reads its reason from the box, and a snoozed
/// item does not stop its pulse.
void main() {
  setUp(() => AppMotion.enabled = true);
  tearDown(() => AppMotion.enabled = false);

  const specs = [
    CanvasSpec(
      'SPEC-001',
      stage: SpecStage.running,
      steps: [StepStatus.done, StepStatus.needsInput],
    ),
  ];

  /// The cards that moved over one shake window.
  Future<Set<int>> shaking(WidgetTester tester) async {
    final moved = <int>{};
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      for (final e in find.byType(AttentionShake).evaluate()) {
        final w = e.widget as AttentionShake;
        final t = find.descendant(
          of: find.byWidget(w),
          matching: find.byType(Transform),
        );
        for (final x in t.evaluate()) {
          final dx = (x.widget as Transform).transform.getTranslation().x;
          if (dx.abs() > .5) moved.add(w.specId);
        }
      }
    }
    return moved;
  }

  testWidgets('not snoozed: no "adiado"; the waiting card keeps the reason '
      'of SPEC-030', (tester) async {
    await pumpCanvas(tester, specs, view: BoardView.columns);
    await pumpFor(tester, 10);
    expect(
      find.byKey(const ValueKey('board-need-snoozed-SPEC-001')),
      findsNothing,
    );
    expect(find.text('R2 aguardando você'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('snoozed, the card says "adiado" and keeps pulsing (D7)', (
    tester,
  ) async {
    final (_, db) = await pumpCanvas(
      tester,
      specs,
      view: BoardView.columns,
      overrides: (_) => [
        // Every item of SPEC-001 snoozed.
        needHiddenKeysProvider.overrideWith(
          (ref) => {
            for (final i in ref.watch(needsMeAllProvider))
              if (i.specCode == 'SPEC-001') i.key,
          },
        ),
      ],
    );
    await pumpFor(tester, 10);
    final rows = (await tester.runAsync(() => db.select(db.specs).get()))!;
    final id = rows.single.id;
    expect(
      find.byKey(const ValueKey('board-need-snoozed-SPEC-001')),
      findsOneWidget,
    );
    expect(find.text('adiado'), findsOneWidget);
    await tester.pump(attentionShakeInterval);
    expect(await shaking(tester), {id});
    await tester.pumpWidget(const SizedBox());
  });
}
