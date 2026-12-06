// SPEC-117 T3 · Pieces shared by the screens of the bug finder: severity
// chip, confidence bars, segmented control, focus chips, the issue badge of
// a finding and the formatting of numbers, tokens and times.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../../core/git/issue_host.dart' show IssueLifecycle;
import '../../../features/cost/cost_format.dart' show spokenTokens;
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../issues/widgets/issue_badge.dart'
    show issueLifecycleIcon, issueLifecycleStyle, openIssue;
import '../../sessions/session_manager.dart' show selectedSessionProvider;
import '../bug_contract.dart';

// --- formatting -----------------------------------------------------------------

/// `6140` → `6.140`.
String bugNumber(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
    b.write(s[i]);
  }
  return b.toString();
}

/// `210000` → `210 mil tokens`.
String bugTokens(int n) => spokenTokens(n);

/// `~7 min`, `~40 s`, `~1 h 10 min`.
String bugDuration(Duration d) {
  if (d.inSeconds < 60) return '${d.inSeconds} s';
  if (d.inMinutes < 60) return '${d.inMinutes} min';
  final m = d.inMinutes % 60;
  return '${d.inHours} h${m == 0 ? '' : ' $m min'}';
}

String _two(int n) => n.toString().padLeft(2, '0');

/// `04/12 15:20`.
String bugWhen(DateTime d) {
  final l = d.toLocal();
  return '${_two(l.day)}/${_two(l.month)} ${_two(l.hour)}:${_two(l.minute)}';
}

/// `hoje 23:58`, `ontem 10:02`, `04/12 15:20`.
String bugWhenRelative(DateTime d, DateTime now) {
  final l = d.toLocal(), n = now.toLocal();
  final day = DateTime(l.year, l.month, l.day);
  final today = DateTime(n.year, n.month, n.day);
  final hm = '${_two(l.hour)}:${_two(l.minute)}';
  if (day == today) return 'hoje $hm';
  if (day == today.subtract(const Duration(days: 1))) return 'ontem $hm';
  return bugWhen(d);
}

/// `issue_new_spec.dart:142` (the basename) or the whole path.
String bugFileLine(BugFinding f, {bool full = false}) {
  final name = full ? f.file : f.file.split('/').last;
  return '$name:${f.startLine}';
}

/// Short label of a focus for narrow cells ("Concorrência", "Lógica").
String bugFocusShort(BugFocus f) => switch (f) {
  BugFocus.concurrency => 'Concorrência',
  BugFocus.nulls => 'Nulos e limites',
  BugFocus.swallowedErrors => 'Erros engolidos',
  BugFocus.resources => 'Recursos',
  BugFocus.security => 'Segurança',
  BugFocus.logic => 'Lógica',
  BugFocus.performance => 'Desempenho',
};

/// The explanatory line of a depth (R4).
String bugDepthHint(BugScanDepth d) => switch (d) {
  BugScanDepth.quick =>
    'rápida: um passe só com todos os focos, sem conferência',
  BugScanDepth.standard =>
    'padrão: um passe por foco e um passe que tenta derrubar cada achado',
  BugScanDepth.deep =>
    'profunda: como a padrão, com mais leitura por arquivo e o grafo de '
        'chamadas',
};

// --- actions --------------------------------------------------------------------

/// Shows [message] in a toast.
void bugToast(BuildContext context, String message, {SnackBarAction? action}) {
  ScaffoldMessenger.maybeOf(context)
  // With an action a SnackBar persists by default: it would stay on
  // screen until clicked, hiding the next toasts.
  ?.showAppToast(
    SnackBar(
      content: Text(message),
      action: action,
      persist: action == null ? null : false,
    ),
  );
}

/// Runs [action]; when it throws, a toast says what went wrong and null is
/// returned (every action goes through `bugActionsProvider`, T4).
Future<T?> runBugAction<T>(
  BuildContext context,
  Future<T> Function() action, {
  String failure = 'Não deu certo',
}) async {
  try {
    return await action();
  } catch (e) {
    if (context.mounted) bugToast(context, '$failure: ${_reason(e)}');
    return null;
  }
}

String _reason(Object e) {
  final s = '$e';
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// Reads [provider]; null when its implementation is not there yet (the
/// contract's providers throw until T1/T2/T4 land).
T? tryReadBug<T>(WidgetRef ref, ProviderListenable<T> provider) {
  try {
    return ref.read(provider);
  } catch (_) {
    return null;
  }
}

/// Selects the session [id] and goes to Sessões (R17's link).
void openBugSession(WidgetRef ref, String id) {
  ref.read(selectedSessionProvider.notifier).select(id);
  ref.read(navigationProvider.notifier).go(AppSection.sessions);
}

// --- small widgets ----------------------------------------------------------------

const bugMono = TextStyle(fontFamily: AppFonts.mono, fontSize: 11.5);

/// Uppercase section label ("ONDE", "VARREDURAS ANTERIORES").
class BugLabel extends StatelessWidget {
  const BugLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: const TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: .8,
      color: AppColors.textSecondary,
    ),
  );
}

/// A bordered panel (the form, the tables, the side cards).
class BugBox extends StatelessWidget {
  const BugBox({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.color = AppColors.panel,
    this.border = AppColors.border,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final Color border;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: border),
    ),
    child: child,
  );
}

/// The look of a severity (bug.css `.sev`).
({Color bg, Color fg, Color border}) bugSeverityColors(BugSeverity s) =>
    switch (s) {
      BugSeverity.critical => (
        bg: const Color(0xFF3A1A17),
        fg: const Color(0xFFFFB4AB),
        border: const Color(0xFF8A3A31),
      ),
      BugSeverity.high => (
        bg: const Color(0xFF33210F),
        fg: const Color(0xFFFFC08A),
        border: const Color(0xFF7A4A1C),
      ),
      BugSeverity.medium => (
        bg: const Color(0xFF2B2612),
        fg: const Color(0xFFF5D98A),
        border: const Color(0xFF5C4F20),
      ),
      BugSeverity.low => (
        bg: const Color(0xFF1A1D23),
        fg: const Color(0xFFA0A8B6),
        border: const Color(0xFF3A4250),
      ),
    };

/// `CRÍTICO`, `ALTO`… (the severity is text, never only a colour).
class BugSeverityChip extends StatelessWidget {
  const BugSeverityChip(this.severity, {super.key, this.lowercase = false});

  final BugSeverity severity;

  /// The label style of the issue preview (`crítico`).
  final bool lowercase;

  @override
  Widget build(BuildContext context) {
    final c = bugSeverityColors(severity);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(lowercase ? 999 : 6),
        border: Border.all(color: c.border),
      ),
      child: Text(
        lowercase ? severity.label : severity.label.toUpperCase(),
        maxLines: 1,
        softWrap: false,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: lowercase ? 0 : .5,
          color: c.fg,
        ),
      ),
    );
  }
}

/// Three bars and the word (bug.css `.conf`).
class BugConfidenceBars extends StatelessWidget {
  const BugConfidenceBars(this.confidence, {super.key});

  final BugConfidence confidence;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'confiança ${confidence.label}',
    excludeSemantics: true,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 3; i++) ...[
          Container(
            key: i <= confidence.level
                ? ValueKey('bug-conf-on-$i')
                : ValueKey('bug-conf-off-$i'),
            width: 6,
            height: 10,
            decoration: BoxDecoration(
              color: i <= confidence.level
                  ? AppColors.teal
                  : const Color(0xFF2E3542),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 3),
        ],
        const SizedBox(width: 4),
        Text(
          confidence.label,
          style: const TextStyle(fontSize: 11.5, color: Color(0xFFC9CED8)),
        ),
      ],
    ),
  );
}

/// `✓ teste falha` (a proof that fails today and passes with the fix).
class BugProvedChip extends StatelessWidget {
  const BugProvedChip({super.key, this.today = false});

  final bool today;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      color: const Color(0xFF11201D),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: const Color(0xFF2F6B5E)),
    ),
    child: Text(
      today ? '✓ teste falha hoje' : '✓ teste falha',
      maxLines: 1,
      softWrap: false,
      style: const TextStyle(fontSize: 11, color: AppColors.teal),
    ),
  );
}

/// A small neutral tag ("padrão", "Concorrência e async").
class BugTag extends StatelessWidget {
  const BugTag(this.text, {super.key, this.color = AppColors.textSecondary});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: AppColors.borderHover),
    ),
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: color),
    ),
  );
}

/// One-of-N buttons in a row (Onde, Profundidade, Rodar sozinho, Agrupar).
class BugSegmented<T> extends StatelessWidget {
  const BugSegmented({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
    this.keyPrefix = 'bug-seg',
    this.keyOf,
    this.expand = false,
  });

  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T>? onChanged;
  final String keyPrefix;
  final String Function(T)? keyOf;

  /// Each segment takes an equal share of the width (side panel).
  final bool expand;

  @override
  Widget build(BuildContext context) {
    Widget seg(T v) {
      final on = v == selected;
      return Semantics(
        selected: on,
        button: true,
        child: InkWell(
          key: ValueKey('$keyPrefix-${keyOf?.call(v) ?? v}'),
          onTap: onChanged == null ? null : () => onChanged!(v),
          child: Container(
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: on ? AppColors.amberTint : null,
            child: Text(
              label(v),
              textAlign: TextAlign.center,
              maxLines: expand ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                color: on ? AppColors.amber : AppColors.textSecondary,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: expand
          ? Row(children: [for (final v in values) Expanded(child: seg(v))])
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [for (final v in values) seg(v)],
              ),
            ),
    );
  }
}

/// A toggle chip with a check when on (focuses, filters).
class BugToggleChip extends StatelessWidget {
  const BugToggleChip({
    super.key,
    required this.label,
    required this.on,
    required this.onTap,
    this.count,
    this.check = true,
  });

  final String label;
  final bool on;
  final VoidCallback? onTap;
  final int? count;
  final bool check;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: on,
    button: true,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
        decoration: BoxDecoration(
          color: on ? AppColors.amberTint : AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: on ? const Color(0xFF7A5A20) : AppColors.borderHover,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (on && check) ...[
              const Icon(Icons.check, size: 12, color: AppColors.amber),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: on ? AppColors.amberLight : AppColors.text,
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 6),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 12,
                  color: on ? AppColors.amber : AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

/// A blue text link.
class BugLink extends StatelessWidget {
  const BugLink(this.label, {super.key, required this.onTap, this.size = 12});

  final String label;
  final VoidCallback? onTap;
  final double size;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Text(
      label,
      style: TextStyle(fontSize: size, color: AppColors.blue),
    ),
  );
}

/// The issue state of a finding (R13, R16), with the look of SPEC-116's
/// badge: `#482 · aberta`, `#482 · concluída`, `#482 · cancelada`.
IssueLifecycle bugIssueLifecycle(BugFinding f) => switch (f.state) {
  BugFindingState.resolved => IssueLifecycle.completed,
  BugFindingState.dismissed
      when f.dismissReason == BugDismissReason.issueCancelled =>
    IssueLifecycle.cancelled,
  _ => IssueLifecycle.open,
};

class BugIssueBadge extends ConsumerWidget {
  const BugIssueBadge({
    super.key,
    required this.finding,
    required this.workspaceId,
  });

  final BugFinding finding;
  final int workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = finding.issue;
    if (n == null) return const SizedBox.shrink();
    final l = bugIssueLifecycle(finding);
    final look = issueLifecycleStyle(l);
    final text = '#$n · ${l.label}';
    return Semantics(
      button: true,
      label: 'Issue $n, ${l.label}',
      excludeSemantics: true,
      child: Tooltip(
        message: 'Abrir a issue #$n',
        child: InkWell(
          key: ValueKey('bug-issue-badge-${finding.id}'),
          borderRadius: BorderRadius.circular(999),
          onTap: () => unawaited(openIssue(context, ref, workspaceId, n)),
          child: Container(
            padding: const EdgeInsets.fromLTRB(6, 2, 8, 2),
            decoration: BoxDecoration(
              color: look.bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: look.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(issueLifecycleIcon(l), size: 11, color: look.fg),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AppFonts.mono,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: look.fg,
                      decoration: look.strike
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks why a finding is dismissed (R20): the three reasons a person picks.
const bugDismissChoices = [
  BugDismissReason.falsePositive,
  BugDismissReason.notWorth,
  BugDismissReason.alreadyKnown,
];

/// A menu with the three reasons under [anchor]; null when closed.
Future<BugDismissReason?> askBugDismissReason(BuildContext anchor) {
  final box = anchor.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(anchor).context.findRenderObject() as RenderBox?;
  final rect = box == null || overlay == null
      ? RelativeRect.fill
      : RelativeRect.fromRect(
          Rect.fromPoints(
            box.localToGlobal(
              box.size.bottomLeft(Offset.zero),
              ancestor: overlay,
            ),
            box.localToGlobal(
              box.size.bottomRight(Offset.zero),
              ancestor: overlay,
            ),
          ),
          Offset.zero & overlay.size,
        );
  return showMenu<BugDismissReason>(
    context: anchor,
    position: rect,
    color: AppColors.panelSolid,
    items: [
      for (final r in bugDismissChoices)
        PopupMenuItem(
          key: ValueKey('bug-dismiss-${r.key}'),
          value: r,
          height: 34,
          child: Text(r.label, style: const TextStyle(fontSize: 12.5)),
        ),
    ],
  );
}
