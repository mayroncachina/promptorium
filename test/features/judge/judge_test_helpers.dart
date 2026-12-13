import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promptorium/features/judge/judge_material.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/judge/judge_service.dart';

/// A fake provider of the judge: records each reading and answers with
/// [answer], which sees the reading (and so the drawn order).
class FakeJudge {
  FakeJudge(this.answer);

  final Map<String, Object?> Function(JudgeRun run) answer;
  final runs = <JudgeRun>[];

  /// When set, a reading waits for it before answering.
  Completer<void>? gate;

  Future<JudgeRunOutput> call(JudgeRun run) async {
    runs.add(run);
    if (gate case final g?) await g.future;
    return (
      data: answer(run),
      provider: 'claude',
      model: 'sonnet',
      effort: 'medium',
      tokens: 20000,
      elapsed: const Duration(seconds: 30),
    );
  }
}

/// A random source whose `nextBool` returns [values] in turn.
class FixedRandom implements Random {
  FixedRandom(this.values);

  final List<bool> values;
  var _i = 0;

  @override
  bool nextBool() => values[_i++ % values.length];

  @override
  double nextDouble() => 0;

  @override
  int nextInt(int max) => 0;
}

ProviderContainer judgeContainer(FakeJudge fake, {Random? random}) =>
    ProviderContainer(
      overrides: [
        judgeRunnerProvider.overrideWithValue(fake.call),
        judgeRandomProvider.overrideWithValue(random ?? FixedRandom([true])),
      ],
    );

/// An answer in the judge's terms (1 and 2) that recommends the side
/// [letter], whatever the order: the number is looked up in the reading.
Map<String, Object?> answerFor(
  JudgeRun run, {
  required String letter,
  String confidence = 'media',
  Map<String, (String, String)> marks = const {},
  String reason = 'O lado 1 é mais curto.',
}) {
  final order = run.material.order;
  return {
    'call': order.numberOf(letter),
    'confidence': confidence,
    'reason': reason,
    'criteria': [
      for (final r in run.material.rows)
        {
          'key': r.key,
          // marks are given in A, B; the judge answers in 1, 2.
          'one': _markOf(marks[r.key], order.sideOf('1')),
          'two': _markOf(marks[r.key], order.sideOf('2')),
          'reason': 'motivo de ${r.key}',
        },
    ],
  };
}

String _markOf((String, String)? ab, String letter) =>
    ab == null ? 'atende' : (letter == 'A' ? ab.$1 : ab.$2);

JudgeInput promptInput({
  String textA = 'Resposta A: use o índice GIN.',
  String textB = 'Resposta B: crie o cache.',
  String? planA,
  JudgeHidden hidden = const JudgeHidden(),
}) => JudgeInput(
  context: JudgeContext.prompt,
  prompt: 'Por que a busca demora?',
  a: JudgeSide(text: textA, plan: planA, durationMs: 134000, tokens: 48200),
  b: JudgeSide(text: textB, durationMs: 94000, tokens: 39600),
  hidden: hidden,
);

String diffOf(Map<String, int> files) => [
  for (final e in files.entries) ...[
    'diff --git a/${e.key} b/${e.key}',
    '--- a/${e.key}',
    '+++ b/${e.key}',
    '@@ -1,1 +1,${e.value} @@',
    for (var i = 0; i < e.value; i++) '+linha $i de ${e.key} ${'x' * 60}',
  ],
].join('\n');
