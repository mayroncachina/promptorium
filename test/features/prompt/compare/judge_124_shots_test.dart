import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/prompt/compare/compare_controller.dart';
import 'package:promptorium/features/prompt/compare/compare_run.dart';
import 'package:promptorium/features/prompt/compare/widgets/compare_card.dart';
import 'package:promptorium/features/sessions/timeline.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../board/canvas_fixture.dart' show loadAppFonts;
import 'judge_fixture.dart';

/// The prints of the PR (docs/mockups/spec-124/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/prompt/compare/judge_124_shots_test.dart
const _size = Size(1366, 760);

Future<void> _shot(WidgetTester tester, String name) async {
  final box = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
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

  Future<void> panel(
    WidgetTester tester,
    CompareView view,
    String name, {
    bool open = false,
    Size size = _size,
    String? tap,
  }) async {
    await pumpJudgePanel(tester, view, size: size);
    await tester.pump(const Duration(milliseconds: 50));
    if (open) tap = 'judge-open';
    if (tap != null) {
      await tester.tap(find.byKey(ValueKey(tap)));
      await tester.pumpAndSettle();
    }
    await _shot(tester, name);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('1 · Pedir parecer', (tester) async {
    await panel(tester, CompareView(run: freteRun()), 'prompt-1-pedir-parecer');
  }, skip: !on);

  testWidgets('2 · Selo do juiz', (tester) async {
    await panel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
      'prompt-2-selo-do-juiz',
    );
  }, skip: !on);

  testWidgets('3 · Ver parecer', (tester) async {
    await panel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
      'prompt-3-ver-parecer',
      open: true,
    );
  }, skip: !on);

  testWidgets('7 · Leitura dupla: empate', (tester) async {
    final run = freteRun(
      providerB: 'claude',
      verdict: freteVerdict(doubleRead: true),
    );
    await panel(tester, CompareView(run: run), 'prompt-7-leitura-dupla-empate');
    await panel(
      tester,
      CompareView(run: run),
      'prompt-7b-leitura-dupla-parecer',
      open: true,
    );
  }, skip: !on);

  // B3 do re-E2E: the Prompt's panel in a 1492×999 window, compact.
  testWidgets('11 · Parecer na janela 1492×999', (tester) async {
    await panel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
      'prompt-11a-parecer-janela-1492x999',
      size: const Size(1050, 540),
    );
    await panel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict())),
      'prompt-11b-metricas-no-painel-compacto',
      size: const Size(1050, 540),
      tap: 'compare-metrics-open',
    );
  }, skip: !on);

  testWidgets('10 · Estados', (tester) async {
    await panel(
      tester,
      CompareView(run: freteRun(stateB: CompareSideState.stopped)),
      'prompt-10a-lado-interrompido',
    );
    await panel(
      tester,
      CompareView(
        run: freteRun(),
        judging: judgingFor(const Duration(seconds: 32)),
      ),
      'prompt-10b-juiz-lendo',
    );
    await panel(
      tester,
      CompareView(run: freteRun(long: false)),
      'prompt-10c-respostas-curtas',
    );
    await panel(
      tester,
      CompareView(
        run: freteRun(),
        judgeError: 'a resposta não veio no formato pedido.',
      ),
      'prompt-10d-falha',
    );
    await panel(
      tester,
      CompareView(run: freteRun(verdict: freteVerdict(partial: true))),
      'prompt-10e-parcial',
      open: true,
    );

    // Reopened the next day: the folded comparison brings the verdict back.
    tester.view.physicalSize = const Size(900, 280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final run = freteRun(
      status: CompareStatus.chosen,
      chosen: 'B',
      verdict: freteVerdict().choose('B'),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.dark(),
            home: Scaffold(
              backgroundColor: AppColors.backgroundSolid,
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: CompareCard(
                  item: CompareItem(
                    jsonDecode(run.encode()) as Map<String, dynamic>,
                    'Comparação · escolhida B',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await _shot(tester, 'prompt-10f-reaberto');
    expect(JudgeCall.b.side, 'B');
  }, skip: !on);
}
