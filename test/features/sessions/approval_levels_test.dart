import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/permissions/action_classifier.dart';
import 'package:promptorium/core/permissions/levels_mode.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/features/settings/permissions_view.dart';
import 'package:promptorium/features/sessions/widgets/side_panel.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

const _root = '/home/ana/vitrine';
const _wt = '/home/ana/vitrine/.worktrees/spec-031';

PendingApproval _bash(String command, {bool suggestion = true}) {
  final line = jsonEncode({
    'type': 'control_request',
    'request_id': 'req-1',
    'request': {
      'subtype': 'can_use_tool',
      'tool_name': 'Bash',
      'input': {'command': command},
      'tool_use_id': 'toolu_1',
      if (suggestion)
        'permission_suggestions': [
          {
            'type': 'addRules',
            'rules': [
              {'toolName': 'Bash', 'ruleContent': '$command:*'},
            ],
            'behavior': 'allow',
            'destination': 'localSettings',
          },
        ],
    },
  });
  return PendingApproval(
    sessionId: 's1',
    sessionTitle: 'Pagamento com Stripe',
    request: ClaudeEvent.parseLine(line).single as PermissionRequest,
    receivedAt: DateTime(2026, 12, 10),
  );
}

Future<({List<String> calls, InMemoryPermissionRulesStore store})> _pump(
  WidgetTester tester,
  PendingApproval a, {
  required bool levels,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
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
          worktreePath: _wt,
          branch: 'spec/031-stripe',
          model: 'sonnet',
        ),
      );
  final store = InMemoryPermissionRulesStore();
  final calls = <String>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseOverride(db),
        permissionRulesStoreProvider.overrideWithValue(store),
        projectConfigProvider.overrideWith(
          (ref, p) async => ProjectConfig.parse('testes: flutter test\n'),
        ),
        usesPermissionLevelsProvider.overrideWith((ref, id) => levels),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: SizedBox(
            width: 420,
            child: ApprovalCard(
              approval: a,
              onOpen: () {},
              onApprove: ({required bool always, input}) async =>
                  calls.add(always ? 'approve-always' : 'approve'),
              onDeny: () async => calls.add('deny'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
  return (calls: calls, store: store);
}

/// [a] as the card of a VIBE in "Por níveis" (SPEC-118 E2E, V1): no
/// session row, the level the conversation classified and its project.
PendingApproval _vibe(PendingApproval a) {
  final d = ActionClassifier(
    const PermissionContext(sessionDir: _wt, home: '/home/ana'),
  ).classifyTool(a.request.toolName, a.request.input);
  return PendingApproval(
    sessionId: 'claude-conv-1',
    sessionTitle: 'Botão verde',
    request: a.request,
    receivedAt: a.receivedAt,
    levels: d,
    levelsProject: _root,
    levelsWhere: 'SPEC-031',
  );
}

void main() {
  testWidgets('outside "Por níveis" the card is as before: no category, the '
      'provider\'s "Sempre permitir"', (tester) async {
    final r = await _pump(
      tester,
      _bash('flutter build apk --release'),
      levels: false,
    );
    expect(find.byKey(const ValueKey('approval-category')), findsNothing);
    expect(
      find.text(
        'Sempre permitir Bash(flutter build apk --release:*) neste projeto '
        '(local)',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('always-req-1')));
    await tester.pumpAndSettle();
    expect(r.calls, ['approve-always']);
  });

  testWidgets('in "Por níveis": category and level; "Sempre permitir neste '
      'projeto" creates an AUTO app rule (not the provider\'s), approves once '
      'and shows "Regra criada"; Desfazer brings the card back (R11, D5)', (
    tester,
  ) async {
    final r = await _pump(
      tester,
      _bash('flutter build apk --release'),
      levels: true,
    );
    expect(find.text('Comando sem categoria'), findsOneWidget);
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.checked,
    );
    expect(find.text('Sempre permitir neste projeto'), findsOneWidget);
    expect(find.text('flutter build apk*'), findsOneWidget);
    expect(find.textContaining('localSettings'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('always-req-1')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(r.calls, ['approve']);
    final rule = (await r.store.rulesFor(_root)).single;
    expect(rule.pattern, 'flutter build apk*');
    expect(rule.level, PermissionLevel.auto);
    expect(rule.origin, AppRuleOrigin.alwaysAllow);
    expect(rule.where, 'sessão “Pagamento com Stripe”');
    expect(rule.before, 'CHECKED (Comando sem categoria)');
    expect(find.byKey(const ValueKey('rule-created')), findsOneWidget);
    expect(find.text('Ver em Permissões'), findsOneWidget);
    // With the rule, the same request is AUTO: no card would show.
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.auto,
    );
    expect(find.text('Sempre permitir neste projeto'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('rule-created-undo')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(await r.store.rulesFor(_root), isEmpty);
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.checked,
    );
    expect(find.text('Sempre permitir neste projeto'), findsOneWidget);
  });

  testWidgets('HUMAN ONLY never offers "Sempre permitir"', (tester) async {
    await _pump(tester, _bash('git push origin main'), levels: true);
    expect(find.text('Só a pessoa'), findsOneWidget);
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.humanOnly,
    );
    expect(find.byKey(const ValueKey('always-req-1')), findsNothing);
  });

  testWidgets('VIBE in "Por níveis" (no session row): category and level, '
      '"Sempre permitir neste projeto" creates the app rule, never the '
      'provider\'s (SPEC-118 E2E, V1)', (tester) async {
    final r = await _pump(
      tester,
      _vibe(_bash('curl -X POST https://example.com/hook')),
      levels: false,
    );
    expect(find.byKey(const ValueKey('approval-category')), findsOneWidget);
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.checked,
    );
    expect(find.text('Sempre permitir neste projeto'), findsOneWidget);
    expect(find.textContaining('(local)'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('always-req-1')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(r.calls, ['approve']);
    final rule = (await r.store.rulesFor(_root)).single;
    expect(rule.level, PermissionLevel.auto);
    expect(rule.where, 'SPEC-031');
    expect(find.byKey(const ValueKey('rule-created')), findsOneWidget);
  });

  testWidgets('VIBE: HUMAN ONLY never offers "Sempre permitir"', (
    tester,
  ) async {
    await _pump(tester, _vibe(_bash('git push origin main')), levels: false);
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.humanOnly,
    );
    expect(find.byKey(const ValueKey('always-req-1')), findsNothing);
  });
}
