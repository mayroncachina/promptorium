// SPEC-124 R10, R15, D9 · The judge's badge: "Juiz recomenda B · alta",
// with text and icon (never only the color), read as "Juiz recomenda a
// resposta B, confiança alta".
import 'package:flutter/material.dart';

import '../../../../ui/theme/tokens.dart';
import '../../../judge/judge_models.dart';

/// The judge's color (the canvas' violet).
const judgeColor = AppColors.lilac;
const judgeTint = Color(0xFF221A2C);
const judgeBorder = Color(0xFF5A4475);

/// "Juiz recomenda B · alta" / "Juiz: empate · baixa".
String judgeCallLabel(JudgeVerdict v) => v.call == JudgeCall.tie
    ? 'Juiz: empate · ${v.confidence.label}'
    : 'Juiz recomenda ${v.call.side} · ${v.confidence.label}';

/// "Juiz recomenda a resposta B, confiança alta" (R15). [noun] is
/// "resposta" (Prompt) or "tentativa" (Quadro).
String judgeCallSpoken(JudgeVerdict v, {String? noun}) {
  final n =
      noun ?? (v.context == JudgeContext.board ? 'tentativa' : 'resposta');
  return v.call == JudgeCall.tie
      ? 'Juiz: empate, confiança ${v.confidence.label}'
      : 'Juiz recomenda a $n ${v.call.side}, confiança ${v.confidence.label}';
}

/// "Juiz recomenda B, confiança alta." (the strip's lead).
String judgeCallSentence(JudgeVerdict v) => v.call == JudgeCall.tie
    ? 'Juiz: empate, confiança ${v.confidence.label}.'
    : 'Juiz recomenda ${v.call.side}, confiança ${v.confidence.label}.';

/// The badge of the verdict: over the recommended column, or in the
/// judge's strip on a tie (D9).
class JudgeBadge extends StatelessWidget {
  const JudgeBadge({super.key, required this.verdict, this.noun, this.text});

  final JudgeVerdict verdict;

  /// "resposta" / "tentativa" for the screen reader.
  final String? noun;

  /// Overrides the visible text ("recomenda A · média" in the Leitura
  /// dupla cards).
  final String? text;

  @override
  Widget build(BuildContext context) => Semantics(
    label: judgeCallSpoken(verdict, noun: noun),
    excludeSemantics: true,
    child: JudgeChip(text: text ?? judgeCallLabel(verdict)),
  );
}

/// The violet chip of the judge, with the scale icon.
class JudgeChip extends StatelessWidget {
  const JudgeChip({super.key, required this.text, this.icon = true});

  final String text;
  final bool icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: judgeTint,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: judgeBorder),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon) ...[
          const Icon(Icons.balance, size: 13, color: judgeColor),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
        ),
      ],
    ),
  );
}
