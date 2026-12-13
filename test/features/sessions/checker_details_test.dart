import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/command_checker_run.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/core/providers/agent_provider.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/prompt/widgets/prompt_side_panel.dart';
import 'package:promptorium/features/sessions/session_changes.dart';
import 'package:promptorium/features/sessions/widgets/side_panel.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';
import 'session_test_utils.dart';

/// SPEC-126 D6: "Conferente  N conferidas · ~X mil tokens" in Detalhes,
/// beside Tokens acumulados; hidden while there are none.
void main() {
  test('the texts of the total', () {
    expect(checkerTotalText(9, 14200), '9 conferidas · ~14 mil tokens');
    expect(checkerTotalText(1, 1600), '1 conferida · ~1,6 mil tokens');
    expect(checkerTotalText(2, 400), '2 conferidas · 400 tokens');
    expect(
      checkerUnavailableChip('Conferente indisponível: não respondeu em 20 s'),
      'tempo esgotado · 20 s',
    );
    expect(
      checkerUnavailableChip(
        'Conferente indisponível: desligado em Provedores',
      ),
      'desligado em Provedores',
    );
  });

  testWidgets('the session: the line shows after the first check', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = memoryDatabase();
    final ws = await db
        .into(db.workspaces)
        .insertReturning(WorkspacesCompanion.insert(path: '/r', name: 'r'));
    await db
        .into(db.sessions)
        .insert(
          SessionsCompanion.insert(
            id: 's1',
            workspaceId: ws.id,
            worktreePath: '/r',
            branch: 'main',
            model: 'sonnet',
            endedAt: Value(DateTime(2026, 12, 12, 10, 30)),
          ),
        );
    final session = (await (db.select(
      db.sessions,
    )..where((s) => s.id.equals('s1'))).getSingle());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sessionOverrides(db: db, cli: FakeCli(), notifier: FakeNotifier()),
          sessionChangesProvider.overrideWith(
            (ref, id) async => const SessionChanges(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: SessionSidePanel(session: session)),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('Tokens acumulados'), findsOneWidget);
    expect(find.byKey(const ValueKey('session-checker')), findsNothing);
    final c = ProviderScope.containerOf(
      tester.element(find.byType(SessionSidePanel)),
    );
    c
        .read(commandCheckTotalsProvider('s1').notifier)
        .add(const CheckResult(verdict: CheckVerdict.safe, tokens: 9000));
    c
        .read(commandCheckTotalsProvider('s1').notifier)
        .add(const CheckResult(verdict: CheckVerdict.dangerous, tokens: 5200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('session-checker')), findsOneWidget);
    expect(find.text('Conferente'), findsOneWidget);
    expect(find.text('2 conferidas · ~14 mil tokens'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  });

  testWidgets('the VIBE: the same line in the context panel', (tester) async {
    final conv = Conversation(
      id: 7,
      workspaceId: 1,
      title: 'Adicionar o left-pad',
      mode: 'levels',
      model: 'haiku',
      provider: 'claude',
      tokensIn: 9000,
      tokensOut: 3000,
      costUsd: 0,
      messageCount: 1,
      createdAt: DateTime(2026, 12, 12),
      updatedAt: DateTime(2026, 12, 12),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: PromptContextSection(
              workspace: null,
              conversation: conv,
              mode: PromptMode.levels,
              files: const [],
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('context-checker')), findsNothing);
    ProviderScope.containerOf(tester.element(find.byType(PromptContextSection)))
        .read(commandCheckTotalsProvider('conversa-7').notifier)
        .add(const CheckResult(verdict: CheckVerdict.safe, tokens: 1600));
    await tester.pump();
    expect(find.byKey(const ValueKey('context-checker')), findsOneWidget);
    expect(find.text('1 conferida · ~1,6 mil tokens'), findsOneWidget);
  });

  // SPEC-126 E2E (N1): a long chip squeezed the title letter by letter.
  for (final reason in [
    '$checkerUnavailableText: Codex sem sandbox nesta máquina',
    '$checkerUnavailableText: desligado em Modelo e consumo',
  ]) {
    testWidgets('a long chip leaves the title on one line: $reason', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 360,
                child: CheckerUnavailableBox(
                  check: CheckResult.unavailable(reason),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final title = tester.getSize(
        find.byKey(const ValueKey('approval-checker-title')),
      );
      final why = tester.getSize(
        find.byKey(const ValueKey('approval-checker-why')),
      );
      // One line of 12 px text (the test font is 12 px a letter), not a
      // column of syllables.
      expect(title.height, lessThan(20));
      expect(title.width, greaterThan(200));
      expect(why.width, greaterThan(0));
      // The chip went below the title.
      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('approval-checker-why')))
            .dy,
        greaterThan(
          tester
              .getBottomLeft(
                find.byKey(const ValueKey('approval-checker-title')),
              )
              .dy,
        ),
      );
    });
  }
}
