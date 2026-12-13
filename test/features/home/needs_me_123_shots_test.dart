import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/home/home_screen.dart';
import 'package:promptorium/features/home/need_actions.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/ui/shell/command_palette.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/shell/shortcut_sheet.dart';

import '../board/canvas_fixture.dart' show loadAppFonts;
import 'needs_me_box_fixture.dart';

/// The prints of the PR (docs/mockups/spec-123/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/home/needs_me_123_shots_test.dart
Future<void> _shot(WidgetTester tester, String name) async {
  // Real shadows, not the black outline of the tests, for this frame.
  debugDisableShadows = false;
  for (final r in tester.allRenderObjects) {
    r.markNeedsPaint();
  }
  await tester.pump();
  final box = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-123/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
  debugDisableShadows = true;
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey k) async {
  await tester.sendKeyEvent(k);
  await settle(tester);
}

/// The content area of the canvas (1366 × 768 minus the shell).
const _size = Size(1290, 660);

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

  boxTest('1 · a caixa', (tester) async {
    await pumpBox(tester, size: _size);
    await _shot(tester, '1-caixa');
  }, skip: !on);

  boxTest('2 · só este workspace', (tester) async {
    await pumpBox(tester, size: _size);
    await tester.tap(find.byKey(const ValueKey('need-scope-active')));
    await settle(tester);
    await _shot(tester, '2-so-este-workspace');
  }, skip: !on);

  boxTest('3 · aprovado pela caixa', (tester) async {
    final c = await pumpBox(tester, size: _size);
    final wget = NeedKey.request(NeedKind.approval, 'session:vibe-002:r-wget');
    c.read(needSelectionProvider.notifier).set((key: wget, index: 1));
    await settle(tester);
    // A answers with the code of the session; the source then drops it.
    await _key(tester, LogicalKeyboardKey.keyA);
    c.read(boxItemsProvider.notifier).remove(wget);
    await settle(tester);
    await _shot(tester, '3-aprovado-pela-caixa');
  }, skip: !on);

  boxTest('4 · adiar', (tester) async {
    final c = await pumpBox(tester, size: _size);
    c.read(needSelectionProvider.notifier).set((
      key: NeedKey.questions(9),
      index: 6,
    ));
    await settle(tester);
    await _key(tester, LogicalKeyboardKey.keyS);
    await _shot(tester, '4-adiar');
  }, skip: !on);

  boxTest('4b · adiar na faixa 1', (tester) async {
    await pumpBox(tester, size: _size);
    await _key(tester, LogicalKeyboardKey.keyS);
    await _shot(tester, '4b-adiar-faixa-1');
  }, skip: !on);

  boxTest('5 · adiados', (tester) async {
    final c = await pumpBox(tester, size: _size);
    c.read(needSelectionProvider.notifier).set((
      key: NeedKey.questions(9),
      index: 6,
    ));
    await settle(tester);
    await _key(tester, LogicalKeyboardKey.keyS);
    await tester.tap(find.byKey(const ValueKey('need-snooze-tomorrow')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('need-tab-snoozed')));
    await settle(tester);
    await _shot(tester, '5-adiados');
  }, skip: !on);

  boxTest('6 · dispensar', (tester) async {
    final c = await pumpBox(tester, size: _size);
    c.read(needSelectionProvider.notifier).set((
      key: NeedKey.debtSuggestion(1),
      index: 7,
    ));
    await settle(tester);
    await _key(tester, LogicalKeyboardKey.keyD);
    await _shot(tester, '6-dispensar');
  }, skip: !on);

  boxTest('7 · dispensados', (tester) async {
    final c = await pumpBox(tester, size: _size);
    c.read(needSelectionProvider.notifier).set((
      key: NeedKey.debtSuggestion(1),
      index: 7,
    ));
    await settle(tester);
    await _key(tester, LogicalKeyboardKey.keyD);
    await tester.tap(find.byKey(const ValueKey('need-dismiss-confirm')));
    await settle(tester);
    // The refused suggestion leaves the registry, as its source does.
    c.read(boxItemsProvider.notifier).remove(NeedKey.debtSuggestion(1));
    c.read(needSelectionProvider.notifier).set((
      key: NeedKey.bug(wsCalc, 'a1b2c3d4e5'),
      index: 3,
    ));
    await settle(tester);
    await _key(tester, LogicalKeyboardKey.keyD);
    await tester.tap(find.byKey(const ValueKey('need-dismiss-confirm')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('need-tab-dismissed')));
    await settle(tester);
    await _shot(tester, '7-dispensados');
  }, skip: !on);

  boxTest('8 · caixa vazia', (tester) async {
    final items = canvasItems()
        .where((i) => i.kind == NeedKind.questions)
        .toList();
    final c = await pumpBox(tester, items: items, size: _size);
    await tester.runAsync(
      () => c
          .read(needSnoozeActionsProvider)
          .snooze(items.single, NeedSnoozeOption.tomorrow),
    );
    await settle(tester);
    await _shot(tester, '8-caixa-vazia');
  }, skip: !on);

  boxTest('10 · paleta', (tester) async {
    final c = await pumpBox(tester, size: _size);
    final element = tester.element(find.byType(HomeScreen));
    showCommandPalette(
      element,
      ref: element as WidgetRef,
      onNavigate: c.read(navigationProvider.notifier).go,
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField).last, 'o que precisa de mim');
    await settle(tester);
    await _shot(tester, '10-paleta');
  }, skip: !on);

  boxTest('10b · folha de atalhos', (tester) async {
    await pumpBox(tester, size: const Size(1290, 900));
    showShortcutSheet(tester.element(find.byType(HomeScreen)));
    await settle(tester);
    await _shot(tester, '10b-atalhos');
  }, skip: !on);
}
