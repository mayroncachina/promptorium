import 'dart:io';

import '../../ui/providers/provider_logos.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/claude_args.dart' show ClaudePermissionMode;
import '../../data/providers.dart';
import '../../ui/theme/tokens.dart';
import '../../ui/widgets/app_toast.dart';
import '../context/context_panel_state.dart';
import '../context/widgets/context_hosts.dart';
import '../project/project_config.dart' show projectConfigProvider;
import 'handoff/continue_widgets.dart';
import 'new_session_dialog.dart';
import 'session_changes.dart';
import 'preview_reload.dart';
import 'replay/replay_view.dart';
import 'session_dev.dart';
import 'session_manager.dart';
import 'timeline_provider.dart';
import 'tool_expanded.dart';
import 'widgets/codex_hooks_chip.dart';
import 'widgets/composer.dart';
import 'widgets/dev_server_control.dart';
import 'widgets/diff_raw_views.dart';
import 'widgets/point_button.dart';
import 'widgets/preview_tab.dart';
import 'widgets/quota_switch_banner.dart';
import 'widgets/session_list_panel.dart';
import 'widgets/session_style.dart';
import 'widgets/session_terminal.dart';
import 'widgets/side_panel.dart';
import '../agents/codex_agent.dart' show sessionAgentLabel, sessionAgentRecord;
import 'widgets/timeline_view.dart';
import 'widgets/undo_dialog.dart';
import 'widgets/tool_expanded_view.dart';
import '../../core/process/platform_process.dart';

enum SessionTab { timeline, replay, terminal, diff, preview, raw }

/// Tab of one session's pane (kept per session: two panes side by side can
/// show different tabs; UX v2, U3).
class SessionTabController extends Notifier<SessionTab> {
  SessionTabController(this.sessionId);

  final String sessionId;

  @override
  SessionTab build() => SessionTab.timeline;

  void set(SessionTab t) => state = t;
}

final sessionTabProvider =
    NotifierProvider.family<SessionTabController, SessionTab, String>(
      SessionTabController.new,
    );

/// Session shown in the second pane ("Lado a lado"; null = one pane).
class SplitSessionController extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? id) => state = id;
}

final splitSessionProvider = NotifierProvider<SplitSessionController, String?>(
  SplitSessionController.new,
);

/// Sessions screen (docs/mockups/Main.dc.html): list · timeline · approvals
/// and details. Only inner panels scroll.
class SessionsScreen extends ConsumerWidget {
  const SessionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ws = ref.watch(activeWorkspaceProvider);
    final sessions = ws == null
        ? const <Session>[]
        : ref.watch(sessionsProvider(ws.id)).value ?? const <Session>[];
    final selectedId = ref.watch(selectedSessionProvider);
    Session? selected;
    for (final s in sessions) {
      if (s.id == selectedId) selected = s;
    }
    selected ??= sessions.isEmpty ? null : sessions.first;
    final splitId = ref.watch(splitSessionProvider);
    // SPEC-058: the expanded tool covers the list, the panes and the panel;
    // they stay mounted below, out of the Tab order.
    final expanded = ref.watch(
      toolExpandedProvider.select((s) => s?.open ?? false),
    );
    Session? second;
    for (final s in sessions) {
      if (s.id == splitId && s.id != selected?.id) second = s;
    }

    // SPEC-082: the replay takes the whole width (list and panel hidden).
    final replayFull =
        second == null &&
        selected != null &&
        ref.watch(sessionTabProvider(selected.id)) == SessionTab.replay &&
        replayAvailable(
          selected.status,
          alive: ref.watch(
            sessionManagerProvider.select((m) => m.isAlive(selected!.id)),
          ),
        );

    return LayoutBuilder(
      builder: (context, c) {
        final narrow = c.maxWidth < 1100;
        final left = narrow ? 240.0 : 280.0;
        final right = narrow ? 260.0 : 300.0;
        // SPEC-087 P1: the Contexto panel of the selected session.
        final ctxOpen =
            !replayFull &&
            second == null &&
            selected != null &&
            ref.watch(contextPanelOpenProvider(ContextPlace.sessions));
        final ctxWidth = (c.maxWidth * .40).clamp(380.0, 560.0);
        final layout = ColoredBox(
          color: AppColors.background,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!replayFull && !ctxOpen) ...[
                SizedBox(
                  width: left,
                  child: SessionListPanel(
                    sessions: sessions,
                    selectedId: selected?.id,
                    splitId: second?.id,
                  ),
                ),
                const VerticalDivider(width: 1),
              ],
              Expanded(
                child: selected == null
                    ? _Empty(hasWorkspace: ws != null)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!replayFull)
                            _PanesBar(
                              sessions: sessions,
                              selected: selected,
                              second: second,
                            ),
                          Expanded(
                            child: second == null
                                ? _SessionMain(
                                    key: ValueKey(
                                      'session-main-${selected.id}',
                                    ),
                                    session: selected,
                                  )
                                : Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Expanded(
                                        child: _SessionMain(
                                          key: ValueKey(
                                            'session-main-${selected.id}',
                                          ),
                                          session: selected,
                                          pane: 'A',
                                        ),
                                      ),
                                      const VerticalDivider(width: 1),
                                      Expanded(
                                        child: _SessionMain(
                                          key: ValueKey(
                                            'session-main-${second.id}',
                                          ),
                                          session: second,
                                          pane: 'B',
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ],
                      ),
              ),
              if (ctxOpen) ...[
                const VerticalDivider(width: 1),
                SizedBox(
                  width: ctxWidth,
                  child: ContextPanelHost(
                    target: SessionTarget(selected.id),
                    provider: selected.provider,
                    title: selected.title,
                  ),
                ),
              ] else if (!replayFull) ...[
                const VerticalDivider(width: 1),
                SizedBox(
                  width: right,
                  child: SessionSidePanel(session: selected),
                ),
              ],
            ],
          ),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            ExcludeFocus(
              excluding: expanded,
              child: ExcludeSemantics(excluding: expanded, child: layout),
            ),
            ToolExpandedOverlay(
              rootOf: (id) {
                for (final s in sessions) {
                  if (s.id == id) return s.worktreePath;
                }
                return null;
              },
            ),
          ],
        );
      },
    );
  }
}

/// "Uma · Lado a lado" above the panes (UX v2, U3). Side by side opens the
/// next session of the list in a second pane; Ctrl+\ does the same.
class _PanesBar extends ConsumerWidget {
  const _PanesBar({
    required this.sessions,
    required this.selected,
    required this.second,
  });

  final List<Session> sessions;
  final Session selected;
  final Session? second;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final split = second != null;
    Widget seg(String label, bool on, VoidCallback onTap, String keyName) =>
        InkWell(
          key: ValueKey('session-panes-$keyName'),
          onTap: onTap,
          child: Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            color: on ? AppColors.amberTint : Colors.transparent,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: on ? AppColors.amber : AppColors.textSecondary,
              ),
            ),
          ),
        );
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          const Text(
            'Visão',
            style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
          const SizedBox(width: 8),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              border: Border.all(color: AppColors.border),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                seg(
                  'Uma',
                  !split,
                  () => ref.read(splitSessionProvider.notifier).set(null),
                  'one',
                ),
                seg(
                  'Lado a lado',
                  split,
                  () => toggleSplit(ref, sessions, selected.id),
                  'split',
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              split
                  ? 'Clique numa sessão da lista para trocá-la no painel A · '
                        'Ctrl+\\ fecha'
                  : 'Ctrl+\\ divide · ⫿ na lista abre ao lado',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the next session of the list (after [selectedId]) in the second
/// pane, or closes the pane if it is open.
void toggleSplit(WidgetRef ref, List<Session> sessions, String selectedId) {
  final split = ref.read(splitSessionProvider.notifier);
  final open = ref.read(splitSessionProvider);
  // Open as the screen shows it: a stale id (the session selected in pane A,
  // or one of another workspace) counts as closed.
  if (open != null && open != selectedId && sessions.any((s) => s.id == open)) {
    return split.set(null);
  }
  final i = sessions.indexWhere((s) => s.id == selectedId);
  final next = [...sessions.skip(i + 1), ...sessions.take(i)].firstOrNull;
  if (next != null) split.set(next.id);
}

class _Empty extends StatelessWidget {
  const _Empty({required this.hasWorkspace});

  final bool hasWorkspace;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            hasWorkspace ? 'Nenhuma sessão ainda' : 'Nenhum workspace',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hasWorkspace
                ? 'Crie uma em "Nova sessão" (Ctrl+N).'
                : 'Selecione ou adicione um workspace na barra de título.',
            style: const TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
            ),
          ),
          if (hasWorkspace) ...[
            const SizedBox(height: 14),
            AmberButton(
              key: const ValueKey('empty-new-session'),
              label: 'Nova sessão',
              onTap: () => showNewSessionDialog(context),
            ),
          ],
        ],
      ),
    );
  }
}

class _SessionMain extends ConsumerWidget {
  const _SessionMain({super.key, required this.session, this.pane});

  final Session session;

  /// `A` / `B` when side by side (null = single pane).
  final String? pane;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dev = ref.watch(sessionDevProvider(session.id));
    var tab = ref.watch(sessionTabProvider(session.id));
    if (tab == SessionTab.preview && dev == null) tab = SessionTab.timeline;
    // SPEC-082 R1: the replay waits for the session to finish.
    final canReplay = replayAvailable(
      session.status,
      alive: ref.watch(
        sessionManagerProvider.select((m) => m.isAlive(session.id)),
      ),
    );
    if (tab == SessionTab.replay && !canReplay) tab = SessionTab.timeline;
    final changes = ref.watch(sessionChangesProvider(session.id)).value;
    final s = session;

    Widget tabButton(SessionTab t, String label, {bool enabled = true}) {
      final on = t == tab;
      return InkWell(
        key: ValueKey('session-tab-${t.name}'),
        onTap: enabled
            ? () => ref.read(sessionTabProvider(s.id).notifier).set(t)
            : null,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: on ? AppColors.amber : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: on ? FontWeight.w500 : FontWeight.w400,
              color: on
                  ? AppColors.text
                  : enabled
                  ? AppColors.textSecondary
                  : AppColors.textDisabled,
            ),
          ),
        ),
      );
    }

    final body = switch (tab) {
      SessionTab.timeline => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: TimelineView(
              sessionId: s.id,
              root: s.worktreePath,
              // SPEC-096 R3: the Codex speaks as the Codex.
              assistantName: providerBrandName(s.provider),
            ),
          ),
          // SPEC-099 R2: the quota ran out; the other agent has some.
          QuotaSwitchBanner(session: s),
          // SPEC-087 R2: the context meter (one per pane, its own window).
          ContextBar(target: SessionTarget(s.id)),
          SessionComposer(
            sessionId: s.id,
            provider: s.provider,
            permissionMode: s.permissionMode,
            root: s.worktreePath,
            onPointAnother: dev == null
                ? null
                : () => pointElement(ref, context, sessionId: s.id, dev: dev),
            onSentWithElements: dev == null
                ? null
                : () => watchPreviewReload(
                    ProviderScope.containerOf(context, listen: false),
                    s.id,
                    dev.worktree,
                  ),
            canSend: () =>
                ref.read(sessionTerminalsProvider.notifier).isRunning(s.id)
                ? 'Feche o terminal interativo desta sessão antes de enviar.'
                : null,
          ),
        ],
      ),
      SessionTab.replay => ReplayView(
        key: ValueKey('replay-${s.id}'),
        session: s,
        onOpenInTimeline: (step) {
          final tool = step.tool;
          if (tool != null) {
            ref.read(toolExpandedProvider.notifier).reveal(s.id, tool.id);
          }
          ref.read(sessionTabProvider(s.id).notifier).set(SessionTab.timeline);
        },
      ),
      SessionTab.terminal => SessionTerminalView(session: s),
      SessionTab.diff => SessionDiffView(
        sessionId: s.id,
        workspaceId: s.workspaceId,
        specId: s.specId,
      ),
      SessionTab.preview => PreviewTab(
        dev: dev!,
        sendToSession: (text) async {
          await ref.read(sessionManagerProvider.notifier).send(s.id, text);
          ref.read(sessionTabProvider(s.id).notifier).set(SessionTab.timeline);
        },
      ),
      SessionTab.raw => RawLogView(sessionId: s.id),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(session: s, pane: pane),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.border)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                tabButton(SessionTab.timeline, 'Timeline'),
                const SizedBox(width: 2),
                if (canReplay)
                  tabButton(SessionTab.replay, 'Replay')
                else
                  Tooltip(
                    key: const ValueKey('session-tab-replay-tip'),
                    message:
                        'O replay fica disponível quando a sessão terminar',
                    child: tabButton(
                      SessionTab.replay,
                      'Replay',
                      enabled: false,
                    ),
                  ),
                const SizedBox(width: 2),
                tabButton(SessionTab.terminal, 'Terminal'),
                const SizedBox(width: 2),
                tabButton(
                  SessionTab.diff,
                  changes == null ? 'Diff' : 'Diff · ${changes.count}',
                ),
                if (dev != null) ...[
                  const SizedBox(width: 2),
                  tabButton(SessionTab.preview, 'Preview'),
                ],
                const SizedBox(width: 2),
                tabButton(SessionTab.raw, 'Log bruto'),
              ],
            ),
          ),
        ),
        Expanded(child: body),
      ],
    );
  }
}

/// `PROMPTORIUM_PORT` of a spec session (`worktree.porta-base` + the
/// worktree index; null = no port) — "Abrir preview" (UX v2, U3).
final previewPortProvider = Provider.autoDispose.family<int?, String>((
  ref,
  sessionId,
) {
  final ws = ref.watch(activeWorkspaceProvider);
  if (ws == null) return null;
  final base = ref
      .watch(projectConfigProvider(ws.path))
      .value
      ?.worktree
      .basePort;
  if (base == null) return null;
  final session = (ref.watch(sessionsProvider(ws.id)).value ?? const [])
      .where((s) => s.id == sessionId)
      .firstOrNull;
  if (session?.specId == null) return null;
  final spec = (ref.watch(specsProvider(ws.id)).value ?? const [])
      .where((x) => x.id == session!.specId)
      .firstOrNull;
  return spec?.worktreeIndex == null ? null : base + spec!.worktreeIndex!;
});

/// Opens `http://localhost:[port]` in the browser (`xdg-open`).
Future<void> openPreview(int port) async {
  try {
    await Process.run(systemOpener, openArgs('http://localhost:$port'));
  } catch (e) {
    debugPrint('xdg-open preview: $e');
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.session, this.pane});

  final Session session;
  final String? pane;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = session;
    final alive = ref.watch(
      sessionManagerProvider.select((m) => m.isAlive(s.id)),
    );
    final model = ref.watch(
      sessionTimelineProvider(s.id).select((t) => t.timeline.model),
    );
    final look = SessionLook.of(s.status, alive: alive);
    final manager = ref.read(sessionManagerProvider.notifier);
    final busy = ref.watch(
      sessionManagerProvider.select((m) => m.live[s.id]?.busy ?? false),
    );
    final codex = s.provider == 'codex';
    // SPEC-096 R12: an interrupted Codex turn keeps its process; "Retomar"
    // continues it.
    final canResume =
        !alive || (codex && !busy && s.status == SessionStatus.interrupted);

    // SPEC-106 R11: "flutter-dev · adaptado" from the run's record.
    final agentRecord = sessionAgentRecord(s);
    final agentModel = [
      sessionAgentLabel(s) ?? 'sem agente',
      model ?? (s.model == 'inherit' ? 'modelo padrão' : s.model),
    ].join(' · ');
    final dev = ref.watch(sessionDevProvider(s.id));
    final previewPort = dev == null
        ? ref.watch(previewPortProvider(s.id))
        : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Dot(look.color),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        sessionTitle(s),
                        key: const ValueKey('session-header-title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        sessionStatusLabel(s, look),
                        key: const ValueKey('session-header-status'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: look.color),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (s.specId != null)
                      InfoTag('SPEC${s.steps == null ? '' : ' ${s.steps}'}')
                    else if (s.taskId != null)
                      InfoTag('TASK #${s.taskId}'),
                    if (hasProviderIdentity(s.provider))
                      ProviderChip(s.provider, dense: true),
                    // SPEC-103 R9: what hooks/list said, while it runs.
                    if (codex && alive)
                      CodexHooksChip(
                        sessionId: s.id,
                        yolo:
                            s.permissionMode ==
                            ClaudePermissionMode.skipPermissions.cliValue,
                      ),
                    if (agentRecord == null)
                      InfoTag(agentModel)
                    else
                      Tooltip(
                        key: const ValueKey('session-codex-agent'),
                        message:
                            'No Codex: ${agentRecord.detail}\n'
                            '${[for (final f in agentRecord.fields) '${f.key}: ${f.value} → ${f.target} (${f.state.label})'].join('\n')}',
                        child: InfoTag(agentModel),
                      ),
                    InfoTag('worktree: ${s.branch}', mono: true),
                  ],
                ),
                // SPEC-099 R9: "continuada de …" / "Continuada no … →".
                ContinueLinkLine(session: s),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            flex: 2,
            // SPEC-075: the Wrap is as wide as the buttons; Align keeps it at
            // the right of its share.
            child: Align(
              alignment: Alignment.topRight,
              heightFactor: 1,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (dev != null)
                    DevServerControl(
                      key: ValueKey('session-dev-${s.id}'),
                      dev: dev,
                      onShowLogs: () => ref
                          .read(sessionTabProvider(s.id).notifier)
                          .set(SessionTab.preview),
                      onOpenPreview: (server) =>
                          openPreviewWindow(ref, context, server),
                      extra: [
                        PointButton(
                          sessionId: s.id,
                          dev: dev,
                          onPicked: () => ref
                              .read(sessionTabProvider(s.id).notifier)
                              .set(SessionTab.timeline),
                        ),
                      ],
                    ),
                  // SPEC-084 R5: beside Fork, while there is a point.
                  UndoLastTurnButton(session: s),
                  SmallButton(
                    key: const ValueKey('session-open-terminal'),
                    label: 'Abrir terminal',
                    onTap: () {
                      ref
                          .read(sessionTabProvider(s.id).notifier)
                          .set(SessionTab.terminal);
                      if (!alive) {
                        ref.read(sessionTerminalsProvider.notifier).open(s);
                      }
                    },
                  ),
                  SmallButton(
                    key: const ValueKey('session-fork'),
                    label: 'Fork',
                    onTap: () => showForkDialog(context, s),
                  ),
                  // SPEC-099 R1: beside Fork.
                  ContinueButton(session: s),
                  if (previewPort != null)
                    SmallButton(
                      key: ValueKey('session-preview-${s.id}'),
                      label: 'Abrir preview :$previewPort',
                      onTap: () => openPreview(previewPort),
                    ),
                  if (pane == 'B')
                    SmallButton(
                      key: const ValueKey('session-pane-close'),
                      label: '×',
                      onTap: () =>
                          ref.read(splitSessionProvider.notifier).set(null),
                    ),
                  // SPEC-096 R12: the Codex turn is interrupted, not killed.
                  if (codex && alive && busy)
                    SmallButton(
                      key: const ValueKey('session-interrupt'),
                      label: 'Interromper',
                      color: AppColors.amber,
                      onTap: () => manager.interrupt(s.id),
                    ),
                  if (canResume)
                    _ResumeButton(
                      key: ValueKey('session-resume-${s.id}'),
                      session: s,
                    )
                  else
                    SmallButton(
                      key: const ValueKey('session-stop'),
                      label: 'Parar',
                      color: AppColors.red,
                      border: SessionColors.stopBorder,
                      onTap: () => manager.stop(s.id),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void _snack(BuildContext context, Object e) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showAppToast(SnackBar(content: Text('$e')));
}

/// "Retomar" of the header: busy ("Retomando…", no tap) while it resumes,
/// so a double click does not send the message twice (SPEC-071 R10).
class _ResumeButton extends ConsumerStatefulWidget {
  const _ResumeButton({super.key, required this.session});

  final Session session;

  @override
  ConsumerState<_ResumeButton> createState() => _ResumeButtonState();
}

class _ResumeButtonState extends ConsumerState<_ResumeButton> {
  bool _busy = false;

  Future<void> _resume() async {
    if (_busy) return;
    final s = widget.session;
    final manager = ref.read(sessionManagerProvider.notifier);
    setState(() => _busy = true);
    try {
      if (s.status == SessionStatus.interrupted ||
          s.status == SessionStatus.failed) {
        await manager.continueSession(s.id);
      } else {
        await manager.resume(s.id);
      }
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy =
        _busy ||
        ref.read(sessionManagerProvider.notifier).isResuming(widget.session.id);
    return SmallButton(
      key: const ValueKey('session-resume'),
      label: busy ? 'Retomando…' : 'Retomar',
      color: AppColors.teal,
      onTap: busy ? null : _resume,
    );
  }
}
