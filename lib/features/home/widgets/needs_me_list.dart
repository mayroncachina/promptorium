// SPEC-123 T3 · The list of the box "Para você" (R6, R8–R12; canvas 1–8):
// the header with the scope, the tabs Abertos / Adiados / Dispensados, the
// band filter, the rows by band and the empty box. The keys of R9 live in
// [NeedsMeKeys], around the list and the detail.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../activities/activity.dart' show ActivityPose;
import '../../activities/widgets/robot_avatar.dart';
import '../../board/widgets/step_decision_parts.dart' show StepKbd;
import '../../repository/hygiene/hygiene_tab.dart' show HygieneHomeCard;
import '../../resume/widgets/since_last_visit.dart';
import '../../sessions/widgets/session_style.dart';
import '../need_actions.dart';
import '../needs_me.dart';

// --- look ---------------------------------------------------------------------------

/// The dot of each band (canvas: amber, red, lilac, teal).
Color needBandColor(NeedBand b) => switch (b) {
  NeedBand.agent => AppColors.amber,
  NeedBand.delivery => AppColors.red,
  NeedBand.decide => AppColors.lilac,
  NeedBand.review => AppColors.teal,
};

/// The icon of an item without a robot.
IconData needKindIcon(NeedKind k) => switch (k) {
  NeedKind.approval => Icons.lock_open_outlined,
  NeedKind.question => Icons.chat_bubble_outline,
  NeedKind.plan => Icons.checklist,
  NeedKind.secret => Icons.key_outlined,
  NeedKind.step => Icons.rule,
  NeedKind.automation => Icons.auto_mode,
  NeedKind.duel => Icons.compare_arrows,
  NeedKind.conflict => Icons.call_split,
  NeedKind.pr => Icons.merge_type,
  NeedKind.interrupted => Icons.pause_circle_outline,
  NeedKind.prep => Icons.build_outlined,
  NeedKind.activity => Icons.bolt_outlined,
  NeedKind.review => Icons.rate_review_outlined,
  NeedKind.questions => Icons.help_outline,
  NeedKind.issue => Icons.block,
  NeedKind.bug => Icons.bug_report_outlined,
  NeedKind.debtSuggestion => Icons.work_outline,
  NeedKind.piggyback => Icons.receipt_long_outlined,
  NeedKind.decision => Icons.signpost_outlined,
};

/// The robot of the agent, or the icon of the kind (R8).
class NeedAvatar extends StatelessWidget {
  const NeedAvatar({
    super.key,
    required this.kind,
    this.seed,
    this.band,
    this.size = 26,
  });

  final NeedKind? kind;
  final String? seed;
  final NeedBand? band;
  final double size;

  @override
  Widget build(BuildContext context) {
    final s = seed;
    if (s != null && band == NeedBand.agent) {
      return SizedBox(
        width: size,
        height: size,
        child: Center(
          child: RobotAvatar(seed: s, pose: ActivityPose.wave, size: size * .8),
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppColors.panelSolid,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: SessionColors.selectedBorder),
      ),
      child: Icon(
        kind == null ? Icons.inbox_outlined : needKindIcon(kind!),
        size: size * .55,
        color: AppColors.textSecondary,
      ),
    );
  }
}

/// `SPEC-002 · etapa 3` in its little box.
class NeedRefChip extends StatelessWidget {
  const NeedRefChip(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: AppColors.borderHover),
    ),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 10.5,
        height: 1.5,
        color: AppColors.textSecondary,
      ),
    ),
  );
}

/// A coloured label: `crítica grave`, `crítico`, `cancelada`, `ASK`.
class NeedLabel extends StatelessWidget {
  const NeedLabel(this.text, {super.key, this.tone = NeedBadgeTone.neutral});

  final String text;
  final NeedBadgeTone tone;

  @override
  Widget build(BuildContext context) {
    final (border, color, bg) = switch (tone) {
      NeedBadgeTone.critical => (
        const Color(0xFF6E3A33),
        AppColors.red,
        SessionColors.delBg,
      ),
      NeedBadgeTone.warning => (
        SessionColors.approvalBorder,
        AppColors.amber,
        SessionColors.approvalBg,
      ),
      NeedBadgeTone.neutral => (
        AppColors.borderHover,
        AppColors.textSecondary,
        AppColors.surfaceRaisedSolid,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: AppFonts.mono,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// `1 · Agente parado`, in the colour of the band.
class NeedBandChip extends StatelessWidget {
  const NeedBandChip(this.band, {super.key});

  final NeedBand band;

  @override
  Widget build(BuildContext context) {
    final c = needBandColor(band);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.withValues(alpha: .7)),
      ),
      child: Text(
        '${band.number} · ${band.label}',
        style: TextStyle(
          fontFamily: AppFonts.mono,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: c,
        ),
      ),
    );
  }
}

/// A row of small buttons glued together (the scope, the band filter).
class NeedSegments<T> extends StatelessWidget {
  const NeedSegments({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onSelect,
    this.keyOf,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onSelect;
  final Key Function(T)? keyOf;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.borderHover),
    ),
    clipBehavior: Clip.antiAlias,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, v) in values.indexed)
          Semantics(
            selected: v == selected,
            button: true,
            child: InkWell(
              key: keyOf?.call(v),
              onTap: () => onSelect(v),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: v == selected
                      ? SessionColors.approvalBg
                      : AppColors.panelSolid,
                  border: i == values.length - 1
                      ? null
                      : const Border(
                          right: BorderSide(color: AppColors.borderHover),
                        ),
                ),
                child: Text(
                  label(v),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: v == selected ? FontWeight.w600 : null,
                    color: v == selected
                        ? AppColors.amber
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

// --- the actions of the screen -------------------------------------------------------

/// The toast of an action of the box, with `U` when it can be undone.
void showNeedToast(
  BuildContext context,
  String strong,
  String rest, {
  bool undoable = false,
  String? note,
  IconData icon = Icons.check,
}) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showAppToast(
      SnackBar(
        key: const ValueKey('need-toast'),
        // Wider than the other toasts: the action, the item and the note.
        width: note == null ? null : 640,
        content: DefaultTextStyle.merge(
          style: const TextStyle(fontFamily: AppFonts.sans),
          child: Row(
            children: [
              Icon(icon, size: 16, color: AppColors.teal),
              const SizedBox(width: 10),
              // The action and the item wrap (up to 2 lines) and the note
              // goes under them: on one line they cut each other (E2E M7).
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: strong,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          TextSpan(text: rest),
                        ],
                      ),
                      key: const ValueKey('need-toast-text'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (note != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        note,
                        key: const ValueKey('need-toast-note'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (undoable) ...[
                const SizedBox(width: 12),
                const StepKbd('U'),
                const SizedBox(width: 6),
                const Text(
                  'desfaz',
                  style: TextStyle(fontSize: 12, color: AppColors.teal),
                ),
              ],
            ],
          ),
        ),
      ),
    );
}

/// What a row, the detail and a key do on an item: the shared code of
/// `need_actions.dart`, plus the toast.
class NeedBoxActions {
  NeedBoxActions(this.context, this.ref, {this.anchor});

  final BuildContext context;
  final WidgetRef ref;

  /// Where the snooze menu opens (the selected row).
  final Rect? Function()? anchor;

  Future<void> answer(NeedItem item, {required bool approve}) async {
    final a = item.approval;
    if (a == null) return;
    final done = await answerNeed(ref.read, item, approve: approve);
    if (!done || !context.mounted) return;
    showNeedToast(
      context,
      approve ? 'Aprovado' : 'Recusado',
      ' · ${item.title} na ${item.ref}. '
      '${approve ? 'O agente continuou.' : 'O agente foi avisado.'}',
      note: 'o item saiu da caixa, do menu e da bandeja',
    );
  }

  Future<void> open(NeedItem item, {FocusNode? returnFocus}) =>
      openNeed(context, ref, item, returnFocus: returnFocus);

  Future<void> snooze(NeedItem item, [NeedSnoozeOption? option]) async {
    final now = ref.read(needClockProvider)();
    final o =
        option ??
        await showNeedSnoozeMenu(
          context,
          item,
          anchor: anchor?.call() ?? _center(),
          now: now,
        );
    if (o == null) return;
    await snoozeNeed(ref.read, item, o);
    if (!context.mounted) return;
    final until = needSnoozeUntil(o, item.band, now: now);
    showNeedToast(
      context,
      'Adiado',
      ' ${_untilText(until, now)} · ${item.ref}',
      undoable: true,
      icon: Icons.schedule,
    );
  }

  static String _untilText(DateTime? until, DateTime now) {
    if (until == null) return 'até a próxima mudança';
    final label = needReturnLabel(until, now);
    return 'até ${label.startsWith('às ') ? label.substring(3) : label}';
  }

  Future<void> dismiss(NeedItem item) async {
    if (!item.dismissible) {
      showNeedToast(
        context,
        'Não dá para dispensar',
        ' · a faixa ${item.band.label} só pode ser adiada.',
        icon: Icons.info_outline,
      );
      return;
    }
    if (needsDismissConfirm(item) && !await confirmDismissNeed(context, item)) {
      return;
    }
    await dismissNeed(ref.read, item);
    if (!context.mounted) return;
    showNeedToast(
      context,
      item.kind == NeedKind.debtSuggestion ? 'Sugestão recusada' : 'Dispensado',
      ' · ${item.kind == NeedKind.debtSuggestion ? item.title : item.ref}',
      undoable: true,
    );
  }

  Future<void> undo() async {
    final key = ref.read(needLastActionProvider)?.undo.key;
    if (!await undoLastNeed(ref.read)) return;
    // The item comes back selected: `A` / `R` / `D` act on it, not on
    // whatever the index pointed at while it was out (E2E M5).
    if (key != null) {
      final s = ref.read(needSelectionProvider);
      ref.read(needSelectionProvider.notifier).set((key: key, index: s.index));
    }
    if (!context.mounted) return;
    showNeedToast(context, 'Desfeito', ' · o item voltou para a caixa');
  }

  Rect _center() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return Rect.zero;
    return box.localToGlobal(Offset.zero) & box.size;
  }
}

// --- the keys -----------------------------------------------------------------------

/// The keys of the box (R9) over [child] (the list and the detail): `J` /
/// `K` and the arrows, `Enter`, `A`, `R`, `S`, `D`, `U`, `1` to `4` and `0`.
/// A text field or a button with the focus keeps its own keys.
class NeedsMeKeys extends ConsumerStatefulWidget {
  const NeedsMeKeys({super.key, required this.child, required this.rowKey});

  final Widget child;

  /// The selected row (the anchor of the snooze menu).
  final GlobalKey rowKey;

  @override
  ConsumerState<NeedsMeKeys> createState() => _NeedsMeKeysState();
}

class _NeedsMeKeysState extends ConsumerState<NeedsMeKeys> {
  final _node = FocusNode(debugLabel: 'needs-me');

  @override
  void initState() {
    super.initState();
    // Arriving at the Início, the box takes the keys (unless a field of
    // the shell has them).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_typing) _node.requestFocus();
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  Rect? _anchor() {
    final box = widget.rowKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  NeedBoxActions get _actions => NeedBoxActions(context, ref, anchor: _anchor);

  bool get _typing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        (ctx.widget is EditableText ||
            ctx.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  /// After a filter: the item the detail shows is selected by its key, so
  /// an item coming back (an undo landing late) does not move the
  /// selection under the next key (E2E M5).
  void _pinSelection() {
    final items = ref.read(needsMeShownProvider);
    final current = selectedNeedOf(items, ref.read(needSelectionProvider));
    if (current == null) return;
    ref.read(needSelectionProvider.notifier).set((
      key: current.key,
      index: items.indexOf(current),
    ));
  }

  void _move(List<NeedItem> items, int by) {
    if (items.isEmpty) return;
    final s = ref.read(needSelectionProvider);
    final current = selectedNeedOf(items, s);
    final at = current == null ? 0 : items.indexOf(current);
    final next = (at + by).clamp(0, items.length - 1);
    ref.read(needSelectionProvider.notifier).set((
      key: items[next].key,
      index: next,
    ));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = widget.rowKey.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(ctx, alignment: .5);
      }
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (_typing) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final tab = ref.read(needTabProvider);
    // The band filter and the undo work on every tab.
    final bands = {
      LogicalKeyboardKey.digit1: 0,
      LogicalKeyboardKey.digit2: 1,
      LogicalKeyboardKey.digit3: 2,
      LogicalKeyboardKey.digit4: 3,
    };
    if (bands[k] case final i?) {
      ref.read(needBandFilterProvider.notifier).set(NeedBand.values[i]);
      _pinSelection();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.digit0) {
      ref.read(needBandFilterProvider.notifier).set(null);
      _pinSelection();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyU) {
      _actions.undo();
      return KeyEventResult.handled;
    }
    if (tab != NeedTab.open) return KeyEventResult.ignored;
    if (e is KeyRepeatEvent &&
        !{
          _down,
          _up,
          LogicalKeyboardKey.keyJ,
          LogicalKeyboardKey.keyK,
        }.contains(k)) {
      return KeyEventResult.ignored;
    }
    final items = ref.read(needsMeShownProvider);
    if (k == _down || k == LogicalKeyboardKey.keyJ) {
      _move(items, 1);
      return KeyEventResult.handled;
    }
    if (k == _up || k == LogicalKeyboardKey.keyK) {
      _move(items, -1);
      return KeyEventResult.handled;
    }
    final item = selectedNeedOf(items, ref.read(needSelectionProvider));
    if (item == null) return KeyEventResult.ignored;
    final a = _actions;
    switch (k) {
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        // A focused button answers its own Enter.
        if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
        a.open(item, returnFocus: _node);
      case LogicalKeyboardKey.keyA when item.approvable:
        a.answer(item, approve: true);
      case LogicalKeyboardKey.keyR when item.approvable:
        a.answer(item, approve: false);
      case LogicalKeyboardKey.keyS:
        a.snooze(item);
      case LogicalKeyboardKey.keyD:
        a.dismiss(item);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static const _down = LogicalKeyboardKey.arrowDown;
  static const _up = LogicalKeyboardKey.arrowUp;

  @override
  Widget build(BuildContext context) {
    ref.listen(needFocusRequestProvider, (_, _) => _node.requestFocus());
    return Focus(
      focusNode: _node,
      onKeyEvent: _onKey,
      child: Listener(
        // A click anywhere in the box gives it the keys back.
        onPointerDown: (_) {
          if (!_node.hasFocus) _node.requestFocus();
        },
        child: widget.child,
      ),
    );
  }
}

// --- the column -----------------------------------------------------------------

/// The list column (canvas 1): title, scope, tabs, band filter, the body
/// of the tab.
class NeedsMeColumn extends ConsumerWidget {
  const NeedsMeColumn({super.key, required this.rowKey, this.workspacePath});

  final GlobalKey rowKey;

  /// The active workspace (the hygiene card).
  final String? workspacePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(needTabProvider);
    final scope = ref.watch(needScopeProvider);
    final band = ref.watch(needBandFilterProvider);
    final all = ref.watch(needsMeProvider);
    final scoped = ref.watch(needsMeScopedProvider);
    final active = ref.watch(activeWorkspaceProvider);
    final inScope = scope == NeedScope.all
        ? (int? _) => true
        : (int? id) => id == active?.id;
    final snoozed = [
      for (final s in ref.watch(needSnoozedProvider))
        if (inScope(s.workspaceId)) s,
    ];
    final dismissed = [
      for (final s in ref.watch(needDismissedProvider))
        if (inScope(s.workspaceId)) s,
    ];
    final workspaces = {for (final i in all) i.workspaceId: i.workspaceName};
    final manyWorkspaces =
        scope == NeedScope.all &&
        (ref.watch(workspacesProvider).value?.length ?? 1) > 1;

    final String summary;
    switch (tab) {
      case NeedTab.open when scoped.isEmpty:
        summary = 'Nada espera uma decisão sua. O resto está andando sozinho.';
      case NeedTab.open when scope == NeedScope.active:
        final out = all.length - scoped.length;
        final others = {
          for (final i in all)
            if (i.workspaceId != active?.id) i.workspaceName,
        };
        summary =
            '${scoped.length} de ${all.length} '
            '${all.length == 1 ? 'item' : 'itens'} · só ${active?.name ?? ''}.'
            '${out == 0 ? '' : ' ${out == 1 ? 'O outro está' : 'Os outros $out estão'} em ${others.join(', ')}.'}';
      case NeedTab.open:
        final n = scoped.length;
        final wsCount = workspaces.length;
        summary =
            '$n ${n == 1 ? 'item espera' : 'itens esperam'} uma decisão sua'
            '${wsCount > 1 ? ' em $wsCount workspaces' : ''}. '
            'O resto está andando sozinho.';
      case NeedTab.snoozed:
        summary = 'Adiados não contam no menu, no radar nem nas notificações.';
      case NeedTab.dismissed:
        summary =
            'Dispensados nos últimos 30 dias. Um item só volta se a fonte '
            'mudar de estado.';
    }

    return Column(
      key: const ValueKey('home-inbox'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Para você',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summary,
                      key: const ValueKey('home-summary'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              NeedSegments<NeedScope>(
                values: NeedScope.values,
                selected: scope,
                keyOf: (s) => ValueKey('need-scope-${s.name}'),
                label: (s) => s == NeedScope.all
                    ? 'Todos os workspaces'
                    : 'Só este workspace',
                onSelect: ref.read(needScopeProvider.notifier).set,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Container(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final t in NeedTab.values)
                          _TabButton(
                            tab: t,
                            count: switch (t) {
                              NeedTab.open => scoped.length,
                              NeedTab.snoozed => snoozed.length,
                              NeedTab.dismissed => dismissed.length,
                            },
                            selected: t == tab,
                            onTap: () =>
                                ref.read(needTabProvider.notifier).set(t),
                          ),
                      ],
                    ),
                  ),
                ),
                const Text(
                  'Faixa',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
                const SizedBox(width: 6),
                NeedSegments<NeedBand?>(
                  values: const [null, ...NeedBand.values],
                  selected: band,
                  keyOf: (b) => ValueKey('need-band-${b?.number ?? 0}'),
                  label: (b) => b == null ? 'Todas' : '${b.number}',
                  onSelect: ref.read(needBandFilterProvider.notifier).set,
                ),
                const SizedBox(height: 36),
              ],
            ),
          ),
        ),
        Expanded(
          child: switch (tab) {
            NeedTab.open when scoped.isEmpty => _EmptyBox(
              snoozed: snoozed,
              dismissed: dismissed.length,
              workspacePath: workspacePath,
            ),
            NeedTab.open => _OpenList(
              rowKey: rowKey,
              manyWorkspaces: manyWorkspaces,
              workspacePath: workspacePath,
            ),
            NeedTab.snoozed => _SnoozedList(
              items: snoozed,
              manyWorkspaces: manyWorkspaces,
              workspaces: workspaces,
            ),
            NeedTab.dismissed => _DismissedList(
              items: dismissed,
              manyWorkspaces: manyWorkspaces,
              workspaces: workspaces,
            ),
          },
        ),
      ],
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    required this.tab,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final NeedTab tab;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: InkWell(
      key: ValueKey('need-tab-${tab.name}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? AppColors.amber : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            Text(
              tab.label,
              style: TextStyle(
                fontSize: 13,
                color: selected ? AppColors.text : AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '$count',
              key: ValueKey('need-tab-count-${tab.name}'),
              style: TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 11,
                color: selected ? AppColors.amber : AppColors.textMuted,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

// --- Abertos ------------------------------------------------------------------------

class _OpenList extends ConsumerWidget {
  const _OpenList({
    required this.rowKey,
    required this.manyWorkspaces,
    this.workspacePath,
  });

  final GlobalKey rowKey;
  final bool manyWorkspaces;
  final String? workspacePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(needsMeShownProvider);
    final selection = ref.watch(needSelectionProvider);
    final selected = selectedNeedOf(items, selection);
    final now = ref.watch(needNowProvider);
    final bands = <NeedBand, List<NeedItem>>{};
    for (final i in items) {
      (bands[i.band] ??= []).add(i);
    }
    var index = 0;
    return ListView(
      key: const ValueKey('need-list'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        // SPEC-080 R12: what the "Retomar" card left unresolved.
        const SinceLastVisit(),
        if (workspacePath case final path?)
          HygieneHomeCard(workspacePath: path),
        if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Nada nesta faixa. 0 limpa o filtro.',
              key: ValueKey('need-band-empty'),
              style: TextStyle(color: AppColors.textMuted),
            ),
          ),
        for (final MapEntry(key: band, value: list) in bands.entries) ...[
          _BandTitle(band: band, count: list.length),
          const SizedBox(height: 6),
          for (final it in list) ...[
            () {
              final i = index++;
              final on = it.key == selected?.key;
              return NeedRow(
                key: on ? rowKey : ValueKey('need-row-${it.key}'),
                item: it,
                selected: on,
                showWorkspace: manyWorkspaces,
                now: now,
                onSelect: () => ref.read(needSelectionProvider.notifier).set((
                  key: it.key,
                  index: i,
                )),
              );
            }(),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

class _BandTitle extends StatelessWidget {
  const _BandTitle({required this.band, required this.count});

  final NeedBand band;
  final int count;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 2, top: 2),
    child: Row(
      key: ValueKey('need-band-title-${band.name}'),
      children: [
        Dot(needBandColor(band), size: 7),
        const SizedBox(width: 8),
        Text(
          band.label.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: .8,
            fontWeight: FontWeight.w600,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '· $count',
          style: const TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 11,
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            band.hint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
          ),
        ),
      ],
    ),
  );
}

/// One item (R8): robot or icon, reference and title with the badges, the
/// reason, the workspace, the age and the quick actions.
class NeedRow extends ConsumerWidget {
  const NeedRow({
    super.key,
    required this.item,
    required this.selected,
    required this.onSelect,
    required this.now,
    this.showWorkspace = false,
  });

  final NeedItem item;
  final bool selected;
  final VoidCallback onSelect;
  final DateTime now;
  final bool showWorkspace;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = NeedBoxActions(context, ref);
    final a = item.approval;
    final id = item.key;
    return Semantics(
      selected: selected,
      label: '${item.ref}: ${item.title}. ${item.reason}',
      child: Material(
        color: selected ? const Color(0xFF1D1910) : AppColors.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
          side: BorderSide(
            color: selected ? AppColors.amber : const Color(0xFF232933),
          ),
        ),
        child: InkWell(
          key: ValueKey('need-item-$id'),
          borderRadius: BorderRadius.circular(9),
          canRequestFocus: false,
          onTap: onSelect,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 42),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                children: [
                  NeedAvatar(kind: item.kind, seed: item.seed, band: item.band),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 150),
                              child: NeedRefChip(item.ref),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            for (final b in item.badges) ...[
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 110,
                                ),
                                child: NeedLabel(b.label, tone: b.tone),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text.rich(
                          TextSpan(
                            children: [
                              const TextSpan(
                                text: '! ',
                                style: TextStyle(
                                  color: AppColors.amber,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(text: item.reason),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (showWorkspace) ...[
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 90),
                      child: Text(
                        item.workspaceName,
                        key: ValueKey('need-ws-$id'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: AppFonts.mono,
                          fontSize: 10.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  SizedBox(
                    width: 66,
                    child: Text(
                      needAge(item.since, now),
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (a != null && !needsChoice(a)) ...[
                    SmallButton(
                      key: ValueKey('need-approve-$id'),
                      label: 'Aprovar',
                      height: 26,
                      color: AppColors.teal,
                      background: SessionColors.runningToolBg,
                      border: SessionColors.runningToolBorder,
                      onTap: () => actions.answer(item, approve: true),
                    ),
                    const SizedBox(width: 6),
                    SmallButton(
                      key: ValueKey('need-refuse-$id'),
                      label: 'Recusar',
                      height: 26,
                      background: AppColors.panelSolid,
                      onTap: () => actions.answer(item, approve: false),
                    ),
                  ] else
                    SmallButton(
                      key: ValueKey('need-open-$id'),
                      label: a != null ? 'Responder' : 'Abrir',
                      height: 26,
                      background: AppColors.panelSolid,
                      onTap: () => actions.open(item),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// --- Adiados and Dispensados ------------------------------------------------------------

class _StoredRow extends StatelessWidget {
  const _StoredRow({
    super.key,
    required this.entry,
    required this.line,
    required this.button,
    required this.onTap,
    this.trailingBadge,
    this.workspace,
  });

  final NeedSnoozed entry;
  final InlineSpan line;
  final String button;
  final VoidCallback onTap;
  final Widget? trailingBadge;
  final String? workspace;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(9),
      border: Border.all(color: const Color(0xFF232933)),
    ),
    child: Row(
      children: [
        NeedAvatar(kind: entry.kind),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 150),
                    child: NeedRefChip(entry.ref),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                  if (trailingBadge != null) ...[
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: trailingBadge!,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text.rich(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        if (workspace != null) ...[
          const SizedBox(width: 8),
          Text(
            workspace!,
            style: const TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 10.5,
              color: AppColors.textMuted,
            ),
          ),
        ],
        const SizedBox(width: 8),
        SmallButton(
          key: ValueKey('need-stored-action-${entry.key}'),
          label: button,
          height: 26,
          background: AppColors.panelSolid,
          onTap: onTap,
        ),
      ],
    ),
  );
}

class _SnoozedList extends ConsumerWidget {
  const _SnoozedList({
    required this.items,
    required this.manyWorkspaces,
    required this.workspaces,
  });

  final List<NeedSnoozed> items;
  final bool manyWorkspaces;
  final Map<int, String> workspaces;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(needNowProvider);
    return ListView(
      key: const ValueKey('need-snoozed'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (items.isEmpty)
          const Text(
            'Nada adiado.',
            style: TextStyle(color: AppColors.textMuted),
          ),
        for (final s in items) ...[
          _StoredRow(
            key: ValueKey('need-snoozed-${s.key}'),
            entry: s,
            trailingBadge: s.item == null ? null : NeedBandChip(s.item!.band),
            workspace: manyWorkspaces
                ? s.item?.workspaceName ?? workspaces[s.workspaceId]
                : null,
            line: TextSpan(
              children: [
                if (s.item != null) TextSpan(text: '${s.item!.reason} · '),
                TextSpan(
                  text: s.until == null
                      ? 'volta quando o item mudar'
                      : 'volta ',
                ),
                if (s.until case final until?) ...[
                  TextSpan(
                    text: needReturnLabel(until, now),
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.text,
                    ),
                  ),
                  const TextSpan(text: ' ou quando o item mudar'),
                ],
              ],
            ),
            button: 'Trazer de volta',
            onTap: () => bringBackNeed(ref.read, s),
          ),
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

class _DismissedList extends ConsumerWidget {
  const _DismissedList({
    required this.items,
    required this.manyWorkspaces,
    required this.workspaces,
  });

  final List<NeedSnoozed> items;
  final bool manyWorkspaces;
  final Map<int, String> workspaces;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(needNowProvider);
    final names = {
      for (final w
          in ref.watch(workspacesProvider).value ?? const <Workspace>[])
        w.id: w.name,
    };
    return ListView(
      key: const ValueKey('need-dismissed'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        for (final s in items) ...[
          _StoredRow(
            key: ValueKey('need-dismissed-${s.key}'),
            entry: s,
            trailingBadge: switch (s.kind) {
              NeedKind.debtSuggestion => const NeedLabel(
                'recusada',
                tone: NeedBadgeTone.critical,
              ),
              _ => switch (s.item?.badges.firstOrNull) {
                final b? => NeedLabel(b.label, tone: b.tone),
                null => null,
              },
            },
            workspace: manyWorkspaces
                ? names[s.workspaceId] ?? workspaces[s.workspaceId]
                : null,
            line: TextSpan(
              text:
                  'Dispensado ${needAge(s.dismissedAt!, now)} · '
                  '${s.reason ?? 'só saiu da caixa'}',
            ),
            button: 'Desfazer',
            onTap: () => undoDismissedNeed(ref.read, s),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 4),
        Text(
          items.isEmpty
              ? 'Nada dispensado nos últimos 30 dias. Só as faixas Para '
                    'decidir e Para revisar podem ser dispensadas.'
              : 'Só as faixas Para decidir e Para revisar podem ser '
                    'dispensadas.',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

// --- empty ------------------------------------------------------------------------

/// "Nada esperando por você" (R12, canvas 8).
class _EmptyBox extends ConsumerWidget {
  const _EmptyBox({
    required this.snoozed,
    required this.dismissed,
    this.workspacePath,
  });

  final List<NeedSnoozed> snoozed;
  final int dismissed;
  final String? workspacePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(needNowProvider);
    // The next to come back: the list is sorted by time.
    final next = snoozed.where((s) => s.until != null).firstOrNull;
    final n = snoozed.length;
    return ListView(
      key: const ValueKey('need-empty'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        const SinceLastVisit(),
        if (workspacePath case final path?)
          HygieneHomeCard(workspacePath: path),
        const SizedBox(height: 120),
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: SessionColors.runningToolBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: SessionColors.runningToolBorder),
            ),
            child: const Icon(
              Icons.inbox_outlined,
              size: 30,
              color: AppColors.teal,
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          'Nada esperando por você',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (n > 0)
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '$n ${n == 1 ? 'adiado' : 'adiados'}'),
                if (next != null) ...[
                  const TextSpan(text: ' · o próximo volta '),
                  TextSpan(
                    text: needReturnLabel(next.until, now),
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppColors.text,
                    ),
                  ),
                  TextSpan(
                    text:
                        ' (${next.ref}'
                        '${next.item == null ? '' : ', ${next.item!.workspaceName}'})',
                  ),
                ],
              ],
            ),
            key: const ValueKey('need-empty-next'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SmallButton(
              key: const ValueKey('need-empty-snoozed'),
              label: 'Ver adiados',
              height: 26,
              background: AppColors.panelSolid,
              onTap: () =>
                  ref.read(needTabProvider.notifier).set(NeedTab.snoozed),
            ),
            const SizedBox(width: 8),
            SmallButton(
              key: const ValueKey('need-empty-dismissed'),
              label: 'Ver dispensados · $dismissed',
              height: 26,
              background: AppColors.panelSolid,
              onTap: () =>
                  ref.read(needTabProvider.notifier).set(NeedTab.dismissed),
            ),
          ],
        ),
        const SizedBox(height: 16),
        const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            StepKbd('Ctrl J'),
            SizedBox(width: 6),
            Text(
              'abre esta caixa de qualquer tela',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ],
        ),
      ],
    );
  }
}
