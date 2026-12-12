import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/gate_policy.dart';
import 'package:promptorium/features/board/spec_runner.dart';

var _id = 0;

StepRun _row(StepRunResult result, {String? reaction, String step = 'R1'}) =>
    StepRun(
      id: ++_id,
      specId: 1,
      step: step,
      model: 'sonnet',
      result: result,
      provider: 'claude',
      reaction: reaction,
      gateCheck: reaction == null ? null : 'testes',
      fingerprint: reaction == null ? null : 'f$_id',
      createdAt: DateTime(2026, 12, 10, 9, _id),
    );

/// SPEC-119: after a restart the trail comes back from the rows, not as
/// `gate_attempts` × corrigir.
void main() {
  test('rerodar stays rerodar; corrigir keeps its place', () {
    final runs = [
      _row(StepRunResult.rerun, reaction: 'rerodar'),
      _row(StepRunResult.retried, reaction: 'corrigir'),
    ];
    final back = restoredGateAttempts(runs, 'R1', 1);
    expect(back.map((a) => a.reaction), [GateReaction.rerun, GateReaction.fix]);
    expect(back.first.key, 'testes');
  });

  test('only since the last escalar, and only the last execution', () {
    final runs = [
      _row(StepRunResult.retried, reaction: 'corrigir'),
      _row(StepRunResult.passed),
      _row(StepRunResult.retried, reaction: 'corrigir'),
      _row(StepRunResult.escalated, reaction: 'escalar'),
      _row(StepRunResult.retried, reaction: 'corrigir'),
      _row(StepRunResult.failed, step: 'R2'),
    ];
    expect(restoredGateAttempts(runs, 'R1', 1).map((a) => a.reaction), [
      GateReaction.fix,
    ]);
  });

  test('resends without a row (before SPEC-119) still count', () {
    final back = restoredGateAttempts(const [], 'R1', 2);
    expect(back.map((a) => a.reaction), [GateReaction.fix, GateReaction.fix]);
    expect(back.first.key, GateKeys.fallback);
  });
}
