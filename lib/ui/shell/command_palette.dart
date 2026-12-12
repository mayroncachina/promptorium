import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../features/instructions/instructions_view.dart'
    show projectInstructionsRequestProvider;
import '../../features/resume/resume_state.dart' show resumeProvider;
import '../../features/board/autopilot.dart';
import '../../features/board/board_rules.dart';
import '../../features/board/widgets/board_tray.dart'
    show boardTrayOpenProvider;
import '../../features/board/spec_runner.dart';
import '../../features/code/worktree_files.dart' show fuzzyScore;
import '../../features/home/home_inbox.dart';
import '../../features/home/need_actions.dart' show openNeedsMe;
import '../../features/home/needs_me.dart'
    show needsMeCountsProvider, needsMeProvider;
import '../../features/issues/widgets/issue_import_dialog.dart';
import '../../features/prompt/conversation_manager.dart';
import '../../features/repository/repository_screen.dart';
import '../../features/review/review_service.dart' show selectedReviewProvider;
import '../../features/sessions/new_session_dialog.dart';
import '../../features/sessions/restore/restore_service.dart';
import '../../features/sessions/session_manager.dart';
import '../../features/sessions/widgets/undo_dialog.dart';
import '../../features/snippets/snippet_actions.dart';
import '../../features/snippets/snippet_naming.dart';
import '../../features/snippets/widgets/snippet_preview.dart';
import '../../features/snippets/widgets/snippets_dialog.dart';
import '../../features/specs/new_spec_view.dart';
import '../../features/specs/spec_service.dart' show selectedSpecProvider;

import '../theme/tokens.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_icon.dart';
import '../widgets/app_toast.dart';
import 'navigation.dart';
import 'about_dialog.dart';
import 'shortcut_sheet.dart';

/// A command shown in the palette.
class PaletteCommand {
  const PaletteCommand({
    required this.label,
    required this.run,
    this.shortcut,
    this.group = 'Telas',
    this.detail,
    this.icon,
    this.meta,
    this.searchText,
    this.semanticLabel,
    this.preview,
    this.secondary,
    this.edit,
    this.alwaysFor,
  });

  final String label;

  /// Grey mono text at the right end (`sql · 17 linhas`, SPEC-078 R6).
  final String? meta;

  /// Also searched, never shown (a snippet's description, R6).
  final String? searchText;

  /// Read by the screen reader instead of the label (R14).
  final String? semanticLabel;

  /// Shown to the right of the list while selected (R7).
  final Widget? preview;

  /// Ctrl+Enter (insert a snippet in the composer, R8).
  final VoidCallback? secondary;

  /// Ctrl+E (edit a snippet, R9).
  final VoidCallback? edit;

  /// Prefix under which it is always listed, whatever the text
  /// ("Gerenciar snippets" under `$`).
  final String? alwaysFor;

  /// Icon of the screen of an "Ir para" command (16px before the label,
  /// SPEC-055 R5). Null = no icon.
  final AppIconData? icon;
  final String? shortcut;

  /// `Pendentes`, `Ações`, `Telas`, `Specs`, `Snippets`, `Sessões` (section
  /// of the list; see [paletteGroups]).
  final String group;

  /// Grey text after the label (what the action is about).
  final String? detail;
  final VoidCallback run;
}

/// Sections of the palette, in display order.
const paletteGroups = [
  'Recentes',
  'Pendentes',
  'Ações',
  'Telas',
  'Specs',
  'Snippets',
  'Sessões',
];

/// Prefix of the query that restricts the list to some groups (UX v2):
/// `>` actions and pending items, `#` specs, `:` sessions, `$` snippets
/// (SPEC-078 R6, P5).
const palettePrefixes = {
  '>': ['Pendentes', 'Ações'],
  '#': ['Specs'],
  ':': ['Sessões'],
  r'$': ['Snippets'],
};

/// `(groups, text)` of a query: `>apr` → (`[Pendentes, Ações]`, `apr`);
/// no prefix → (null, query).
(List<String>?, String) parsePaletteQuery(String query) {
  final q = query.trimLeft();
  if (q.isNotEmpty && palettePrefixes.containsKey(q[0])) {
    return (palettePrefixes[q[0]], q.substring(1).trim());
  }
  return (null, query.trim());
}

/// Commands of the palette, best match first ([fuzzyScore], the same
/// search as "Ir para arquivo"). Empty query = the list as given. A prefix
/// (`>`, `#`, `:`) keeps only its groups.
List<PaletteCommand> filterCommands(List<PaletteCommand> all, String query) {
  final (groups, text) = parsePaletteQuery(query);
  final q = query.trimLeft();
  final prefix = groups == null ? null : q[0];
  final scoped = groups == null
      ? all
      : [
          for (final c in all)
            if (groups.contains(c.group)) c,
        ];
  final pinned = prefix == null
      ? const <PaletteCommand>[]
      : [
          for (final c in all)
            if (c.alwaysFor == prefix && !groups!.contains(c.group)) c,
        ];
  if (text.isEmpty) return [...scoped, ...pinned];
  final scored = <(PaletteCommand, int)>[];
  for (final c in scoped) {
    final s = fuzzyScore([c.label, ?c.detail, ?c.searchText].join(' '), text);
    if (s != null) scored.add((c, s));
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  return [for (final (c, _) in scored) c, ...pinned];
}

/// Everything Ctrl+K reaches (F10, UX v2): the pending items of Início
/// (approve / deny / answer / review / resume), actions (autopilot, new
/// session / spec), screens, the specs of the workspace (open, run) and its
/// sessions. Recent commands come first ([recentPaletteLabels]).
List<PaletteCommand> paletteCommands(
  BuildContext context,
  WidgetRef ref, {
  required void Function(AppSection) onNavigate,
  List<Snippet>? snippets,
}) {
  final ws = ref.read(activeWorkspaceProvider);
  final specs = ws == null
      ? const <Spec>[]
      : ref.read(specsProvider(ws.id)).value ?? const <Spec>[];
  final sessions = ws == null
      ? const <Session>[]
      : ref.read(sessionsProvider(ws.id)).value ?? const <Session>[];
  final manager = ref.read(sessionManagerProvider.notifier);
  final conversations = ref.read(conversationManagerProvider.notifier);
  final messenger = ScaffoldMessenger.maybeOf(context);
  void toast(String msg) => messenger
    ?..hideCurrentSnackBar()
    ..showAppToast(SnackBar(content: Text(msg)));
  final byCode = specsByCode(specs);
  void openSession(String id) {
    ref.read(selectedSessionProvider.notifier).select(id);
    onNavigate(AppSection.sessions);
  }

  final pending = <PaletteCommand>[];
  for (final g in ref.read(inboxProvider)) {
    for (final it in g.items) {
      final a = it.approval;
      final id = it.sessionId;
      switch (g.kind) {
        case InboxKind.approval:
          if (a == null) continue;
          final conv = it.conversationId;
          pending.add(
            PaletteCommand(
              label: a.request.toolName == 'AskUserQuestion'
                  ? 'Responder'
                  : 'Aprovar',
              detail: '${it.ref} · ${it.detail}',
              group: 'Pendentes',
              run: () {
                // A question needs the user's choice: just go to it.
                if (a.request.toolName == 'AskUserQuestion') {
                  if (conv != null) {
                    ref
                        .read(selectedConversationProvider.notifier)
                        .select(conv);
                    onNavigate(AppSection.prompt);
                  } else {
                    ref
                        .read(selectedSessionProvider.notifier)
                        .select(a.sessionId);
                    onNavigate(AppSection.sessions);
                  }
                  return;
                }
                conv != null
                    ? conversations.approve(conv, a.requestId)
                    : manager.approve(a.sessionId, a.requestId);
              },
            ),
          );
          pending.add(
            PaletteCommand(
              label: 'Negar',
              detail: '${it.ref} · ${it.detail}',
              group: 'Pendentes',
              run: () => conv != null
                  ? conversations.deny(conv, a.requestId)
                  : manager.deny(a.sessionId, a.requestId),
            ),
          );
        case InboxKind.secret:
          if (id == null) continue;
          pending.add(
            PaletteCommand(
              label: 'Ver achados',
              detail: '${it.ref} · ${it.detail}',
              group: 'Pendentes',
              run: () => openSession(id),
            ),
          );
        case InboxKind.needsAnswer:
          if (id == null) continue;
          pending.add(
            PaletteCommand(
              label: 'Responder',
              detail: '${it.ref} · ${it.title}',
              group: 'Pendentes',
              run: () => openSession(id),
            ),
          );
        case InboxKind.review || InboxKind.prProblem:
          pending.add(
            PaletteCommand(
              label: 'Abrir review',
              detail: '${it.ref} · ${it.title}',
              group: 'Pendentes',
              run: () {
                if (id != null) {
                  ref.read(selectedReviewProvider.notifier).select(id);
                }
                onNavigate(AppSection.review);
              },
            ),
          );
        case InboxKind.interrupted:
          if (id == null) continue;
          pending.add(
            PaletteCommand(
              label: 'Retomar',
              detail: '${it.ref} · ${it.detail}',
              group: 'Pendentes',
              run: () async {
                try {
                  await manager.continueSession(id);
                  openSession(id);
                } catch (e) {
                  toast('$e');
                }
              },
            ),
          );
      }
    }
  }

  // SPEC-084 R5: undo the last turn of the selected session.
  final selectedId = ref.read(selectedSessionProvider);
  final selected = sessions.where((x) => x.id == selectedId).firstOrNull;
  final undoTarget = selected == null
      ? null
      : lastUndoable(
          ref.read(sessionRestorePointsProvider(selected.id)).value ??
              const <RestorePoint>[],
        );
  final selectedBusy =
      selected != null &&
      (ref.read(sessionManagerProvider).live[selected.id]?.busy ?? false);

  return [
    ...pending,
    if (selected != null && undoTarget != null && !selectedBusy)
      PaletteCommand(
        label: 'Desfazer o último turno da sessão',
        detail: '${sessionTitle(selected)} · turno ${undoTarget.turn}',
        group: 'Ações',
        run: () {
          onNavigate(AppSection.sessions);
          openUndoDialog(context, ref, session: selected, point: undoTarget);
        },
      ),
    if (ws != null)
      ref.read(autopilotProvider).contains(ws.id)
          ? PaletteCommand(
              label: 'Parar Autopilot',
              group: 'Ações',
              run: () => ref.read(autopilotProvider.notifier).stop(ws.id),
            )
          : PaletteCommand(
              label: 'Ligar Autopilot (Executar tudo)',
              group: 'Ações',
              run: () => ref.read(autopilotProvider.notifier).start(ws.id),
            ),
    PaletteCommand(
      label: 'Nova sessão',
      shortcut: 'Ctrl N',
      group: 'Ações',
      run: () {
        onNavigate(AppSection.sessions);
        showNewSessionDialog(context);
      },
    ),
    PaletteCommand(
      label: 'Nova spec',
      group: 'Ações',
      run: () => openNewSpec(ref),
    ),
    // SPEC-074 R3 (P5): the Bandeja opens and the dialog over it.
    if (ws != null)
      PaletteCommand(
        label: 'Importar issues',
        detail: 'do GitHub para a Bandeja',
        group: 'Ações',
        run: () {
          onNavigate(AppSection.tasks);
          ref.read(boardTrayOpenProvider.notifier).set(true);
          showIssueImportDialog(context, ref, ws);
        },
      ),
    // SPEC-044 R10: the Releases tab, and its dialog opened on arrival.
    PaletteCommand(
      label: 'Criar release',
      group: 'Ações',
      run: () {
        ref.read(repositoryTabProvider.notifier).select('releases');
        ref
            .read(repositoryActionProvider.notifier)
            .request(RepositoryAction.createRelease);
        onNavigate(AppSection.repository);
      },
    ),
    PaletteCommand(
      label: 'Atalhos de teclado',
      shortcut: 'Ctrl /',
      group: 'Ações',
      run: () => showShortcutSheet(context),
    ),
    PaletteCommand(
      label: 'Sobre',
      shortcut: 'F1',
      group: 'Ações',
      run: () => showAboutPromptorium(context),
    ),
    for (final s in specs)
      if (s.status != SpecStatus.archived &&
          s.kind != SpecKind.vibe &&
          isOnBoard(s) &&
          s.stage != SpecStage.done &&
          s.stage != SpecStage.review &&
          !ref.read(gateRunningProvider).contains(s.id) &&
          !ref.read(specRunnerProvider).isStarting(s.id) &&
          specBlockers(s, byCode, reviewUnblocks: true).isEmpty)
        PaletteCommand(
          label: 'Executar ${s.code}',
          detail: s.title,
          group: 'Ações',
          run: () async {
            try {
              // Follows "Abrir Executar em Automático", like the autopilot
              // and "Executar tudo" (SPEC-035 R19, D6).
              await ref
                  .read(specRunnerProvider)
                  .runAuto(s.id, reviewUnblocks: true);
              onNavigate(AppSection.tasks);
            } catch (e) {
              toast('$e');
            }
          },
        ),
    for (final s in [
      ...AppSection.shortcutItems,
      AppSection.activities,
      AppSection.debts,
      AppSection.skills,
      AppSection.mcp,
      AppSection.instructions,
      AppSection.settings,
    ])
      PaletteCommand(
        label: 'Ir para ${s == AppSection.agents ? 'Agentes' : s.label}',
        // SPEC-113 R7: the instructions live in Projeto › Instruções.
        detail: s == AppSection.instructions ? 'Projeto' : null,
        shortcut: s.shortcutLabel,
        icon: s.icon,
        run: s == AppSection.instructions
            ? () {
                ref.read(projectInstructionsRequestProvider.notifier).request();
                onNavigate(AppSection.project);
              }
            : () => onNavigate(s),
      ),
    // SPEC-123 R7, D9: the box, also found as "o que precisa de mim".
    PaletteCommand(
      label: 'Para você',
      detail: 'também: o que precisa de mim',
      searchText: 'o que precisa de mim caixa pendências',
      // The count only when the box is already loaded (the Início or the
      // shell watches it): reading it cold would start the registry here.
      meta: switch (ref.exists(needsMeProvider)
          ? ref.read(needsMeCountsProvider).total
          : 0) {
        0 => null,
        final n => '$n',
      },
      shortcut: 'Ctrl J',
      icon: AppIcons.home,
      run: () => openNeedsMe(ref.read, go: onNavigate),
    ),
    PaletteCommand(
      label: 'Abrir Releases',
      detail: 'Repositório',
      run: () {
        ref.read(repositoryTabProvider.notifier).select('releases');
        onNavigate(AppSection.repository);
      },
    ),
    // SPEC-080 R13: the card with the journal of the last 24 h.
    PaletteCommand(
      label: 'Retomar de onde parei',
      detail: 'o que esperou, terminou e continua rodando',
      group: 'Ações',
      searchText: 'o que aconteceu fora visto',
      run: () => ref.read(resumeProvider.notifier).showManual(),
    ),
    for (final s in specs)
      if (s.status != SpecStatus.archived)
        PaletteCommand(
          label: '${s.code} · ${s.title}',
          group: 'Specs',
          run: () {
            ref.read(selectedSpecProvider.notifier).select(s.id);
            onNavigate(AppSection.specs);
          },
        ),
    // SPEC-078 R6–R9: the snippets of the workspace, used last first.
    if (ws != null)
      PaletteCommand(
        label: 'Gerenciar snippets',
        meta: '${snippets?.length ?? 0} no ${ws.name}',
        icon: AppIcons.code,
        group: 'Ações',
        alwaysFor: r'$',
        run: () => showSnippetsDialog(context, ref),
      ),
    for (final s in snippets ?? const <Snippet>[])
      PaletteCommand(
        label: s.name,
        group: 'Snippets',
        icon: AppIcons.code,
        meta: snippetMeta(s.language, s.body),
        searchText: s.description,
        semanticLabel: snippetSpoken(s.name, s.language, s.body),
        preview: SnippetPreview(snippet: s),
        run: () => copySnippet(ref, s, messenger: messenger),
        secondary: () => insertSnippet(ref, s, messenger: messenger),
        edit: () => showSnippetsDialog(context, ref, selectId: s.id),
      ),
    for (final x in sessions.take(50))
      PaletteCommand(
        label: sessionTitle(x),
        detail: x.branch,
        group: 'Sessões',
        run: () => openSession(x.id),
      ),
  ];
}

/// Labels of the last commands run (newest first).
List<String> recentPaletteLabels(AppSettingsController settings) => [
  for (final l in (settings.get(AppSettingKeys.paletteRecent) ?? '').split(
    '\n',
  ))
    if (l.isNotEmpty) l,
];

/// Remembers [label] as the most recent command (8 kept).
Future<void> rememberPaletteLabel(
  AppSettingsController settings,
  String label,
) {
  final list = [
    label,
    ...recentPaletteLabels(settings).where((l) => l != label),
  ];
  return settings.set(AppSettingKeys.paletteRecent, list.take(8).join('\n'));
}

/// [commands] with a "Recentes" copy of the ones run before (same label), in
/// the order they were run. Only a label that names one command counts, and
/// never a pending item: "Aprovar" / "Negar" / "Retomar" repeat per request
/// and a recent one would answer whichever request comes first.
List<PaletteCommand> withRecents(
  List<PaletteCommand> commands,
  List<String> recents,
) {
  final byLabel = <String, PaletteCommand>{};
  final repeated = <String>{};
  for (final c in commands) {
    if (c.group == 'Pendentes') continue;
    if (byLabel.containsKey(c.label)) repeated.add(c.label);
    byLabel.putIfAbsent(c.label, () => c);
  }
  repeated.forEach(byLabel.remove);
  return [
    for (final l in recents)
      if (byLabel[l] case final c?)
        PaletteCommand(
          label: c.label,
          detail: c.detail,
          shortcut: c.shortcut,
          icon: c.icon,
          meta: c.meta,
          searchText: c.searchText,
          semanticLabel: c.semanticLabel,
          preview: c.preview,
          secondary: c.secondary,
          edit: c.edit,
          group: 'Recentes',
          run: c.run,
        ),
    ...commands,
  ];
}

/// Command palette (Ctrl+K).
Future<void> showCommandPalette(
  BuildContext context, {
  required WidgetRef ref,
  required void Function(AppSection) onNavigate,
}) {
  final settings = ref.read(appSettingsProvider.notifier);
  final ws = ref.read(activeWorkspaceProvider);
  final recents = recentPaletteLabels(settings);
  return showAppDialog<void>(
    context: context,
    barrierColor: AppColors.scrim,
    // The snippets arrive from their stream (SPEC-078 R6): the list is
    // made again when they do.
    builder: (_) => Consumer(
      builder: (_, watch, _) => CommandPalette(
        commands: withRecents(
          paletteCommands(
            context,
            ref,
            onNavigate: onNavigate,
            snippets: ws == null
                ? null
                : watch.watch(snippetsProvider(ws.id)).value,
          ),
          recents,
        ),
        onRun: (c) => rememberPaletteLabel(settings, c.label),
        // The shell's context: the palette is gone when the sheet opens.
        onShortcuts: () => showShortcutSheet(context),
      ),
    ),
  );
}

class CommandPalette extends StatefulWidget {
  const CommandPalette({
    super.key,
    required this.commands,
    this.onRun,
    this.onShortcuts,
  });

  final List<PaletteCommand> commands;

  /// Called with the command before it runs (recents).
  final void Function(PaletteCommand)? onRun;

  /// "Todos os atalhos" of the footer, called after the palette closes.
  final VoidCallback? onShortcuts;

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final _query = TextEditingController();
  int _selected = 0;

  List<PaletteCommand> get _filtered {
    final list = filterCommands(widget.commands, _query.text);
    // Recents only while nothing is typed; with a query every command
    // appears once (its own group).
    final (_, text) = parsePaletteQuery(_query.text);
    return text.isEmpty
        ? list
        : [
            for (final c in list)
              if (c.group != 'Recentes') c,
          ];
  }

  void _run(PaletteCommand c, [VoidCallback? action]) {
    widget.onRun?.call(c);
    Navigator.of(context).pop();
    (action ?? c.run)();
  }

  PaletteCommand? _current(List<PaletteCommand> items) =>
      items.isEmpty ? null : items[_selected.clamp(0, items.length - 1)];

  void _setPrefix(String? prefix) {
    final (_, text) = parsePaletteQuery(_query.text);
    _query.text = '${prefix ?? ''}$text';
    _query.selection = TextSelection.collapsed(offset: _query.text.length);
    setState(() => _selected = 0);
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    if (_selected >= items.length) {
      _selected = items.isEmpty ? 0 : items.length - 1;
    }
    final (activeGroups, _) = parsePaletteQuery(_query.text);
    final activePrefix = activeGroups == null
        ? null
        : palettePrefixes.entries
              .firstWhere((e) => e.value == activeGroups)
              .key;
    // Rows: a header before the first command of each group.
    final rows = <Object>[];
    String? lastGroup;
    for (final c in items) {
      if (c.group != lastGroup) {
        rows.add(c.group);
        lastGroup = c.group;
      }
      rows.add(c);
    }
    final current = _current(items);
    final preview = current?.preview;
    return Align(
      alignment: const Alignment(0, -0.6),
      child: Material(
        color: AppColors.panel,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: AppColors.border),
          borderRadius: BorderRadius.circular(10),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          // A snippet opens its preview at the right (SPEC-078 R7).
          width: preview == null ? 640 : 960,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
              ): () {
                final c = _current(items);
                if (c?.secondary case final f?) _run(c!, f);
              },
              const SingleActivator(
                LogicalKeyboardKey.keyE,
                control: true,
              ): () {
                final c = _current(items);
                if (c?.edit case final f?) _run(c!, f);
              },
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  setState(() {
                    if (items.isNotEmpty) {
                      _selected = (_selected + 1) % items.length;
                    }
                  }),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  setState(() {
                    if (items.isNotEmpty) {
                      _selected = (_selected - 1 + items.length) % items.length;
                    }
                  }),
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      AppIcon(
                        AppIcons.search,
                        size: 14,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _query,
                          autofocus: true,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.text,
                          ),
                          decoration: const InputDecoration(
                            hintText: 'Buscar ou executar comando…',
                            hintStyle: TextStyle(
                              color: AppColors.textSecondary,
                            ),
                            border: InputBorder.none,
                          ),
                          onChanged: (_) => setState(() => _selected = 0),
                          onSubmitted: (_) {
                            if (items.isNotEmpty) _run(items[_selected]);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      runSpacing: 4,
                      children: [
                        _chip('Tudo', null, activePrefix),
                        for (final e in palettePrefixes.entries)
                          _chip(
                            '${e.key} ${e.value.join(' e ')}',
                            e.key,
                            activePrefix,
                          ),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                _withPreview(
                  preview,
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 360),
                    child: items.isEmpty
                        ? const Padding(
                            padding: EdgeInsets.all(16),
                            child: Text(
                              'Nenhum comando encontrado',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            itemCount: rows.length,
                            itemBuilder: (context, i) {
                              final r = rows[i];
                              if (r is String) {
                                return Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    8,
                                    16,
                                    4,
                                  ),
                                  child: Text(
                                    r.toUpperCase(),
                                    key: ValueKey('palette-group-$r'),
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.8,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                );
                              }
                              final c = r as PaletteCommand;
                              final sel = items.indexOf(c) == _selected;
                              final row = InkWell(
                                onTap: () => _run(c),
                                child: Container(
                                  height: 32,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: sel
                                        ? AppColors.amberTint
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Row(
                                    children: [
                                      if (c.icon case final icon?) ...[
                                        AppIcon(
                                          icon,
                                          key: ValueKey(
                                            'palette-icon-${c.label}',
                                          ),
                                          size: 16,
                                          color: sel
                                              ? AppColors.amber
                                              : AppColors.textSecondary,
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                      Expanded(
                                        child: Text.rich(
                                          TextSpan(
                                            text: c.label,
                                            children: [
                                              if (c.detail != null)
                                                TextSpan(
                                                  text: '  ${c.detail}',
                                                  style: const TextStyle(
                                                    color:
                                                        AppColors.textSecondary,
                                                  ),
                                                ),
                                            ],
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: sel
                                                ? AppColors.amber
                                                : AppColors.text,
                                          ),
                                        ),
                                      ),
                                      if (c.meta case final m?) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          m,
                                          style: const TextStyle(
                                            fontFamily: AppFonts.mono,
                                            fontSize: 11,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                      if (c.shortcut != null) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          c.shortcut!,
                                          style: const TextStyle(
                                            fontFamily: AppFonts.mono,
                                            fontSize: 11,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                              final spoken = c.semanticLabel;
                              if (spoken == null) return row;
                              return Semantics(
                                button: true,
                                selected: sel,
                                label: spoken,
                                excludeSemantics: true,
                                child: row,
                              );
                            },
                          ),
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: current?.secondary != null
                            ? const _SnippetKeys()
                            : const Text(
                                '↑↓ navegar · Enter executar · Esc fechar',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                      ),
                      TextButton(
                        key: const ValueKey('palette-shortcuts'),
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onShortcuts?.call();
                        },
                        child: const Text(
                          'Todos os atalhos · Ctrl+/',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The list, and at its right the preview of the selected command (R7).
  Widget _withPreview(Widget? preview, Widget list) {
    if (preview == null) return list;
    // Taller than the list alone: 14 code lines, the description and the
    // usage line fit without scrolling (R7).
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 440),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: list),
          const VerticalDivider(width: 1),
          Expanded(
            child: SingleChildScrollView(
              key: const ValueKey('palette-preview'),
              padding: const EdgeInsets.all(16),
              child: preview,
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, String? prefix, String? active) {
    final on = prefix == active;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        key: ValueKey('palette-chip-${prefix ?? 'all'}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => _setPrefix(prefix),
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: on ? AppColors.amberTint : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: on ? AppColors.amber : AppColors.border),
          ),
          // Centered without growing to the Wrap's width.
          child: Center(
            widthFactor: 1,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: on ? AppColors.amber : AppColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keys of a selected snippet in the footer (SPEC-078 R7).
class _SnippetKeys extends StatelessWidget {
  const _SnippetKeys();

  @override
  Widget build(BuildContext context) {
    Widget key(String k) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(
        k,
        style: const TextStyle(
          fontFamily: AppFonts.mono,
          fontSize: 10.5,
          color: AppColors.text,
        ),
      ),
    );
    const label = TextStyle(fontSize: 11, color: AppColors.textSecondary);
    Widget pair(String k, String l) => Padding(
      padding: const EdgeInsets.only(right: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          key(k),
          const SizedBox(width: 5),
          Text(l, style: label),
        ],
      ),
    );
    return SingleChildScrollView(
      key: const ValueKey('palette-snippet-keys'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          pair('Enter', 'copiar'),
          pair('Ctrl Enter', 'inserir no composer'),
          pair('Ctrl E', 'editar'),
          pair('↑↓', 'navegar'),
          pair('Esc', 'fechar'),
        ],
      ),
    );
  }
}
