import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/judge/judge_models.dart';

import '../judge/judge_test_helpers.dart';
import 'canvas_fixture.dart' show loadAppFonts;
import 'duel_judge_fixture.dart';

/// The prints of the PR (docs/mockups/spec-124/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/board/duel_judge_shots_test.dart
const _shotKey = ValueKey('shot');

Future<void> _shot(WidgetTester tester, String name) async {
  final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-124/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  final on = Platform.environment['PROMPTORIUM_SHOTS'] != null;

  setUpAll(() async {
    if (!on) return;
    await loadAppFonts();
    final icons = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts/MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())));
      await loader.load();
    }
  });

  Future<void> page(
    WidgetTester tester,
    String name, {
    JudgeVerdict? verdict,
    bool gateB = true,
    bool panel = false,
    FakeJudge? fake,
    Future<void> Function()? then,
  }) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (db, duel) = await duelDb(verdict: verdict, gateB: gateB);
    await tester.pumpWidget(
      duelHost(
        duelOverrides(db, gateB: gateB, fake: fake),
        duel,
        shotKey: _shotKey,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    if (panel) {
      await tester.tap(find.byKey(const ValueKey('duel-judge-view')));
      await tester.pumpAndSettle();
    }
    await then?.call();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await _shot(tester, name);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('1 · sugestão do juiz', (tester) async {
    await page(tester, 'quadro-1-sugestao-do-juiz');
  }, skip: !on);

  testWidgets('2 · juiz lendo', (tester) async {
    final fake = FakeJudge((r) => answerFor(r, letter: 'A'))
      ..gate = Completer<void>();
    await page(
      tester,
      'quadro-2-juiz-lendo',
      fake: fake,
      then: () async {
        await tester.tap(find.byKey(const ValueKey('duel-judge-ask')));
        await tester.pump();
        await tester.pump();
      },
    );
  }, skip: !on);

  testWidgets('3 · parecer por critério', (tester) async {
    await page(
      tester,
      'quadro-3-parecer-por-criterio',
      verdict: verdictByCriterion(),
      panel: true,
    );
  }, skip: !on);

  testWidgets('4 · parecer parcial e divergência', (tester) async {
    await page(
      tester,
      'quadro-4-parecer-parcial',
      verdict: verdictPartial(),
      gateB: false,
      panel: true,
      // The row where the judge diverged from the measure.
      then: () async {
        await tester.drag(
          find.byKey(const ValueKey('duel-judge-panel')),
          const Offset(0, -150),
        );
        await tester.pumpAndSettle();
      },
    );
  }, skip: !on);

  testWidgets('5 · gate vermelho × verde', (tester) async {
    await page(tester, 'quadro-5-gate-vermelho-verde', gateB: false);
  }, skip: !on);

  testWidgets('6 · empate só na faixa', (tester) async {
    await page(tester, 'quadro-6-empate', verdict: verdictTie());
  }, skip: !on);
}
