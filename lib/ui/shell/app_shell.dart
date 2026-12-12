import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/agents/agents_screen.dart';
import '../../features/code/code_screen.dart';
import '../../features/debts/widgets/debts_screen.dart';
import '../../features/home/home_inbox.dart';
import '../../features/home/need_actions.dart';
import '../../features/home/needs_me.dart' show needsMeProvider;
import '../../features/notifications/alert_target.dart'
    show alertNoticeProvider;
import '../../features/home/home_screen.dart';
import '../../features/mcp/mcp_screen.dart';
import '../../features/mcp/mcp_state.dart' show mcpListProvider;
import '../../features/mcp/widgets/add_server_dialog.dart';
import '../../features/project/widgets/first_run_host.dart';
import '../../features/project/widgets/start_screen.dart'
    show startScreenProvider;
import '../../features/project/project_screen.dart';
import '../../features/prompt/conversation_manager.dart';
import '../../features/prompt/prompt_screen.dart';
import '../../features/repository/releases/release_dispatcher.dart';
import '../../features/repository/repository_screen.dart';
import '../../features/review/review_screen.dart';
import '../../features/sessions/new_session_dialog.dart';
import '../../features/sessions/session_manager.dart';
import '../../features/sessions/sessions_screen.dart'
    show SessionsScreen, toggleSplit;
import '../../features/settings/settings_screen.dart';
import '../../features/instructions/instructions_view.dart';
import '../../features/skills/skills_screen.dart';
import '../../features/skills/widgets/skill_dialogs.dart';
import '../../features/specs/new_spec_view.dart';
import '../../features/specs/specs_screen.dart';
import '../../features/specs/workspace_watcher.dart';
import '../../features/board/board_screen.dart';
import '../../features/activities/activities_screen.dart';
import '../../features/resume/widgets/resume_host.dart';
import '../../core/memory/ai_memory_state.dart';
import '../../core/update/update_check.dart';
import '../../data/providers.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import '../widgets/app_toast.dart';
import 'command_palette.dart';
import 'editor_zoom.dart';
import 'global_approvals.dart';
import 'navigation.dart';
import 'section_transition.dart';
import 'shell_intents.dart';
import 'about_dialog.dart';
import 'shortcut_sheet.dart';
import 'side_bar.dart';
import 'status_footer.dart';
import 'title_bar.dart';
import 'tools_tabs.dart';
import 'workspace_picker.dart';

/// IDE shell (docs/mockups/Main.dc.html): title bar, sidebar, content, footer.
///
/// The shell never scrolls: it always fills the window and only inner panels
/// of each screen scroll.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _paletteOpen = false;

  /// Last tab of "Ferramentas" (Ctrl+0 / the sidebar go back to it).
  AppSection _lastTool = AppSection.agents;

  void _go(AppSection s) {
    if (s.isTool) _lastTool = s;
    unawaited(ref.read(navigationProvider.notifier).request(s));
  }

  /// Sidebar / Ctrl+0: "Ferramentas" opens its last tab.
  void _goNav(AppSection s) {
    if (s == AppSection.agents) {
      final current = ref.read(navigationProvider);
      if (current.isTool) return;
      return _go(_lastTool);
    }
    _go(s);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _shortcutsNotice();
      unawaited(_updatedNotice());
      _warmMcpList();
      _checkUpdate();
      // A release followed when the app closed comes back (SPEC-044 R7).
      unawaited(
        ref
            .read(releaseDispatcherProvider.notifier)
            .resume()
            .catchError((Object e) => debugPrint('releases: $e')),
      );
    });
  }

  /// A newer release on GitHub becomes a notification (F18; once a day).
  void _checkUpdate() {
    if (Platform.environment['FLUTTER_TEST'] == 'true') return;
    unawaited(
      () async {
        final u = await ref.read(updateCheckerProvider.notifier).check();
        if (u == null || !mounted) return;
        await ref
            .read(notificationsRepoProvider)
            .add(
              title: 'Versão ${u.version} disponível',
              body: u.url,
              section: AppSection.settings.name,
            );
      }().catchError((Object e) => debugPrint('atualização: $e')),
    );
  }

  /// `claude mcp list` health-checks every server (slow): it runs once in
  /// the background after the splash and the MCP screen opens with the
  /// result (cached per workspace for the app session; F12).
  void _warmMcpList() {
    if (Platform.environment['FLUTTER_TEST'] == 'true') return;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 3), () async {
        if (!mounted) return;
        final cwd = ref.read(activeWorkspaceProvider)?.path;
        await ref.read(mcpListProvider(cwd).future);
      }).catchError((Object e) {
        debugPrint('mcp list em segundo plano: $e');
      }),
    );
  }

  /// Once, on the first start after an update (SPEC-070 R6): the version the
  /// update recorded before closing, with "Ver novidades" opening Sobre.
  /// When this copy is on another version, the update didn't reach it, and
  /// the notice says so instead (R13).
  Future<void> _updatedNotice() async {
    if (!mounted) return;
    final settings = ref.read(appSettingsProvider.notifier);
    // Any start ends the wait for a restart (R4).
    unawaited(settings.remove(AppSettingKeys.pendingRestart));
    final version = settings.get(AppSettingKeys.justInstalled);
    if (version == null) return;
    unawaited(settings.remove(AppSettingKeys.justInstalled));
    final running = await ref.read(appVersionProvider.future);
    if (!mounted) return;
    // 0.0.0: the version couldn't be read, so there is nothing to compare.
    final applied = running == version || running == '0.0.0';
    ScaffoldMessenger.maybeOf(context)?.showAppToast(
      SnackBar(
        key: ValueKey(applied ? 'update-installed' : 'update-not-applied'),
        duration: const Duration(seconds: 10),
        content: Text(
          applied
              ? 'Atualizado para a $version'
              : 'A $version foi instalada, mas esta cópia está na $running '
                    '(${File(Platform.resolvedExecutable).parent.path})',
        ),
        action: SnackBarAction(
          label: applied ? 'Ver novidades' : 'Ver no Sobre',
          onPressed: _openAbout,
        ),
      ),
    );
  }

  /// Once, after the menus were reordered (F10): the old digits moved.
  void _shortcutsNotice() {
    if (!mounted) return;
    final settings = ref.read(appSettingsProvider.notifier);
    final seen = settings.getInt(AppSettingKeys.shortcutsVersion) ?? 0;
    if (seen >= AppSection.shortcutsVersion) return;
    settings.set(
      AppSettingKeys.shortcutsVersion,
      '${AppSection.shortcutsVersion}',
    );
    // A first run has nothing to unlearn.
    if (settings.get(AppSettingKeys.lastSection) == null) return;
    ScaffoldMessenger.maybeOf(context)?.showAppToast(
      SnackBar(
        key: const ValueKey('shortcuts-changed'),
        duration: const Duration(seconds: 10),
        content: Text(
          'Os atalhos mudaram com a nova ordem dos menus: '
          '${[for (final s in AppSection.shortcutItems) '${s.shortcutLabel} ${s.navLabel}'].join(' · ')}.',
        ),
      ),
    );
  }

  Future<void> _openPalette() async {
    if (_paletteOpen) return;
    _paletteOpen = true;
    try {
      await showCommandPalette(context, ref: ref, onNavigate: _go);
    } finally {
      _paletteOpen = false;
    }
  }

  bool _sheetOpen = false;

  Future<void> _openShortcuts() async {
    if (_sheetOpen) return;
    _sheetOpen = true;
    try {
      await showShortcutSheet(context);
    } finally {
      _sheetOpen = false;
    }
  }

  bool _aboutOpen = false;

  Future<void> _openAbout() async {
    if (_aboutOpen) return;
    _aboutOpen = true;
    try {
      await showAboutPromptorium(context);
    } finally {
      _aboutOpen = false;
    }
  }

  /// Ctrl+Shift+A / D (SPEC-123 R9): the first approval in the order of
  /// the box; the inbox of the workspace while the box is not loaded.
  Future<void> _answerOldest({required bool approve}) async {
    final first = ref
        .read(needsMeProvider)
        .where((i) => i.approval != null)
        .firstOrNull;
    if (first != null) {
      await answerNeed(ref.read, first, approve: approve);
      return;
    }
    final items = [
      for (final g in ref.read(inboxProvider))
        if (g.kind == InboxKind.approval) ...g.items,
    ]..sort((a, b) => a.at.compareTo(b.at));
    final it = items.firstOrNull;
    final a = it?.approval;
    if (it == null || a == null) return;
    final conv = it.conversationId;
    // A question needs the user's choice: open it instead of answering.
    if (approve && needsChoice(a)) {
      if (conv != null) {
        ref.read(selectedConversationProvider.notifier).select(conv);
        _go(AppSection.prompt);
      } else {
        ref.read(selectedSessionProvider.notifier).select(a.sessionId);
        _go(AppSection.sessions);
      }
      return;
    }
    await (approve
        ? approveRequest(ref.read, a, conversationId: conv)
        : denyRequest(ref.read, a, conversationId: conv));
  }

  /// Ctrl+\: goes to Sessões and opens / closes the second pane.
  void _toggleSplit() {
    _go(AppSection.sessions);
    final ws = ref.read(activeWorkspaceProvider);
    if (ws == null) return;
    final sessions = ref.read(sessionsProvider(ws.id)).value ?? const [];
    if (sessions.isEmpty) return;
    final selected = ref.read(selectedSessionProvider) ?? sessions.first.id;
    toggleSplit(ref, sessions, selected);
  }

  void _zoom(ZoomOp op) {
    final key = ref.read(navigationProvider).editorKey;
    if (key == null) return; // no editor on this screen
    final z = ref.read(editorZoomProvider(key).notifier);
    switch (op) {
      case ZoomOp.zoomIn:
        z.zoomIn();
      case ZoomOp.zoomOut:
        z.zoomOut();
      case ZoomOp.reset:
        z.reset();
    }
  }

  bool _newSessionOpen = false;

  Future<void> _newSession() async {
    if (_newSessionOpen) return;
    _newSessionOpen = true;
    _go(AppSection.sessions);
    try {
      await showNewSessionDialog(context);
    } finally {
      _newSessionOpen = false;
    }
  }

  void _onAction(AppSection section) {
    if (section == AppSection.sessions) {
      _newSession();
    } else if (section == AppSection.prompt) {
      // Draft of a new conversation (the composer creates it on send).
      ref.read(selectedConversationProvider.notifier).select(null);
    } else if (section == AppSection.agents) {
      ref.read(selectedAgentProvider.notifier).newDraft();
    } else if (section == AppSection.specs || section == AppSection.tasks) {
      openNewSpec(ref);
    } else if (section == AppSection.mcp) {
      showAddMcpServerDialog(context);
    } else if (section == AppSection.project) {
      ref.read(startScreenProvider.notifier).set(true);
    } else if (section == AppSection.debts) {
      newDebtByHand(context, ref);
    } else if (section == AppSection.skills) {
      showNewSkillDialog(context);
    } else {
      _notImplemented(section.actionLabel ?? '');
    }
  }

  void _notImplemented(String what) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showAppToast(
        SnackBar(
          content: Text('$what — em construção'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Widget _screenFor(AppSection s) => s.isTool
      ? ToolsTabs(active: s, onSelect: _go, child: _screen(s))
      : _screen(s);

  static Widget _screen(AppSection s) => switch (s) {
    AppSection.home => const HomeScreen(),
    AppSection.activities => const ActivitiesScreen(),
    AppSection.project => const ProjectScreen(),
    AppSection.sessions => const SessionsScreen(),
    AppSection.prompt => const PromptScreen(),
    AppSection.specs => const SpecsScreen(),
    AppSection.tasks => const BoardScreen(),
    AppSection.debts => const DebtsScreen(),
    AppSection.agents => const AgentsScreen(),
    AppSection.skills => const SkillsScreen(),
    AppSection.review => const ReviewScreen(),
    AppSection.repository => const RepositoryScreen(),
    AppSection.code => const CodeScreen(),
    AppSection.mcp => const McpScreen(),
    AppSection.instructions => const InstructionsShortcut(),
    AppSection.settings => const SettingsScreen(),
  };

  @override
  Widget build(BuildContext context) {
    final section = ref.watch(navigationProvider);
    // Watches the workspace's specs / agents / skills / config (F11).
    ref.watch(workspaceWatcherProvider);
    // SPEC-098 R1: ai-memory is detected when the app opens (only the disk,
    // `--version` and /healthz; nothing at all without the binary) and the
    // result stays cached until "Verificar de novo".
    ref.listen(aiMemoryDetectionProvider, (_, _) {});
    // SPEC-086 R7: the request of a notification was already answered.
    ref.listen(alertNoticeProvider, (_, notice) {
      if (notice == null) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showAppToast(
          SnackBar(
            key: const ValueKey('alert-notice'),
            content: Text(notice.text),
          ),
        );
    });
    return Shortcuts(
      shortcuts: shellShortcuts,
      child: Actions(
        actions: {
          OpenPaletteIntent: CallbackAction<OpenPaletteIntent>(
            onInvoke: (_) {
              _openPalette();
              return null;
            },
          ),
          ZoomIntent: CallbackAction<ZoomIntent>(
            onInvoke: (i) {
              _zoom(i.op);
              return null;
            },
          ),
          NewSessionIntent: CallbackAction<NewSessionIntent>(
            onInvoke: (_) {
              _newSession();
              return null;
            },
          ),
          ToggleSplitIntent: CallbackAction<ToggleSplitIntent>(
            onInvoke: (_) {
              _toggleSplit();
              return null;
            },
          ),
          OpenShortcutsIntent: CallbackAction<OpenShortcutsIntent>(
            onInvoke: (_) {
              _openShortcuts();
              return null;
            },
          ),
          OpenAboutIntent: CallbackAction<OpenAboutIntent>(
            onInvoke: (_) {
              _openAbout();
              return null;
            },
          ),
          OpenNeedsMeIntent: CallbackAction<OpenNeedsMeIntent>(
            onInvoke: (_) {
              openNeedsMe(ref.read);
              return null;
            },
          ),
          AnswerOldestApprovalIntent:
              CallbackAction<AnswerOldestApprovalIntent>(
                onInvoke: (i) {
                  _answerOldest(approve: i.approve);
                  return null;
                },
              ),
          GoToSectionIntent: CallbackAction<GoToSectionIntent>(
            onInvoke: (i) {
              _goNav(i.section);
              return null;
            },
          ),
        },
        // A scope, not a plain Focus: when the focused widget goes away (a
        // field of a screen left behind, a dialog closed) focus falls back to
        // this scope, inside the Shortcuts above. Falling back to the route's
        // scope (above them) left every global shortcut dead.
        child: FocusScope(
          autofocus: true,
          child: Scaffold(
            backgroundColor: AppColors.background,
            // The shell floats in glass over the backdrop (SPEC-049 R2).
            // SPEC-080: presence, the journal and the "Retomar" card.
            body: ResumeHost(
              child: Padding(
                padding: const EdgeInsets.all(shellGap),
                child: Column(
                  children: [
                    AppGlass(
                      radius: 14,
                      child: TitleBar(
                        section: section,
                        onOpenPalette: _openPalette,
                        onAction: () => _onAction(section),
                        onWorkspace: () => showWorkspacePicker(context),
                      ),
                    ),
                    const SizedBox(height: shellGap),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AppGlass(
                            radius: 16,
                            child: SideBar(active: section, onSelect: _goNav),
                          ),
                          const SizedBox(width: shellGap),
                          Expanded(
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: SectionTransition(
                                    section: section,
                                    child: KeyedSubtree(
                                      key: ValueKey('screen-${section.name}'),
                                      child: _screenFor(section),
                                    ),
                                  ),
                                ),
                                // Approvals of sessions / conversations that are
                                // not on screen, answerable from anywhere.
                                const Positioned.fill(child: GlobalApprovals()),
                                // SPEC-080 R10, R11: over the screen, not modal.
                                const Positioned.fill(child: ResumeOverlay()),
                                const FirstRunHost(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: shellGap),
                    const AppGlass(radius: 12, child: StatusFooter()),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
