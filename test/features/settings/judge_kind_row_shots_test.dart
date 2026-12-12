import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/structured_run.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/judge/judge_service.dart';
import 'package:promptorium/features/settings/provider_kind_card.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../helpers/test_db.dart';
import '../board/canvas_fixture.dart' show loadAppFonts;

/// The prints of the PR (docs/mockups/spec-124/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/settings/judge_kind_row_shots_test.dart
final _ws = Workspace(
  id: 1,
  path: '/home/ana/loja-api',
  name: 'loja-api',
  createdAt: DateTime(2026),
);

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

  Future<void> page(
    WidgetTester tester,
    String name, {
    Map<String, String> settings = const {},
    double width = 1100,
    double height = 980,
    Future<void> Function()? then,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        databaseOverride(memoryDatabase()),
        activeWorkspaceProvider.overrideWithValue(_ws),
        providerAvailabilityProvider.overrideWith(
          (ref, id) async =>
              const ProviderAvailability(ProviderStatus.ready, ''),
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
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: RepaintBoundary(
              key: ValueKey('shot'),
              child: ColoredBox(
                color: AppColors.panelSolid,
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(20),
                  child: ProviderKindCard(judgeDetails: true),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await then?.call();
    await tester.pumpAndSettle();
    await _shot(tester, name);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets('1 · Linha do juiz', (tester) async {
    await page(
      tester,
      'provedores-1-linha-juiz',
      settings: {
        ProviderKind.judge.settingKey: 'claude',
        judgeSettingKey(judgeAutoKey, 1): JudgeAuto.board.key,
        judgeSettingKey(judgeDoubleReadKey, 1): '1',
      },
    );
  }, skip: !on);

  testWidgets('2 · Juiz no Codex e teto inválido', (tester) async {
    await page(
      tester,
      'provedores-2-codex-teto-invalido',
      settings: {
        ProviderKind.judge.settingKey: 'codex',
        'codex.model.judge': 'gpt-6.1-terra',
        'codex.effort.judge': 'high',
      },
      then: () async {
        await tester.enterText(
          find.byKey(const ValueKey('judge-ceiling')),
          'muito',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
      },
    );
  }, skip: !on);

  testWidgets('3 · Janela estreita', (tester) async {
    await page(tester, 'provedores-3-estreito', width: 760, height: 1240);
  }, skip: !on);
}
