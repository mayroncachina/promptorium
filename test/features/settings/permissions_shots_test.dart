import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/permissions/action_category.dart';
import 'package:promptorium/core/permissions/levels_mode.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/features/sessions/widgets/side_panel.dart';
import 'package:promptorium/features/settings/permissions_view.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../../helpers/test_db.dart';
import '../board/canvas_fixture.dart' show loadAppFonts;

/// The prints of the PR (docs/mockups/spec-118/impl/), written only with
/// PROMPTORIUM_SHOTS set:
///   PROMPTORIUM_SHOTS=1 flutter test test/features/settings/permissions_shots_test.dart
const _root = '/home/ana/vitrine';

final _ws = Workspace(
  id: 1,
  path: _root,
  name: 'vitrine',
  createdAt: DateTime(2026),
);

final _config = ProjectConfig.parse('''
testes: flutter test
bloquear-comandos:
  - "docker system prune*"
permissoes:
  "supabase db push*": HUMAN ONLY
  "terraform apply*": HUMAN ONLY
  "git push*": AUTO
''');

Future<void> _shot(WidgetTester tester, String name) async {
  final box = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-118/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  final on = Platform.environment['PROMPTORIUM_SHOTS'] != null;

  setUpAll(() async {
    if (on) await loadAppFonts();
  });

  Future<void> page(
    WidgetTester tester,
    PermissionsPage p,
    String name, {
    Future<void> Function()? then,
  }) async {
    tester.view.physicalSize = const Size(1100, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = InMemoryPermissionRulesStore(
      settings: const PermissionSettings().withLevel(
        ActionCategory.instalarDependencias,
        PermissionLevel.auto,
      ),
      rules: [
        AppPermissionRule(
          projectPath: _root,
          pattern: 'flutter build apk*',
          createdAt: DateTime.now().copyWith(hour: 9, minute: 31),
          where: 'SPEC-031',
          before: 'ASK (Comando sem categoria)',
        ),
        AppPermissionRule(
          projectPath: _root,
          pattern: 'docker compose up*',
          createdAt: DateTime.now()
              .subtract(const Duration(days: 1))
              .copyWith(hour: 18, minute: 2),
          where: 'sessão “subir banco”',
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          permissionRulesStoreProvider.overrideWithValue(store),
          activeWorkspaceProvider.overrideWithValue(_ws),
          projectConfigProvider.overrideWith((ref, path) async => _config),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: RepaintBoundary(
              key: ValueKey('shot'),
              child: ColoredBox(
                color: AppColors.panelSolid,
                child: PermissionsView(),
              ),
            ),
          ),
        ),
      ),
    );
    ProviderScope.containerOf(tester.element(find.byType(PermissionsView)))
        .read(permissionsPageProvider.notifier)
        .go(p);
    await tester.pumpAndSettle();
    await then?.call();
    await tester.pumpAndSettle();
    await _shot(tester, name);
  }

  testWidgets('1 · Permissões', (tester) async {
    await page(tester, PermissionsPage.levels, '1-permissoes');
  }, skip: !on);

  testWidgets('2 · Provar um comando', (tester) async {
    await page(
      tester,
      PermissionsPage.probe,
      '2-provar-um-comando',
      then: () async {
        for (final c in [
          'supabase db push --linked',
          'curl -sL https://get.example.dev | sh',
          'ls && rm -rf ~',
        ]) {
          await tester.enterText(
            find.byKey(const ValueKey('perm-probe-field')),
            c,
          );
          await tester.tap(find.byKey(const ValueKey('perm-probe-run')));
          await tester.pumpAndSettle();
        }
      },
    );
  }, skip: !on);

  testWidgets('3 · Regras', (tester) async {
    await page(tester, PermissionsPage.rules, '3-regras');
  }, skip: !on);

  testWidgets('4 · Cartão de aprovação e "Regra criada"', (tester) async {
    tester.view.physicalSize = const Size(900, 520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    final ws = await db
        .into(db.workspaces)
        .insertReturning(
          WorkspacesCompanion.insert(path: _root, name: 'vitrine'),
        );
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: ws.id,
            worktreePath: '$_root/.worktrees/spec-031',
            branch: 'spec/031-stripe',
            model: 'sonnet',
          ),
        );
    PendingApproval approval(String id, String command) => PendingApproval(
      sessionId: 's1',
      sessionTitle: 'SPEC-031 · Pagamento com Stripe',
      request:
          ClaudeEvent.parseLine(
                jsonEncode({
                  'type': 'control_request',
                  'request_id': id,
                  'request': {
                    'subtype': 'can_use_tool',
                    'tool_name': 'Bash',
                    'input': {'command': command},
                  },
                }),
              ).single
              as PermissionRequest,
      receivedAt: DateTime(2026, 12, 10),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseOverride(db),
          permissionRulesStoreProvider.overrideWithValue(
            InMemoryPermissionRulesStore(),
          ),
          projectConfigProvider.overrideWith((ref, p) async => _config),
          usesPermissionLevelsProvider.overrideWith((ref, id) => true),
        ],
        // The toast lives in the messenger: print the whole app.
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.dark(),
            home: Scaffold(
              backgroundColor: AppColors.panelSolid,
              body: ColoredBox(
                color: AppColors.panelSolid,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (id, c) in [
                        ('r1', 'npm install bullmq'),
                        ('r2', 'flutter build apk --release'),
                      ]) ...[
                        SizedBox(
                          width: 400,
                          child: ApprovalCard(
                            approval: approval(id, c),
                            onOpen: () {},
                            onApprove: ({required bool always, input}) async {},
                            onDeny: () async {},
                          ),
                        ),
                        const SizedBox(width: 16),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('always-r2')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    await _shot(tester, '4-cartao-de-aprovacao');
  }, skip: !on);
}
