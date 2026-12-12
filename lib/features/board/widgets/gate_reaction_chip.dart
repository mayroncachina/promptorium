import 'package:flutter/material.dart';

import '../../../ui/theme/tokens.dart';
import '../gate_policy.dart';

/// Colors of a reaction chip (SPEC-119 canvas): `rerodar` teal (no tokens),
/// `corrigir`/`refazer` neutral, `escalar` lilac, `parar` amber, `seguir`
/// dashed amber; an invalid rung is red.
({Color fg, Color border, Color fill}) reactionColors(
  GateReaction r, {
  bool invalid = false,
}) {
  if (invalid) {
    return (
      fg: AppColors.red,
      border: AppColors.red,
      fill: AppColors.red.withValues(alpha: 0.10),
    );
  }
  return switch (r) {
    GateReaction.rerun => (
      fg: AppColors.teal,
      border: AppColors.teal.withValues(alpha: 0.55),
      fill: AppColors.teal.withValues(alpha: 0.10),
    ),
    GateReaction.escalate => (
      fg: AppColors.lilac,
      border: AppColors.lilac.withValues(alpha: 0.55),
      fill: AppColors.lilac.withValues(alpha: 0.10),
    ),
    GateReaction.stop || GateReaction.proceed => (
      fg: AppColors.amber,
      border: AppColors.amber.withValues(alpha: 0.55),
      fill: AppColors.amber.withValues(alpha: 0.08),
    ),
    GateReaction.fix || GateReaction.redo => (
      fg: AppColors.text,
      border: AppColors.borderHover,
      fill: AppColors.background,
    ),
  };
}

/// One rung as a chip: `corrigir 2`, `escalar`. Shared by the policy
/// section (SPEC-119 R14), the attempts list (R11) and the waived badge (R9).
class GateReactionChip extends StatelessWidget {
  const GateReactionChip(
    this.reaction, {
    super.key,
    this.label,
    this.invalid = false,
    this.dim = false,
    this.fontSize = 12,
  });

  final double fontSize;

  final GateReaction reaction;

  /// Text of the chip (default: the reaction word).
  final String? label;
  final bool invalid;

  /// Disabled look ("+ seguir" where it does not apply).
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final c = reactionColors(reaction, invalid: invalid);
    final dashed = reaction == GateReaction.proceed && !invalid;
    final text = Text(
      label ?? reaction.key,
      style: TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: fontSize,
        color: dim ? AppColors.textMuted : c.fg,
      ),
    );
    final pad = const EdgeInsets.symmetric(horizontal: 9, vertical: 3);
    if (dashed) {
      return Opacity(
        opacity: dim ? 0.45 : 1,
        child: CustomPaint(
          painter: _DashedPill(color: c.border),
          child: Container(
            padding: pad,
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(999),
            ),
            child: text,
          ),
        ),
      );
    }
    return Opacity(
      opacity: dim ? 0.45 : 1,
      child: Container(
        padding: pad,
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.border),
        ),
        child: text,
      ),
    );
  }
}

class _DashedPill extends CustomPainter {
  _DashedPill({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()..addRRect(rrect.deflate(0.5));
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + 3), paint);
        d += 6;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedPill old) => old.color != color;
}
