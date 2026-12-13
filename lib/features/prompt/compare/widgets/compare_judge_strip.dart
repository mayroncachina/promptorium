// SPEC-124 R1, R2, R10, R12, R14, D9 · The judge's strip of the Prompt's
// Comparar: the suggestion with "Pedir parecer" and its estimate, the
// reason when it is off, the reading with Cancelar, and the verdict with
// "Ver parecer" and "Pedir de novo". A tie lives only here (D9).
import 'package:flutter/material.dart';

import '../../../../ui/theme/tokens.dart';
import '../../../judge/judge_models.dart';
import '../../../judge/judge_service.dart' show JudgeEstimate;
import '../../../judge/judge_suggest.dart';
import '../../../sessions/widgets/session_style.dart';
import '../compare_judge.dart';
import '../compare_weight.dart' show compareClock, compareTokens;
import 'compare_metrics.dart' show CompareTicker;
import 'judge_badge.dart';
import 'judge_panel.dart' show judgeShortLine, judgeWhoLabel, judgeSpentLabel;

/// "~38 mil tokens · ~1 min" (R12).
String judgeEstimateLabel(JudgeEstimate e) {
  final t = judgeTokensRounded(e.tokens);
  final s = e.duration.inSeconds;
  final d = s < 60 ? '~$s s' : '~${(s / 60).round()} min';
  return '~$t tokens · $d';
}

/// `950`, `38 mil`: an estimate needs no decimals.
String judgeTokensRounded(int n) =>
    n < 1000 ? '$n' : '${(n / 1000).round()} mil';

/// "Pedir parecer · ~22 mil tokens · ~45 s".
String judgeAskLabel(JudgeEstimate? e) =>
    e == null ? 'Pedir parecer' : 'Pedir parecer · ${judgeEstimateLabel(e)}';

/// The "Pedir parecer" button (R1, R15: before the choice buttons in the
/// Tab order).
class JudgeAskButton extends StatelessWidget {
  const JudgeAskButton({super.key, required this.estimate, this.onTap});

  final JudgeEstimate? estimate;

  /// Null = off (R1: the reason is beside it).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => FocusTraversalOrder(
    order: const NumericFocusOrder(1),
    child: SmallButton(
      key: const ValueKey('judge-ask'),
      label: judgeAskLabel(estimate),
      color: judgeColor,
      border: judgeBorder,
      background: judgeTint,
      height: 30,
      semanticLabel: estimate == null
          ? 'Pedir parecer ao juiz'
          : 'Pedir parecer ao juiz, cerca de '
                '${compareTokens(estimate!.tokens)} tokens',
      onTap: onTap,
    ),
  );
}

/// What the strip shows.
enum CompareJudgeStripKind {
  none,
  blocked,
  suggested,
  running,
  failed,
  verdict,
}

/// Which strip [run]'s state calls for; `none` keeps "Pedir parecer" in the
/// choice bar (R2: short answers, no suggestion).
CompareJudgeStripKind compareJudgeStripKind({
  required CompareJudgeGate gate,
  required JudgeHint hint,
  required bool judging,
  required bool failed,
  required JudgeVerdict? verdict,
}) {
  if (judging) return CompareJudgeStripKind.running;
  if (failed) return CompareJudgeStripKind.failed;
  if (verdict != null) return CompareJudgeStripKind.verdict;
  return switch (gate) {
    CompareJudgeGate.hidden => CompareJudgeStripKind.none,
    CompareJudgeGate.blocked => CompareJudgeStripKind.blocked,
    CompareJudgeGate.ready =>
      hint == JudgeHint.suggested
          ? CompareJudgeStripKind.suggested
          : CompareJudgeStripKind.none,
  };
}

class CompareJudgeStrip extends StatelessWidget {
  const CompareJudgeStrip({
    super.key,
    required this.kind,
    this.estimate,
    this.reason,
    this.judging,
    this.error,
    this.verdict,
    this.onAsk,
    this.onCancel,
    this.onOpen,
    this.compact = false,
  });

  final CompareJudgeStripKind kind;

  /// Short panel (B3): the verdict's reason takes two lines, the rest is
  /// in "Ver parecer".
  final bool compact;
  final JudgeEstimate? estimate;

  /// Why "Pedir parecer" is off (R1).
  final String? reason;
  final CompareJudging? judging;
  final String? error;
  final JudgeVerdict? verdict;
  final VoidCallback? onAsk;
  final VoidCallback? onCancel;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    const lead = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w700,
      color: AppColors.text,
    );
    const body = TextStyle(fontSize: 13, color: AppColors.text);
    const sub = TextStyle(fontSize: 11, color: AppColors.textSecondary);
    final (content, actions) = switch (kind) {
      CompareJudgeStripKind.none => (const SizedBox.shrink(), <Widget>[]),
      CompareJudgeStripKind.blocked => (
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              reason ?? '',
              key: const ValueKey('judge-blocked'),
              style: body,
            ),
            const SizedBox(height: 2),
            const Text(compareJudgeOnlyReady, style: sub),
          ],
        ),
        [const JudgeAskButton(estimate: null)],
      ),
      CompareJudgeStripKind.suggested => (
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              judgeSuggestPromptText,
              key: ValueKey('judge-suggest'),
              style: lead,
            ),
            SizedBox(height: 2),
            Text(
              'Lê as duas às cegas, como 1 e 2 · somente leitura · '
              'recomenda, não escolhe',
              style: sub,
            ),
          ],
        ),
        [JudgeAskButton(estimate: estimate, onTap: onAsk)],
      ),
      CompareJudgeStripKind.running => (
        _Reading(judging: judging!, previous: verdict),
        [
          SmallButton(
            key: const ValueKey('judge-cancel'),
            label: 'Cancelar',
            height: 30,
            semanticLabel: 'Cancelar o parecer do juiz',
            onTap: onCancel,
          ),
        ],
      ),
      CompareJudgeStripKind.failed => (
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  const TextSpan(text: 'O parecer não saiu. ', style: lead),
                  TextSpan(text: error ?? ''),
                ],
              ),
              key: const ValueKey('judge-error'),
              style: body,
            ),
            const SizedBox(height: 2),
            const Text(
              'Nada foi guardado. A escolha continua sua.',
              style: sub,
            ),
          ],
        ),
        [
          FocusTraversalOrder(
            order: const NumericFocusOrder(1),
            child: SmallButton(
              key: const ValueKey('judge-retry'),
              label: 'Tentar de novo',
              height: 30,
              onTap: onAsk,
            ),
          ),
        ],
      ),
      CompareJudgeStripKind.verdict => (
        _VerdictText(verdict: verdict!, maxLines: compact ? 2 : 3),
        [
          FocusTraversalOrder(
            order: const NumericFocusOrder(1),
            child: SmallButton(
              key: const ValueKey('judge-open'),
              label: 'Ver parecer',
              color: judgeColor,
              border: judgeBorder,
              height: 30,
              semanticLabel: 'Ver parecer do juiz',
              onTap: onOpen,
            ),
          ),
          FocusTraversalOrder(
            order: const NumericFocusOrder(1),
            child: SmallButton(
              key: const ValueKey('judge-again'),
              label: 'Pedir de novo',
              height: 30,
              semanticLabel: 'Pedir de novo o parecer, com outra ordem',
              onTap: onAsk,
            ),
          ),
        ],
      ),
    };
    if (kind == CompareJudgeStripKind.none) return const SizedBox.shrink();
    final failed = kind == CompareJudgeStripKind.failed;
    return Container(
      key: ValueKey('judge-strip-${kind.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: failed ? SessionColors.delBg : judgeTint,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: failed ? SessionColors.stopBorder : judgeBorder,
        ),
      ),
      child: Row(
        children: [
          if (kind != CompareJudgeStripKind.verdict ||
              verdict!.call != JudgeCall.tie) ...[
            Icon(
              failed ? Icons.error_outline : Icons.balance,
              size: 18,
              color: failed ? AppColors.red : judgeColor,
            ),
            const SizedBox(width: 12),
          ],
          Expanded(child: content),
          for (final a in actions) ...[const SizedBox(width: 8), a],
        ],
      ),
    );
  }
}

class _VerdictText extends StatelessWidget {
  const _VerdictText({required this.verdict, this.maxLines = 3});

  final JudgeVerdict verdict;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final v = verdict;
    const sub = TextStyle(fontSize: 11, color: AppColors.textSecondary);
    final tie = v.call == JudgeCall.tie;
    final lead = tie
        ? (v.readingsDisagree
              ? 'As duas leituras discordaram.'
              : 'O juiz não separou os lados.')
        : judgeCallSentence(v);
    final reason = tie && v.readingsDisagree
        ? 'Com a ordem trocada, o juiz mudou de lado: ele pode estar '
              'preferindo a posição, não a resposta. Nenhuma coluna ganha '
              'selo; leia os dois lados.'
        : (tie ? '${v.reason} Nenhuma coluna ganha selo.' : v.reason);
    final line = v.doubleRead
        ? 'Leitura dupla ligada · juiz ${judgeWhoLabel(v)} · '
              '${v.readings.length} leituras · ${judgeSpentLabel(v)}'
        : '${judgeShortLine(v)} · o juiz recomenda, a escolha é sua';
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: '$lead ',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              TextSpan(text: reason),
            ],
          ),
          key: const ValueKey('judge-verdict-text'),
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13, color: AppColors.text),
        ),
        const SizedBox(height: 3),
        Text(
          [
            line,
            if (v.partial) 'parcial',
            if (v.diverged) 'o juiz divergiu de uma medida',
          ].join(' · '),
          key: const ValueKey('judge-verdict-line'),
          style: sub,
        ),
      ],
    );
    if (!tie) return text;
    // D9: on a tie the badge is only here, never on the columns.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        JudgeBadge(key: const ValueKey('judge-tie'), verdict: v),
        const SizedBox(width: 12),
        Expanded(child: text),
      ],
    );
  }
}

class _Reading extends StatelessWidget {
  const _Reading({required this.judging, this.previous});

  final CompareJudging judging;

  /// The verdict "Pedir de novo" will replace (M6 do E2E): it stays on
  /// screen until the new one arrives.
  final JudgeVerdict? previous;

  @override
  Widget build(BuildContext context) => CompareTicker(
    active: true,
    builder: (_) {
      final elapsed = DateTime.now().difference(judging.startedAt);
      final total = judging.duration.inMilliseconds;
      final progress = total <= 0
          ? null
          : (elapsed.inMilliseconds / total).clamp(0.02, 0.95);
      return Column(
        key: const ValueKey('judge-reading'),
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            label: 'Juiz lendo às cegas',
            child: Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'Juiz lendo às cegas…  ',
                    style: TextStyle(fontSize: 13, color: AppColors.text),
                  ),
                  TextSpan(
                    text:
                        '${compareClock(elapsed)} · '
                        '~${judgeTokensRounded(judging.tokens)} tokens',
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: AppFonts.mono,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 5,
              color: judgeColor,
              backgroundColor: AppColors.border,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            [
              'Cancelar não deixa parecer pela metade.',
              if (previous case final p?)
                'O parecer anterior (${judgeCallLabel(p)}) fica até o novo '
                    'chegar.',
              'Os botões de escolha seguem livres.',
            ].join(' '),
            key: const ValueKey('judge-reading-note'),
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      );
    },
  );
}
