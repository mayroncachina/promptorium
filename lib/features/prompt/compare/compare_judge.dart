// SPEC-124 R1, R2, R5 · The Prompt's side of the judge: when "Pedir
// parecer" can run and what the judge reads of the two sides.
import 'package:flutter/foundation.dart';

import '../../../core/claude/run_prefs.dart' show defaultEffort;

import '../../judge/judge_material.dart';
import '../../judge/judge_models.dart';
import '../../judge/judge_suggest.dart';
import '../../sessions/timeline.dart';
import 'compare_run.dart';

/// Below the reason of a disabled "Pedir parecer" (R1).
const compareJudgeOnlyReady =
    'O juiz só lê dois lados prontos; lados com erro ou interrompidos não '
    'entram.';

/// Where "Pedir parecer" is (R1).
enum CompareJudgeGate {
  /// Both sides still run: nothing is shown yet.
  hidden,

  /// Shown, but off: [compareJudgeReadiness] says why.
  blocked,

  /// Both sides are ready.
  ready,
}

/// A side the judge reads: it ended with an answer or a plan (R1).
bool compareJudgeable(CompareSide s) =>
    s.state == CompareSideState.done || s.state == CompareSideState.planReady;

/// Whether "Pedir parecer" can run, and why not (R1).
({CompareJudgeGate gate, String? reason}) compareJudgeReadiness(
  CompareRun run,
) {
  if (run.sides.every((s) => s.state.live)) {
    return (gate: CompareJudgeGate.hidden, reason: null);
  }
  for (final s in run.sides) {
    final why = switch (s.state) {
      CompareSideState.starting ||
      CompareSideState.running => 'O lado ${s.letter} ainda está respondendo.',
      CompareSideState.error => 'O lado ${s.letter} parou com erro.',
      CompareSideState.stopped => 'O lado ${s.letter} foi interrompido.',
      _ => null,
    };
    if (why != null) return (gate: CompareJudgeGate.blocked, reason: why);
  }
  return (gate: CompareJudgeGate.ready, reason: null);
}

/// The answer of a side: its top-level texts, in order.
String compareSideText(List<TimelineItem> items) => [
  for (final i in items)
    if (i is AssistantTextItem &&
        i.parentToolUseId == null &&
        i.text.trim().isNotEmpty)
      i.text.trim(),
].join('\n\n');

/// The files a side read (R5), relative to [root] when inside it.
List<String> compareSideFilesRead(List<TimelineItem> items, {String? root}) {
  final out = <String>{};
  for (final i in items) {
    if (i is! ToolItem || i.isFileChange) continue;
    final p = i.filePath;
    if (p == null) continue;
    out.add(
      root != null && root.isNotEmpty && p.startsWith('$root/')
          ? p.substring(root.length + 1)
          : p,
    );
  }
  return out.toList();
}

/// The words of a side's answer (text and plan), for the suggestion (R2).
int compareSideWords(CompareSide s, List<TimelineItem> items) =>
    judgeWordCount('${compareSideText(items)} ${s.plan ?? ''}');

/// The suggestion of the Prompt (R2): both ready and each answer over 400
/// words.
JudgeHint compareJudgeHint(
  CompareRun run,
  List<TimelineItem> Function(String letter) itemsOf,
) => promptJudgeHint(
  bothReady: run.sides.every(compareJudgeable),
  wordsA: compareSideWords(run.a, itemsOf('A')),
  wordsB: compareSideWords(run.b, itemsOf('B')),
);

/// What the judge reads of [run] (R4, R5): the prompt, the starting
/// context, the final text, the plan and the files read of each side,
/// with time and tokens as facts. Names of providers, models and efforts
/// go in [JudgeHidden] so the material can blind them.
JudgeInput compareJudgeInput(
  CompareRun run,
  List<TimelineItem> Function(String letter) itemsOf, {
  String? root,
}) {
  JudgeSide side(CompareSide s) {
    final items = itemsOf(s.letter);
    final m = s.metrics;
    return JudgeSide(
      text: compareSideText(items),
      plan: s.plan == null || s.plan!.trim().isEmpty ? null : s.plan,
      filesRead: compareSideFilesRead(items, root: root),
      durationMs: m?.durationMs ?? 0,
      tokens: m?.totalTokens ?? 0,
    );
  }

  return JudgeInput(
    context: JudgeContext.prompt,
    a: side(run.a),
    b: side(run.b),
    prompt: run.prompt,
    handoff: run.handoff?.text,
    hidden: JudgeHidden(
      providers: [
        for (final s in run.sides) ...[
          s.provider,
          compareProviderLabel(s.provider),
        ],
      ],
      models: [
        for (final s in run.sides)
          if (s.model != 'inherit' && s.model.isNotEmpty) ...[
            s.model,
            s.modelLabel,
          ],
      ],
      efforts: [
        for (final s in run.sides)
          if (s.effort case final e? when e.isNotEmpty && e != defaultEffort) e,
      ],
    ),
  );
}

/// The judge reading now (R14): the progress strip.
@immutable
class CompareJudging {
  const CompareJudging({
    required this.startedAt,
    required this.tokens,
    required this.duration,
  });

  final DateTime startedAt;

  /// The estimate shown on the button (R12).
  final int tokens;
  final Duration duration;
}
