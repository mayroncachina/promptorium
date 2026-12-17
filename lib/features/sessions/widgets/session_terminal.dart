import '../../../core/providers/capabilities.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';

import '../../../core/claude/claude_cli.dart';
import '../../../core/claude/claude_args.dart';
import '../../../core/codex/codex_cli.dart';
import '../../../core/codex/codex_command.dart';
import '../../../core/process/platform_process.dart';
import '../../../core/process/process_runner.dart';
import '../../../core/providers/agent_provider.dart';
import '../../../core/providers/permission_policy.dart'
    show codexLevelsTerminalNotice;
import '../../../core/claude/run_prefs.dart';
import '../../../data/providers.dart';
import '../../../ui/shell/shell_intents.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../../core/memory/ai_memory_state.dart';
import '../handoff/handoff_wait.dart' show aiMemoryRunArgs;
import '../session_manager.dart';
import 'session_style.dart';

/// Interactive `claude --resume <id>` in a PTY (xterm + flutter_pty, wiring
/// copied from xterm-4.0.0/example/lib/main.dart).
class SessionTerminal {
  SessionTerminal(this.sessionId);

  /// Session id (Sessões) or worktree path (Código).
  final String sessionId;
  final terminal = Terminal(maxLines: 10000);

  /// What runs, for the header (null = the agent's resume command).
  String? title;
  final controller = TerminalController();
  Pty? pty;
  bool running = false;

  void start({
    required String executable,
    required List<String> args,
    required String cwd,
    required VoidCallback onExit,
    Map<String, String>? environment,
  }) {
    // SPEC-140 R1/R2: whole environment, executable resolved on Windows.
    final cmd = ptyCommand(executable, args, extra: environment);
    final p = Pty.start(
      cmd.executable,
      arguments: cmd.args,
      workingDirectory: cwd,
      environment: cmd.environment,
      columns: terminal.viewWidth,
      rows: terminal.viewHeight,
    );
    pty = p;
    running = true;
    p.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(terminal.write);
    p.exitCode.then((code) {
      running = false;
      terminal.write('\r\n[processo encerrado com código $code]\r\n');
      onExit();
    });
    terminal.onOutput = (data) => p.write(const Utf8Encoder().convert(data));
    // The pseudo console is gone once the process ends (Windows).
    terminal.onResize = (w, h, pw, ph) {
      if (running) p.resize(h, w);
    };
  }

  /// Ends the process and what it started (SPEC-140 R3): `claude` leaves
  /// node, MCP servers and shells behind if only its pid gets the signal.
  /// [sync] when the app is closing (nothing async runs after).
  void kill({bool sync = false}) {
    final p = pty;
    if (!running || p == null) return;
    if (sync) {
      killProcessTreeSync(p.pid, force: Platform.isWindows);
    } else {
      killProcessTree(p.pid, force: Platform.isWindows);
    }
  }
}

/// Terminals by session id (kept while switching tabs / sessions).
class SessionTerminals extends Notifier<Map<String, SessionTerminal>> {
  /// Mirror of [state] (state cannot be read inside `onDispose`).
  final Map<String, SessionTerminal> _all = {};

  @override
  Map<String, SessionTerminal> build() {
    ref.onDispose(() {
      for (final t in _all.values) {
        t.kill(sync: true);
      }
    });
    return const {};
  }

  @override
  set state(Map<String, SessionTerminal> value) {
    _all
      ..clear()
      ..addAll(value);
    super.state = value;
  }

  bool isRunning(String id) => state[id]?.running ?? false;

  /// Starts `claude --resume <id>` interactively in the session worktree.
  Future<void> open(Session s) async {
    final existing = state[s.id];
    if (existing != null && existing.running) return;
    final t = SessionTerminal(s.id);
    final model = s.model == 'inherit' || s.model.isEmpty ? null : s.model;
    final prefs = ref.read(runPrefsProvider);
    final effort = effortArg(
      s.effort ??
          (isClaudeCode(s.provider) ? prefs.effort(RunKind.session) : null),
    );
    // Only the CLIs with an interactive terminal (Claude, Codex).
    if (!isClaudeCode(s.provider) && s.provider != 'codex') {
      throw AgentUnavailable('Terminal não disponível para ${s.provider}.');
    }
    final codex = s.provider == 'codex';
    if (codex && s.permissionMode == 'bypassPermissions') {
      final ws = await ref.read(workspacesRepoProvider).getById(s.workspaceId);
      if (ws == null || ws.path == s.worktreePath) {
        throw const AgentUnavailable('Codex YOLO exige um worktree isolado.');
      }
    }

    if (codex && (s.externalId == null || s.externalId!.isEmpty)) {
      throw const AgentUnavailable(
        'A sessão Codex não tem thread externa para retomar.',
      );
    }
    final executable = codex
        ? ref.read(codexExecutableProvider)
        : ref.read(claudeExecutableProvider);
    final args = codex
        ? codexCommandArgs(
            threadId: s.externalId,
            model: model,
            effort: effort,
            permissionMode: ClaudePermissionMode.fromCli(s.permissionMode),
          )
        : <String>[
            '--resume',
            s.id,
            if (model != null) ...['--model', model],
            if (effort != null) ...['--effort', effort],
            '--autocompact',
            prefs.autocompact,
            if (s.agentName != null) ...['--agent', s.agentName!],
            if (ClaudePermissionMode.fromCli(s.permissionMode) ==
                ClaudePermissionMode.skipPermissions)
              '--dangerously-skip-permissions'
            else if (s.permissionMode != null) ...[
              '--permission-mode',
              // SPEC-118: "Por níveis" is `default` for the CLI.
              ClaudePermissionMode.fromCli(s.permissionMode)?.cliFlag ??
                  s.permissionMode!,
            ],
          ];
    if (codex) {
      await validateCodexCommand(
        executable,
        args,
        ref.read(processRunnerProvider),
      );
      if (!ref.mounted) return;
      if (state[s.id]?.running ?? false) return;
    }
    if (ref.read(sessionManagerProvider.notifier).isAlive(s.id)) {
      throw const AgentUnavailable(
        'Pare a sessão antes de abrir seu terminal interativo.',
      );
    }
    // SPEC-118 R6: the Codex terminal has no `untrusted`; "Por níveis"
    // opens as Editar, and says so.
    if (codex &&
        ClaudePermissionMode.fromCli(s.permissionMode) ==
            ClaudePermissionMode.levels) {
      t.terminal.write('[$codexLevelsTerminalNotice]\r\n');
    }
    t.start(
      executable: executable,
      args: args,
      cwd: s.worktreePath,
      environment: switch (ref.read(worktreeEnvProvider)[s.worktreePath]) {
        final env? => {...Platform.environment, ...env},
        null => null,
      },
      onExit: () {
        if (ref.mounted) state = {...state};
      },
    );
    state = {...state, s.id: t};
  }

  /// SPEC-099 R6: `ai-memory run <destino> --no-autowire` in the session's
  /// worktree. Out of the timeline: the app opens the terminal and does not
  /// follow nor record that conversation.
  Future<void> openAiMemoryRun(
    Session s, {
    required String target,
    bool yolo = false,
  }) async {
    final existing = state[s.id];
    if (existing != null && existing.running) {
      throw const AgentUnavailable(
        'Feche o terminal interativo desta sessão antes.',
      );
    }
    final exe = await ref.read(aiMemoryExecutableProvider.future);
    if (exe == null) {
      throw const AgentUnavailable('O ai-memory não foi encontrado.');
    }
    if (!ref.mounted) return;
    final t = SessionTerminal(s.id)
      ..title =
          'ai-memory ${aiMemoryRunArgs(target, yolo: yolo).join(' ')} · fora '
          'da timeline';
    t.terminal.write(
      '[ai-memory run ${aiMemoryRunArgs(target, yolo: yolo).skip(1).join(' ')}'
      ' · fora da timeline]\r\n',
    );
    t.start(
      executable: exe,
      args: aiMemoryRunArgs(target, yolo: yolo),
      cwd: s.worktreePath,
      environment: switch (ref.read(worktreeEnvProvider)[s.worktreePath]) {
        final env? => {...Platform.environment, ...env},
        null => null,
      },
      onExit: () {
        if (ref.mounted) state = {...state};
      },
    );
    state = {...state, s.id: t};
  }

  /// App closing: kills every PTY (`claude` interactive processes).
  void killAll() {
    for (final t in _all.values) {
      t.kill(sync: true);
    }
  }

  void close(String id) {
    state[id]?.kill();
    state = {...state}..remove(id);
  }
}

final sessionTerminalsProvider =
    NotifierProvider<SessionTerminals, Map<String, SessionTerminal>>(
      SessionTerminals.new,
    );

const _terminalTheme = TerminalTheme(
  cursor: AppColors.amber,
  selection: SessionColors.terminalSelection,
  foreground: AppColors.text,
  background: AppColors.background,
  black: AppColors.panel,
  red: AppColors.red,
  green: AppColors.teal,
  yellow: AppColors.amber,
  blue: AppColors.blue,
  magenta: AppColors.lilac,
  cyan: AppColors.bubble,
  white: AppColors.text,
  brightBlack: AppColors.textMuted,
  brightRed: AppColors.red,
  brightGreen: AppColors.teal,
  brightYellow: AppColors.amber,
  brightBlue: AppColors.blue,
  brightMagenta: AppColors.lilac,
  brightCyan: AppColors.glowText,
  brightWhite: Colors.white,
  searchHitBackground: SessionColors.approvalBorder,
  searchHitBackgroundCurrent: AppColors.amber,
  searchHitForeground: AppColors.backgroundSolid,
);

/// "Terminal" tab.
class SessionTerminalView extends ConsumerWidget {
  const SessionTerminalView({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final term = ref.watch(sessionTerminalsProvider)[session.id];
    final alive = ref.watch(
      sessionManagerProvider.select((s) => s.isAlive(session.id)),
    );
    final busy = ref.watch(
      sessionManagerProvider.select((s) => s.live[session.id]?.busy ?? false),
    );
    // SPEC-096 R13, P4: one writer per thread — with the Codex turn
    // running, the terminal waits for "Interromper".
    if (session.provider == 'codex' &&
        alive &&
        busy &&
        (term == null || !term.running)) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                codexTerminalBusyMessage,
                key: ValueKey('terminal-codex-busy'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              SmallButton(
                key: const ValueKey('terminal-interrupt'),
                label: 'Interromper',
                color: AppColors.amber,
                onTap: () => ref
                    .read(sessionManagerProvider.notifier)
                    .interrupt(session.id),
              ),
            ],
          ),
        ),
      );
    }
    if (term == null || (!term.running && alive)) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                alive
                    ? 'A sessão está rodando em modo headless. Para usá-la no '
                          'terminal interativo, pare-a antes '
                          '— dois processos na mesma sessão conflitam.'
                    : 'Abre ${session.provider == 'codex' ? 'Codex' : 'Claude Code'} interativo nesta sessão no worktree.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              AmberButton(
                key: const ValueKey('terminal-open'),
                label: alive ? 'Parar e abrir no terminal' : 'Abrir terminal',
                onTap: () async {
                  if (alive) {
                    await ref
                        .read(sessionManagerProvider.notifier)
                        .stop(session.id);
                  }
                  try {
                    final fresh = await ref
                        .read(sessionsRepoProvider)
                        .getById(session.id);
                    await ref
                        .read(sessionTerminalsProvider.notifier)
                        .open(fresh ?? session);
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showAppToast(SnackBar(content: Text('$e')));
                    }
                  }
                },
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: Row(
            children: [
              Dot(term.running ? AppColors.teal : AppColors.textMuted, size: 6),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${ref.watch(sessionTerminalsProvider)[session.id]?.title ?? (session.provider == 'codex' ? 'codex resume ${session.externalId}' : 'claude --resume ${session.id}')} · ${session.worktreePath}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              if (term.running)
                SmallButton(
                  label: 'Encerrar',
                  height: 24,
                  fontSize: 11,
                  onTap: () => ref
                      .read(sessionTerminalsProvider.notifier)
                      .close(session.id),
                )
              else
                SmallButton(
                  label: 'Reabrir',
                  height: 24,
                  fontSize: 11,
                  onTap: () async {
                    try {
                      final fresh = await ref
                          .read(sessionsRepoProvider)
                          .getById(session.id);
                      await ref
                          .read(sessionTerminalsProvider.notifier)
                          .open(fresh ?? session);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context)
                            .showAppToast(SnackBar(content: Text('$e')));
                      }
                    }
                  },
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: AppTerminalView(term: term),
          ),
        ),
      ],
    );
  }
}

/// xterm view of a [SessionTerminal] with the app theme; right click copies
/// the selection or pastes (Sessões and Código, Fase 10).
class AppTerminalView extends StatelessWidget {
  const AppTerminalView({
    super.key,
    required this.term,
    this.autofocus = true,
    this.fontSize = 13,
  });

  final SessionTerminal term;
  final bool autofocus;
  final double fontSize;

  /// F1 opens "Sobre" (R14): xterm would otherwise turn it into an escape
  /// sequence for the PTY. Other function keys still go to the PTY.
  static KeyEventResult _aboutKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.f1 ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final context = node.context;
    if (event is KeyDownEvent && context != null) {
      Actions.maybeInvoke(context, const OpenAboutIntent());
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => TerminalView(
    term.terminal,
    controller: term.controller,
    autofocus: autofocus,
    onKeyEvent: _aboutKey,
    theme: _terminalTheme,
    textStyle: TerminalStyle(fontFamily: AppFonts.mono, fontSize: fontSize),
    onSecondaryTapDown: (details, offset) async {
      final selection = term.controller.selection;
      if (selection != null) {
        final text = term.terminal.buffer.getText(selection);
        term.controller.clearSelection();
        await Clipboard.setData(ClipboardData(text: text));
      } else {
        final data = await Clipboard.getData('text/plain');
        final text = data?.text;
        if (text != null) term.terminal.paste(text);
      }
    },
  );
}

/// SPEC-096 P4: the App Server and the TUI never write the same thread.
const codexTerminalBusyMessage =
    'Pare o turno para abrir o terminal: um escritor por thread. O terminal '
    'só abre com o turno parado.';
