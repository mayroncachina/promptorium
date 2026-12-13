import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/ui/shell/global_approvals.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../core/claude/claude_event_test.dart' show permissionRequestLine;
import '../features/home/needs_me_box_fixture.dart' show IdleJanitor;
import '../features/sessions/session_test_utils.dart';
import '../helpers/test_db.dart';

Future<void> pumpFor(WidgetTester tester, [int times = 10]) async {
  for (var i = 0; i < times; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('a pending approval is answerable from another screen and '
      'hidden where it is already shown', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    final cli = FakeCli();
    final ws = await db
        .into(db.workspaces)
        .insertReturning(
          WorkspacesCompanion.insert(path: '/work/repo', name: 'repo'),
        );
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: ws.id,
            worktreePath: '/work/repo',
            branch: 'pr/x',
            model: 'sonnet',
            title: const Value.absentIfNull('Shell da IDE'),
            status: const Value(SessionStatus.interrupted),
          ),
        );
    final c = ProviderContainer(
      overrides: sessionOverrides(db: db, cli: cli, notifier: FakeNotifier()),
    );
    await c.read(appSettingsProvider.notifier).load();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: GlobalApprovals()),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(Duration.zero);
    });

    // The user is on Specs, not on the session.
    c.read(navigationProvider.notifier).go(AppSection.specs);
    await c.read(sessionManagerProvider.notifier).send('s1', 'continue');
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);

    cli.last.emit(permissionRequestLine);
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsOneWidget);
    expect(find.text('Shell da IDE · quer executar'), findsOneWidget);

    // On Sessões with that session selected, the session panel shows it.
    c.read(navigationProvider.notifier).go(AppSection.sessions);
    c.read(selectedSessionProvider.notifier).select('s1');
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);

    // Another session selected: back in the corner; answer it from there.
    c.read(selectedSessionProvider.notifier).select('outra');
    await pumpFor(tester);
    await tester.tap(find.byKey(const ValueKey('approve-req-1')));
    await pumpFor(tester);
    final resp = cli.last.writtenJson.last;
    expect(resp['type'], 'control_response');
    expect(resp['response']['request_id'], 'req-1');
    expect(resp['response']['response']['behavior'], 'allow');
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('SPEC-123 · snoozed in the box, the floating card hides until '
      'the snooze ends, then comes back if still pending', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    final cli = FakeCli();
    final ws = await db
        .into(db.workspaces)
        .insertReturning(
          WorkspacesCompanion.insert(path: '/work/repo', name: 'repo'),
        );
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: ws.id,
            worktreePath: '/work/repo',
            branch: 'pr/x',
            model: 'sonnet',
            title: const Value.absentIfNull('Shell da IDE'),
            status: const Value(SessionStatus.interrupted),
          ),
        );
    var now = DateTime(2026, 12, 13, 10);
    final c = ProviderContainer(
      overrides: [
        ...sessionOverrides(db: db, cli: cli, notifier: FakeNotifier()),
        needClockProvider.overrideWithValue(() => now),
        needSnoozeJanitorProvider.overrideWith(IdleJanitor.new),
        // The box holds the pending requests of the session.
        needsMeAllProvider.overrideWith(
          (ref) => [
            for (final a in ref.watch(
              sessionManagerProvider.select((s) => s.approvals),
            ))
              NeedItem(
                key: approvalNeedKey(a, sessionId: a.sessionId),
                kind: NeedKind.approval,
                workspaceId: ws.id,
                workspaceName: 'repo',
                ref: 'Shell da IDE',
                title: 'executar',
                reason: 'quer executar',
                since: a.receivedAt,
                target: AlertTarget(
                  workspaceId: ws.id,
                  kind: AlertKind.approval,
                  sessionId: a.sessionId,
                ),
                sessionId: a.sessionId,
                approval: a,
              ),
          ],
        ),
      ],
    );
    await c.read(appSettingsProvider.notifier).load();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: GlobalApprovals()),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(Duration.zero);
    });
    c.read(navigationProvider.notifier).go(AppSection.specs);
    await c.read(sessionManagerProvider.notifier).send('s1', 'continue');
    cli.last.emit(permissionRequestLine);
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsOneWidget);

    // "Adiar por 1 hora" in the box: the floating card goes away too.
    final item = c.read(needsMeAllProvider).single;
    await tester.runAsync(
      () =>
          c.read(needSnoozeActionsProvider).snooze(item, NeedSnoozeOption.hour),
    );
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);
    // Still hidden by the table once the instant hide of the screen ends.
    now = now.add(const Duration(minutes: 30));
    await tester.pump(const Duration(seconds: 30));
    await pumpFor(tester);
    expect(c.read(needPendingHiddenProvider), isEmpty);
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);

    // The snooze ends with the request still pending: it comes back.
    now = now.add(const Duration(minutes: 31));
    await tester.pump(const Duration(hours: 1, minutes: 1));
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('global-approvals')), findsOneWidget);
    expect(find.text('Shell da IDE · quer executar'), findsOneWidget);
  });

  testWidgets('an AskUserQuestion shows its options and sends the answers '
      'as the tool input', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    final cli = FakeCli();
    final ws = await db
        .into(db.workspaces)
        .insertReturning(
          WorkspacesCompanion.insert(path: '/work/repo', name: 'repo'),
        );
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: ws.id,
            worktreePath: '/work/repo',
            branch: 'pr/x',
            model: 'sonnet',
            title: const Value.absentIfNull('Shell da IDE'),
            status: const Value(SessionStatus.interrupted),
          ),
        );
    final c = ProviderContainer(
      overrides: sessionOverrides(db: db, cli: cli, notifier: FakeNotifier()),
    );
    await c.read(appSettingsProvider.notifier).load();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: GlobalApprovals()),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(Duration.zero);
    });
    c.read(navigationProvider.notifier).go(AppSection.specs);
    await c.read(sessionManagerProvider.notifier).send('s1', 'continue');
    cli.last.emit(
      jsonEncode({
        'type': 'control_request',
        'request_id': 'req-q',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'AskUserQuestion',
          'input': {
            'questions': [
              {
                'question': 'Qual banco?',
                'header': 'Banco',
                'multiSelect': false,
                'options': [
                  {'label': 'SQLite', 'description': 'Local'},
                  {'label': 'Postgres', 'description': 'Servidor'},
                ],
              },
            ],
          },
          'tool_use_id': 'toolu_q',
        },
      }),
    );
    await pumpFor(tester);
    expect(find.byKey(const ValueKey('question-card')), findsOneWidget);
    // No generic "Aprovar": the user has to choose.
    expect(find.byKey(const ValueKey('approve-req-q')), findsNothing);
    expect(find.text('Postgres'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('question-0-option-1')));
    await pumpFor(tester);
    await tester.tap(find.byKey(const ValueKey('question-submit')));
    await pumpFor(tester);
    final resp = cli.last.writtenJson.last;
    expect(resp['type'], 'control_response');
    expect(resp['response']['request_id'], 'req-q');
    final r = resp['response']['response'];
    expect(r['behavior'], 'allow');
    expect(r['updatedInput']['answers'], {'Qual banco?': 'Postgres'});
    expect(r['updatedInput']['questions'], isNotEmpty);
    expect(find.byKey(const ValueKey('global-approvals')), findsNothing);
  });
}
