import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../ui/shell/notification_center.dart'
    show recentNotificationsProvider;
import '../../ui/theme/tokens.dart';
import '../board/autopilot.dart';
import '../board/board_screen.dart' show openSession;
import '../board/widgets/card_extras.dart' show LiveToolLine;
import '../project/project_config.dart';
import '../sessions/session_manager.dart';
import '../sessions/widgets/session_style.dart';
import 'need_actions.dart';
import 'needs_me.dart';
import 'widgets/need_detail.dart';
import 'widgets/needs_me_list.dart';

/// Início · the box "Para você" (SPEC-123 R6, D5, D10; canvas 1–8): the
/// list of every workspace (or only this one), the detail of the selected
/// item and "Agora" (running sessions, Autopilot, the day's numbers and the
/// last notices), which follows the same scope.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  /// The selected row: the snooze menu opens next to it.
  final _rowKey = GlobalKey(debugLabel: 'need-selected-row');

  @override
  Widget build(BuildContext context) {
    final ws = ref.watch(activeWorkspaceProvider);
    if (ws == null) {
      return const Center(
        child: Text(
          'Selecione um workspace na barra de título.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }
    final tab = ref.watch(needTabProvider);
    final selected = selectedNeedOf(
      ref.watch(needsMeShownProvider),
      ref.watch(needSelectionProvider),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: NeedsMeKeys(
            rowKey: _rowKey,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: NeedsMeColumn(rowKey: _rowKey, workspacePath: ws.path),
                ),
                if (tab == NeedTab.open && selected != null)
                  Container(
                    width: 352,
                    decoration: const BoxDecoration(
                      border: Border(left: BorderSide(color: AppColors.border)),
                    ),
                    child: NeedDetail(item: selected, rowKey: _rowKey),
                  ),
              ],
            ),
          ),
        ),
        Container(
          width: 264,
          decoration: const BoxDecoration(
            color: AppColors.panel,
            border: Border(left: BorderSide(color: AppColors.border)),
          ),
          child: _NowPanel(workspace: ws),
        ),
      ],
    );
  }
}

/// Right column: running sessions, Autopilot, today and the last notices.
class _NowPanel extends ConsumerWidget {
  const _NowPanel({required this.workspace});

  final Workspace workspace;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ws = workspace;
    final manager = ref.watch(sessionManagerProvider);
    // D10: "Agora" follows the scope of the box.
    final only = ref.watch(needScopeProvider) == NeedScope.active;
    final workspaces = only
        ? [ws]
        : ref.watch(workspacesProvider).value ?? [ws];
    final names = {for (final w in workspaces) w.id: w.name};
    bool live(Session s) =>
        manager.isAlive(s.id) &&
        (s.status == SessionStatus.running ||
            s.status == SessionStatus.waitingApproval);
    final sessions = [
      for (final w in workspaces) ...?ref.watch(sessionsProvider(w.id)).value,
    ];
    final running = [
      for (final s in sessions)
        if (live(s)) s,
    ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final here = only
        ? running
        : [
            for (final s in running)
              if (s.workspaceId == ws.id) s,
          ];
    // Running in the other workspaces ("Fora deste workspace").
    var elsewhere = 0;
    if (only) {
      for (final w in ref.watch(workspacesProvider).value ?? const []) {
        if (w.id == ws.id) continue;
        for (final s in ref.watch(sessionsProvider(w.id)).value ?? const []) {
          if (live(s)) elsewhere++;
        }
      }
    }
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final today = sessions.where((s) => !s.startedAt.isBefore(day)).toList();
    final merges = sessions
        .where(
          (s) =>
              s.status == SessionStatus.merged &&
              s.endedAt != null &&
              !s.endedAt!.isBefore(day),
        )
        .length;
    final on = ref.watch(autopilotProvider).contains(ws.id);
    final config = ref.watch(projectConfigProvider(ws.path)).value;
    final parallel = config?.autopilot.parallel;
    final budget = config?.autopilot.dailyBudgetUsd;
    // SPEC-101 R14 (SPEC-097 R9): the Codex runs never add as \$0.00.
    // The budget of the Autopilot is this workspace's.
    final spent = formatRunsCost(
      today.where((s) => s.specId != null && s.workspaceId == ws.id),
    );
    final schedule = AutopilotSchedule.decode(
      ref.watch(
        appSettingsProvider.select((m) => m[AutopilotSchedule.key(ws.id)]),
      ),
    );
    final ids = {for (final s in sessions) s.id};
    final notices = [
      for (final n
          in ref.watch(recentNotificationsProvider).value ??
              const <AppNotification>[])
        // A notice of a session of another workspace stays out of "só
        // este".
        if (!only || n.sessionId == null || ids.contains(n.sessionId)) n,
    ];

    return ListView(
      key: const ValueKey('home-now'),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
      children: [
        Row(
          children: [
            const Expanded(child: Text('AGORA', style: sectionTitleStyle)),
            if (only)
              Container(
                key: const ValueKey('home-now-scope'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: SessionColors.approvalBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: SessionColors.approvalBorder),
                ),
                child: Text(
                  'só ${ws.name}',
                  style: const TextStyle(fontSize: 11, color: AppColors.amber),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _title('Em execução', '· ${running.length}'),
        if (running.isEmpty)
          const Text(
            'Nenhuma sessão rodando.',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        for (final s in running) ...[
          InkWell(
            key: ValueKey('home-running-${s.id}'),
            borderRadius: BorderRadius.circular(8),
            onTap: () => openSession(ref, s.id),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Dot(
                        s.status == SessionStatus.waitingApproval
                            ? AppColors.amber
                            : AppColors.teal,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          sessionTitle(s),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        ),
                      ),
                      Text(
                        formatRunCost(
                          s.provider,
                          s.costUsd,
                          unavailable: 'indisp.',
                        ),
                        style: const TextStyle(
                          fontFamily: AppFonts.mono,
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  if (!only && names.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(left: 16, top: 2),
                      child: Text(
                        names[s.workspaceId] ?? '',
                        key: ValueKey('home-running-ws-${s.id}'),
                        style: const TextStyle(
                          fontFamily: AppFonts.mono,
                          fontSize: 11,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(left: 16, top: 2),
                    child: LiveToolLine(session: s, specCode: 'home-${s.id}'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 14),
        Container(
          key: const ValueKey('home-autopilot'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: on ? SessionColors.runningToolBg : AppColors.background,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: on ? SessionColors.runningToolBorder : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Dot(on ? AppColors.teal : AppColors.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      on ? 'Autopilot ligado' : 'Autopilot desligado',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  SmallButton(
                    key: const ValueKey('home-autopilot-toggle'),
                    label: on ? 'Pausar' : 'Ligar',
                    height: 26,
                    fontSize: 11,
                    background: Colors.transparent,
                    border: on
                        ? SessionColors.runningToolBorder
                        : AppColors.border,
                    onTap: () => on
                        ? ref.read(autopilotProvider.notifier).stop(ws.id)
                        : ref.read(autopilotProvider.notifier).start(ws.id),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _kv(
                'Em paralelo',
                parallel == null
                    ? '${here.length}'
                    : '${here.length} de $parallel',
              ),
              if (only) _kv('Fora deste workspace', '$elsewhere'),
              _kv(
                only ? 'Gasto aqui hoje' : 'Orçamento do dia',
                budget == null || only
                    ? spent
                    : '$spent / ${formatCost(budget)}',
              ),
              _kv('Agendado', schedule?.label ?? '—'),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _title('Hoje', ''),
        Row(
          children: [
            // SPEC-097 decision 5: a Codex run never adds as "\$0.00".
            _stat('Custo', formatRunsCost(today)),
            const SizedBox(width: 8),
            _stat('Sessões', '${today.length}'),
            const SizedBox(width: 8),
            _stat('Merges', '$merges'),
          ],
        ),
        const SizedBox(height: 18),
        _title('Últimos avisos', ''),
        if (notices.isEmpty)
          const Text(
            'Nenhum aviso ainda.',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        for (final n in notices.take(5))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatClock(n.createdAt),
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    n.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _title(String text, String count) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Text(text.toUpperCase(), style: sectionTitleStyle),
        if (count.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(
            count,
            style: const TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    ),
  );

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            k,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        Text(
          v,
          style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
        ),
      ],
    ),
  );

  Widget _stat(String label, String value) => Expanded(
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}
