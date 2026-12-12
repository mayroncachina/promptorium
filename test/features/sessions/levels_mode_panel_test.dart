import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/widgets/levels_mode_panel.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

/// SPEC-118 E2E: the summary of the mode and the remembered mode (D3).
void main() {
  test('projectRulesSummary: applied and ignored apart, singular/plural', () {
    expect(projectRulesSummary(0, 0), '0 regras no projeto');
    expect(projectRulesSummary(1, 0), '1 regra no projeto');
    expect(projectRulesSummary(2, 0), '2 regras no projeto');
    expect(projectRulesSummary(1, 1), '1 regra no projeto · 1 ignorada');
    expect(projectRulesSummary(3, 2), '3 regras no projeto · 2 ignoradas');
  });

  test('rememberedMode: "Por níveis" only with "Usar como padrão" (D3)', () {
    const levels = ClaudePermissionMode.levels;
    expect(rememberedMode(levels, const {}), isNull);
    expect(
      rememberedMode(levels, const {levelsInviteKey: 'agora-nao'}),
      isNull,
    );
    expect(rememberedMode(levels, const {levelsDefaultKey: '1'}), levels);
    expect(
      rememberedMode(ClaudePermissionMode.skipPermissions, const {}),
      ClaudePermissionMode.skipPermissions,
    );
    expect(rememberedMode(null, const {}), isNull);
  });

  testWidgets('the panel counts the ignored rule apart', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('levels-panel-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/${ProjectConfig.filePath}')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
permissoes:
  "npm publish*": HUMAN ONLY
  "git push*": AUTO
''');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseOverride(memoryDatabase()),
          permissionRulesStoreProvider.overrideWithValue(
            InMemoryPermissionRulesStore(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: LevelsModePanel(projectPath: tmp.path)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('1 regra no projeto · 1 ignorada'),
      findsOneWidget,
    );
  });
}
