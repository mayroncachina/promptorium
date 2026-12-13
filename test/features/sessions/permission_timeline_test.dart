import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/permission_gate.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/features/sessions/timeline.dart';
import 'package:promptorium/features/sessions/widgets/permission_timeline.dart';
import 'package:promptorium/features/sessions/widgets/timeline_view.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../core/secrets/fake_secrets.dart';

ToolItem _bash(String id, String command, {int minute = 1}) {
  final t = ToolItem(
    id: id,
    name: 'Bash',
    input: {'command': command},
    at: DateTime(2026, 12, 12, 10, minute),
  );
  t
    ..result = 'ok'
    ..doneAt = DateTime(2026, 12, 12, 10, minute);
  return t;
}

PermissionLogEntry _entry(
  String toolId,
  DecidedBy by,
  DecisionOutcome outcome, {
  PermissionLevel level = PermissionLevel.checked,
}) => PermissionLogEntry(
  toolUseId: toolId,
  tool: 'Bash',
  command: 'x',
  categoryId: 'rede',
  level: level,
  decidedBy: by,
  outcome: outcome,
  verdict: by == DecidedBy.checker ? CheckVerdict.safe : null,
  at: DateTime(2026, 12, 12),
);

Future<void> _pump(
  WidgetTester tester,
  List<TimelineItem> items, {
  TimelinePermissions? permissions,
}) async {
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: TimelineListView(items: items, permissions: permissions),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// SPEC-126 R10: the timeline of a run in "Por níveis".
void main() {
  test('autoGroups: runs of released actions, the person\'s and the denied '
      'ones break them', () {
    final items = <TimelineItem>[
      UserItem('Faça'),
      _bash('a', 'flutter pub get'),
      _bash('b', 'flutter test'),
      _bash('c', 'dart format .'),
      AssistantTextItem('Pronto'),
      _bash('d', 'git push origin spec/031'),
      _bash('e', 'ls'),
      _bash('f', 'git status'),
      _bash('g', 'rm x')..denied = true,
      _bash('h', 'cat a'),
    ];
    final perms = TimelinePermissions.of([
      _entry('a', DecidedBy.checker, DecisionOutcome.released),
      _entry(
        'd',
        DecidedBy.person,
        DecisionOutcome.approved,
        level: PermissionLevel.ask,
      ),
    ]);
    expect(autoGroups(items, perms, const {}), [(1, 3), (6, 7)]);
    // A call waiting for its card is not released either.
    expect(autoGroups(items, perms, const {'b'}), [(6, 7)]);
    expect(perms.conferred('a'), isTrue);
    expect(perms.conferred('b'), isFalse);
    expect(
      autoGroupSummary([for (final i in items.sublist(1, 4)) i as ToolItem]),
      'flutter pub get · flutter test · dart format .',
    );
  });

  testWidgets('the released actions fold into one line with the count of '
      'conferred ones; a click opens them with the "conferido" seal', (
    tester,
  ) async {
    final items = <TimelineItem>[
      UserItem('Faça'),
      _bash('a', 'flutter pub get', minute: 1),
      _bash('b', 'flutter test', minute: 3),
      _bash('c', 'git commit -m x', minute: 5),
    ];
    await _pump(
      tester,
      items,
      permissions: TimelinePermissions.of(const [], conferred: const ['a']),
    );
    expect(find.text('3 ações liberadas'), findsOneWidget);
    expect(find.text('1 conferida'), findsOneWidget);
    expect(find.text('10:01–10:05'), findsOneWidget);
    expect(find.byType(ToolCard), findsNothing);
    await tester.tap(find.byKey(const ValueKey('auto-group-1')));
    await tester.pumpAndSettle();
    expect(find.byType(ToolCard), findsNWidgets(3));
    expect(find.byKey(const ValueKey('tool-conferred-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('tool-conferred-b')), findsNothing);
    expect(find.text('recolher'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auto-group-1')));
    await tester.pumpAndSettle();
    expect(find.byType(ToolCard), findsNothing);
  });

  testWidgets('outside "Por níveis" nothing folds', (tester) async {
    await _pump(tester, [_bash('a', 'ls'), _bash('b', 'pwd')]);
    expect(find.byType(ToolCard), findsNWidgets(2));
    expect(find.byType(AutoGroupLine), findsNothing);
  });

  testWidgets('a HUMAN ONLY refusal is a grey card with the rule, the secret '
      'masked', (tester) async {
    final key = fakeStripe;
    final text = humanOnlyRefusalText(
      text: 'curl -u x:$key https://api.x.dev && git push origin HEAD:main',
      categoryId: 'so-a-pessoa',
      rule: 'push para a branch principal',
    );
    await _pump(tester, [NoticeItem(text, at: DateTime(2026, 12, 12, 10, 25))]);
    expect(find.byKey(const ValueKey('human-only-refusal')), findsOneWidget);
    expect(find.text('Recusado pela regra'), findsOneWidget);
    expect(find.text('HUMAN ONLY'), findsOneWidget);
    expect(find.textContaining('push para a branch principal'), findsOneWidget);
    expect(find.textContaining(key), findsNothing);
    expect(find.textContaining('sk_live_'), findsOneWidget);
  });

  test('parseHumanOnlyRefusal and the entry it records (R11)', () {
    final text = humanOnlyRefusalText(
      text: 'git push origin HEAD:main',
      categoryId: 'so-a-pessoa',
      rule: 'push para a branch principal',
    );
    final r = parseHumanOnlyRefusal(text)!;
    expect(r.command, 'git push origin HEAD:main');
    expect(r.rule, 'push para a branch principal');
    final e = refusalLogEntry(text)!;
    expect(e.level, PermissionLevel.humanOnly);
    expect(e.decidedBy, DecidedBy.rule);
    expect(e.outcome, DecisionOutcome.refused);
    expect(parseHumanOnlyRefusal('Hook bloqueou `rm -rf /` (x)'), isNull);
  });
}
