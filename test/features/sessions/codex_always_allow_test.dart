import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/codex/codex_provider.dart';
import 'package:promptorium/core/permissions/action_classifier.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/permission_gate.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/features/sessions/widgets/side_panel.dart';
import 'package:promptorium/features/settings/permissions_view.dart'
    show LevelBadge;
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

const _root = '/home/ana/vitrine';
const _wt = '/home/ana/vitrine/.worktrees/codex-niveis';

/// The `can_use_tool` the Codex run emits for a command its levels left to
/// the app (`item/commandExecution/requestApproval`, [providerAskKey]).
PermissionRequest _codexAsk(String command) =>
    ClaudeEvent.parseLine(
          jsonEncode({
            'type': 'control_request',
            'request_id': 'codex-7',
            'request': {
              'subtype': 'can_use_tool',
              'tool_name': 'Bash',
              'tool_use_id': 'exec-7',
              'description': 'publicar a branch',
              'input': {
                'threadId': 'th',
                'turnId': 'turn-1',
                'itemId': 'exec-7',
                'command': "/usr/bin/zsh -lc '$command'",
                'cwd': _wt,
              },
              'permission_suggestions': [codexSessionSuggestion],
              providerAskKey: true,
            },
          }),
        ).single
        as PermissionRequest;

/// SPEC-126 (decisão final): o cartão ASK do Codex em "Por níveis" oferece
/// "Sempre permitir neste projeto", como o do Claude Code, e não o oferece
/// com parecer perigoso (D5).
void main() {
  Future<({List<String> calls, InMemoryPermissionRulesStore store})> pump(
    WidgetTester tester,
    PendingApproval a,
  ) async {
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
            branch: 'pr/codex-niveis',
            model: 'gpt-6.2',
            provider: const Value('codex'),
            permissionMode: Value(ClaudePermissionMode.levels.cliValue),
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
            (ref, p) async => ProjectConfig.parse(''),
          ),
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

  PendingApproval approval(PermissionRequest r, {CheckResult? check}) {
    var d = ActionClassifier(
      const PermissionContext(sessionDir: _wt, home: '/home/ana'),
    ).classifyTool(r.toolName, r.input);
    if (check != null) d = d.withCheck(check);
    return PendingApproval(
      sessionId: 's1',
      sessionTitle: 'codex niveis',
      request: r,
      receivedAt: DateTime(2026, 12, 13),
      levels: d,
    );
  }

  testWidgets('ASK do Codex: "Sempre permitir neste projeto" no lugar de '
      '"Aprovar nesta conversa"; o clique cria a regra AUTO do app e aprova '
      'uma vez', (tester) async {
    final r = await pump(
      tester,
      approval(_codexAsk('git push origin feat/botao')),
    );
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.ask,
    );
    expect(find.text('Sempre permitir neste projeto'), findsOneWidget);
    expect(find.text('git push origin*'), findsOneWidget);
    expect(find.text('Aprovar nesta conversa'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('always-codex-7')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    // Approved once: the provider's `acceptForSession` is never used.
    expect(r.calls, ['approve']);
    final rule = (await r.store.rulesFor(_root)).single;
    expect(rule.pattern, 'git push origin*');
    expect(rule.level, PermissionLevel.auto);
    expect(rule.origin, AppRuleOrigin.alwaysAllow);
    expect(rule.where, 'sessão “codex niveis”');
    expect(find.byKey(const ValueKey('rule-created')), findsOneWidget);
    // With the rule, the same command of the Codex is AUTO.
    expect(
      tester
          .widget<LevelBadge>(find.byKey(const ValueKey('approval-level')))
          .level,
      PermissionLevel.auto,
    );
  });

  testWidgets('CHECKED do Codex com parecer perigoso: sem "Sempre '
      'permitir", só aprovar desta vez (D5)', (tester) async {
    final r = await pump(
      tester,
      approval(
        _codexAsk('npm install left-pad'),
        check: const CheckResult(
          verdict: CheckVerdict.dangerous,
          reason: 'instala pacote de terceiros',
        ),
      ),
    );
    expect(find.text('Sempre permitir neste projeto'), findsNothing);
    expect(find.text('Aprovar nesta conversa'), findsNothing);
    expect(find.byKey(const ValueKey('approval-once-only')), findsOneWidget);
    expect(await r.store.rulesFor(_root), isEmpty);
  });

  testWidgets('CHECKED do Codex sem parecer perigoso (conferente '
      'indisponível): oferece "Sempre permitir"', (tester) async {
    await pump(
      tester,
      approval(
        _codexAsk('npm install left-pad'),
        check: const CheckResult.unavailable('Codex sem sandbox nesta máquina'),
      ),
    );
    expect(find.text('Sempre permitir neste projeto'), findsOneWidget);
    expect(find.text('npm install left-pad*'), findsOneWidget);
  });
}
