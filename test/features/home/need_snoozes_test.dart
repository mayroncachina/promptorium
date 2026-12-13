import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/need_snoozes_repo.dart';
import 'package:promptorium/features/home/need_actions.dart'
    show snoozeNeed, undoLastNeed;
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/notifications/alert_target.dart';

/// SPEC-123 T2 · snooze and dismiss (R10, R11), with a fake clock: each
/// option, the one hour of the band 1, dismissing refused in the bands 1
/// and 2, the return on time and on a change of the source, undo, the 30
/// days of "Dispensados" and the cleanup.

final start = DateTime(2026, 12, 12, 16, 10); // a Saturday

NeedItem item(
  String key, {
  NeedKind kind = NeedKind.questions,
  String stamp = 'a',
}) => NeedItem(
  key: key,
  kind: kind,
  workspaceId: 1,
  workspaceName: 'e2e118',
  ref: 'SPEC-009',
  title: 'Atalhos de teclado',
  reason: '2 perguntas em aberto',
  since: start.subtract(const Duration(minutes: 40)),
  target: const AlertTarget(workspaceId: 1, kind: AlertKind.questions),
  stamp: stamp,
);

NeedSnoozeRow row(
  String key, {
  DateTime? until,
  DateTime? dismissedAt,
  String stamp = 'a',
  String? mode,
}) => NeedSnoozeRow(
  needKey: key,
  until: until,
  mode: mode,
  dismissedAt: dismissedAt,
  stamp: stamp,
  ref: '',
  title: '',
  createdAt: start,
);

void main() {
  group('needSnoozeUntil', () {
    test('1 hora, amanhã às 9h, próxima mudança', () {
      expect(
        needSnoozeUntil(NeedSnoozeOption.hour, NeedBand.decide, now: start),
        DateTime(2026, 12, 12, 17, 10),
      );
      expect(
        needSnoozeUntil(NeedSnoozeOption.tomorrow, NeedBand.decide, now: start),
        DateTime(2026, 12, 13, 9),
      );
      // Past midnight "amanhã" is still the next day.
      expect(
        needSnoozeUntil(
          NeedSnoozeOption.tomorrow,
          NeedBand.review,
          now: DateTime(2026, 12, 31, 0, 30),
        ),
        DateTime(2027, 1, 1, 9),
      );
      expect(
        needSnoozeUntil(NeedSnoozeOption.change, NeedBand.delivery, now: start),
        isNull,
      );
    });

    test('band 1: never past one hour', () {
      final cap = start.add(const Duration(hours: 1));
      for (final o in NeedSnoozeOption.values) {
        expect(
          needSnoozeUntil(o, NeedBand.agent, now: start),
          cap,
          reason: '$o',
        );
      }
    });
  });

  group('needHiddenKeys', () {
    Set<String> hidden(
      DateTime now,
      List<NeedSnoozeRow> rows,
      Map<String, String> stamps,
    ) => needHiddenKeys(now: now, snoozes: rows, stamps: stamps);

    test('a timed snooze holds until its time', () {
      final r = [row('q:1', until: start.add(const Duration(hours: 1)))];
      expect(hidden(start, r, {'q:1': 'a'}), {'q:1'});
      expect(hidden(start.add(const Duration(minutes: 59)), r, {'q:1': 'a'}), {
        'q:1',
      });
      expect(
        hidden(start.add(const Duration(hours: 1)), r, {'q:1': 'a'}),
        isEmpty,
      );
    });

    test('any snooze ends when the stamp changes', () {
      final timed = row('q:1', until: start.add(const Duration(days: 1)));
      final change = row('q:2', mode: 'change');
      expect(hidden(start, [timed, change], {'q:1': 'a', 'q:2': 'a'}), {
        'q:1',
        'q:2',
      });
      expect(hidden(start, [timed, change], {'q:1': 'b', 'q:2': 'b'}), isEmpty);
      // "Até a próxima mudança" has no time.
      expect(
        hidden(start.add(const Duration(days: 90)), [change], {'q:2': 'a'}),
        {'q:2'},
      );
    });

    test('a dismissal holds until the stamp changes; only existing items', () {
      final r = [row('debt:7', dismissedAt: start)];
      expect(hidden(start.add(const Duration(days: 60)), r, {'debt:7': 'a'}), {
        'debt:7',
      });
      expect(hidden(start, r, {'debt:7': 'b'}), isEmpty);
      expect(hidden(start, r, const {}), isEmpty);
    });
  });

  test('nextNeedWake: the next timed snooze after now', () {
    final rows = [
      row('a', until: start.add(const Duration(hours: 2))),
      row('b', until: start.add(const Duration(minutes: 30))),
      row('c', until: start.subtract(const Duration(minutes: 1))),
      row('d', mode: 'change'),
      row('e', dismissedAt: start),
    ];
    expect(nextNeedWake(start, rows), start.add(const Duration(minutes: 30)));
    expect(nextNeedWake(start, [rows[3], rows[4]]), isNull);
  });

  group('the lists', () {
    test('Adiados: only holding snoozes of existing items, next first', () {
      final rows = [
        row('q:1', mode: 'change'),
        row('q:2', until: start.add(const Duration(hours: 3))),
        row('q:3', until: start.add(const Duration(hours: 1))),
        row('q:4', until: start.add(const Duration(hours: 1)), stamp: 'old'),
        row('q:5', until: start.add(const Duration(hours: 1))), // gone
        row('q:6', dismissedAt: start),
      ];
      final items = [
        for (var i = 1; i <= 6; i++)
          if (i != 5) item('q:$i'),
      ];
      expect(
        snoozedNeeds(now: start, snoozes: rows, items: items).map((s) => s.key),
        ['q:3', 'q:2', 'q:1'],
      );
    });

    test('Dispensados: last 30 days, newest first, the source may be gone', () {
      final rows = [
        row('debt:1', dismissedAt: start.subtract(const Duration(days: 1))),
        row('debt:2', dismissedAt: start),
        row('debt:3', dismissedAt: start.subtract(const Duration(days: 31))),
        row('debt:4', dismissedAt: start, stamp: 'old'),
      ];
      final list = dismissedNeeds(
        now: start,
        snoozes: rows,
        items: [item('debt:1'), item('debt:3'), item('debt:4')],
      );
      expect(list.map((s) => s.key), ['debt:2', 'debt:1']);
      expect(list.first.item, isNull);
      expect(list.last.item, isNotNull);
      // On the 30th day it is still there; on the 31st it is not.
      expect(
        dismissedNeeds(
          now: start.add(const Duration(days: 30)),
          snoozes: [rows[1]],
          items: const [],
        ),
        hasLength(1),
      );
      expect(
        dismissedNeeds(
          now: start.add(const Duration(days: 30, minutes: 1)),
          snoozes: [rows[1]],
          items: const [],
        ),
        isEmpty,
      );
    });
  });

  test(
    'staleNeedSnoozes: ended snoozes and dismissals go, holding ones stay',
    () {
      final rows = [
        row('s:ok', until: start.add(const Duration(hours: 1))),
        row('s:ended', until: start.subtract(const Duration(minutes: 1))),
        row('s:changed', mode: 'change', stamp: 'old'),
        row('s:gone', mode: 'change'),
        row('d:ok', dismissedAt: start.subtract(const Duration(days: 90))),
        row('d:changed', dismissedAt: start, stamp: 'old'),
        row(
          'd:gone-recent',
          dismissedAt: start.subtract(const Duration(days: 2)),
        ),
        row(
          'd:gone-old',
          dismissedAt: start.subtract(const Duration(days: 31)),
        ),
      ];
      final stamps = {
        's:ok': 'a',
        's:ended': 'a',
        's:changed': 'a',
        'd:ok': 'a',
        'd:changed': 'a',
      };
      expect(staleNeedSnoozes(now: start, snoozes: rows, stamps: stamps), {
        's:ended',
        's:changed',
        's:gone',
        'd:changed',
        'd:gone-old',
      });
    },
  );

  group('NeedSnoozeActions', () {
    late AppDatabase db;
    late NeedSnoozesRepo repo;
    late DateTime now;
    late NeedSnoozeActions actions;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = NeedSnoozesRepo(db);
      now = start;
      actions = NeedSnoozeActions(repo, clock: () => now);
    });
    tearDown(() => db.close());

    test(
      'each snooze option is stored with the stamp and the snapshot',
      () async {
        final q = item('questions:9');
        await actions.snooze(q, NeedSnoozeOption.hour);
        var r = (await repo.byKey(q.key))!;
        expect(
          (r.until, r.mode, r.stamp, r.ref, r.title, r.workspaceId),
          (
            start.add(const Duration(hours: 1)),
            'hour',
            'a',
            'SPEC-009',
            'Atalhos de teclado',
            1,
          ),
        );
        await actions.snooze(q, NeedSnoozeOption.tomorrow);
        r = (await repo.byKey(q.key))!;
        expect((r.until, r.mode), (DateTime(2026, 12, 13, 9), 'tomorrow'));
        await actions.snooze(q, NeedSnoozeOption.change);
        r = (await repo.byKey(q.key))!;
        expect((r.until, r.mode), (null, 'change'));
        expect(await repo.all(), hasLength(1));
      },
    );

    test('band 1: "amanhã" is cut to one hour', () async {
      final a = item('approval:x', kind: NeedKind.approval);
      await actions.snooze(a, NeedSnoozeOption.tomorrow);
      expect(
        (await repo.byKey(a.key))!.until,
        start.add(const Duration(hours: 1)),
      );
    });

    test('dismiss: refused in the bands 1 and 2, stored in 3 and 4', () async {
      for (final k in [NeedKind.approval, NeedKind.pr]) {
        await expectLater(
          actions.dismiss(item('${k.prefix}:1', kind: k)),
          throwsA(isA<NeedNotDismissible>()),
        );
      }
      expect(await repo.all(), isEmpty);
      await actions.dismiss(item('bug:1:fp', kind: NeedKind.bug));
      await actions.dismiss(
        item('debt:7', kind: NeedKind.debtSuggestion),
        reason: 'a sugestão foi recusada em Débitos e decisões',
      );
      final d = (await repo.byKey('debt:7'))!;
      expect(
        (d.dismissedAt, d.reason, d.until),
        (start, 'a sugestão foi recusada em Débitos e decisões', null),
      );
    });

    test('bring back, undo a dismissal and undo the last action', () async {
      final q = item('questions:9');
      await actions.snooze(q, NeedSnoozeOption.change);
      // Undoing a dismissal does not end a snooze, and vice versa.
      await actions.undoDismiss(q.key);
      expect(await repo.byKey(q.key), isNotNull);
      await actions.bringBack(q.key);
      expect(await repo.byKey(q.key), isNull);

      final b = item('bug:1:fp', kind: NeedKind.bug);
      await actions.dismiss(b);
      await actions.bringBack(b.key);
      expect(await repo.byKey(b.key), isNotNull);
      await actions.undoDismiss(b.key);
      expect(await repo.byKey(b.key), isNull);

      // `U` puts back what was there before.
      final first = await actions.snooze(q, NeedSnoozeOption.hour);
      expect(first.previous, isNull);
      now = start.add(const Duration(minutes: 5));
      final second = await actions.dismiss(q);
      expect(second.previous?.mode, 'hour');
      await actions.undo(second);
      final back = (await repo.byKey(q.key))!;
      expect((back.dismissedAt, back.mode), (null, 'hour'));
      await actions.undo(first);
      expect(await repo.byKey(q.key), isNull);
    });

    test('cleanUp removes what no longer holds anything', () async {
      final q = item('questions:9');
      final gone = item('questions:10');
      await actions.snooze(q, NeedSnoozeOption.hour);
      await actions.snooze(gone, NeedSnoozeOption.change);
      await actions.dismiss(item('debt:7', kind: NeedKind.debtSuggestion));
      expect(await actions.cleanUp([q]), 1);
      now = start.add(const Duration(hours: 2));
      expect(await actions.cleanUp([q]), 1);
      expect((await repo.all()).map((r) => r.needKey), ['debt:7']);
      now = start.add(const Duration(days: 31));
      expect(await actions.cleanUp(const []), 1);
      expect(await repo.all(), isEmpty);
    });
  });

  group('providers', () {
    test('the box hides the snoozed and the dismissed; a change brings '
        'them back', () async {
      var items = [
        item('questions:9'),
        item('debt:7', kind: NeedKind.debtSuggestion),
        item('pr:1:41', kind: NeedKind.pr),
      ];
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          needClockProvider.overrideWithValue(() => start),
          needsMeAllProvider.overrideWith((ref) => items),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final sub = c.listen(needsMeProvider, (_, _) {});
      final actions = c.read(needSnoozeActionsProvider);
      await actions.snooze(items[0], NeedSnoozeOption.change);
      await actions.dismiss(items[1]);
      await pumpEventQueue();
      expect(sub.read().map((i) => i.key), ['pr:1:41']);
      expect(c.read(needSnoozedProvider).map((s) => s.key), ['questions:9']);
      expect(c.read(needDismissedProvider).map((s) => s.key), ['debt:7']);
      expect(c.read(needsMeCountsProvider).total, 1);

      // A new comment changes the stamp of the question: it comes back.
      items = [item('questions:9', stamp: 'b'), items[1], items[2]];
      c.invalidate(needsMeAllProvider);
      expect(sub.read().map((i) => i.key), ['questions:9', 'pr:1:41']);
      expect(c.read(needSnoozedProvider), isEmpty);
    });

    test('E2E M6: adiar e dispensar pela tela escondem na hora, antes de a '
        'tabela responder; U traz de volta', () async {
      final items = [
        item('decision:1:DP-01', kind: NeedKind.decision, stamp: 'linha 1'),
        item('pr:1:41', kind: NeedKind.pr),
      ];
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          needClockProvider.overrideWithValue(() => start),
          needsMeAllProvider.overrideWith((ref) => items),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final sub = c.listen(needsMeProvider, (_, _) {});
      // An older snooze of the same key, of another stamp (it came back by
      // a change of the file).
      await c
          .read(needSnoozeActionsProvider)
          .snooze(
            item('decision:1:DP-01', kind: NeedKind.decision, stamp: 'linha 0'),
            NeedSnoozeOption.change,
          );
      await pumpEventQueue();
      expect(sub.read().map((i) => i.key), ['decision:1:DP-01', 'pr:1:41']);
      // Not awaited: the item leaves in the same frame.
      final done = snoozeNeed(c.read, items[0], NeedSnoozeOption.change);
      expect(sub.read().map((i) => i.key), ['pr:1:41']);
      await done;
      await pumpEventQueue();
      expect(sub.read().map((i) => i.key), ['pr:1:41']);
      // The table holds it now: the screen's mark is gone.
      expect(c.read(needPendingHiddenProvider), isEmpty);
      expect(await undoLastNeed(c.read), isTrue);
      await pumpEventQueue();
      expect(sub.read().map((i) => i.key), ['decision:1:DP-01', 'pr:1:41']);
    });

    test('the timer brings a snoozed item back on time', () {
      fakeAsync((async) {
        final items = [item('questions:9')];
        DateTime clock() => start.add(async.elapsed);
        final c = ProviderContainer(
          overrides: [
            needClockProvider.overrideWithValue(clock),
            needSnoozeJanitorProvider.overrideWith(_IdleJanitor.new),
            needsMeAllProvider.overrideWith((ref) => items),
            needSnoozeRowsProvider.overrideWith(
              (ref) => Stream.value([
                row('questions:9', until: start.add(const Duration(hours: 1))),
              ]),
            ),
          ],
        );
        final sub = c.listen(needsMeProvider, (_, _) {});
        async.flushMicrotasks();
        expect(sub.read(), isEmpty);
        async.elapse(const Duration(minutes: 59));
        expect(sub.read(), isEmpty);
        async.elapse(const Duration(minutes: 1));
        expect(sub.read().map((i) => i.key), ['questions:9']);
        c.dispose();
        async.flushTimers();
      });
    });
  });
}

/// No cleanup in the timer test (it would open the real database).
class _IdleJanitor extends NeedSnoozeJanitor {
  @override
  int build() => 0;
}
