// SPEC-123 T3 · The actions of the box "Para você" (R8–R11). The box
// decides nothing new (D2): approving, refusing, resuming and opening call
// the same code as the screens of origin, and the Início, the floating
// cards and Ctrl+Shift+A / D share these functions.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../ui/shell/navigation.dart';
import '../../ui/theme/tokens.dart';
import '../../ui/widgets/app_dialog.dart';
import '../../ui/widgets/app_toast.dart';
import '../board/board_screen.dart' show openSessionIn;
import '../board/widgets/duel_dialog.dart'
    show openDuelsProvider, showDuelDialog;
import '../board/widgets/step_decision_dialog.dart' show openStep;
import '../debts/debt_service.dart' show debtServiceProvider;
import '../notifications/alert_target.dart';
import '../prompt/conversation_manager.dart';
import '../secrets/secret_blocks.dart';
import '../secrets/secret_flow.dart' show openPendingSecret;
import '../sessions/session_manager.dart';
import '../sessions/widgets/session_style.dart' show AmberButton, SmallButton;
import 'needs_me.dart';

// --- answering an approval ------------------------------------------------------

/// "Aprovar" of an approval card: the session's or the conversation's
/// manager, as the card of the screen of origin.
Future<void> approveRequest(
  Reader read,
  PendingApproval a, {
  int? conversationId,
  bool always = false,
  Map<String, dynamic>? input,
}) {
  if (conversationId != null) {
    return read(
      conversationManagerProvider.notifier,
    ).approve(conversationId, a.requestId, always: always, updatedInput: input);
  }
  return read(sessionManagerProvider.notifier)
      .approve(a.sessionId, a.requestId, always: always, updatedInput: input);
}

/// "Recusar" of an approval card.
Future<void> denyRequest(
  Reader read,
  PendingApproval a, {
  int? conversationId,
}) {
  if (conversationId != null) {
    return read(conversationManagerProvider.notifier)
        .deny(conversationId, a.requestId);
  }
  return read(sessionManagerProvider.notifier).deny(a.sessionId, a.requestId);
}

/// A question needs the person's choice: `A` opens it instead of answering.
bool needsChoice(PendingApproval a) => a.request.toolName == 'AskUserQuestion';

/// `A` / `R` on an item (R9). Returns false when nothing was answered (not
/// an approval, or a question that `A` opens on its screen).
Future<bool> answerNeed(
  Reader read,
  NeedItem item, {
  required bool approve,
}) async {
  final a = item.approval;
  if (a == null) return false;
  if (approve && needsChoice(a)) {
    await openAlertTarget(read, item.target, pending: true);
    return false;
  }
  await (approve
      ? approveRequest(read, a, conversationId: item.conversationId)
      : denyRequest(read, a, conversationId: item.conversationId));
  return true;
}

// --- opening ------------------------------------------------------------------

/// The label of the main action of the detail (R8).
String needOpenLabel(NeedItem item) => switch (item.kind) {
  NeedKind.step => 'Abrir decisão do gate',
  NeedKind.duel => 'Abrir Comparar A/B',
  NeedKind.questions => 'Responder na Specs',
  NeedKind.bug => 'Abrir na aba Bugs',
  NeedKind.automation => 'Abrir em Automações',
  NeedKind.issue =>
    item.target.section == AppSection.specs
        ? 'Abrir na Specs'
        : 'Abrir no Quadro',
  NeedKind.debtSuggestion ||
  NeedKind.piggyback ||
  NeedKind.decision => 'Abrir em Débitos',
  NeedKind.pr || NeedKind.review => 'Abrir review',
  NeedKind.secret => 'Ver achados',
  NeedKind.plan => 'Ver plano',
  NeedKind.question => 'Responder',
  NeedKind.interrupted => 'Abrir sessão',
  NeedKind.conflict =>
    item.sessionId == null || item.step != null
        ? 'Abrir no Quadro'
        : 'Abrir review',
  _ => 'Abrir',
};

/// `Enter` (R9): the destination of [item], the same screen and dialog as
/// its source. A gate opens its decision modal and an A/B its comparison
/// over the Início, as on the Quadro; the rest goes to its screen
/// ([openAlertTarget]).
Future<void> openNeed(
  BuildContext context,
  WidgetRef ref,
  NeedItem item, {
  Rect? origin,
  FocusNode? returnFocus,
}) async {
  final read = ref.read;
  Future<bool> sameWorkspace() async {
    if (read(activeWorkspaceProvider)?.id != item.workspaceId) {
      await read(workspaceActionsProvider).select(item.workspaceId);
    }
    return context.mounted;
  }

  switch (item.kind) {
    case NeedKind.step when item.spec != null && item.step != null:
      if (!await sameWorkspace() || !context.mounted) return;
      final box = context.findRenderObject();
      final rect =
          origin ??
          (box is RenderBox && box.hasSize
              ? box.localToGlobal(Offset.zero) & box.size
              : Rect.zero);
      if (!context.mounted) return;
      return openStep(
        context,
        item.spec!,
        item.step!,
        rect,
        returnFocus: returnFocus,
      );
    case NeedKind.duel:
      final id = int.tryParse(item.key.split(':').last);
      final duel = read(openDuelsProvider(item.workspaceId)).value
          ?.where((d) => d.id == id)
          .firstOrNull;
      if (duel == null) break;
      if (!await sameWorkspace()) return;
      if (!context.mounted) return;
      return showDuelDialog(context, duel);
    case NeedKind.secret when item.sessionId == null:
      final key = item.key.substring('secret:'.length);
      final p = read(secretBlocksProvider).values
          .where((p) => p.key == key)
          .firstOrNull;
      if (p == null) break;
      if (!await sameWorkspace()) return;
      if (!context.mounted) return;
      return openPendingSecret(context, ref, p);
    default:
      break;
  }
  await openAlertTarget(read, item.target, pending: true);
}

/// "Retomar" of an interrupted session: the same as the Sessões.
Future<void> resumeNeedSession(BuildContext context, String sessionId) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  // The item leaves the box once the session is alive again: keep the
  // container, not the widget.
  final container = ProviderScope.containerOf(context);
  try {
    await container
        .read(sessionManagerProvider.notifier)
        .continueSession(sessionId);
    openSessionIn(container, sessionId);
  } catch (e) {
    messenger?.showAppToast(SnackBar(content: Text('$e')));
  }
}

// --- the state of the screen ----------------------------------------------------

/// The tabs of the box (R10, R11).
enum NeedTab {
  open('Abertos'),
  snoozed('Adiados'),
  dismissed('Dispensados');

  const NeedTab(this.label);

  final String label;
}

class _Value<T> extends Notifier<T> {
  _Value(this._initial);

  final T _initial;

  @override
  T build() => _initial;

  void set(T value) => state = value;
}

final needTabProvider = NotifierProvider<_Value<NeedTab>, NeedTab>(
  () => _Value(NeedTab.open),
);

/// `1` to `4` filter by band, `0` clears (R9).
final needBandFilterProvider = NotifierProvider<_Value<NeedBand?>, NeedBand?>(
  () => _Value(null),
);

/// The key of the selected item, and its position, so the next one takes
/// its place when it leaves (canvas 3).
typedef NeedSelection = ({String? key, int index});

final needSelectionProvider =
    NotifierProvider<_Value<NeedSelection>, NeedSelection>(
      () => _Value((key: null, index: 0)),
    );

/// Bumped by `Ctrl+J`: the list takes the keyboard focus.
final needFocusRequestProvider = NotifierProvider<_Value<int>, int>(
  () => _Value(0),
);

/// The list of the tab "Abertos" as the Início shows it: the scope and the
/// band filter.
final needsMeShownProvider = Provider.autoDispose<List<NeedItem>>((ref) {
  final band = ref.watch(needBandFilterProvider);
  final items = ref.watch(needsMeScopedProvider);
  return band == null ? items : filterNeeds(items, band: band);
});

/// The item the detail shows: the selected one, or the one now in its
/// place (null = the list is empty).
NeedItem? selectedNeedOf(List<NeedItem> items, NeedSelection s) {
  if (items.isEmpty) return null;
  for (final i in items) {
    if (i.key == s.key) return i;
  }
  return items[s.index.clamp(0, items.length - 1)];
}

/// `Ctrl+J` and the palette (R7): Início, tab "Abertos", the first item
/// selected and the list focused.
void openNeedsMe(Reader read, {void Function(AppSection)? go}) {
  read(needTabProvider.notifier).set(NeedTab.open);
  final first = read(needsMeShownProvider).firstOrNull;
  read(needSelectionProvider.notifier).set((key: first?.key, index: 0));
  (go ?? read(navigationProvider.notifier).go)(AppSection.home);
  final focus = read(needFocusRequestProvider.notifier);
  focus.set(read(needFocusRequestProvider) + 1);
}

// --- snooze, dismiss and undo ---------------------------------------------------------

/// What `U` undoes (R9): the stored row before the last snooze or
/// dismissal, and the debt suggestion that dismissal refused.
@immutable
class NeedLastAction {
  const NeedLastAction(this.undo, {this.refusedLink});

  final NeedSnoozeUndo undo;
  final int? refusedLink;
}

final needLastActionProvider =
    NotifierProvider<_Value<NeedLastAction?>, NeedLastAction?>(
      () => _Value(null),
    );

/// `S` (R10).
Future<void> snoozeNeed(
  Reader read,
  NeedItem item,
  NeedSnoozeOption option,
) async {
  read(needPendingHiddenProvider.notifier).add(item.key, item.stamp);
  final undo = await read(needSnoozeActionsProvider).snooze(item, option);
  read(needLastActionProvider.notifier).set(NeedLastAction(undo));
}

/// The link of `debt:<id>`.
int? needDebtLinkOf(String key) =>
    NeedKey.kindOf(key) == NeedKind.debtSuggestion
    ? int.tryParse(key.substring('debt:'.length))
    : null;

/// The line of the tab "Dispensados" (R11).
String needDismissReason(NeedItem item) => switch (item.kind) {
  NeedKind.debtSuggestion => 'a sugestão foi recusada em Débitos e decisões',
  NeedKind.bug => 'continua novo na aba Bugs; use Descartar lá para não voltar',
  _ => 'só saiu da caixa; a fonte não mudou',
};

/// `D` after the confirmation (R11): only the bands 3 and 4
/// ([NeedNotDismissible] otherwise). A debt suggestion is refused through
/// SPEC-112, the same as "Descartar" of the suggestions strip.
Future<void> dismissNeed(Reader read, NeedItem item) async {
  if (item.dismissible) {
    read(needPendingHiddenProvider.notifier).add(item.key, item.stamp);
  }
  final undo = await read(needSnoozeActionsProvider)
      .dismiss(item, reason: needDismissReason(item));
  final link = item.kind == NeedKind.debtSuggestion ? item.debtLink?.id : null;
  if (link != null) await read(debtServiceProvider).discard(link);
  read(needLastActionProvider.notifier)
      .set(NeedLastAction(undo, refusedLink: link));
}

/// `U` (R9): undoes the last snooze or dismissal. False = nothing to undo.
Future<bool> undoLastNeed(Reader read) async {
  final last = read(needLastActionProvider);
  if (last == null) return false;
  read(needLastActionProvider.notifier).set(null);
  read(needPendingHiddenProvider.notifier).remove(last.undo.key);
  await read(needSnoozeActionsProvider).undo(last.undo);
  if (last.refusedLink case final link?) {
    await read(debtServiceProvider).restoreSuggestion(link);
  }
  return true;
}

/// "Desfazer" of the tab "Dispensados" (R11): the item is back, and a
/// refused suggestion is pending again.
Future<void> undoDismissedNeed(Reader read, NeedSnoozed s) async {
  read(needPendingHiddenProvider.notifier).remove(s.key);
  await read(needSnoozeActionsProvider).undoDismiss(s.key);
  if (needDebtLinkOf(s.key) case final link?) {
    await read(debtServiceProvider).restoreSuggestion(link);
  }
  final last = read(needLastActionProvider);
  if (last?.undo.key == s.key) read(needLastActionProvider.notifier).set(null);
}

/// "Trazer de volta" of the tab "Adiados" (R10).
Future<void> bringBackNeed(Reader read, NeedSnoozed s) async {
  read(needPendingHiddenProvider.notifier).remove(s.key);
  await read(needSnoozeActionsProvider).bringBack(s.key);
  final last = read(needLastActionProvider);
  if (last?.undo.key == s.key) read(needLastActionProvider.notifier).set(null);
}

// --- words ------------------------------------------------------------------------

const _weekdays = ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'];

String _two(int v) => v.toString().padLeft(2, '0');

/// `9h`, `17:10`.
String needHour(DateTime t) =>
    t.minute == 0 ? '${t.hour}h' : '${t.hour}:${_two(t.minute)}';

/// "há 14 min", "há 1 h", "ontem", "há 2 dias" (R8).
String needAge(DateTime since, DateTime now) {
  final d = now.difference(since);
  if (d.inMinutes < 1) return 'agora';
  if (d.inMinutes < 60) return 'há ${d.inMinutes} min';
  if (d.inHours < 24) return 'há ${d.inHours} h';
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(since.year, since.month, since.day)).inDays;
  if (days <= 1) return 'ontem';
  return 'há $days dias';
}

/// When a snooze ends, as the menu shows it: `até 17:10` today, `dom 9:00`
/// another day (canvas 4).
String needMenuTime(DateTime until, DateTime now) {
  final sameDay =
      until.year == now.year &&
      until.month == now.month &&
      until.day == now.day;
  final clock = '${until.hour}:${_two(until.minute)}';
  return sameDay ? 'até $clock' : '${_weekdays[until.weekday - 1]} $clock';
}

/// When a snoozed item comes back: `às 17:10`, `amanhã às 9h`,
/// `em 14/12 às 9h`; null until = when the item changes.
String needReturnLabel(DateTime? until, DateTime now) {
  if (until == null) return 'quando o item mudar';
  final day = DateTime(until.year, until.month, until.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = day.difference(today).inDays;
  final hour = needHour(until);
  if (diff == 0) return 'às $hour';
  if (diff == 1) return 'amanhã às $hour';
  return 'em ${_two(until.day)}/${_two(until.month)} às $hour';
}

// --- the snooze menu and the confirmation ---------------------------------------------

/// The menu of `S` (canvas 4), next to [anchor] (global). The times
/// shown are the real ones: in the band 1 every option ends within the hour
/// (R10). Arrows and Enter choose, Esc closes.
Future<NeedSnoozeOption?> showNeedSnoozeMenu(
  BuildContext context,
  NeedItem item, {
  required Rect anchor,
  required DateTime now,
}) => showGeneralDialog<NeedSnoozeOption>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Fechar',
  barrierColor: Colors.transparent,
  transitionDuration: Duration.zero,
  pageBuilder: (context, _, _) =>
      _SnoozeMenu(item: item, anchor: anchor, now: now),
);

class _SnoozeMenu extends StatelessWidget {
  const _SnoozeMenu({
    required this.item,
    required this.anchor,
    required this.now,
  });

  final NeedItem item;
  final Rect anchor;
  final DateTime now;

  static const _width = 320.0;
  static const _height = 196.0;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final capped = item.band.maxSnooze != null;
    var left = anchor.right - _width - 18;
    left = left.clamp(8.0, math.max(8.0, screen.width - _width - 8));
    // Under the row when it fits, else over it.
    var top = anchor.bottom - 22;
    if (top + _height > screen.height - 8) top = anchor.top - _height + 22;
    top = top.clamp(8.0, math.max(8.0, screen.height - _height - 8));
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: _width,
          child: Material(
            key: const ValueKey('need-snooze-menu'),
            color: AppColors.panelSolid,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(11),
              side: const BorderSide(color: AppColors.borderHover),
            ),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x99000000),
                    blurRadius: 40,
                    offset: Offset(0, 16),
                  ),
                ],
              ),
              child: Shortcuts(
                shortcuts: const {
                  SingleActivator(LogicalKeyboardKey.arrowDown):
                      NextFocusIntent(),
                  SingleActivator(LogicalKeyboardKey.arrowUp):
                      PreviousFocusIntent(),
                },
                child: FocusTraversalGroup(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
                        child: Text(
                          'ADIAR ${item.ref.toUpperCase()}',
                          style: sectionTitleMuted,
                        ),
                      ),
                      for (final (i, o) in NeedSnoozeOption.values.indexed)
                        _SnoozeOptionTile(
                          option: o,
                          autofocus: i == 0,
                          until: needSnoozeUntil(o, item.band, now: now),
                          now: now,
                        ),
                      const Divider(height: 9, color: AppColors.border),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
                        child: Text(
                          capped
                              ? 'Agente parado: adiar vai até 1 hora, no '
                                    'máximo. Sai da caixa, do contador, do '
                                    'radar e das notificações.'
                              : 'Sai da caixa, do contador, do radar e das '
                                    'notificações. Na faixa Agente parado, só '
                                    '1 hora.',
                          key: const ValueKey('need-snooze-hint'),
                          style: const TextStyle(
                            fontSize: 11.5,
                            height: 1.4,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SnoozeOptionTile extends StatefulWidget {
  const _SnoozeOptionTile({
    required this.option,
    required this.autofocus,
    required this.until,
    required this.now,
  });

  final NeedSnoozeOption option;
  final bool autofocus;
  final DateTime? until;
  final DateTime now;

  @override
  State<_SnoozeOptionTile> createState() => _SnoozeOptionTileState();
}

class _SnoozeOptionTileState extends State<_SnoozeOptionTile> {
  bool _on = false;

  @override
  Widget build(BuildContext context) {
    final o = widget.option;
    final color = _on ? AppColors.amber : AppColors.text;
    return InkWell(
      key: ValueKey('need-snooze-${o.key}'),
      autofocus: widget.autofocus,
      borderRadius: BorderRadius.circular(7),
      onTap: () => Navigator.of(context).pop(o),
      onFocusChange: (v) => setState(() => _on = v),
      onHover: (v) => setState(() => _on = v),
      focusColor: Colors.transparent,
      hoverColor: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: _on ? SessionColors.approvalBg : null,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(
              o == NeedSnoozeOption.change
                  ? Icons.update
                  : Icons.schedule_outlined,
              size: 15,
              color: _on ? AppColors.amber : AppColors.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                o.label,
                style: TextStyle(fontSize: 12.5, color: color),
              ),
            ),
            if (widget.until case final until?)
              Text(
                needMenuTime(until, widget.now),
                style: TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: _on ? AppColors.amber : AppColors.textMuted,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

const sectionTitleMuted = TextStyle(
  fontSize: 10.5,
  fontWeight: FontWeight.w600,
  letterSpacing: .7,
  color: AppColors.textMuted,
);

/// Whether `D` asks first (R11): only where dismissing touches the source
/// or can be mistaken for it, a debt suggestion (refused) and a finding
/// (still new in Bugs). The rest of the bands 3 and 4 only leaves the box,
/// with `U` to undo.
bool needsDismissConfirm(NeedItem item) =>
    item.kind == NeedKind.debtSuggestion || item.kind == NeedKind.bug;

/// The confirmation of `D` (canvas 6). True = dismiss.
Future<bool> confirmDismissNeed(BuildContext context, NeedItem item) async {
  final (title, body, button) = switch (item.kind) {
    NeedKind.debtSuggestion => (
      'Dispensar a sugestão de débito?',
      TextSpan(
        children: [
          const TextSpan(text: 'Dispensar uma sugestão é '),
          const TextSpan(
            text: 'recusá-la',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
          TextSpan(
            text:
                '. "${item.title}" sai da caixa e fica como recusada em '
                'Débitos e decisões.',
          ),
        ],
      ),
      'Recusar sugestão',
    ),
    NeedKind.bug => (
      'Dispensar o achado?',
      TextSpan(
        text:
            '"${item.title}" sai da caixa, mas continua novo na aba Bugs. '
            'Para não voltar nas próximas varreduras, use Descartar lá.',
      ),
      'Dispensar',
    ),
    _ => (
      'Dispensar ${item.ref}?',
      TextSpan(
        text:
            '"${item.title}" sai da caixa e só volta se a fonte mudar de '
            'estado.',
      ),
      'Dispensar',
    ),
  };
  final ok = await showAppDialog<bool>(
    context: context,
    barrierColor: AppColors.scrim,
    builder: (context) => CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            Navigator.of(context).pop(true),
      },
      // Enter confirms, Esc cancels.
      child: Focus(
        autofocus: true,
        child: AlertDialog(
          key: const ValueKey('need-dismiss-dialog'),
          backgroundColor: AppColors.panelSolid,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: AppColors.border),
          ),
          title: Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  body,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: SessionColors.approvalBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: SessionColors.approvalBorder),
                  ),
                  child: Text(
                    item.kind == NeedKind.debtSuggestion
                        ? 'Os outros itens das faixas 3 e 4 só saem da caixa; a '
                              'fonte não muda.'
                        : 'Só as faixas Para decidir e Para revisar podem ser '
                              'dispensadas. Dá para desfazer na aba Dispensados.',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.amber,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            SmallButton(
              key: const ValueKey('need-dismiss-cancel'),
              label: 'Cancelar',
              height: 32,
              background: AppColors.panelSolid,
              onTap: () => Navigator.of(context).pop(false),
            ),
            AmberButton(
              key: const ValueKey('need-dismiss-confirm'),
              label: button,
              height: 32,
              onTap: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
      ),
    ),
  );
  return ok ?? false;
}
