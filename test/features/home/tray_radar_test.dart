import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/tray_service.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/home/home_inbox.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/home/tray_radar.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/features/prompt/conversation_manager.dart';
import 'package:promptorium/features/review/review_service.dart'
    show selectedReviewProvider;
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/ui/shell/navigation.dart';

import '../../helpers/test_db.dart';

/// An item of the box (SPEC-123): the radar reads the box, in its order.
NeedItem need(
  NeedKind kind,
  String ref, {
  String title = 'Título',
  int workspace = 1,
  String name = 'promptorium',
  String? session,
  int? conversation,
  int minute = 0,
  AlertKind alert = AlertKind.approval,
}) => NeedItem(
  key: '${kind.name}:$ref:$workspace',
  kind: kind,
  workspaceId: workspace,
  workspaceName: name,
  ref: ref,
  title: title,
  reason: '',
  since: DateTime(2026, 11, 6, 12, minute),
  target: AlertTarget(
    workspaceId: workspace,
    kind: alert,
    sessionId: session,
    conversationId: conversation,
  ),
  sessionId: session,
  conversationId: conversation,
);

RadarWorkspace ws(
  int id, {
  String name = 'promptorium',
  List<RadarSession> running = const [],
}) => RadarWorkspace(id: id, name: name, running: running);

TrayRadar radarOf(List<NeedItem> needs, {List<RadarWorkspace>? workspaces}) =>
    buildTrayRadar(workspaces ?? [ws(1)], needs: sortNeeds(needs));

InboxItem item(InboxKind kind, String ref, {String? session}) => InboxItem(
  kind: kind,
  ref: ref,
  title: 'Título',
  detail: '',
  at: DateTime(2026, 11, 6, 12),
  sessionId: session,
);

RadarSession run(String id, {int minute = 0}) => RadarSession(
  id: id,
  ref: 'SPEC-001 · R1',
  title: 'Sessão $id',
  startedAt: DateTime(2026, 11, 6, 12, minute),
);

List<String> labels(TrayRadar radar) => [
  for (final row in radar.status.rows)
    if (!row.isSeparator) row.label,
];

void main() {
  group('R1: estado do ícone (SPEC-123 R14)', () {
    TrayState stateOf(List<NeedItem> items, {bool running = false}) => radarOf(
      items,
      workspaces: [
        ws(1, running: running ? [run('s')] : const []),
      ],
    ).status.state;

    test('sem nada: Parado', () {
      expect(stateOf(const []), TrayState.idle);
    });

    test('sessão rodando: Trabalhando', () {
      expect(stateOf(const [], running: true), TrayState.working);
    });

    test('faixa 2 (PR com problema) vence Trabalhando', () {
      expect(
        stateOf([need(NeedKind.pr, 'PR')], running: true),
        TrayState.problem,
      );
    });

    test('faixa 1 vence a faixa 2', () {
      final pr = need(NeedKind.pr, 'PR');
      expect(stateOf([pr, need(NeedKind.approval, 'A')]), TrayState.attention);
      expect(stateOf([pr, need(NeedKind.step, 'B')]), TrayState.attention);
    });

    test('faixas 3 e 4 não mudam o ícone nem entram no menu, mas contam', () {
      final radar = radarOf([
        need(NeedKind.review, 'SPEC-039', title: 'Revisar'),
        need(NeedKind.decision, 'DP-01', title: 'Decidir'),
      ]);
      expect(radar.status.state, TrayState.idle);
      expect(labels(radar), ['2 em Para você']);
    });

    test('interrompida é faixa 2: muda o ícone e entra no menu', () {
      final radar = radarOf([need(NeedKind.interrupted, 'SPEC-038')]);
      expect(radar.status.state, TrayState.problem);
      expect(labels(radar), [
        '1 em Para você',
        'Para você',
        'SPEC-038 · Título',
      ]);
    });

    test('sessão ociosa ou esperando aprovação não está rodando', () {
      expect(isRadarRunning(null), isFalse);
      expect(isRadarRunning(const LiveSession()), isFalse);
      expect(isRadarRunning(LiveSession(busySince: DateTime(2026))), isTrue);
    });

    test('os quatro ícones estão no projeto', () {
      for (final state in TrayState.values) {
        expect(File(state.asset).existsSync(), isTrue, reason: state.asset);
      }
    });
  });

  group('R3: vários workspaces', () {
    test('item de outro workspace muda o ícone e entra no menu', () {
      final radar = radarOf(
        [need(NeedKind.approval, 'SPEC-012', workspace: 2, name: 'loja')],
        workspaces: [
          ws(1),
          ws(2, name: 'loja'),
        ],
      );
      expect(radar.status.state, TrayState.attention);
      expect(radar.alerts.values.single.workspaceId, 2);
    });

    test('PR observado fica só no workspace da sessão dele (Ao voltar)', () {
      final groups = [
        InboxGroup(InboxKind.prProblem, [
          item(InboxKind.prProblem, 'A', session: 'minha'),
          item(InboxKind.prProblem, 'B', session: 'outra'),
        ]),
        InboxGroup(InboxKind.review, [item(InboxKind.review, 'C')]),
      ];
      final out = radarInbox(groups, {'minha'});
      expect(out.first.items.map((i) => i.ref), ['A']);
      expect(out.last.items.map((i) => i.ref), ['C']);
    });

    test('com itens de dois workspaces o rótulo traz o nome', () {
      final radar = radarOf(
        [
          need(NeedKind.approval, 'A', session: 's1'),
          need(
            NeedKind.approval,
            'B',
            session: 's2',
            workspace: 2,
            name: 'loja',
          ),
        ],
        workspaces: [
          ws(1),
          ws(2, name: 'loja'),
        ],
      );
      expect(labels(radar), contains('promptorium · A · Título'));
      expect(labels(radar), contains('loja · B · Título'));
    });

    test('com um workspace só o rótulo não traz o nome', () {
      final radar = radarOf(
        [need(NeedKind.approval, 'A')],
        workspaces: [
          ws(1),
          ws(2, name: 'loja'),
        ],
      );
      expect(labels(radar), contains('A · Título'));
    });
  });

  group('R4: tooltip', () {
    test('só números: rodando e o total da caixa', () {
      expect(
        radarSummary(running: 2, waiting: 3),
        '2 rodando · 3 em Para você',
      );
      expect(radarSummary(running: 0, waiting: 1), '1 em Para você');
      expect(radarSummary(running: 1, waiting: 0), '1 rodando');
    });

    test('sem nada para contar é Promptorium', () {
      final status = radarOf(const []).status;
      expect(status.tooltip, 'Promptorium');
      expect(status.rows, isEmpty);
    });

    test('não traz títulos', () {
      final status = radarOf([need(NeedKind.approval, 'A', title: 'Segredo')])
          .status;
      expect(status.tooltip, 'Promptorium · 1 em Para você');
      expect(status.tooltip, isNot(contains('Segredo')));
    });
  });

  group('R5: menu', () {
    test('resumo, Para você e rodando, nessa ordem', () {
      final radar = radarOf(
        [need(NeedKind.pr, 'R'), need(NeedKind.approval, 'A')],
        workspaces: [
          ws(1, running: [run('s')]),
        ],
      );
      expect(labels(radar), [
        '1 rodando · 2 em Para você',
        'Para você',
        'A · Título',
        'R · Título',
        'Rodando',
        'SPEC-001 · R1 · Sessão s',
      ]);
      final rows = radar.status.rows;
      expect(rows.first.id, isNull);
      expect(rows[1].isSeparator, isTrue);
      expect(rows[2].id, isNull);
      expect(rows[3].id, isNotNull);
    });

    test('na ordem da caixa: o que espera há mais tempo vem antes', () {
      final radar = radarOf([
        need(NeedKind.approval, 'novo', session: 'b', minute: 9),
        need(NeedKind.approval, 'velho', session: 'a', minute: 1),
      ]);
      expect(labels(radar)[2], startsWith('velho'));
    });

    test('passando dos limites vira a linha Mais N', () {
      final radar = radarOf(
        [
          for (var i = 0; i < 10; i++)
            need(NeedKind.approval, 'A$i', session: 's$i'),
          need(NeedKind.review, 'R'),
        ],
        workspaces: [
          ws(1, running: [for (var i = 0; i < 5; i++) run('r$i')]),
        ],
      );
      final all = labels(radar);
      expect(all.first, '5 rodando · 11 em Para você');
      expect(all.where((l) => l.startsWith('A')), hasLength(6));
      expect(all.where((l) => l.startsWith('SPEC-001')), hasLength(3));
      // Only the bands 1 and 2 are in the menu: 10 - 6.
      expect(all, containsAll(['Mais 4 em Início', 'Mais 2 em Sessões']));
    });

    test('Mais N abre o workspace do primeiro item oculto', () {
      final radar = radarOf(
        [
          for (var i = 0; i < 6; i++)
            need(NeedKind.approval, 'A$i', session: 'a$i', minute: 1),
          need(
            NeedKind.approval,
            'B',
            session: 'b',
            minute: 30,
            workspace: 2,
            name: 'loja',
          ),
        ],
        workspaces: [
          ws(1),
          ws(2, name: 'loja'),
        ],
      );
      expect(
        radar.targets['more:inbox'],
        const RadarTarget(workspaceId: 2, section: AppSection.home),
      );
    });

    test('corta em 48 caracteres com reticências', () {
      final label = radarLabel('SPEC-041 · R3', 'x' * 60, workspace: 'loja');
      expect(label.runes, hasLength(radarLabelLimit));
      expect(label, endsWith('…'));
      final exact = radarLabel('', 'y' * radarLabelLimit);
      expect(exact, 'y' * radarLabelLimit);
    });

    test('referência igual ao título não se repete', () {
      expect(radarLabel('Sessão', 'Sessão'), 'Sessão');
      expect(radarLabel('', 'Sessão'), 'Sessão');
    });
  });

  group('R6/R7: destinos', () {
    late ProviderContainer container;

    ProviderContainer radarWith(
      List<NeedItem> needs, {
      List<RadarWorkspace>? workspaces,
    }) {
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          trayRadarProvider.overrideWithValue(
            radarOf(needs, workspaces: workspaces),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    String idOf(String label) => container
        .read(trayRadarProvider)
        .status
        .rows
        .firstWhere((r) => r.label == label)
        .id!;

    int? activeWorkspace() => int.tryParse(
      container.read(appSettingsProvider)['workspace.active'] ?? '',
    );

    test('aprovação de sessão abre a sessão, no workspace dela', () async {
      container = radarWith(
        [need(NeedKind.approval, 'A', session: 's1', workspace: 7)],
        workspaces: [ws(7)],
      );
      await openRadarItem(container, idOf('A · Título'));
      expect(activeWorkspace(), 7);
      expect(container.read(selectedSessionProvider), 's1');
      expect(container.read(navigationProvider), AppSection.sessions);
    });

    test('aprovação de conversa abre a conversa no Prompt', () async {
      container = radarWith([
        need(NeedKind.approval, 'Prompt', conversation: 9),
      ]);
      await openRadarItem(container, idOf('Prompt · Título'));
      expect(container.read(selectedConversationProvider), 9);
      expect(container.read(navigationProvider), AppSection.prompt);
    });

    test('PR abre o item em Review', () async {
      container = radarWith([
        need(NeedKind.pr, 'R', session: 's1', alert: AlertKind.pr),
      ]);
      await openRadarItem(container, idOf('R · Título'));
      expect(container.read(selectedReviewProvider), 's1');
      expect(container.read(navigationProvider), AppSection.review);
    });

    test('interrompida abre a sessão sem retomar', () async {
      container = radarWith([
        need(
          NeedKind.interrupted,
          'I',
          session: 's1',
          alert: AlertKind.interrupted,
        ),
      ]);
      await openRadarItem(container, idOf('I · Título'));
      expect(container.read(selectedSessionProvider), 's1');
      expect(container.read(navigationProvider), AppSection.sessions);
      expect(container.read(sessionManagerProvider).live, isEmpty);
    });

    test('sessão rodando abre a sessão', () async {
      container = radarWith(
        const [],
        workspaces: [
          ws(1, running: [run('s1')]),
        ],
      );
      await openRadarItem(container, 'running:s1');
      expect(container.read(selectedSessionProvider), 's1');
      expect(container.read(navigationProvider), AppSection.sessions);
    });

    test('item que saiu do radar abre Início', () async {
      container = radarWith(const []);
      container.read(navigationProvider.notifier).go(AppSection.review);
      await openRadarItem(container, 'need:approval:s1:r1');
      expect(container.read(navigationProvider), AppSection.home);
    });

    test('abrir uma aprovação não responde nada', () async {
      container = radarWith([need(NeedKind.approval, 'A', session: 's1')]);
      await openRadarItem(container, idOf('A · Título'));
      expect(container.read(sessionManagerProvider).approvals, isEmpty);
    });
  });
}
