import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/issue_host.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_issue_watcher.dart';

import 'fake_bug_store.dart';

void main() {
  IssueStatus s(IssueLifecycle l, {int number = 493}) =>
      IssueStatus(number: number, lifecycle: l);
  final linked = testFinding(state: BugFindingState.withIssue, issue: 493);

  test('fechada como concluída ou por merge → resolvido (R16)', () {
    for (final l in [IssueLifecycle.completed, IssueLifecycle.merged]) {
      final next = bugIssueStateChange(linked, s(l));
      expect(next?.state, BugFindingState.resolved, reason: '$l');
      expect(next?.issue, 493);
      expect(bugIssueStateChange(next!, s(l)), isNull, reason: 'stable');
    }
  });

  test('cancelada → descartado com o motivo "issue cancelada"', () {
    final next = bugIssueStateChange(linked, s(IssueLifecycle.cancelled))!;
    expect(next.state, BugFindingState.dismissed);
    expect(next.dismissReason, BugDismissReason.issueCancelled);
    expect(bugIssueStateChange(next, s(IssueLifecycle.cancelled)), isNull);
    // Reopened: back to "com issue", without the reason.
    final back = bugIssueStateChange(next, s(IssueLifecycle.open))!;
    expect(back.state, BugFindingState.withIssue);
    expect(back.dismissReason, isNull);
  });

  test('aberta, em PR, duplicada ou não encontrada não mudam; outra issue '
      'é ignorada', () {
    for (final l in [
      IssueLifecycle.open,
      IssueLifecycle.inReview,
      IssueLifecycle.duplicate,
      IssueLifecycle.notFound,
    ]) {
      expect(bugIssueStateChange(linked, s(l)), isNull, reason: '$l');
    }
    expect(
      bugIssueStateChange(linked, s(IssueLifecycle.completed, number: 1)),
      isNull,
    );
    // A dismissal by hand is not undone by an open issue.
    final byHand = testFinding(state: BugFindingState.dismissed, issue: 493);
    expect(bugIssueStateChange(byHand, s(IssueLifecycle.open)), isNull);
  });

  test('o selo fica guardado por workspace e número', () {
    final statuses = {'1#493': s(IssueLifecycle.open)};
    expect(bugIssueStatusOf(statuses, 1, 493)?.lifecycle, IssueLifecycle.open);
    expect(bugIssueStatusOf(statuses, 2, 493), isNull);
  });
}
