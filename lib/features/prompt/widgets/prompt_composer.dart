import 'package:flutter/material.dart';

import '../../../ui/providers/provider_logos.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/codex/codex_probe.dart' show CodexModelInfo;
import '../../../core/providers/agent_registry.dart';
import '../../../core/providers/provider_preferences.dart';
import '../../../core/providers/provider_availability.dart';
import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_icon.dart';
import '../../sessions/widgets/session_style.dart';
import '../attachments.dart' show imageMediaType;
import '../conversation_manager.dart' show modelLabel;
import '../prompt_actions.dart';
import 'package:path/path.dart' as pathlib;

/// Replaces `[start, end)` of [c] with [text] and puts the cursor after it.
void replaceComposerRange(
  TextEditingController c,
  int start,
  int end,
  String text,
) {
  final v = c.text;
  final s = start.clamp(0, v.length), e = end.clamp(s, v.length);
  c.value = TextEditingValue(
    text: v.replaceRange(s, e, text),
    selection: TextSelection.collapsed(offset: s + text.length),
  );
}

/// Inserts a saved prompt's body: replaces the `/query` being typed, else
/// goes at the cursor (or the end). Increments `uses`.
Future<void> insertSavedPrompt(
  WidgetRef ref,
  TextEditingController c,
  SavedPrompt p, {
  ComposerTrigger? trigger,
}) async {
  final sel = c.selection;
  final cursor = sel.isValid ? sel.extentOffset : c.text.length;
  if (trigger != null) {
    replaceComposerRange(c, trigger.start, cursor, p.body);
  } else {
    final start = sel.isValid ? sel.start : c.text.length;
    final end = sel.isValid ? sel.end : c.text.length;
    replaceComposerRange(c, start, end, p.body);
  }
  await ref.read(savedPromptsRepoProvider).incrementUses(p.command);
}

/// Big message box of the Prompt screen: `@` file picker, `/` saved prompts,
/// provider / model / mode selectors and Enviar (Ctrl+Enter).
class PromptComposer extends ConsumerStatefulWidget {
  const PromptComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.workspaceRoot,
    this.hintText,
    required this.attachments,
    required this.onAttach,
    required this.onRemoveAttachment,
    this.files = const [],
    this.onPickFiles,
    this.onRemoveFile,
    this.dropping = false,
    required this.provider,
    required this.model,
    required this.mode,
    required this.onProvider,
    required this.onModel,
    required this.onMode,
    required this.busy,
    this.blockedReason,
    required this.onSend,
    required this.onStop,
    this.onVibe,
    this.compareBar,
    this.onToggleCompare,
    this.onCompareSend,
    this.sendLabel,
    this.canSteer = false,
    this.stopLabel = 'Parar',
    this.effort,
    this.levelsLabel,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// Root for `git ls-files` (null = no workspace).
  final String? workspaceRoot;

  /// Placeholder of the field (null = the default one).
  final String? hintText;
  final List<String> attachments;
  final ValueChanged<String> onAttach;
  final ValueChanged<String> onRemoveAttachment;

  /// Absolute paths picked or dropped (images, PDFs, anything): they go with
  /// the next message.
  final List<String> files;
  final VoidCallback? onPickFiles;
  final ValueChanged<String>? onRemoveFile;

  /// A file is being dragged over the window.
  final bool dropping;
  final AgentProvider provider;
  final String model;
  final PromptMode mode;
  final ValueChanged<AgentProvider> onProvider;
  final ValueChanged<String> onModel;
  final ValueChanged<PromptMode> onMode;
  final bool busy;

  /// SPEC-118 R6: offers "Por níveis" in the mode switch (a VIBE, which has
  /// its worktree), with this text as its hint ([levelsOptionLabel], "Só
  /// Claude Code" where the provider has no levels); null hides it.
  final String? levelsLabel;

  /// Why Enviar is off for now (SPEC-071 R5: a VIBE's gate is running);
  /// shown above the buttons. Null = free.
  final String? blockedReason;
  final VoidCallback onSend;
  final VoidCallback onStop;

  /// "Fazer como tarefa" (SPEC-069 R1); null hides it.
  final VoidCallback? onVibe;

  /// The strip of sides A and B while Comparar is on (SPEC-079 R1); the
  /// model and mode then go on the sides.
  final Widget? compareBar;

  /// The Comparar switch (R1); null hides it.
  final VoidCallback? onToggleCompare;

  /// Ctrl+Shift+Enter: turns Comparar on and sends (R4); null = off.
  final VoidCallback? onCompareSend;

  /// Label of Enviar when free ("Enviar os dois").
  final String? sendLabel;

  /// A message during the turn directs it (Codex `turn/steer`, SPEC-096
  /// R7): Enviar stays on while busy.
  final bool canSteer;

  /// "Parar" / "Interromper" (the Codex turn is interrupted, R7).
  final String stopLabel;

  /// Effort shown next to the model ("gpt-6.2-sol · medium", R4).
  final String? effort;

  @override
  ConsumerState<PromptComposer> createState() => _PromptComposerState();
}

class _PromptComposerState extends ConsumerState<PromptComposer> {
  ComposerTrigger? _trigger;
  int _highlight = 0;

  /// Trigger the user closed with Esc (not reopened until it changes).
  int? _dismissedAt;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
  }

  @override
  void didUpdateWidget(PromptComposer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    super.dispose();
  }

  void _onText() {
    final c = widget.controller;
    final cursor = c.selection.isValid ? c.selection.extentOffset : -1;
    var t = triggerAt(c.text, cursor);
    if (t != null && t.start == _dismissedAt) t = null;
    if (t?.start != _trigger?.start || t?.char != _trigger?.char) {
      _highlight = 0;
    }
    if (t == null && _trigger == null) return;
    setState(() => _trigger = t);
  }

  /// Models of the composer: the Codex catalog read from `model/list`
  /// (SPEC-094 R8) — never the Claude aliases.
  List<String> _models() {
    if (widget.provider.id != ProviderCapabilities.codex.providerId) {
      return widget.provider.models;
    }
    final cache = codexModelsCache(ref.watch(appSettingsProvider));
    return [
      'inherit',
      for (final m in cache?.models ?? const <CodexModelInfo>[]) m.id,
      if (widget.model != 'inherit' && !(cache?.has(widget.model) ?? false))
        widget.model,
    ];
  }

  List<String> _files() {
    final root = widget.workspaceRoot;
    final t = _trigger;
    if (root == null || t == null || t.char != '@') return const [];
    final all = ref.watch(workspaceFilesProvider(root)).value ?? const [];
    return filterFiles(all, t.query);
  }

  List<SavedPrompt> _prompts() {
    final t = _trigger;
    if (t == null || t.char != '/') return const [];
    final q = t.query.toLowerCase();
    final all = ref.watch(savedPromptsProvider).value ?? const [];
    return [
      for (final p in all)
        if (p.command.contains(q) || p.description.toLowerCase().contains(q)) p,
    ];
  }

  void _pickFile(String path) {
    final t = _trigger;
    if (t == null) return;
    final c = widget.controller;
    final cursor = c.selection.isValid ? c.selection.extentOffset : t.start;
    replaceComposerRange(c, t.start, cursor, '@$path ');
    widget.onAttach(path);
    setState(() => _trigger = null);
    widget.focusNode.requestFocus();
  }

  Future<void> _pickPrompt(SavedPrompt p) async {
    final t = _trigger;
    setState(() => _trigger = null);
    await insertSavedPrompt(ref, widget.controller, p, trigger: t);
    widget.focusNode.requestFocus();
  }

  void _move(int delta, int count) {
    if (count == 0) return;
    setState(() => _highlight = (_highlight + delta) % count);
  }

  void _dismiss() => setState(() {
    _dismissedAt = _trigger?.start;
    _trigger = null;
  });

  @override
  Widget build(BuildContext context) {
    final files = _files();
    final prompts = _prompts();
    final trigger = _trigger;
    final showing = trigger != null;
    final count = trigger?.char == '@' ? files.length : prompts.length;
    final hi = count == 0 ? 0 : _highlight.clamp(0, count - 1);
    void choose() {
      if (count == 0) return;
      if (trigger!.char == '@') {
        _pickFile(files[hi]);
      } else {
        _pickPrompt(prompts[hi]);
      }
    }

    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
        if ((!widget.busy || widget.canSteer) && widget.blockedReason == null) {
          widget.onSend();
        }
      },
      if (widget.onCompareSend case final compare?)
        const SingleActivator(
          LogicalKeyboardKey.enter,
          control: true,
          shift: true,
        ): () {
          if (!widget.busy) compare();
        },
      if (showing) ...{
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _move(1, count),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _move(-1, count),
        const SingleActivator(LogicalKeyboardKey.escape): _dismiss,
        if (count > 0) ...{
          const SingleActivator(LogicalKeyboardKey.enter): choose,
          const SingleActivator(LogicalKeyboardKey.tab): choose,
        },
      },
    };

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showing)
                ComposerSuggestions(
                  trigger: trigger,
                  files: files,
                  prompts: prompts,
                  highlight: hi,
                  hasWorkspace: widget.workspaceRoot != null,
                  onFile: _pickFile,
                  onPrompt: _pickPrompt,
                ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.panel,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: widget.dropping
                        ? AppColors.amber
                        : SessionColors.selectedBorder,
                    width: widget.dropping ? 2 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.dropping)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Solte os arquivos aqui para anexar',
                          key: ValueKey('prompt-drop-hint'),
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.amber,
                          ),
                        ),
                      ),
                    if (widget.attachments.isNotEmpty ||
                        widget.files.isNotEmpty) ...[
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final a in widget.attachments)
                            FileChip(
                              path: a,
                              onRemove: () => widget.onRemoveAttachment(a),
                            ),
                          for (final f in widget.files)
                            AttachedFileChip(
                              path: f,
                              onRemove: widget.onRemoveFile == null
                                  ? null
                                  : () => widget.onRemoveFile!(f),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    CallbackShortcuts(
                      bindings: bindings,
                      child: TextField(
                        key: const ValueKey('prompt-field'),
                        controller: widget.controller,
                        focusNode: widget.focusNode,
                        minLines: 3,
                        maxLines: 10,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.5,
                          color: AppColors.text,
                        ),
                        decoration: InputDecoration.collapsed(
                          hintText: widget.busy && widget.canSteer
                              ? 'Mensagem com o turno rodando vai como '
                                    'direcionamento (turn/steer)…'
                              : widget.hintText ??
                                    'Pergunte qualquer coisa…  @ anexa arquivo  '
                                        '/ usa um prompt salvo',
                          hintStyle: const TextStyle(
                            fontSize: 14,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (widget.blockedReason case final reason?) ...[
                      Text(
                        reason,
                        key: const ValueKey('prompt-blocked-reason'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.amber,
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (widget.onPickFiles != null)
                                IconButton(
                                  key: const ValueKey('prompt-attach'),
                                  tooltip:
                                      'Anexar arquivos (ou arraste para cá)',
                                  visualDensity: VisualDensity.compact,
                                  iconSize: 18,
                                  color: AppColors.textSecondary,
                                  onPressed: widget.onPickFiles,
                                  icon: const Icon(Icons.attach_file),
                                ),
                              _ProviderButton(
                                active: widget.provider,
                                onSelected: widget.onProvider,
                              ),
                              if (widget.compareBar != null)
                                const Text(
                                  'o modelo e o modo vão nos lados',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textSecondary,
                                  ),
                                )
                              else ...[
                                _ModelButton(
                                  models: _models(),
                                  model: widget.model,
                                  effort: widget.effort,
                                  raw: !isClaudeCode(widget.provider.id),
                                  onSelected: widget.onModel,
                                ),
                                _ModeSwitch(
                                  mode: widget.mode,
                                  onSelected: widget.onMode,
                                  levelsLabel: widget.levelsLabel,
                                ),
                                Text(
                                  widget.mode.hint,
                                  key: const ValueKey('prompt-mode-hint'),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                              // SPEC-079 R1: in the wrap, so a narrow
                              // composer never overflows.
                              if (widget.onToggleCompare case final toggle?)
                                _CompareSwitch(
                                  on: widget.compareBar != null,
                                  onTap: widget.busy ? null : toggle,
                                ),
                              if (widget.onVibe case final onVibe?)
                                SmallButton(
                                  key: const ValueKey('prompt-vibe'),
                                  label: 'Fazer como tarefa',
                                  icon: Icons.bolt,
                                  height: 28,
                                  color: AppColors.lilac,
                                  background: Colors.transparent,
                                  semanticLabel:
                                      'Fazer como tarefa: pede direto ao '
                                      'agente num worktree próprio, sem spec',
                                  onTap: onVibe,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (widget.busy) ...[
                          SmallButton(
                            key: const ValueKey('prompt-stop'),
                            label: widget.stopLabel,
                            color: AppColors.red,
                            border: SessionColors.stopBorder,
                            height: 32,
                            onTap: widget.onStop,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Tooltip(
                          message: widget.blockedReason ?? '',
                          child: AmberButton(
                            key: const ValueKey('prompt-send'),
                            label: widget.busy && widget.canSteer
                                ? 'Direcionar'
                                : widget.busy
                                ? 'Respondendo…'
                                : widget.sendLabel ??
                                      (widget.blockedReason != null
                                          ? 'Verificando…'
                                          : 'Enviar'),
                            height: 32,
                            onTap:
                                (widget.busy && !widget.canSteer) ||
                                    widget.blockedReason != null
                                ? null
                                : widget.onSend,
                          ),
                        ),
                      ],
                    ),
                    if (widget.compareBar case final bar?) ...[
                      const SizedBox(height: 10),
                      bar,
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Comparar" (SPEC-079 R1): two columns; amber while on.
class _CompareSwitch extends StatelessWidget {
  const _CompareSwitch({required this.on, required this.onTap});

  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: on
          ? 'Desligar a comparação'
          : 'Comparar: o mesmo prompt em dois lados (Ctrl+Shift+Enter envia '
                'comparando)',
      child: Semantics(
        toggled: on,
        child: SmallButton(
          key: const ValueKey('prompt-compare'),
          label: 'Comparar',
          icon: Icons.view_column_outlined,
          height: 28,
          color: on ? AppColors.amber : AppColors.text,
          border: on ? AppColors.amber : AppColors.border,
          background: on ? AppColors.amberTint : AppColors.panel,
          onTap: onTap,
        ),
      ),
    );
  }
}

/// Chip of a picked / dropped file (name + remove), with an image mark.
class AttachedFileChip extends StatelessWidget {
  const AttachedFileChip({super.key, required this.path, this.onRemove});

  final String path;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final name = path.split(RegExp(r'[/\\]')).last;
    final image = imageMediaType(path) != null;
    return Tooltip(
      message: path,
      child: Container(
        key: ValueKey('attached-chip-$path'),
        height: 26,
        padding: EdgeInsets.only(left: 8, right: onRemove == null ? 8 : 4),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: AppColors.amber),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              image ? Icons.image_outlined : Icons.attach_file,
              size: 13,
              color: AppColors.amber,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: AppColors.text),
              ),
            ),
            if (onRemove != null)
              InkWell(
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: AppIcon(
                    AppIcons.close,
                    size: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// `@file` chip (composer and context panel).
class FileChip extends StatelessWidget {
  const FileChip({super.key, required this.path, this.onRemove});

  final String path;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final name = pathlib.basename(path);
    return Tooltip(
      message: path,
      child: Container(
        key: ValueKey('file-chip-$path'),
        height: 26,
        padding: EdgeInsets.only(left: 8, right: onRemove == null ? 8 : 4),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                '@$name',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ),
            if (onRemove != null)
              InkWell(
                onTap: onRemove,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: AppIcon(
                    AppIcons.close,
                    size: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// `@` file / `/` saved-prompt suggestions above a composer (Prompt and
/// Sessões; UX v2, U4).
class ComposerSuggestions extends StatelessWidget {
  const ComposerSuggestions({
    super.key,
    required this.trigger,
    required this.files,
    required this.prompts,
    required this.highlight,
    required this.hasWorkspace,
    required this.onFile,
    required this.onPrompt,
  });

  final ComposerTrigger trigger;
  final List<String> files;
  final List<SavedPrompt> prompts;
  final int highlight;
  final bool hasWorkspace;
  final ValueChanged<String> onFile;
  final ValueChanged<SavedPrompt> onPrompt;

  @override
  Widget build(BuildContext context) {
    final isFile = trigger.char == '@';
    final empty = isFile
        ? (hasWorkspace ? 'Nenhum arquivo encontrado.' : 'Sem workspace.')
        : 'Nenhum prompt salvo com esse nome.';
    final n = isFile ? files.length : prompts.length;
    Widget row(int i) {
      final on = i == highlight;
      final Widget child;
      final VoidCallback tap;
      if (isFile) {
        final f = files[i];
        tap = () => onFile(f);
        child = Text(
          f,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 12,
            color: AppColors.text,
          ),
        );
      } else {
        final p = prompts[i];
        tap = () => onPrompt(p);
        child = Row(
          children: [
            Text(
              '/${p.command}',
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 12,
                color: AppColors.amber,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                p.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        );
      }
      return Material(
        color: on ? AppColors.amberTint : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          key: ValueKey(
            isFile
                ? 'suggest-file-${files[i]}'
                : 'suggest-prompt-'
                      '${prompts[i].command}',
          ),
          borderRadius: BorderRadius.circular(6),
          onTap: tap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: child,
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('prompt-suggestions'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(maxHeight: 220),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SessionColors.selectedBorder),
      ),
      child: n == 0
          ? Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                empty,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            )
          : ListView.builder(
              shrinkWrap: true,
              itemCount: n,
              itemBuilder: (_, i) => row(i),
            ),
    );
  }
}

class _ProviderButton extends StatelessWidget {
  const _ProviderButton({required this.active, required this.onSelected});

  final AgentProvider active;
  final ValueChanged<AgentProvider> onSelected;

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) {
        final all = ref.watch(agentProvidersProvider);
        final flows = ref.watch(providerFlowsProvider);
        // R11: a provider not released for the Prompt stays listed, locked.
        // SPEC-096 R10a: the Codex without the sandbox stays listed, locked.
        bool noSandbox(AgentProvider p) =>
            p.id == ProviderCapabilities.codex.providerId &&
            ref
                    .watch(providerAvailabilityProvider(p.id))
                    .value
                    ?.sandboxWarning !=
                null;
        bool usable(AgentProvider p) =>
            p.enabled && flows.allows(p.id, AppFlow.prompt) && !noSandbox(p);
        return PopupMenuButton<String>(
          key: const ValueKey('prompt-provider'),
          tooltip: 'Provedor',
          color: AppColors.surfaceRaisedSolid,
          position: PopupMenuPosition.over,
          onSelected: (id) => onSelected(all.firstWhere((p) => p.id == id)),
          itemBuilder: (_) => [
            for (final p in all)
              PopupMenuItem<String>(
                key: ValueKey('provider-${p.id}'),
                value: p.id,
                enabled: usable(p),
                height: 36,
                child: Row(
                  children: [
                    if (hasProviderIdentity(p.id))
                      ProviderLogo(p.id, size: 14)
                    else
                      Dot(usable(p) ? AppColors.amber : AppColors.textMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        p.displayName,
                        style: TextStyle(
                          fontSize: 12,
                          color: usable(p)
                              ? AppColors.text
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Text(
                      flows.isOff(p.id)
                          ? providerOffLabel
                          : p.id == active.id
                          ? 'ativo'
                          : !p.enabled
                          ? 'em breve'
                          : usable(p)
                          ? ''
                          : noSandbox(p)
                          ? 'Sandbox do Codex indisponível'
                          : 'Só Claude Code por enquanto',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: SessionColors.approvalBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: SessionColors.approvalBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasProviderIdentity(active.id))
                  ProviderLogo(active.id, size: 14)
                else
                  AppIcon(active.icon, size: 14, color: AppColors.amber),
                const SizedBox(width: 6),
                Text(
                  active.displayName,
                  style: const TextStyle(fontSize: 12, color: AppColors.amber),
                ),
                const SizedBox(width: 6),
                AppIcon(AppIcons.chevronUp, size: 12, color: AppColors.amber),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ModelButton extends StatelessWidget {
  const _ModelButton({
    required this.models,
    required this.model,
    required this.onSelected,
    this.effort,
    this.raw = false,
  });

  final List<String> models;
  final String model;
  final ValueChanged<String> onSelected;
  final String? effort;

  /// Codex ids are shown as they are ("gpt-6.2-sol", not "Gpt-6.2-sol").
  final bool raw;

  String _label(String m) =>
      raw && m != 'inherit' && m.isNotEmpty ? m : modelLabel(m);

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      key: const ValueKey('prompt-model'),
      tooltip: 'Modelo (vale a partir da próxima mensagem)',
      color: AppColors.surfaceRaisedSolid,
      position: PopupMenuPosition.over,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final m in models)
          PopupMenuItem(
            value: m,
            height: 34,
            child: Text(_label(m), style: const TextStyle(fontSize: 12)),
          ),
      ],
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.border),
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            effort == null || effort == 'default'
                ? _label(model)
                : '${_label(model)} · $effort',
            key: const ValueKey('prompt-model-label'),
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({
    required this.mode,
    required this.onSelected,
    this.levelsLabel,
  });

  final PromptMode mode;
  final ValueChanged<PromptMode> onSelected;
  final String? levelsLabel;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Wrap(
        children: [
          for (final m in [
            ...PromptMode.selectable,
            if (levelsLabel != null) PromptMode.levels,
            if (!PromptMode.selectable.contains(mode) &&
                (mode != PromptMode.levels || levelsLabel == null))
              mode,
          ])
            Tooltip(
              message: m == PromptMode.levels ? levelsLabel ?? m.hint : '',
              child: Material(
                color: m == mode ? AppColors.amberTint : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                child: InkWell(
                  key: ValueKey('mode-${m.name}'),
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => onSelected(m),
                  child: Container(
                    height: 24,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        m.label,
                        style: TextStyle(
                          fontSize: 12,
                          color: m == mode
                              ? AppColors.amber
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
