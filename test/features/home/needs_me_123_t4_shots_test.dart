import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/activities/activities_screen.dart';
import 'package:promptorium/features/activities/activities_state.dart';
import 'package:promptorium/features/activities/activity.dart';
import 'package:promptorium/features/board/board_screen.dart';
import 'package:promptorium/features/home/need_readers.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/home/tray_radar.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/shell/side_bar.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../helpers/test_db.dart';
import '../activities/activities_screen_test.dart' show act;
import '../board/canvas_fixture.dart'
    show CanvasSpec, loadAppFonts, pumpCanvas, pumpFor;
import 'needs_me_box_fixture.dart';

/// The prints of T4 (docs/mockups/spec-123/impl/9*), the same number read
/// from the box (canvas 9). Written only with PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/home/needs_me_123_t4_shots_test.dart
Future<void> _shot(WidgetTester tester, String name, {Rect? crop}) async {
  debugDisableShadows = false;
  for (final r in tester.allRenderObjects) {
    r.markNeedsPaint();
  }
  await tester.pump();
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  await tester.runAsync(() async {
    final image = await layer.toImage(crop ?? Offset.zero & view.size);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-123/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
  debugDisableShadows = true;
}

/// The box of the canvas 9: six items open, two in "Agente parado"; the
/// open questions of SPEC-009 are snoozed (out of every count).
final _snoozed = NeedKey.questions(9);
List<NeedItem> _all() => [
  for (final i in canvasItems())
    if (i.kind != NeedKind.approval && i.kind != NeedKind.decision) i,
];
List<NeedItem> _box() => [
  for (final i in _all())
    if (i.key != _snoozed) i,
];

/// The Atividades of the same moment: the two stopped agents and three
/// running.
final _activities = [
  act(
    'step:2:R3',
    ws: wsE2e,
    wsName: 'e2e118',
    pose: ActivityPose.wave,
    needsYou: true,
    specId: 2,
    title: 'SPEC-002 · Teto com falha variável',
    status: 'Gate recusou a etapa · escolha o próximo passo',
    seed: 'spec:1:SPEC-002',
  ),
  act(
    'spec:4',
    ws: wsCalc,
    wsName: 'calculadora',
    pose: ActivityPose.wave,
    needsYou: true,
    specId: 4,
    title: 'SPEC-004 · Histórico de operações',
    status: 'Comparar A/B · escolha uma',
    seed: 'spec:2:SPEC-004',
  ),
  act(
    'session:s6',
    ws: wsE2e,
    wsName: 'e2e118',
    sessionId: 's6',
    title: 'SPEC-006 · Exportar CSV',
    seed: 'spec:1:SPEC-006',
  ),
  act(
    'session:s5',
    ws: wsE2e,
    wsName: 'e2e118',
    sessionId: 's5',
    title: 'SPEC-005 · Modo científico',
    column: ActivityColumn.review,
    status: 'Revisando',
    seed: 'spec:1:SPEC-005',
  ),
  act(
    'session:s8',
    ws: wsCalc,
    wsName: 'calculadora',
    sessionId: 's8',
    title: 'SPEC-008 · Teclado',
    seed: 'spec:2:SPEC-008',
  ),
];

final _ws = Workspace(
  id: wsE2e,
  path: '/home/ana/e2e118',
  name: 'e2e118',
  createdAt: DateTime(2026),
);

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

  testWidgets('9a · menu e Atividades › Para você', (tester) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final box = _box();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseOverride(memoryDatabase()),
          activeWorkspaceProvider.overrideWithValue(_ws),
          needsMeProvider.overrideWithValue(box),
          activitiesProvider.overrideWithValue(_activities),
          activitiesSnapshotProvider.overrideWithValue((
            items: _activities,
            labels: const {},
            order: const [wsE2e, wsCalc],
          )),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(1366, 768),
              disableAnimations: true,
            ),
            child: Scaffold(
              backgroundColor: AppColors.backgroundSolid,
              body: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SideBar(active: AppSection.activities, onSelect: (_) {}),
                  const Expanded(child: ActivitiesScreen()),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final c = ProviderScope.containerOf(tester.element(find.byType(SideBar)));
    c.read(activitiesTabProvider.notifier).select(ActivityTab.forYou);
    await tester.pump(const Duration(milliseconds: 300));
    final badges = c.read(navBadgesProvider);
    expect(badges[AppSection.home], 6);
    expect(badges[AppSection.activities], 2);
    await _shot(tester, '9a-menu-e-atividades');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }, skip: !on);

  testWidgets('9b · bandeja', (tester) async {
    tester.view.physicalSize = const Size(560, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    RadarSession run(String id, String ref, String title) =>
        RadarSession(id: id, ref: ref, title: title, startedAt: boxNow);
    final radar = buildTrayRadar(needs: _box(), [
      RadarWorkspace(
        id: wsE2e,
        name: 'e2e118',
        running: [
          run('s6', 'SPEC-006 · etapa 2', 'Exportar CSV'),
          run('s5', 'SPEC-005 · revisão', 'Modo científico'),
        ],
      ),
      RadarWorkspace(
        id: wsCalc,
        name: 'calculadora',
        running: [run('s8', 'SPEC-008 · etapa 1', 'Teclado')],
      ),
    ]);
    expect(radar.status.tooltip, 'Promptorium · 3 rodando · 6 em Para você');
    // The tray menu is drawn by the system: this is its text, as given to
    // the tray, in a panel of the app.
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        home: Scaffold(
          backgroundColor: AppColors.backgroundSolid,
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceRaised,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      radar.status.tooltip,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.panel,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final r in radar.status.rows)
                        if (r.isSeparator)
                          const Divider(height: 9, color: AppColors.border)
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 5,
                            ),
                            child: Text(
                              r.label,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: r.id == null
                                    ? AppColors.textSecondary
                                    : AppColors.text,
                                fontWeight: r.id == null
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await _shot(tester, '9b-bandeja');
  }, skip: !on);

  testWidgets('9c · card adiado continua pulsando', (tester) async {
    await pumpCanvas(
      tester,
      const [
        CanvasSpec(
          'SPEC-009',
          title: 'Atalhos de teclado',
          stage: SpecStage.running,
          steps: [StepStatus.done, StepStatus.needsInput],
        ),
        CanvasSpec(
          'SPEC-010',
          title: 'Modo escuro',
          stage: SpecStage.running,
          steps: [StepStatus.running],
        ),
      ],
      view: BoardView.columns,
      size: const Size(1100, 520),
      overrides: (_) => [
        needHiddenKeysProvider.overrideWith(
          (ref) => {
            for (final i in ref.watch(needsMeAllProvider))
              if (i.specCode == 'SPEC-009') i.key,
          },
        ),
      ],
    );
    await pumpFor(tester, 10);
    expect(
      find.byKey(const ValueKey('board-need-snoozed-SPEC-009')),
      findsOneWidget,
    );
    // Let the screen fade in, then keep the column of the cards.
    await tester.pump(const Duration(seconds: 2));
    final badge = tester.getRect(
      find.byKey(const ValueKey('board-need-snoozed-SPEC-009')),
    );
    await _shot(
      tester,
      '9c-card-adiado',
      crop: Rect.fromLTWH(badge.left - 100, badge.top - 50, 280, 330),
    );
    await tester.pumpWidget(const SizedBox());
  }, skip: !on);
}
