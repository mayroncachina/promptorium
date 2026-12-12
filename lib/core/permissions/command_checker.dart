/// The conferente of the CHECKED level (SPEC-126 R4–R7): the contract the
/// session decision (T1) calls and the structured run (T2) implements.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'action_category.dart';
import 'command_checker_run.dart';

/// What the conferente said about one action.
enum CheckVerdict {
  /// Runs without the card, with the "conferido" seal.
  safe,

  /// The card shows, with [CheckResult.reason] and [CheckResult.risk];
  /// no "Sempre permitir neste projeto" (D5).
  dangerous,

  /// Off, failed or past the time limit: the action becomes ASK, with
  /// "Conferente indisponível" on the card (R6, D2).
  unavailable,
}

/// The only things the conferente sees (R4, D3): never the messages of the
/// session. [action] may carry secrets: the implementation masks them
/// before the run (SPEC-085 R8).
class CheckRequest {
  const CheckRequest({
    required this.sessionId,
    required this.toolName,
    required this.action,
    required this.cwd,
    required this.category,
    this.agentReason,
    this.stepTitle,
  });

  final String sessionId;

  /// `Bash`, `Write`… as the provider names it.
  final String toolName;

  /// The command, or the tool's target when it is not a shell command.
  final String action;

  /// The folder of the session.
  final String cwd;

  final ActionCategory category;

  /// What the agent said it is doing, when it said.
  final String? agentReason;

  /// The step title, in a spec run.
  final String? stepTitle;
}

/// The conferente's answer.
class CheckResult {
  const CheckResult({
    required this.verdict,
    this.reason,
    this.risk,
    this.tokens = 0,
    this.cached = false,
  });

  const CheckResult.unavailable([String? why])
    : verdict = CheckVerdict.unavailable,
      reason = why,
      risk = null,
      tokens = 0,
      cached = false;

  final CheckVerdict verdict;

  /// One sentence: why safe or dangerous; for [CheckVerdict.unavailable],
  /// what went wrong.
  final String? reason;

  /// What could go wrong (only when dangerous).
  final String? risk;

  /// Tokens the run spent (0 when [cached]).
  final int tokens;

  /// The same action in the same session reused the verdict (R6).
  final bool cached;
}

/// Reads an action before it runs. Never throws: a failure is
/// [CheckResult.unavailable]. Only called for CHECKED actions (R7).
abstract class CommandChecker {
  Future<CheckResult> check(CheckRequest request);
}

/// The conferente when none is set up: every CHECKED becomes ASK.
class UnavailableCommandChecker implements CommandChecker {
  const UnavailableCommandChecker();

  @override
  Future<CheckResult> check(CheckRequest request) async =>
      const CheckResult.unavailable('Conferente indisponível');
}

/// The app's conferente: the structured run (SPEC-126 R4–R6), with the
/// cache of each session and its total (D6).
final commandCheckerProvider = Provider<CommandChecker>(
  (ref) => StructuredCommandChecker(
    runner: ref.watch(checkerRunnerProvider),
    cache: ref.watch(commandCheckCacheProvider),
    unavailableReason: () => checkerUnavailableReason(ref),
    onResult: (session, result) =>
        ref.read(commandCheckTotalsProvider(session).notifier).add(result),
  ),
);
