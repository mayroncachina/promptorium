import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/activities/activities_state.dart'
    show activitiesProvider;
import 'package:promptorium/features/activities/activity.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/automations/automations_backend.dart';
import 'package:promptorium/features/home/need_readers.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/home/tray_radar.dart';
import 'package:promptorium/features/notifications/agent_alerts.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/ui/shell/navigation.dart';

import '../../helpers/test_db.dart';
import '../activities/activities_screen_test.dart' show act;
import '../automations/automation_fixture.dart';

/// SPEC-123 T4 · The reading points of the box (R13–R16): the menu, the
/// tray, the Atividades and the notifications count from the registry.

final _ws1 = Workspace(
  id: 1,
  path: '/r/loja',
  name: 'loja',
  createdAt: DateTime(2026),
);

/// The sources: three agents stopped waiting (two workspaces), a stuck
/// "Corrigir CI" and one activity that needs nothing.
final _activities = [
  act(
    'session:a',
    pose: ActivityPose.wave,
    needsYou: true,
    sessionId: 'a',
    title: 'SPEC-001 · Login',
  ),
  act(
    'session:c',
    pose: ActivityPose.wave,
    needsYou: true,
    sessionId: 'c',
    title: 'SPEC-003 · Busca',
  ),
  act(
    'ci:7',
    kind: ActivityKind.ciFix,
    pose: ActivityPose.wave,
    needsYou: true,
    error: true,
    seed: null,
    title: 'PR #7 · CI',
  ),
  act(
    'session:b',
    ws: 2,
    wsName: 'blog',
    pose: ActivityPose.wave,
    needsYou: true,
    sessionId: 'b',
    title: 'SPEC-002 · Feed',
  ),
  act('session:d', sessionId: 'd', title: 'SPEC-004 · Rodando'),
];

/// The registry of [_activities], snoozed included.
List<NeedItem> _registry() => buildNeedsMe(
  const [
    NeedsMeWorkspace(id: 1, name: 'loja'),
    NeedsMeWorkspace(id: 2, name: 'blog'),
  ],
  NeedsMeLive(activities: _activities),
  now: DateTime(2026, 12, 12, 16),
);

class _Hidden extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void set(Set<String> keys) => state = keys;
}

final _hiddenProvider = NotifierProvider<_Hidden, Set<String>>(_Hidden.new);

ProviderContainer _container() {
  final c = ProviderContainer(
    overrides: [
      databaseOverride(memoryDatabase()),
      activeWorkspaceProvider.overrideWithValue(_ws1),
      activitiesProvider.overrideWith((ref) => _activities),
      needsMeAllProvider.overrideWith((ref) => _registry()),
      needHiddenKeysProvider.overrideWith((ref) => ref.watch(_hiddenProvider)),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// `6` of `Promptorium · 3 rodando · 6 em Para você`.
int _tooltipCount(TrayRadar radar) {
  final m = RegExp(r'(\d+) em Para você').firstMatch(radar.status.tooltip);
  return m == null ? 0 : int.parse(m.group(1)!);
}

void main() {
  group('SPEC-120 · pedidos das regras em "Para você"', () {
    // Valid for 24 h from now (the fixture's date is fixed).
    final req = AutomationRequest(
      id: fixtureRequest.id,
      workspaceId: fixtureWs.id,
      ruleId: fixtureRequest.ruleId,
      ruleName: fixtureRequest.ruleName,
      action: fixtureRequest.action,
      groupKey: fixtureRequest.groupKey,
      target: fixtureRequest.target,
      createdAt: DateTime.now(),
      expiresAt: DateTime.now().add(const Duration(hours: 24)),
    );
    ProviderContainer container(Set<String> hidden) {
      final view = fixtureView(requests: false);
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          needReadsAutomationsProvider.overrideWithValue(true),
          automationAllViewsProvider.overrideWith(
            (ref) async => [
              (
                fixtureWs,
                AutomationsView(
                  statuses: view.statuses,
                  lastRuns: view.lastRuns,
                  spentToday: view.spentToday,
                  requests: [req],
                  waiting: const [],
                  legacy: const [],
                  quotaUsed: view.quotaUsed,
                  origins: view.origins,
                ),
              ),
            ],
          ),
          needHiddenKeysProvider.overrideWithValue(hidden),
          activitiesForYouProvider.overrideWithValue({'session:a'}),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('o pedido soma no contador da aba e do menu', () async {
      final c = container(const {});
      c.listen(activitiesForYouCountProvider, (_, _) {});
      await c.read(automationAllViewsProvider.future);
      expect(c.read(activitiesForYouRequestsProvider), {
        'automation:${fixtureWs.id}:${req.id}',
      });
      expect(c.read(activitiesForYouCountProvider), 2);
    });

    test('pedido adiado na caixa sai da contagem', () async {
      final c = container({'automation:${fixtureWs.id}:${req.id}'});
      c.listen(activitiesForYouCountProvider, (_, _) {});
      await c.read(automationAllViewsProvider.future);
      expect(c.read(activitiesForYouCountProvider), 1);
    });
  });

  group('R13–R15: o mesmo número em todo lugar', () {
    test('caixa, menu, bandeja e Atividades contam igual; adiar tira de '
        'todos', () {
      final c = _container();
      c.listen(trayRadarProvider, (_, _) {});

      ({int box, int home, int tray, int band1, int badge, int tab}) numbers() {
        final badges = c.read(navBadgesProvider);
        final forYou = c.read(activitiesForYouProvider);
        final counts = c.read(needsMeCountsProvider);
        return (
          box: counts.total,
          home: badges[AppSection.home] ?? 0,
          tray: _tooltipCount(c.read(trayRadarProvider)),
          band1: counts.ofBand(NeedBand.agent),
          badge: badges[AppSection.activities] ?? 0,
          tab: activityTabCounts(
            _activities,
            forYou: forYou,
          )[ActivityTab.forYou]!,
        );
      }

      var n = numbers();
      // Three agents stopped (band 1) and the stuck CI (band 2).
      expect(n.box, 4);
      expect(n.home, n.box);
      expect(n.tray, n.box);
      expect(n.band1, 3);
      expect(n.badge, n.band1);
      expect(n.tab, n.band1);
      expect(c.read(trayRadarProvider).status.state.name, 'attention');

      // Snoozing the agent of the blog silences every reader (D7).
      final blog = c
          .read(needsMeAllProvider)
          .firstWhere((i) => i.activityId == 'session:b');
      c.read(_hiddenProvider.notifier).set({blog.key});
      n = numbers();
      expect(n.box, 3);
      expect(n.home, 3);
      expect(n.tray, 3);
      expect(n.band1, 2);
      expect(n.badge, 2);
      expect(n.tab, 2);
      expect(
        c.read(trayRadarProvider).status.rows.map((r) => r.label),
        isNot(contains(contains('Feed'))),
      );
    });

    test('a bandeja lista as faixas 1 e 2 sob "Para você" e abre o item '
        'pelo destino da caixa', () {
      final c = _container();
      final radar = c.read(trayRadarProvider);
      final labels = [
        for (final r in radar.status.rows)
          if (!r.isSeparator) r.label,
      ];
      expect(labels.first, '4 em Para você');
      expect(labels[1], 'Para você');
      expect(labels.where((l) => l.contains('SPEC-')), hasLength(3));
      expect(labels, contains(contains('PR #7')));
      expect(radar.alerts, hasLength(4));
    });

    test('sem workspace aberto o menu não lê o registro', () {
      final c = ProviderContainer(
        overrides: [
          activeWorkspaceProvider.overrideWithValue(null),
          needsMeProvider.overrideWith(
            (ref) => throw StateError('registry read'),
          ),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(navBadgesProvider), isEmpty);
    });

    test('as telas de um workspace contam só os itens dele', () {
      NeedItem item(NeedKind kind, int ws, {String? s, int? conv}) => NeedItem(
        key: '${kind.name}:$ws:${s ?? conv}',
        kind: kind,
        workspaceId: ws,
        workspaceName: 'w$ws',
        ref: 'r',
        title: 't',
        reason: '',
        since: DateTime(2026),
        target: AlertTarget(workspaceId: ws, kind: AlertKind.approval),
        sessionId: s,
        conversationId: conv,
      );
      final box = [
        item(NeedKind.approval, 1, s: 's1'),
        item(NeedKind.approval, 2, s: 's2'),
        item(NeedKind.plan, 1, conv: 3),
        item(NeedKind.step, 1, s: 's4'),
        item(NeedKind.pr, 1, s: 's5'),
        item(NeedKind.review, 2, s: 's6'),
        item(NeedKind.bug, 1),
      ];
      expect(navBadgesOf(box, activeWorkspaceId: 1, forYou: 2), {
        AppSection.home: 7,
        AppSection.activities: 2,
        AppSection.tasks: 1,
        AppSection.sessions: 1,
        AppSection.prompt: 1,
        AppSection.review: 1,
      });
    });
  });

  group('R16: notificações', () {
    test('adiado ou dispensado não notifica; o resto continua', () {
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          activitiesProvider.overrideWith((ref) => const []),
          needsMeAllProvider.overrideWith((ref) => _registry()),
          needHiddenKeysProvider.overrideWith(
            (ref) => ref.watch(_hiddenProvider),
          ),
        ],
      );
      addTearDown(c.dispose);
      final all = c.read(needsMeAllProvider);
      final a = all.firstWhere((i) => i.activityId == 'session:a');
      final b = all.firstWhere((i) => i.activityId == 'session:b');
      expect(c.read(needHiddenAlertKeysProvider), isEmpty);

      c.read(_hiddenProvider.notifier).set({a.key, b.key});
      // The items of the Atividades carry no request key of their own: the
      // ones the sources give do (`session:<id>:<request>`).
      expect(
        hiddenAlertKeys(
          [
            for (final i in all)
              NeedItem(
                key: i.key,
                kind: i.kind,
                workspaceId: i.workspaceId,
                workspaceName: i.workspaceName,
                ref: i.ref,
                title: i.title,
                reason: i.reason,
                since: i.since,
                target: i.target,
                alertKey: '${i.activityId}:r1',
              ),
          ],
          {a.key, b.key},
        ),
        {'session:a:r1', 'session:b:r1'},
      );

      AgentRequest req(String key) => AgentRequest(
        key: key,
        seed: 'spec:1:SPEC-001',
        where: 'SPEC-001',
        what: 'quer executar',
        since: DateTime(2026),
        target: const AlertTarget(workspaceId: 1, kind: AlertKind.approval),
      );
      final pending = [req('session:a:r1'), req('session:c:r1')];
      expect(
        withoutHiddenRequests(pending, {'session:a:r1'}).map((r) => r.key),
        ['session:c:r1'],
      );
      expect(withoutHiddenRequests(pending, const {}), same(pending));
    });

    test('a etapa parada adiada sai de agentRequestsProvider', () {
      final step = act(
        'step:9:R2',
        pose: ActivityPose.wave,
        needsYou: true,
        specId: 9,
        status: 'R2 · verificação falhou',
      );
      final item = NeedItem(
        key: NeedKey.step(9, 'R2'),
        kind: NeedKind.step,
        workspaceId: 1,
        workspaceName: 'loja',
        ref: 'SPEC-075 · etapa 2',
        title: 'Botões',
        reason: 'Gate recusou a etapa',
        since: DateTime(2026),
        target: const AlertTarget(
          workspaceId: 1,
          kind: AlertKind.needsInput,
          specId: 9,
        ),
        specId: 9,
        activityId: 'step:9:R2',
        alertKey: 'step:9:R2',
      );
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          activitiesProvider.overrideWith((ref) => [step]),
          needsMeAllProvider.overrideWith((ref) => [item]),
          needHiddenKeysProvider.overrideWith(
            (ref) => ref.watch(_hiddenProvider),
          ),
        ],
      );
      addTearDown(c.dispose);
      c.listen(agentRequestsProvider, (_, _) {});
      expect(c.read(agentRequestsProvider).map((r) => r.key), ['step:9:R2']);
      c.read(_hiddenProvider.notifier).set({item.key});
      expect(c.read(agentRequestsProvider), isEmpty);
      // It comes back with the snooze.
      c.read(_hiddenProvider.notifier).set(const {});
      expect(c.read(agentRequestsProvider), hasLength(1));
    });
  });

  group('R17: card do Quadro', () {
    NeedItem item(String key, int spec, String reason) => NeedItem(
      key: key,
      kind: NeedKind.questions,
      workspaceId: 1,
      workspaceName: 'loja',
      ref: 'SPEC-009',
      title: 'Atalhos',
      reason: reason,
      since: DateTime(2026),
      target: const AlertTarget(workspaceId: 1, kind: AlertKind.questions),
      specId: spec,
    );

    test('o motivo vem do primeiro item da spec, com "Para você"; review '
        'fica com o texto do card', () {
      final all = [
        item('q:9', 9, '2 perguntas em aberto · na fila do Autopilot'),
        item('x:9', 9, 'outra coisa'),
        item('q:8', 8, 'de outra spec'),
      ];
      expect(
        needCardOf(9, all, const {}),
        const NeedCardInfo(
          reason: 'Para você · 2 perguntas em aberto',
          snoozed: false,
        ),
      );
      expect(needCardOf(7, all, const {}), isNull);
      final review = NeedItem(
        key: 'review:5',
        kind: NeedKind.review,
        workspaceId: 1,
        workspaceName: 'loja',
        ref: 'SPEC-005',
        title: 't',
        reason: 'Aguardando review',
        since: DateTime(2026),
        target: const AlertTarget(workspaceId: 1, kind: AlertKind.review),
        specId: 5,
      );
      expect(needCardOf(5, [review], const {})!.ownReason, isFalse);
      // One snoozed: the next one speaks for the card.
      expect(needCardOf(9, all, {'q:9'})!.reason, 'Para você · outra coisa');
      // All snoozed: the card says "adiado", with the first reason.
      expect(
        needCardOf(9, all, {'q:9', 'x:9'}),
        const NeedCardInfo(
          reason: 'Para você · 2 perguntas em aberto',
          snoozed: true,
        ),
      );
    });
  });
}
