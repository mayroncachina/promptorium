import 'package:flutter/material.dart';

import '../../../ui/theme/tokens.dart';
import '../board_rules.dart';
import '../step_gate.dart';

/// `seguiu com falha · lint`: the failed checks of the steps that went on
/// (`seguir`, SPEC-119 R9), without repeats, in step order.
String waivedLabel(Iterable<StepView> steps, {bool short = false}) {
  final head = short ? 'seguiu' : 'seguiu com falha';
  final names = <String>{
    for (final s in steps)
      if (s.waived case final r?) ...r.failures.map((c) => c.label),
  };
  if (names.isEmpty) return head;
  // The short form fits a node: one name, or how many.
  if (short && names.length > 1) return '$head · ${names.length} verificações';
  return '$head · ${names.join(', ')}';
}

/// Tooltip of the badge: each step, its failed checks and the end of their
/// output, and whether the person already accepted it.
String waivedTooltip(Iterable<StepView> steps) => [
  for (final s in steps)
    if (s.waived case final r?)
      [
        '${s.id} · ${r.summary}${s.waivedAck ? ' · aceito' : ' · '
                  'pendente no "Pronto para merge?"'}',
        for (final c in r.failures)
          if (c.output.trim().isNotEmpty) tailLines(c.output, 6),
      ].join('\n'),
].join('\n\n');

/// Amber badge of a card, a step or a node of the Grafo when a step went on
/// with a failed check (SPEC-119 R9, D3). The report shows on hover.
/// Nothing when no step went on.
class GateWaivedBadge extends StatelessWidget {
  const GateWaivedBadge({
    super.key,
    required this.steps,
    this.fontSize = 10,
    this.compact = false,
    this.short = false,
    this.keyId,
  });

  /// `seguiu · lint` (narrow places: the node of the Grafo).
  final bool short;

  /// The steps of the card (or the single step of a row).
  final List<StepView> steps;
  final double fontSize;

  /// Only the icon (narrow header of the column card).
  final bool compact;

  /// Suffix of the key (`board-gate-waived-<keyId>`), for tests.
  final String? keyId;

  @override
  Widget build(BuildContext context) {
    final waived = [
      for (final s in steps)
        if (s.isDone && s.waived != null) s,
    ];
    if (waived.isEmpty) return const SizedBox.shrink();
    final label = waivedLabel(waived, short: short);
    final style = TextStyle(
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      color: AppColors.amber,
    );
    return Tooltip(
      message: waivedTooltip(waived),
      textStyle: const TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 11,
        color: AppColors.text,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaisedSolid,
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Semantics(
        container: true,
        label: label,
        excludeSemantics: true,
        child: Container(
          key: keyId == null ? null : ValueKey('board-gate-waived-$keyId'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: AppColors.amber.withValues(alpha: .12),
            border: Border.all(color: AppColors.amber.withValues(alpha: .55)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: fontSize + 2,
                color: AppColors.amber,
              ),
              if (!compact) ...[
                const SizedBox(width: 3),
                // The short form sits at its own width (a Row that does not
                // bound it); the long one ellipsizes where it is bounded.
                if (short)
                  Text(label, style: style)
                else
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// `R5 · lint reprovou; R7 · build reprovou`: the detail of the "Etapas que
/// seguiram com falha" item of "Pronto para merge?" (SPEC-119 R9).
String waivedItemDetail(Iterable<StepView> steps) => [
  for (final s in steps)
    if (s.waived case final r?) '${s.id} · ${r.summary} reprovou',
].join('; ');
