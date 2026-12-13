// E2E B3 · SPEC-123 R16: the new items of the band 2 and the critical
// findings notify without a robot, once per item, with the rules against
// spam of SPEC-086.
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/notifications/agent_alerts.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/features/notifications/need_alerts.dart';
import 'package:promptorium/features/sessions/app_notifier.dart';

import '../../helpers/test_db.dart';

final t0 = DateTime(2026, 12, 13, 16);

NeedItem pr(int n, {String reason = 'CI falhou em test'}) => NeedItem(
  key: 'pr:1:$n',
  kind: NeedKind.pr,
  workspaceId: 1,
  workspaceName: 'calc123',
  ref: 'PR #$n',
  title: 'Divisão por zero',
  reason: reason,
  since: t0,
  target: const AlertTarget(workspaceId: 1, kind: AlertKind.pr),
);

NeedItem bug(String fp, BugSeverity severity) => NeedItem(
  key: 'bug:1:$fp',
  kind: NeedKind.bug,
  workspaceId: 1,
  workspaceName: 'calc123',
  ref: 'bug $fp',
  title: 'Divide por zero sem erro',
  reason: 'Bug finder · lib/calc.dart:12 · confiança alta',
  since: t0,
  boosted: severity == BugSeverity.critical,
  target: const AlertTarget(workspaceId: 1, kind: AlertKind.bug),
  finding: BugFinding(
    scanId: 1,
    fingerprint: fp,
    title: 'Divide por zero sem erro',
    focus: BugFocus.logic,
    file: 'lib/calc.dart',
    startLine: 12,
    endLine: 12,
    snippet: '',
    snippetStart: 12,
    whatHappens: '',
    howToReproduce: const [],
    severity: severity,
    confidence: BugConfidence.high,
    foundAt: t0,
  ),
);

NeedItem review(int n) => NeedItem(
  key: 'review:s$n',
  kind: NeedKind.review,
  workspaceId: 1,
  workspaceName: 'calc123',
  ref: 'SPEC-00$n',
  title: 'Review',
  reason: 'aguardando review',
  since: t0,
  target: const AlertTarget(workspaceId: 1, kind: AlertKind.review),
);

DateTime at(int s) => t0.add(Duration(seconds: s));

void main() {
  test(
    'o que notifica: faixa 2 e achado crítico; não o alto nem a faixa 3',
    () {
      expect(needNotifies(pr(25)), isTrue);
      expect(needNotifies(bug('a', BugSeverity.critical)), isTrue);
      expect(needNotifies(bug('b', BugSeverity.high)), isFalse);
      expect(needNotifies(review(1)), isFalse);
    },
  );

  group('planNeedAlerts', () {
    test('espera 3 s, notifica uma vez e fecha quando sai da caixa', () {
      var p = planNeedAlerts(
        const NeedAlertsMemory(),
        [pr(25)],
        at(0),
        windowActive: false,
      );
      expect(p.actions, isEmpty, reason: 'a espera de 3 s (SPEC-086 R11)');
      p = planNeedAlerts(p.memory, [pr(25)], at(3), windowActive: false);
      final show = p.actions.single as ShowNeedAlert;
      expect(needAlertTitle(show.item), 'PR #25 · CI falhou em test');
      expect(needAlertBody(show.item), 'Divisão por zero · calc123');
      p = planNeedAlerts(p.memory, [pr(25)], at(60), windowActive: false);
      expect(p.actions, isEmpty, reason: 'uma vez por item');
      // Snoozed (out of the box): the notification closes.
      p = planNeedAlerts(p.memory, const [], at(61), windowActive: false);
      expect(p.actions.single, isA<CloseNeedAlert>());
      // Back in the box: already notified, no second notice.
      p = planNeedAlerts(p.memory, [pr(25)], at(70), windowActive: false);
      p = planNeedAlerts(p.memory, [pr(25)], at(80), windowActive: false);
      expect(p.actions, isEmpty);
    });

    test('com a janela em frente nada sai e o item conta como visto', () {
      var p = planNeedAlerts(
        const NeedAlertsMemory(),
        [pr(25)],
        at(0),
        windowActive: true,
      );
      p = planNeedAlerts(p.memory, [pr(25)], at(10), windowActive: false);
      expect(p.actions, isEmpty);
      expect(p.memory.notified.keys, ['pr:1:25']);
    });

    test('a opção desligada não avisa', () {
      var p = planNeedAlerts(
        const NeedAlertsMemory(),
        [pr(25)],
        at(0),
        windowActive: false,
        settings: const AlertSettings(agents: false),
      );
      p = planNeedAlerts(
        p.memory,
        [pr(25)],
        at(10),
        windowActive: false,
        settings: const AlertSettings(agents: false),
      );
      expect(p.actions, isEmpty);
    });

    test('achado crítico sai com o texto do achado', () {
      var p = planNeedAlerts(
        const NeedAlertsMemory(),
        [bug('a', BugSeverity.critical), review(1)],
        at(0),
        windowActive: false,
      );
      p = planNeedAlerts(
        p.memory,
        [bug('a', BugSeverity.critical), review(1)],
        at(3),
        windowActive: false,
      );
      final show = p.actions.single as ShowNeedAlert;
      expect(needAlertTitle(show.item), 'Achado crítico · calc123');
      expect(
        needAlertBody(show.item),
        'Divide por zero sem erro — Bug finder · lib/calc.dart:12 · '
        'confiança alta',
      );
    });

    test('três ou mais de uma vez viram um resumo (SPEC-086 R10)', () {
      final box = [pr(1), pr(2), bug('a', BugSeverity.critical)];
      var p = planNeedAlerts(
        const NeedAlertsMemory(),
        box,
        at(0),
        windowActive: false,
      );
      p = planNeedAlerts(p.memory, box, at(3), windowActive: false);
      final s = p.actions.single as ShowNeedSummary;
      expect(needSummaryTitle(s), '3 novos em Para você');
      expect(needSummaryBody(s), 'PR #1, PR #2 e bug a');
      // All gone: the summary closes.
      p = planNeedAlerts(p.memory, const [], at(5), windowActive: false);
      expect(p.actions.single, isA<CloseNeedSummary>());
    });
  });

  group('NeedAlerts', () {
    late _Notifier notifier;
    late ProviderContainer c;
    late List<NeedItem> box;
    var now = t0;

    setUp(() async {
      notifier = _Notifier();
      box = [];
      now = t0;
      NeedAlerts.clock = () => now;
      c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          appNotifierProvider.overrideWithValue(notifier),
          needsMeProvider.overrideWith((ref) => box),
          alertSettingsProvider.overrideWithValue(const AlertSettings()),
        ],
      );
      c.read(windowActiveProvider.notifier).set(false);
      c.read(needAlertsProvider);
      await c.read(appSettingsProvider.notifier).load();
    });

    tearDown(() {
      c.dispose();
      NeedAlerts.clock = DateTime.now;
    });

    Future<void> tick(int seconds) async {
      now = at(seconds);
      c.invalidate(needsMeProvider);
      c.read(needAlertsProvider.notifier).tick();
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('o PR com CI vermelho com o app minimizado notifica sem robô, '
        'uma vez, e guarda que avisou', () async {
      box = [pr(25)];
      await tick(0);
      await tick(3);
      expect(notifier.shown.single.title, 'PR #25 · CI falhou em test');
      expect(notifier.shown.single.image, isNull);
      await tick(10);
      expect(notifier.shown, hasLength(1));
      // Remembered across reopening the app.
      expect(
        decodeNeedNotified(c.read(appSettingsProvider)[needAlertsNotifiedKey])
            .keys,
        ['pr:1:25'],
      );
      box = [];
      await tick(11);
      expect(notifier.closed, [1]);
    });
  });

  test('E2E 123b: reabrir o app não avisa de novo o PR que entra depois do '
      'início', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var box = <NeedItem>[];
    var now = t0;
    NeedAlerts.clock = () => now;
    addTearDown(() => NeedAlerts.clock = DateTime.now);

    Future<(ProviderContainer, _Notifier)> open() async {
      final notifier = _Notifier();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appNotifierProvider.overrideWithValue(notifier),
          needsMeProvider.overrideWith((ref) => box),
          alertSettingsProvider.overrideWithValue(const AlertSettings()),
        ],
      );
      // As main.dart: the alerts start before the splash loads the
      // settings; the window starts in front.
      c.read(needAlertsProvider);
      await pumpEventQueue();
      await c.read(appSettingsProvider.notifier).load();
      await pumpEventQueue();
      return (c, notifier);
    }

    Future<void> tick(ProviderContainer c, int seconds) async {
      now = at(seconds);
      c.invalidate(needsMeProvider);
      c.read(needAlertsProvider.notifier).tick();
      await pumpEventQueue();
    }

    // First run: a critical finding at the start, the PR later, minimized.
    var (c, n) = await open();
    box = [bug('a', BugSeverity.critical)];
    await tick(c, 0);
    c.read(windowActiveProvider.notifier).set(false);
    box = [bug('a', BugSeverity.critical), pr(28)];
    await tick(c, 1);
    await tick(c, 5);
    expect(n.shown.map((s) => s.title), ['PR #28 · CI falhou em test']);
    c.dispose();

    // Reopen: the finding is there at once; the PR only after the tick of
    // the babysitter, with the window minimized.
    box = [];
    (c, n) = await open();
    box = [bug('a', BugSeverity.critical)];
    await tick(c, 100);
    c.read(windowActiveProvider.notifier).set(false);
    await tick(c, 101);
    box = [bug('a', BugSeverity.critical), pr(28)];
    await tick(c, 102);
    await tick(c, 110);
    expect(n.shown, isEmpty);
    expect(
      decodeNeedNotified(c.read(appSettingsProvider)[needAlertsNotifiedKey])
          .keys,
      containsAll(['bug:1:a', 'pr:1:28']),
    );
    c.dispose();
  });
}

class _Shown {
  _Shown(this.title, this.body, this.image);
  final String title;
  final String body;
  final NotificationImage? image;
}

class _Notifier implements AppNotifier {
  final shown = <_Shown>[];
  final closed = <int>[];
  var _next = 1;

  @override
  Future<int?> show(
    String title,
    String body, {
    VoidCallback? onClick,
    NotificationImage? image,
    int? replaces,
    List<(String, String)> actions = const [clickAction],
    String? noActionsHint,
    String? category,
  }) async {
    shown.add(_Shown(title, body, image));
    return replaces ?? _next++;
  }

  @override
  Future<void> close(int id) async => closed.add(id);
}
