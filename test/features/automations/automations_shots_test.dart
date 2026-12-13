import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/automations/automation_engine.dart'
    show AutomationWaiting;
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_switches.dart';
import 'package:promptorium/features/automations/automations_backend.dart';
import 'package:promptorium/features/automations/widgets/automation_activities.dart';
import 'package:promptorium/features/automations/widgets/automations_tab.dart';
import 'package:promptorium/features/automations/widgets/bug_run_alone.dart';

import '../board/canvas_fixture.dart' show loadAppFonts;
import 'automation_fixture.dart';

/// The prints of the PR (docs/mockups/spec-120/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/automations/automations_shots_test.dart
Future<void> _shot(WidgetTester tester, String name) async {
  final box = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-120/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  final on = Platform.environment['PROMPTORIUM_SHOTS'] != null;

  setUpAll(() async {
    if (on) await loadAppFonts();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    AutomationsView? view,
    Size size = const Size(1366, 860),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      automationsHarness(FakeAutomationsBackend(view ?? fixtureView()), child),
    );
    await tester.pumpAndSettle();
  }

  Widget tab() => AutomationsTab(workspace: fixtureWs, now: fixtureNow);

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('1 · Automações', (tester) async {
    await pump(tester, tab());
    await _shot(tester, '1-automacoes');
  }, skip: !on);

  testWidgets('1b · lista vazia', (tester) async {
    await pump(tester, tab(), view: const AutomationsView(quotaUsed: .34));
    await _shot(tester, '1b-lista-vazia');
  }, skip: !on);

  testWidgets('2 · Editor de regra', (tester) async {
    await pump(tester, tab());
    await tap(tester, 'automation-rule-bugs-apos-merge');
    await _shot(tester, '2-editor-de-regra');
  }, skip: !on);

  testWidgets('3 · Modelos prontos', (tester) async {
    await pump(tester, tab());
    await tap(tester, 'automations-new');
    await _shot(tester, '3-modelos-prontos');
  }, skip: !on);

  testWidgets('4 · Converter em regras', (tester) async {
    await pump(
      tester,
      tab(),
      view: fixtureView(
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
    await tap(tester, 'automation-legacy-convert');
    await _shot(tester, '4-converter-em-regras');
  }, skip: !on);

  testWidgets('5 · Bugs › Rodar sozinho', (tester) async {
    await pump(
      tester,
      SizedBox(
        width: 360,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: BugRunAloneBox(workspace: fixtureWs, now: fixtureNow),
        ),
      ),
      size: const Size(360, 620),
    );
    await _shot(tester, '5-bugs-rodar-sozinho');
  }, skip: !on);

  testWidgets('6 · Histórico', (tester) async {
    await pump(tester, tab());
    await tap(tester, 'automations-history');
    await _shot(tester, '6-historico');
  }, skip: !on);

  testWidgets('8 · Pedido do modo perguntar e eventos esperando', (
    tester,
  ) async {
    await pump(
      tester,
      Padding(
        padding: const EdgeInsets.all(20),
        child: AutomationActivitiesStrip(maxHeight: 800, now: fixtureNow),
      ),
      view: fixtureView(
        waiting: [AutomationWaiting('bugs-apos-merge', 2, fixtureNow)],
      ),
      size: const Size(820, 720),
    );
    await _shot(tester, '8-pedido-perguntar');
  }, skip: !on);

  testWidgets('10 · Regra nova do projeto', (tester) async {
    await pump(tester, tab());
    await tap(tester, 'automation-banner-see-revisar-apos-comentario');
    await _shot(tester, '10-regra-nova-do-projeto');
  }, skip: !on);

  testWidgets('11 · Regra alterada no projeto', (tester) async {
    await pump(
      tester,
      tab(),
      view: fixtureView(
        statuses: fixtureStatuses(reviewState: AutomationLocalState.changed),
      ),
    );
    await tap(tester, 'automation-banner-see-revisar-apos-comentario');
    await _shot(tester, '11-regra-alterada-no-projeto');
  }, skip: !on);
}
