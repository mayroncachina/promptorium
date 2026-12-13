import 'secret_block_card.dart';

import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/claude/claude_event.dart';
import '../../../core/permissions/levels_mode.dart'
    show usesPermissionLevelsProvider;
import '../../../core/permissions/permission_log.dart'
    show parseHumanOnlyRefusal;
import '../../../data/providers.dart';
import '../../../ui/theme/motion.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/copy_button.dart';
import '../../../ui/widgets/diff_view.dart';
import '../../../ui/widgets/markdown/app_markdown.dart';
import '../../../ui/widgets/motion_enter.dart';
import '../../context/context_panel_state.dart';
import '../../debts/widgets/message_debt.dart';
import '../../snippets/snippet_scope.dart';
import '../edit_diff.dart';
import '../restore/restore_service.dart';
import '../session_manager.dart';
import '../handoff/handoff_card.dart';
import '../timeline.dart';
import '../timeline_provider.dart';
import '../tool_expanded.dart';
import 'conversation_cards.dart';
import 'permission_timeline.dart';
import 'restore_points_section.dart';
import 'session_activity.dart';
import 'session_style.dart';
import 'undo_dialog.dart';

/// Edit diffs of a session timeline, per snapshot.
final _sessionDiffs = Expando<Map<String, EditDiff>>('edit diffs');

/// Diffs of the edits of [snap], by tool id (SPEC-026 R3: a Write after an
/// edit of the same file is compared with the text it knows). Computed once
/// per snapshot.
Map<String, EditDiff> sessionEditDiffs(TimelineSnapshot snap, String? root) =>
    _sessionDiffs[snap] ??= editDiffsOf(snap.items, root: root);

/// Center column of the Sessions screen: user bubbles, Claude's text (live
/// while streaming), tool cards with results, subagent messages nested under
/// their Task card. Scrolls internally and sticks to the end (reversed list).
class TimelineView extends ConsumerWidget {
  const TimelineView({
    super.key,
    required this.sessionId,
    this.root,
    this.assistantName = 'Claude',
  });

  final String sessionId;

  /// Who speaks in the timeline ("Codex" in a Codex session, SPEC-096 R3).
  final String assistantName;

  /// Worktree path (tool targets are shown relative to it).
  final String? root;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snap = ref.watch(sessionTimelineProvider(sessionId));
    final waitingTools = {
      for (final a in ref.watch(
        sessionManagerProvider.select(
          (s) => s.live[sessionId]?.approvals ?? const <PendingApproval>[],
        ),
      ))
        ?a.request.toolUseId,
    };
    final since = ref.watch(
      sessionManagerProvider.select((s) => s.live[sessionId]?.busySince),
    );
    final diffs = sessionEditDiffs(snap, root);
    // SPEC-126 R10: in "Por níveis" the released actions fold and the
    // conferred ones get the seal.
    final levels = ref.watch(usesPermissionLevelsProvider(sessionId));
    final permissions = levels
        ? TimelinePermissions.of(
            ref.watch(sessionPermissionLogProvider(sessionId)).value ??
                const [],
            // Joined, so a publish that changes nothing does not rebuild.
            conferred: ref
                .watch(
                  sessionManagerProvider.select(
                    (s) => s.live[sessionId]?.conferred.keys.join('\n') ?? '',
                  ),
                )
                .split('\n'),
          )
        : null;
    // SPEC-058: a click expands the card over the screen; after the close,
    // the card comes back focused.
    ref.watch(
      toolExpandedProvider.select(
        (s) => s == null || s.open || s.sessionId != sessionId
            ? null
            : (s.toolId, s.seq),
      ),
    );
    final expanded = ref.read(toolExpandedProvider.notifier);
    final reveal = expanded.revealFor(sessionId);
    // SPEC-084 R10: the restore point of each message that opened a turn.
    final points =
        ref.watch(sessionRestorePointsProvider(sessionId)).value ??
        const <RestorePoint>[];
    final users = [
      for (final it in snap.items)
        if (it is UserItem) it,
    ];
    final markers = points.isEmpty
        ? const <Object, RestorePoint>{}
        : restorePointsByMessage(users, (m) => (m as UserItem).at, points);
    return ToolExpandHost(
      onOpen: (t, origin) => expanded.open(sessionId, t.id, origin: origin),
      cards: expanded.cards(sessionId),
      reveal: reveal,
      child: SessionSnippetScope(
        sessionId: sessionId,
        child: SessionDebtScope(
          sessionId: sessionId,
          child: SecretSessionScope(
            sessionId: sessionId,
            child: TimelineListView(
              key: ValueKey('timeline-$sessionId'),
              assistantName: assistantName,
              reveal: reveal,
              jump: ref.watch(timelineJumpProvider('session:$sessionId')),
              editInfo: (t) =>
                  diffs[t.id] == null ? null : EditInfo(diff: diffs[t.id]),
              userMarker: markers.isEmpty
                  ? null
                  : (u) {
                      final p = markers[u];
                      if (p == null) return null;
                      return RestorePointMarker(
                        point: p,
                        onTap: () => _openPoint(context, ref, p),
                      );
                    },
              footer: since == null
                  ? null
                  : SessionActivity(items: snap.items, since: since),
              items: snap.items,
              loading: snap.loading,
              root: root,
              waitingTools: waitingTools,
              permissions: permissions,
            ),
          ),
        ),
      ),
    );
  }
}

/// A click on the marker of a message (R10): the undo window of that turn,
/// or "Refazer" when it was undone.
Future<void> _openPoint(
  BuildContext context,
  WidgetRef ref,
  RestorePoint p,
) async {
  final s = await ref.read(sessionsRepoProvider).getById(p.sessionId ?? '');
  if (s == null || !context.mounted) return;
  if (p.state == RestoreState.undone) {
    if (p.undoneSha == null) return;
    return openUndoDialog(context, ref, session: s, point: p, redo: true);
  }
  return openUndoDialog(context, ref, session: s, point: p);
}

/// Scrollable list of timeline items (sessions and Prompt conversations).
/// Reversed, so the end stays visible while new items arrive. [footer] is
/// shown after the last item (inline approvals, answer actions). Items that
/// arrive after the list opened enter with motion (SPEC-034 R8).
class TimelineListView extends StatefulWidget {
  const TimelineListView({
    super.key,
    required this.items,
    this.loading = false,
    this.root,
    this.waitingTools = const {},
    this.footer,
    this.maxWidth,
    this.assistantName = 'Claude',
    this.assistantNameOf,
    this.emptyText = 'Nenhum evento ainda.',
    this.answerFooter,
    this.editInfo,
    this.reveal,
    this.customItem,
    this.userMarker,
    this.jump,
    this.permissions,
  });

  final List<TimelineItem> items;
  final bool loading;
  final String? root;
  final Set<String> waitingTools;
  final Widget? footer;

  /// Centers the content in a column of at most this width.
  final double? maxWidth;
  final String assistantName;

  /// Who wrote one answer, when it is not [assistantName] (a conversation
  /// that moved to another provider, SPEC-108 R9).
  final String? Function(AssistantTextItem item)? assistantNameOf;
  final String emptyText;

  /// Shown under each finished top-level answer when it returns a widget
  /// (Prompt: "Spec detectada", SPEC-016).
  final Widget? Function(AssistantTextItem item)? answerFooter;

  /// Diff, target and marks of an edit card (Prompt refine, SPEC-026);
  /// null = the card works them out from the tool input.
  final EditInfo? Function(ToolItem tool)? editInfo;

  /// Card to scroll into view, when off screen (SPEC-058 R8).
  final ToolReveal? reveal;

  /// Widget of an item the screen draws itself (the folded comparison of
  /// the Prompt, SPEC-079); null = the default view.
  final Widget? Function(TimelineItem item)? customItem;

  /// Beside the time of a message (the restore point, SPEC-084 R10).
  final Widget? Function(UserItem item)? userMarker;

  /// "Ir ao turno" of the Contexto panel (SPEC-087 R6): scrolls item
  /// [TimelineJump.index] into view.
  final TimelineJump? jump;

  /// SPEC-126 R10: the decisions of a run in "Por níveis" (fold the
  /// released actions, seal the conferred ones); null = another mode.
  final TimelinePermissions? permissions;

  @override
  State<TimelineListView> createState() => _TimelineListViewState();
}

class _TimelineListViewState extends State<TimelineListView> {
  /// More than this many items inside [_burstWindow] enter without motion.
  static const _burstSize = 3;
  static const _burstWindow = Duration(milliseconds: 300);

  /// Items already accounted for. The list only grows, so the position of an
  /// item is its id: the only one every kind of item has.
  late int _seen;

  /// Items from this position on arrived in the frame [_arrivedAt]. One that
  /// is not built in that frame is off screen, and shows up later as history.
  late int _arrivedFrom;
  Duration? _arrivedAt;

  /// Items before this position were part of a burst.
  var _settled = 0;

  /// Frame of each recent arrival.
  final _recent = ListQueue<Duration>();

  final _scroll = ScrollController();

  /// Positions of the items built now (on screen or in the cache extent).
  final _built = <int>{};

  /// Contexts of the built items (SPEC-087 "Ir ao turno").
  final _contexts = <int, BuildContext>{};

  /// Groups of released actions opened by the person, by their first
  /// position (SPEC-126 R10).
  final _openGroups = <int>{};

  Duration get _frame => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  bool _isArriving(int idx) =>
      idx >= _arrivedFrom && idx >= _settled && _frame == _arrivedAt;

  @override
  void initState() {
    super.initState();
    _seen = _arrivedFrom = widget.items.length;
    if (widget.reveal != null) _reveal(widget.reveal!);
    if (widget.jump != null) _jumpTo(widget.jump!.index);
  }

  /// Scrolls item [idx] into view, a viewport at a time towards it.
  void _jumpTo(int idx) {
    if (idx < 0 || idx >= widget.items.length) return;
    var tries = 0;
    void step(Duration _) {
      if (!mounted || !_scroll.hasClients) return;
      final ctx = _contexts[idx];
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(ctx, alignment: .5);
        return;
      }
      final pos = _scroll.position;
      final older = _built.isEmpty || idx < _built.reduce(math.min);
      final to = (pos.pixels + (older ? .8 : -.8) * pos.viewportDimension)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (++tries > 200 || to == pos.pixels) return;
      pos.jumpTo(to);
      SchedulerBinding.instance
        ..addPostFrameCallback(step)
        ..scheduleFrame();
    }

    SchedulerBinding.instance.addPostFrameCallback(step);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Position of the top-level item that holds tool [id] (itself or a
  /// subagent card under it); -1 = none.
  static int _itemOf(List<TimelineItem> items, String id) {
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (it is ToolItem &&
          (it.id == id || findTool(it.children, id) != null)) {
        return i;
      }
    }
    return -1;
  }

  /// Scrolls card [r] into view (SPEC-058 R8): a card on screen moves only
  /// as much as needed; one the list has not built is looked for a viewport
  /// at a time, towards its side.
  void _reveal(ToolReveal r) {
    if (r.taken) return;
    final idx = _itemOf(widget.items, r.toolId);
    if (idx < 0) return;
    var tries = 0;
    void step(Duration _) {
      if (!mounted || r.taken || !_scroll.hasClients) return;
      final cards = context
          .getInheritedWidgetOfExactType<ToolExpandHost>()
          ?.cards;
      final card = cards?.contextOf(r.toolId);
      if (card != null) {
        for (final policy in const [
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ]) {
          Scrollable.ensureVisible(card, alignmentPolicy: policy);
        }
        return;
      }
      final pos = _scroll.position;
      // Reversed list: older items (lower positions) sit further up.
      final older = _built.isEmpty || idx < _built.reduce(math.min);
      final to = (pos.pixels + (older ? .8 : -.8) * pos.viewportDimension)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (++tries > 200 || to == pos.pixels) return;
      pos.jumpTo(to);
      SchedulerBinding.instance
        ..addPostFrameCallback(step)
        ..scheduleFrame();
    }

    SchedulerBinding.instance.addPostFrameCallback(step);
  }

  @override
  void didUpdateWidget(covariant TimelineListView old) {
    super.didUpdateWidget(old);
    final r = widget.reveal;
    if (r != null && !identical(r, old.reveal)) _reveal(r);
    final j = widget.jump;
    if (j != null && !identical(j, old.jump)) _jumpTo(j.index);
    // The list is mutated in place, so old.items cannot tell what is new.
    final items = widget.items;
    final count = items.length;
    if (old.loading ||
        widget.loading ||
        !identical(items, old.items) ||
        count < _seen) {
      // The stored rows land all at once, when loading ends: that is history.
      _seen = _arrivedFrom = count;
      return;
    }
    if (count == _seen) return;
    final now = _frame;
    while (_recent.isNotEmpty && now - _recent.first > _burstWindow) {
      _recent.removeFirst();
    }
    _recent.addAll(List.filled(count - _seen, now));
    if (_recent.length > _burstSize) _settled = count;
    _arrivedFrom = _seen;
    _arrivedAt = now;
    _seen = count;
  }

  /// SPEC-110 R10: the badge goes on the answers of a reverted turn, or on
  /// its message when there is none.
  static bool _revertedBadge(List<TimelineItem> items, int idx) {
    final item = items[idx];
    if (item is AssistantTextItem) return true;
    if (item is! UserItem) return false;
    for (var i = idx + 1; i < items.length; i++) {
      if (items[i] is AssistantTextItem) return false;
      if (items[i] is UserItem || items[i].reverted == null) break;
    }
    return true;
  }

  Widget _wrap(Widget child) => widget.maxWidth == null
      ? child
      : Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.maxWidth!),
            child: child,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final foot = widget.footer;
    if (items.isEmpty && foot == null) {
      return Center(
        child: Text(
          widget.loading ? 'Carregando…' : widget.emptyText,
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      );
    }
    final extra = foot == null ? 0 : 1;
    // SPEC-126 R10: the released actions of a run in "Por níveis", each
    // run of them folded on its first position.
    final perms = widget.permissions;
    final groupOf = <int, (int, int)>{};
    if (perms != null) {
      for (final g in autoGroups(items, perms, widget.waitingTools)) {
        for (var i = g.$1; i <= g.$2; i++) {
          groupOf[i] = g;
        }
      }
    }
    final list = ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.all(20),
      itemCount: items.length + extra,
      // A new item shifts every index: the keys keep each one on its element.
      findChildIndexCallback: (key) => switch ((key as ValueKey).value) {
        final int idx when idx < items.length => items.length - 1 - idx + extra,
        _footerKey when foot != null => 0,
        _ => null,
      },
      itemBuilder: (context, i) {
        if (foot != null && i == 0) {
          return KeyedSubtree(
            key: const ValueKey(_footerKey),
            child: _wrap(
              Padding(
                padding: EdgeInsets.only(top: items.isEmpty ? 0 : 10),
                child: foot,
              ),
            ),
          );
        }
        final idx = items.length - 1 - (i - extra);
        final item = items[idx];
        final group = groupOf[idx];
        final open = group != null && _openGroups.contains(group.$1);
        if (group != null && !open && idx != group.$1) {
          return KeyedSubtree(
            key: ValueKey(idx),
            child: const SizedBox.shrink(),
          );
        }
        final prev = idx > 0 ? items[idx - 1] : null;
        final gap = prev == null
            ? 0.0
            : group != null && idx != group.$1
            ? 4.0
            : (item is ToolItem && prev is ToolItem ? 4.0 : 14.0);
        final view =
            widget.customItem?.call(item) ??
            TimelineItemView(
              item: item,
              root: widget.root,
              waitingTools: widget.waitingTools,
              assistantName: item is AssistantTextItem
                  ? widget.assistantNameOf?.call(item) ?? widget.assistantName
                  : widget.assistantName,
              editInfo: widget.editInfo,
              userMarker: widget.userMarker,
            );
        final reverted = item.reverted;
        final shown = reverted == null
            ? view
            : RevertedItem(
                mark: reverted,
                badge: _revertedBadge(items, idx),
                right: item is UserItem,
                child: view,
              );
        final extraBelow =
            item is AssistantTextItem &&
                item.parentToolUseId == null &&
                !item.live
            ? widget.answerFooter?.call(item)
            : null;
        Widget body = extraBelow == null
            ? shown
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [shown, const SizedBox(height: 8), extraBelow],
              );
        if (group != null) {
          final member = open ? AutoGroupMember(child: body) : null;
          if (idx == group.$1) {
            final tools = [
              for (var j = group.$1; j <= group.$2; j++) items[j] as ToolItem,
            ];
            final header = AutoGroupLine(
              key: ValueKey('auto-group-${group.$1}'),
              tools: tools,
              conferred: tools.where((t) => perms!.conferred(t.id)).length,
              open: open,
              onToggle: () => setState(() {
                if (!_openGroups.remove(group.$1)) _openGroups.add(group.$1);
              }),
            );
            body = member == null
                ? header
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [header, const SizedBox(height: 4), member],
                  );
          } else {
            body = member!;
          }
        }
        return _ItemEntrance(
          key: ValueKey(idx),
          index: idx,
          built: _built,
          contexts: _contexts,
          arriving: _isArriving(idx),
          settled: idx < _settled,
          child: _wrap(
            Padding(
              padding: EdgeInsets.only(top: gap),
              child: body,
            ),
          ),
        );
      },
    );
    return perms == null
        ? list
        : TimelinePermissionScope(permissions: perms, child: list);
  }
}

const _footerKey = 'timeline-footer';

/// One timeline item. The list remounts items as they scroll, so [arriving]
/// only counts on the first mount: an item that left and came back stays put.
class _ItemEntrance extends StatefulWidget {
  const _ItemEntrance({
    super.key,
    required this.index,
    required this.built,
    required this.contexts,
    required this.arriving,
    required this.settled,
    required this.child,
  });

  /// Position in the list, kept in [built] while mounted.
  final int index;
  final Set<int> built;
  final Map<int, BuildContext> contexts;
  final bool arriving;

  /// A burst caught up with this item: it stops moving, if it still is.
  final bool settled;
  final Widget child;

  @override
  State<_ItemEntrance> createState() => _ItemEntranceState();
}

class _ItemEntranceState extends State<_ItemEntrance> {
  late final bool _enters = widget.arriving;

  @override
  void initState() {
    super.initState();
    widget.built.add(widget.index);
    widget.contexts[widget.index] = context;
  }

  @override
  void dispose() {
    widget.built.remove(widget.index);
    if (identical(widget.contexts[widget.index], context)) {
      widget.contexts.remove(widget.index);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _enters
      ? MotionEnter(dy: 6, animate: !widget.settled, child: widget.child)
      : widget.child;
}

class TimelineItemView extends StatelessWidget {
  const TimelineItemView({
    super.key,
    required this.item,
    this.root,
    this.waitingTools = const {},
    this.nested = false,
    this.assistantName = 'Claude',
    this.editInfo,
    this.userMarker,
  });

  final TimelineItem item;
  final String? root;
  final Set<String> waitingTools;
  final bool nested;
  final String assistantName;
  final EditInfo? Function(ToolItem tool)? editInfo;
  final Widget? Function(UserItem item)? userMarker;

  @override
  Widget build(BuildContext context) {
    final it = item;
    return switch (it) {
      UserItem() => _UserBubble(it, marker: userMarker?.call(it)),
      AssistantTextItem() => _AssistantText(
        it,
        nested: nested,
        name: assistantName,
      ),
      ToolItem() => ToolCard(
        tool: it,
        root: root,
        waitingTools: waitingTools,
        edit: editInfo?.call(it),
        editInfo: editInfo,
      ),
      ThinkingItem() => ThinkingCard(item: it),
      // SPEC-099 R8: where the session came from and what came with it.
      HandoffItem() => HandoffCard(
        item: it,
        sessionId: SecretSessionScope.of(context),
      ),
      // SPEC-110 R8: the conversation that went back (or did not).
      ConversationItem() => ConversationCard(
        item: it,
        sessionId: SecretSessionScope.of(context),
      ),
      SecretBlockItem() => switch (SecretSessionScope.of(context)) {
        final String id => SecretBlockCard(item: it, sessionId: id),
        null => _Notice(it),
      },
      // SPEC-126 R10: a HUMAN ONLY refused, as a grey card with the rule.
      NoticeItem() => switch (parseHumanOnlyRefusal(it.text)) {
        final r? => HumanOnlyRefusalCard(refusal: r, at: it.at),
        null => _Notice(it),
      },
    };
  }
}

/// Claude's reasoning, collapsed by default (UX v2, U3): a dashed line with
/// the size; click to read it.
class ThinkingCard extends StatefulWidget {
  const ThinkingCard({super.key, required this.item});

  final ThinkingItem item;

  @override
  State<ThinkingCard> createState() => _ThinkingCardState();
}

class _ThinkingCardState extends State<ThinkingCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final words = it.text.trim().isEmpty
        ? 0
        : it.text.trim().split(RegExp(r'\s+')).length;
    final label = it.live
        ? 'Pensando…'
        : 'Pensou · ${words == 1 ? '1 palavra' : '$words palavras'}';
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Container(
          key: const ValueKey('thinking-card'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: SessionColors.selectedBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                key: const ValueKey('thinking-toggle'),
                onTap: () => setState(() => _open = !_open),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _open ? Icons.expand_less : Icons.expand_more,
                        size: 14,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_open)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                  child: SelectableText(
                    it.text,
                    style: const TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble(this.item, {this.marker});

  final UserItem item;
  final Widget? marker;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: SessionColors.selectedBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: SessionColors.selectedBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Você · ${formatClock(item.at)}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  if (marker != null) ...[const SizedBox(width: 8), marker!],
                ],
              ),
              const SizedBox(height: 4),
              SelectableText(
                item.text,
                style: const TextStyle(fontSize: 13, color: AppColors.text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AssistantText extends StatefulWidget {
  const _AssistantText(this.item, {this.nested = false, this.name = 'Claude'});

  final AssistantTextItem item;
  final bool nested;
  final String name;

  @override
  State<_AssistantText> createState() => _AssistantTextState();
}

class _AssistantTextState extends State<_AssistantText> {
  /// Pointer over the message or focus inside it: shows Copiar mensagem
  /// (SPEC-077 R7).
  bool _hover = false;
  bool _focus = false;

  /// Text selected in the message: "Virar débito" takes it (SPEC-112 R9).
  String? _selection;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final debt = MessageDebtScope.maybeOf(context);
    final theme = Theme.of(context);
    final style = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: const TextStyle(fontSize: 13, color: AppColors.text, height: 1.45),
      code: const TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 12,
        color: AppColors.amber,
        backgroundColor: Colors.transparent,
      ),
    );
    final head = Text(
      '${widget.nested ? 'Subagente' : widget.name} · ${formatClock(item.at)}'
      '${item.live ? ' · escrevendo…' : ''}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (v) => setState(() => _focus = v),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.live)
                  // Same height as the finished header: no jump at the end.
                  SizedBox(
                    height: 24,
                    child: Align(alignment: Alignment.centerLeft, child: head),
                  )
                else
                  SizedBox(
                    height: 24,
                    child: Row(
                      children: [
                        Flexible(child: head),
                        const SizedBox(width: 6),
                        // Kept in the tree (and in the Tab order) while
                        // hidden: focusing it shows it.
                        Opacity(
                          opacity: _hover || _focus ? 1 : 0,
                          child: CopyButton(
                            key: const ValueKey('copy-message'),
                            text: () => item.text,
                            iconOnly: true,
                            tooltip: 'Copiar mensagem (markdown)',
                            semanticLabel: 'Copiar mensagem',
                            announcement: 'Mensagem copiada',
                          ),
                        ),
                        if (debt != null)
                          Opacity(
                            opacity: _hover || _focus ? 1 : 0,
                            child: MessageDebtButton(
                              key: const ValueKey('message-debt'),
                              onTap: () => debt.onDebt(
                                context,
                                MessageDebtRequest(
                                  message: item.text,
                                  selection: _selection,
                                  at: item.at,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
                if (item.live)
                  Text(
                    '${item.text}▍',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.text,
                      height: 1.45,
                    ),
                  )
                else
                  AppMarkdown(
                    data: item.text,
                    styleSheet: style,
                    collapseLongCode: true,
                    owner: item,
                    onSelectionChanged: debt == null
                        ? null
                        : (c) => _selection = c?.plainText,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.item);

  final NoticeItem item;

  @override
  Widget build(BuildContext context) {
    final color = switch (item.level) {
      NoticeLevel.info => AppColors.textMuted,
      NoticeLevel.success => AppColors.teal,
      NoticeLevel.error => AppColors.red,
    };
    return Row(
      children: [
        Dot(color, size: 6),
        const SizedBox(width: 8),
        Expanded(
          child: SelectableText(
            item.text,
            style: TextStyle(fontSize: 11, color: color),
          ),
        ),
        // SPEC-103 P4: the hook cards of a Codex session carry its badge.
        if (item.provider == 'codex') ...[
          const ProviderTag(key: ValueKey('notice-provider-codex')),
          const SizedBox(width: 6),
        ],
        if (item.at != null)
          Text(
            formatClock(item.at),
            style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
          ),
      ],
    );
  }
}

Color toolColor(String name) => switch (name) {
  'Read' || 'Glob' || 'Grep' || 'LS' => AppColors.blue,
  'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit' => AppColors.amber,
  'Bash' || 'Task' || 'Agent' => AppColors.lilac,
  // SPEC-108 R6: a command that only reads.
  'Ler' || 'Buscar' || 'Listar' => AppColors.blue,
  // SPEC-095: the cards of neutral events.
  NeutralToolNames.file => AppColors.amber,
  NeutralToolNames.command => AppColors.lilac,
  _ => AppColors.textSecondary,
};

/// Shows the commands that only read as what they do ([commandReading]) in
/// the timelines below it: the columns of a comparison (SPEC-108 R6), where
/// a side that reads by command sits beside one that reads by tool.
class ReadingCommands extends InheritedWidget {
  const ReadingCommands({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReadingCommands>() != null;

  @override
  bool updateShouldNotify(ReadingCommands oldWidget) => false;
}

/// A command whose actions are only reads, searches or listings (Codex
/// `commandActions`), as what it does: `Ler lib/a.dart · sed -n`. Null for
/// any other command, and for one that redirects its output.
({String label, String target})? commandReading(
  CommandEvent c, {
  String? root,
}) {
  final actions = c.actions;
  final text = c.displayCommand.trim();
  if (actions.isEmpty || text.contains('>')) return null;
  String rel(String? p) {
    if (p == null || p.isEmpty) return '';
    return root != null && root.isNotEmpty && p.startsWith('$root/')
        ? p.substring(root.length + 1)
        : p;
  }

  final words = text.split(RegExp(r'\s+'));
  final via = words.length > 1 && words[1].startsWith('-')
      ? '${words[0]} ${words[1]}'
      : words[0];
  final first = actions.first;
  final reads = [
    for (final a in actions)
      if (a.type == CommandAction.read) rel(a.path),
  ];
  if (reads.isNotEmpty) {
    return (label: 'Ler', target: '${reads.join(', ')} · $via');
  }
  final search = actions
      .where((a) => a.type == CommandAction.search)
      .firstOrNull;
  if (search != null) {
    final where = rel(search.path);
    final query = search.query ?? '';
    final what = [
      if (query.isNotEmpty) '"$query"',
      if (where.isNotEmpty) where,
    ].join(' ');
    return (label: 'Buscar', target: what.isEmpty ? text : '$what · $via');
  }
  final where = rel(first.path);
  return (label: 'Listar', target: '${where.isEmpty ? '.' : where} · $via');
}

/// "novo", "alterado", "removido", "movido" (SPEC-095 R1).
String fileChangeKindLabel(FileChangeKind k) => switch (k) {
  FileChangeKind.add => 'novo',
  FileChangeKind.update => 'alterado',
  FileChangeKind.delete => 'removido',
  FileChangeKind.move => 'movido',
};

/// "4,2 s", "120 ms".
String commandDuration(int ms) => ms < 1000
    ? '$ms ms'
    : '${(ms / 1000).toStringAsFixed(1).replaceAll('.', ',')} s';

/// A small outlined label of a card ("alterado", "exit 1").
class ToolBadge extends StatelessWidget {
  const ToolBadge(this.text, {super.key, this.color = AppColors.textSecondary});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: color.withValues(alpha: .6)),
    ),
    child: Text(text, style: TextStyle(color: color, fontSize: 11)),
  );
}

/// One tool call: name + target + summary. A click expands the result over
/// the Sessions screen (SPEC-058), or in place where no [ToolExpandHost] is
/// around (Prompt). Task / Agent cards show the subagent's messages indented
/// below.
class ToolCard extends StatefulWidget {
  const ToolCard({
    super.key,
    required this.tool,
    this.root,
    this.waitingTools = const {},
    this.edit,
    this.editInfo,
  });

  final ToolItem tool;
  final String? root;
  final Set<String> waitingTools;

  /// Diff and target of an edit (SPEC-026 R2); null = from the input alone.
  final EditInfo? edit;

  /// Passed to the subagent's nested cards.
  final EditInfo? Function(ToolItem tool)? editInfo;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

/// `3 ferramentas · 41 s` of a finished subagent card (UX v2, U3).
String _subagentSummary(ToolItem t) {
  final n = t.childToolCount;
  final tools = n == 1 ? '1 ferramenta' : '$n ferramentas';
  final start = t.at, end = t.doneAt;
  if (start == null || end == null) return tools;
  final secs = end.difference(start).inSeconds;
  return secs < 1 ? tools : '$tools · ${formatDuration(end.difference(start))}';
}

class _ToolCardState extends State<ToolCard>
    with SingleTickerProviderStateMixin {
  bool _open = false;

  /// Pointer over the card or focus inside it: shows Copiar comando
  /// (SPEC-077 R9).
  bool _hover = false;
  bool _focusIn = false;
  final _focus = FocusNode(debugLabel: 'tool card');
  ToolExpandHost? _host;

  /// Amber highlight after the expanded view closes (SPEC-058 R8).
  AnimationController? _flash;
  static const _flashTime = Duration(milliseconds: 1200);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final host = ToolExpandHost.maybeOf(context);
    if (!identical(host?.cards, _host?.cards)) {
      _host?.cards.remove(widget.tool.id, context);
      host?.cards.add(widget.tool.id, context, _rect);
    }
    _host = host;
    final r = host?.reveal;
    if (r != null && !r.taken && r.toolId == widget.tool.id) {
      r.taken = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _comeBack());
    }
  }

  @override
  void didUpdateWidget(covariant ToolCard old) {
    super.didUpdateWidget(old);
    if (old.tool.id != widget.tool.id) {
      _host?.cards.remove(old.tool.id, context);
      _host?.cards.add(widget.tool.id, context, _rect);
    }
  }

  /// Focus and an amber highlight that fades in 1.2 s (R8).
  void _comeBack() {
    if (!mounted) return;
    _focus.requestFocus();
    final c = _flash ??= AnimationController(vsync: this, duration: _flashTime);
    setState(() {
      c.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _host?.cards.remove(widget.tool.id, context);
    _flash?.dispose();
    _focus.dispose();
    super.dispose();
  }

  final _box = GlobalKey(debugLabel: 'tool card box');

  /// Global rectangle of the card (null when not laid out).
  Rect? _rect() {
    final box = _box.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _tap() {
    final host = _host;
    if (host == null) {
      setState(() => _open = !_open);
      return;
    }
    host.onOpen(widget.tool, _rect());
  }

  static const _mono = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 12,
    color: AppColors.text,
  );

  @override
  Widget build(BuildContext context) {
    final t = widget.tool;
    final info = widget.edit;
    final isEdit = isFileTool(t);
    final diff = isEdit ? (info?.diff ?? editDiffOfTool(t)) : null;
    final change = t.change;
    final neutralCommand = t.commandEvent;
    final denied = t.denied;
    final waiting = !denied && widget.waitingTools.contains(t.id);
    final running = !t.done && !waiting && !denied;
    final stats = t.stats;
    final expands = _host != null;
    // The expanded view also follows a call still running (SPEC-058 R1).
    final canOpen = t.done || denied || (expands && running);
    final border = running
        ? SessionColors.runningToolBorder
        : (waiting ? SessionColors.approvalBorder : AppColors.border);
    final bg = running
        ? SessionColors.runningToolBg
        : (waiting ? SessionColors.approvalBg : AppColors.panel);

    final List<Widget> trailing = [
      // SPEC-126 R10: the conferente read it and said safe.
      if (TimelinePermissionScope.of(context)?.conferred(t.id) ?? false)
        ConferredSeal(key: ValueKey('tool-conferred-${t.id}')),
      if (info?.outside ?? false)
        Container(
          key: ValueKey('tool-outside-${t.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: SessionColors.approvalBorder),
          ),
          child: const Text(
            'fora da spec',
            style: TextStyle(color: AppColors.amber, fontSize: 11),
          ),
        ),
      if (change != null)
        ToolBadge(
          fileChangeKindLabel(change.kind),
          key: ValueKey('tool-kind-${t.id}'),
          color: change.kind == FileChangeKind.add
              ? AppColors.teal
              : AppColors.blue,
        ),
      if (denied)
        Row(
          key: ValueKey('tool-denied-${t.id}'),
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.block, size: 13, color: AppColors.textSecondary),
            const SizedBox(width: 5),
            Text(
              deniedToolText(TimelinePermissionScope.of(context)?.byTool[t.id]),
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ],
        )
      else if (waiting)
        const Text(
          'aguardando aprovação',
          style: TextStyle(color: AppColors.amber),
        )
      else if (running)
        const Text('executando', style: TextStyle(color: AppColors.teal))
      else if (neutralCommand?.exitCode case final code?) ...[
        ToolBadge(
          'exit $code',
          key: ValueKey('tool-exit-${t.id}'),
          color: code == 0 ? AppColors.textSecondary : AppColors.red,
        ),
        if ((neutralCommand!.durationMs ?? 0) > 0)
          Text(
            commandDuration(neutralCommand.durationMs!),
            style: const TextStyle(color: AppColors.textSecondary),
          ),
      ] else if (t.other != null)
        Text(
          _open ? 'aberto' : 'recolhido ›',
          key: ValueKey('tool-other-${t.id}'),
          style: const TextStyle(color: AppColors.textMuted),
        )
      else if (t.isError)
        const Text('erro', style: TextStyle(color: AppColors.red))
      else if (t.isSubagent) ...[
        Text(
          _subagentSummary(t),
          key: ValueKey('subagent-summary-${t.id}'),
          style: const TextStyle(color: AppColors.lilac),
        ),
      ] else if (diff != null) ...[
        Text('+${diff.added}', style: const TextStyle(color: AppColors.teal)),
        if (diff.removed > 0)
          Text(
            '−${diff.removed}',
            style: const TextStyle(color: AppColors.red),
          ),
      ] else if (stats != null) ...[
        Text('+${stats.$1}', style: const TextStyle(color: AppColors.teal)),
        if (stats.$2 > 0)
          Text('−${stats.$2}', style: const TextStyle(color: AppColors.red)),
      ] else
        Text(
          resultSummary(t),
          style: const TextStyle(color: AppColors.textSecondary),
        ),
    ];

    final cmd = neutralCommand?.displayCommand ?? t.command?.command;
    final command = cmd != null && cmd.trim().isNotEmpty ? cmd : null;

    final reading = neutralCommand == null || !ReadingCommands.of(context)
        ? null
        : commandReading(neutralCommand, root: widget.root);
    final name = reading?.label ?? t.name;
    final target = reading != null
        ? reading.target
        : info?.outside ?? false
        ? (editFilePath(t.input) ?? toolTarget(t.name, t.input))
        : (info?.target ?? toolTarget(t.name, t.input, root: widget.root));

    final header = Semantics(
      container: true,
      button: canOpen,
      expanded: canOpen && !expands ? _open : null,
      child: InkWell(
        key: ValueKey('tool-toggle-${t.id}'),
        focusNode: _focus,
        onTap: canOpen ? _tap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              if (running) ...[
                const Dot(AppColors.teal),
                const SizedBox(width: 10),
              ] else if (isEdit && canOpen && !expands) ...[
                Icon(
                  _open ? Icons.expand_more : Icons.chevron_right,
                  size: 14,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 6),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44),
                child: Text(
                  name,
                  style: _mono.copyWith(color: toolColor(name)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  target,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _mono,
                ),
              ),
              if (command != null) ...[
                const SizedBox(width: 6),
                // In the tree (and the Tab order) while hidden: focusing it
                // shows it.
                Opacity(
                  opacity: _hover || _focusIn ? 1 : 0,
                  child: CopyButton(
                    key: ValueKey('tool-copy-command-${t.id}'),
                    iconOnly: true,
                    text: () => command,
                    tooltip: 'Copiar comando',
                    semanticLabel: 'Copiar comando',
                    announcement: 'Comando copiado',
                  ),
                ),
              ],
              for (final w in trailing) ...[
                const SizedBox(width: 10),
                DefaultTextStyle.merge(style: _mono, child: w),
              ],
            ],
          ),
        ),
      ),
    );

    final result = t.result ?? '';
    final lines = result.split('\n');
    final clipped = lines.length > 40
        ? '${lines.take(40).join('\n')}\n… (+${lines.length - 40} linhas)'
        : result;
    // SPEC-026 R2: an edit shows its diff; the tool output only on error.
    final showDiff = diff != null && (denied || !t.isError);

    final flash = _flash;
    Widget card(Widget child) {
      child = _hoverable(command != null, child);
      if (flash == null || flash.isDismissed || flash.isCompleted) {
        return Container(
          key: ValueKey('tool-${t.id}'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: border),
          ),
          child: child,
        );
      }
      // Reduced motion: the highlight stays whole, then goes at once.
      final fades = AppMotion.animate(context);
      return AnimatedBuilder(
        animation: flash,
        child: child,
        builder: (context, child) {
          final k = flash.isCompleted
              ? 1.0
              : (fades ? Curves.easeIn.transform(flash.value) : 0.0);
          return Container(
            key: ValueKey('tool-${t.id}'),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: Color.lerp(AppColors.amberTint, bg, k),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: Color.lerp(AppColors.amber, border, k)!,
              ),
            ),
            child: child,
          );
        },
      );
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        key: _box,
        constraints: const BoxConstraints(maxWidth: 640),
        child: card(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              if (_open && canOpen && showDiff)
                Container(
                  key: ValueKey('tool-diff-${t.id}'),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  decoration: const BoxDecoration(
                    color: AppColors.background,
                    border: Border(top: BorderSide(color: AppColors.border)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (diff.unknownBefore)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(10, 2, 10, 4),
                          child: Text(
                            'Conteúdo anterior desconhecido',
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      DiffView(rows: diff.rows, muted: denied, collapseSame: 3),
                      if (change?.cutLabel case final cut?)
                        Padding(
                          key: ValueKey('tool-diff-cut-${t.id}'),
                          padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
                          child: Text(
                            '$cut · abra o arquivo para ver tudo',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              else if (_open && t.done)
                Container(
                  padding: const EdgeInsets.fromLTRB(64, 8, 10, 8),
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: AppColors.border)),
                  ),
                  child: SelectableText(
                    clipped.isEmpty ? '(sem saída)' : clipped,
                    style: _mono.copyWith(
                      color: t.isError
                          ? AppColors.red
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
              if (t.children.isNotEmpty)
                Container(
                  key: ValueKey('subagent-${t.id}'),
                  margin: const EdgeInsets.fromLTRB(12, 0, 10, 10),
                  padding: const EdgeInsets.only(left: 12),
                  decoration: const BoxDecoration(
                    border: Border(
                      left: BorderSide(color: AppColors.lilac, width: 2),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final c in t.children)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: TimelineItemView(
                            item: c,
                            root: widget.root,
                            waitingTools: widget.waitingTools,
                            nested: true,
                            editInfo: widget.editInfo,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// [child] tracking hover and focus inside it, for Copiar comando (R9).
  Widget _hoverable(bool on, Widget child) => !on
      ? child
      : MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: (v) => setState(() => _focusIn = v),
            child: child,
          ),
        );
}
