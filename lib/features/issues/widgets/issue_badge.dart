import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/git/gh_cli.dart' show cliRunnerProvider;
import '../../../core/git/issue_host.dart';
import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_toast.dart';
import '../issue_availability.dart';
import '../issue_status_cache.dart';
import '../../../core/process/platform_process.dart';

/// `14/11`.
String _day(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';

/// What the badge of the issue of [spec] says (SPEC-074 R1, R9, R10, R12):
/// the visible text, the screen reader's and the tooltip. The states are
/// text, never only a color.
({String text, String semantics, String tooltip}) issueBadgeText(Spec spec) {
  final n = spec.issueNumber!;
  final pending = spec.issueCommentPending ? ' · comentário pendente' : '';
  return switch (spec.issueState) {
    IssueState.closed => (
      text: '#$n fechada$pending',
      semantics: 'Issue $n, fechada$pending',
      tooltip:
          'Fechada no GitHub'
          '${spec.issueClosedAt == null ? '' : ' em ${_day(spec.issueClosedAt!.toLocal())}'}'
          '${switch (spec.issueClosedBy) {
            null => '',
            'à mão' => ', à mão',
            final by => ', pelo $by',
          }}. A spec fica onde está.',
    ),
    IssueState.notFound => (
      text: '#$n não encontrada$pending',
      semantics: 'Issue $n, não encontrada$pending',
      tooltip: 'A issue #$n foi apagada ou transferida.',
    ),
    IssueState.open => (
      text: '#$n$pending',
      semantics: 'Issue $n, aberta$pending',
      tooltip: 'Abrir a issue #$n no GitHub',
    ),
    null => (
      text: '#$n$pending',
      semantics: 'Issue $n$pending',
      tooltip: 'Abrir a issue #$n no GitHub',
    ),
  };
}

/// "há 2 h" (SPEC-116 R19: when the state was last checked).
String issueCheckedAgo(DateTime at, DateTime now) {
  final d = now.difference(at);
  if (d.inMinutes < 1) return 'agora';
  if (d.inMinutes < 60) return 'há ${d.inMinutes} min';
  if (d.inHours < 24) return 'há ${d.inHours} h';
  final days = d.inDays;
  return 'há $days ${days == 1 ? 'dia' : 'dias'}';
}

/// The look of a detailed state (mock 7): background, text, border;
/// cancelled is struck through, duplicate has a dashed border.
({Color bg, Color fg, Color border, bool strike, bool dashed})
issueLifecycleStyle(IssueLifecycle l) => switch (l) {
  IssueLifecycle.open => (
    bg: const Color(0xFF12352B),
    fg: const Color(0xFF7BE3C5),
    border: const Color(0xFF2F6B5E),
    strike: false,
    dashed: false,
  ),
  IssueLifecycle.inReview => (
    bg: const Color(0xFF122A47),
    fg: const Color(0xFF9CD3FF),
    border: const Color(0xFF2A5A80),
    strike: false,
    dashed: false,
  ),
  IssueLifecycle.merged => (
    bg: const Color(0xFF251B38),
    fg: const Color(0xFFD3B8FF),
    border: const Color(0xFF4A3A6C),
    strike: false,
    dashed: false,
  ),
  IssueLifecycle.completed => (
    bg: const Color(0xFF1E2229),
    fg: const Color(0xFFC9CED8),
    border: const Color(0xFF3A4250),
    strike: false,
    dashed: false,
  ),
  IssueLifecycle.cancelled => (
    bg: const Color(0xFF1A1D23),
    fg: const Color(0xFFA0A8B6),
    border: const Color(0xFF3A4250),
    strike: true,
    dashed: false,
  ),
  IssueLifecycle.duplicate => (
    bg: const Color(0xFF1A1D23),
    fg: const Color(0xFFA0A8B6),
    border: const Color(0xFF3A4250),
    strike: false,
    dashed: true,
  ),
  IssueLifecycle.notFound => (
    bg: const Color(0xFF2A1715),
    fg: const Color(0xFFFFB4AB),
    border: const Color(0xFF6B2F29),
    strike: false,
    dashed: false,
  ),
};

/// The icon of a detailed state: the state is icon and text, never only a
/// color (R20).
IconData issueLifecycleIcon(IssueLifecycle l) => switch (l) {
  IssueLifecycle.open => Icons.radio_button_unchecked,
  IssueLifecycle.inReview => Icons.call_split,
  IssueLifecycle.merged => Icons.merge,
  IssueLifecycle.completed => Icons.check,
  IssueLifecycle.cancelled => Icons.block,
  IssueLifecycle.duplicate => Icons.copy_outlined,
  IssueLifecycle.notFound => Icons.link_off,
};

/// `#481` on GitHub, `!481` on GitLab.
String changeRequestRef(IssueHostKind kind, int n) =>
    kind == IssueHostKind.gitlab ? '!$n' : '#$n';

/// What the badge says of a detailed state (SPEC-116 R18–R20):
/// "#474 · aberta", "#473 · em PR #481", "#463 · #471 mergeado",
/// "#401 · concluída", "#388 · cancelada", "#371 · duplicada de #352".
/// The tooltip has the date, who closed it and when it was checked.
({String text, String semantics, String tooltip}) issueStatusBadgeText(
  CachedIssueStatus c, {
  required DateTime now,
  bool commentPending = false,
}) {
  final s = c.status;
  final n = s.number;
  final host = c.kind.label;
  final cr = s.changeRequest == null
      ? null
      : changeRequestRef(c.kind, s.changeRequest!);
  final pending = commentPending ? ' · comentário pendente' : '';
  final state = switch (s.lifecycle) {
    IssueLifecycle.open => 'aberta',
    IssueLifecycle.inReview =>
      cr == null
          ? 'em ${c.kind.changeRequest}'
          : 'em ${c.kind.changeRequest} $cr',
    IssueLifecycle.merged => cr == null ? 'mergeada' : '$cr mergeado',
    IssueLifecycle.completed => 'concluída',
    IssueLifecycle.cancelled => 'cancelada',
    IssueLifecycle.duplicate =>
      s.duplicateOf == null ? 'duplicada' : 'duplicada de #${s.duplicateOf}',
    IssueLifecycle.notFound => 'não encontrada',
  };
  final when = s.closedAt == null ? '' : ' em ${_day(s.closedAt!.toLocal())}';
  final by = s.closedBy == null ? '' : ' por ${s.closedBy}';
  final main = switch (s.lifecycle) {
    IssueLifecycle.open =>
      s.reopened ? 'Reaberta no $host$when$by.' : 'Aberta no $host.',
    IssueLifecycle.inReview =>
      'Aberta no $host; o ${c.kind.changeRequest}${cr == null ? '' : ' $cr'} '
          'a fecha quando for mergeado.',
    IssueLifecycle.merged =>
      'Fechada pelo merge do ${c.kind.changeRequest}${cr == null ? '' : ' $cr'}$when$by.',
    IssueLifecycle.completed =>
      'Fechada como concluída, sem ${c.kind.changeRequest}$when$by.',
    IssueLifecycle.cancelled => 'Fechada como não planejada$when$by.',
    IssueLifecycle.duplicate =>
      'Fechada como duplicada${s.duplicateOf == null ? '' : ' de #${s.duplicateOf}'}$when$by.',
    IssueLifecycle.notFound => 'A issue #$n foi apagada ou transferida.',
  };
  final checked = s.checkedAt == null
      ? ''
      : '\nConferido ${issueCheckedAgo(s.checkedAt!, now)}.';
  return (
    text: '#$n · $state$pending',
    semantics: 'Issue $n, $state$pending',
    tooltip: '$main$checked',
  );
}

/// Opens the issue [number] of the workspace of [workspaceId] in the
/// browser, in the repository of the Review's remote (R1). Without GitHub,
/// the reason shows in a notice.
Future<void> openIssue(
  BuildContext context,
  WidgetRef ref,
  int workspaceId,
  int number,
) async {
  final ws = await ref.read(workspacesRepoProvider).getById(workspaceId);
  if (ws == null) return;
  final a = await ref.read(issueAvailabilityProvider(ws.path).future);
  final url = a.issueUrl(number);
  if (url == null) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showAppToast(
      SnackBar(content: Text(a.reason ?? 'Não deu para abrir a issue.')),
    );
    return;
  }
  try {
    await ref.read(cliRunnerProvider)(systemOpener, openArgs(url));
  } catch (e) {
    debugPrint('xdg-open $url: $e');
  }
}

/// The `#N` badge of a spec linked to an issue (R1): on the Bandeja, the
/// cards of the Quadro, the list and the header of Specs. A click opens
/// the issue; [onTap] replaces it (the menu of the Bandeja).
///
/// [compact] (the card of the Quadro): when the whole text does not fit,
/// the badge shows `#N` with an icon of the state instead of cutting it
/// ("#2 fecha…"); the whole text goes to the tooltip and to the screen
/// reader.
class IssueBadge extends ConsumerWidget {
  const IssueBadge({
    super.key,
    required this.spec,
    this.onTap,
    this.compact = false,
  });

  final Spec spec;
  final VoidCallback? onTap;
  final bool compact;

  static const _padding = EdgeInsets.symmetric(horizontal: 5, vertical: 1);

  static TextStyle _style(Color color) => TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 10.5,
    fontWeight: FontWeight.w600,
    color: color,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = spec.issueNumber;
    if (n == null) return const SizedBox.shrink();
    // SPEC-116 R20: the detailed state, when the host was asked.
    final cached = ref.watch(issueStatusProvider(spec.id));
    if (cached != null && cached.status.number == n) {
      return _detailed(context, ref, cached, n);
    }
    final t = issueBadgeText(spec);
    final color = switch (spec.issueState) {
      IssueState.closed => AppColors.lilac,
      IssueState.notFound => AppColors.red,
      _ => CanvasColors.agent,
    };
    final style = _style(color);
    Widget badge(bool short) => Tooltip(
      message: short ? '${t.text}\n${t.tooltip}' : t.tooltip,
      child: InkWell(
        key: ValueKey('issue-badge-${spec.code}'),
        borderRadius: BorderRadius.circular(5),
        onTap:
            onTap ??
            () => unawaited(openIssue(context, ref, spec.workspaceId, n)),
        child: Container(
          padding: _padding,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: color.withValues(alpha: .55)),
          ),
          child: short
              ? Row(
                  key: ValueKey('issue-badge-short-${spec.code}'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('#$n', maxLines: 1, softWrap: false, style: style),
                    for (final icon in [
                      ?switch (spec.issueState) {
                        IssueState.closed => Icons.check_circle_outline,
                        IssueState.notFound => Icons.link_off,
                        _ => null,
                      },
                      if (spec.issueCommentPending) Icons.schedule,
                    ]) ...[
                      const SizedBox(width: 3),
                      Icon(icon, size: 11, color: color),
                    ],
                  ],
                )
              : Text(
                  t.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
        ),
      ),
    );
    return Semantics(
      button: true,
      label: t.semantics,
      excludeSemantics: true,
      child: !compact
          ? badge(false)
          : LayoutBuilder(
              builder: (context, box) {
                final painter = TextPainter(
                  text: TextSpan(text: t.text, style: style),
                  maxLines: 1,
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout();
                final width = painter.width + _padding.horizontal + 2;
                painter.dispose();
                return badge(width > box.maxWidth);
              },
            ),
    );
  }

  Widget _detailed(
    BuildContext context,
    WidgetRef ref,
    CachedIssueStatus cached,
    int n,
  ) {
    final l = cached.status.lifecycle;
    final t = issueStatusBadgeText(
      cached,
      now: DateTime.now(),
      commentPending: spec.issueCommentPending,
    );
    final look = issueLifecycleStyle(l);
    final style = _style(look.fg).copyWith(
      decoration: look.strike ? TextDecoration.lineThrough : null,
      decorationColor: const Color(0xFF626C7C),
    );
    final icon = Icon(
      issueLifecycleIcon(l),
      key: ValueKey('issue-badge-icon-${spec.code}'),
      size: 11,
      color: look.fg,
    );
    Widget badge(bool short) {
      Widget row(bool bounded) {
        final label = short
            ? Text('#$n', maxLines: 1, softWrap: false, style: style)
            : Text(
                t.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                style: style,
              );
        return Row(
          key: short ? ValueKey('issue-badge-short-${spec.code}') : null,
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 4),
            // In a bounded row the text gives way; unbounded (the path line
            // of the header) it takes its width.
            if (bounded && !short) Flexible(child: label) else label,
            if (spec.issueCommentPending && short) ...[
              const SizedBox(width: 3),
              Icon(Icons.schedule, size: 11, color: look.fg),
            ],
          ],
        );
      }

      final content = LayoutBuilder(
        builder: (context, box) => row(box.hasBoundedWidth),
      );
      final radius = BorderRadius.circular(999);
      return Tooltip(
        message: short ? '${t.text}\n${t.tooltip}' : t.tooltip,
        child: InkWell(
          key: ValueKey('issue-badge-${spec.code}'),
          borderRadius: radius,
          onTap:
              onTap ??
              () => unawaited(openIssue(context, ref, spec.workspaceId, n)),
          child: CustomPaint(
            painter: look.dashed
                ? _DashedBorder(color: look.border, radius: 999)
                : null,
            child: Container(
              padding: const EdgeInsets.fromLTRB(6, 1, 8, 1),
              decoration: BoxDecoration(
                color: look.bg,
                borderRadius: radius,
                border: look.dashed ? null : Border.all(color: look.border),
              ),
              child: content,
            ),
          ),
        ),
      );
    }

    return Semantics(
      button: true,
      label: t.semantics,
      excludeSemantics: true,
      child: !compact
          ? badge(false)
          : LayoutBuilder(
              builder: (context, box) {
                final painter = TextPainter(
                  text: TextSpan(text: t.text, style: style),
                  maxLines: 1,
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout();
                final width = painter.width + 6 + 8 + 15 + 2;
                painter.dispose();
                return badge(width > box.maxWidth);
              },
            ),
    );
  }
}

/// The dashed border of the "duplicada" badge (mock 7).
class _DashedBorder extends CustomPainter {
  const _DashedBorder({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final r = radius.clamp(0, size.height / 2).toDouble();
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(r),
        ).deflate(.5),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + 3), paint);
        d += 6;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) =>
      old.color != color || old.radius != radius;
}
