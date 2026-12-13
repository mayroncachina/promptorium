// SPEC-120 T5 · A prévia do editor (R14): o que a regra teria disparado nos
// últimos 7 dias, sem rodar nada.
//
// The preview reads the same sources as the engine ([AutomationEventSource])
// from a cursor as it was 7 days ago, and the same matching
// ([AutomationRuleMatch]): what it says is what the engine would have done.
// Only the events whose past the app can rebuild have a preview: the merge
// (git), the tag (git), the issue (the closing date the watcher stored) and
// the schedule (the clock). CI, comments and specs are only read from now on.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/git/git_service.dart' show GitException;
import '../../data/providers.dart';
import 'automation_events.dart';
import 'automation_occurrence.dart';
import 'automation_rule.dart';

/// R14: how far back the preview looks.
const automationPreviewWindow = Duration(days: 7);

/// One event of the last 7 days and whether the rule would have run.
@immutable
class AutomationPreviewItem {
  const AutomationPreviewItem({
    required this.at,
    required this.summary,
    this.mismatch,
  });

  final DateTime at;
  final String summary;

  /// Why the conditions let it pass by ("não toca lib/**"); null = would run.
  final String? mismatch;

  bool get wouldRun => mismatch == null;
}

@immutable
class AutomationPreview {
  const AutomationPreview(this.items, {this.unavailable});

  /// The app cannot rebuild the past of this event.
  const AutomationPreview.unavailable(String why)
    : this(const [], unavailable: why);

  /// Newest first.
  final List<AutomationPreviewItem> items;
  final String? unavailable;

  /// R8: the events of one range become one run, but the preview counts
  /// each event (what "teria rodado 3 vezes" means to the person).
  int get runs => items.where((i) => i.wouldRun).length;
}

/// Builds the preview of a rule (faked in widget tests).
abstract class AutomationPreviewer {
  Future<AutomationPreview> preview(Workspace ws, AutomationRule rule);
}

class SourceAutomationPreviewer implements AutomationPreviewer {
  SourceAutomationPreviewer(
    this._sources,
    this._git,
    this._issues,
    this._clock,
  );

  final Map<AutomationEvent, AutomationEventSource> _sources;
  final AutomationGit _git;
  final AutomationIssueReader _issues;
  final DateTime Function() _clock;

  static const _onlyFromNow =
      'Este evento só é lido daqui em diante: o app não guarda o passado '
      'dele. A prévia mostra o que a regra fizer a partir de agora.';

  @override
  Future<AutomationPreview> preview(Workspace ws, AutomationRule rule) async {
    final source = _sources[rule.event];
    if (source == null) {
      return const AutomationPreview.unavailable(_onlyFromNow);
    }
    final since = _clock().subtract(automationPreviewWindow);
    final String? cursor;
    try {
      cursor = await _cursorAt(ws, rule, since);
    } on GitException {
      return const AutomationPreview.unavailable(
        'O git não respondeu: sem prévia agora.',
      );
    }
    if (cursor == null) {
      return const AutomationPreview.unavailable(_onlyFromNow);
    }
    final AutomationPoll poll;
    try {
      poll = await source.poll(ws, cursor: cursor, conditions: rule.conditions);
    } on Object catch (e) {
      return AutomationPreview.unavailable('Sem prévia agora: $e');
    }
    return AutomationPreview([
      for (final o in poll.occurrences.reversed)
        if (!o.at.isBefore(since))
          AutomationPreviewItem(
            at: o.at,
            summary: o.summary,
            mismatch: rule.mismatch(o),
          ),
    ]);
  }

  /// The cursor of [rule]'s source as it was at [since]; null when the app
  /// cannot rebuild it.
  Future<String?> _cursorAt(
    Workspace ws,
    AutomationRule rule,
    DateTime since,
  ) async {
    switch (rule.event) {
      case AutomationEvent.merge:
        // The engine's merge cursor is the head of the default branch.
        return _git.commitBefore(ws.path, since);
      case AutomationEvent.newTag:
        final tags = await _git.tags(ws.path);
        return jsonEncode(
          [
            for (final t in tags)
              if (t.at != null && t.at!.isBefore(since)) t.name,
          ]..sort(),
        );
      case AutomationEvent.issueClosed:
        final closed = await _issues.closedIssues(ws);
        // The key of [IssueClosedEventSource].
        return jsonEncode(
          [
            for (final i in closed)
              if (i.closedAt.isBefore(since))
                '${i.number}@${i.closedAt.toUtc().toIso8601String()}',
          ]..sort(),
        );
      case AutomationEvent.schedule:
        return since.toIso8601String();
      case AutomationEvent.ciFailed:
      case AutomationEvent.prComment:
      case AutomationEvent.specCreated:
        return null;
    }
  }
}

final automationPreviewerProvider = Provider<AutomationPreviewer>(
  (ref) => SourceAutomationPreviewer(
    ref.watch(automationEventSourcesProvider),
    ref.watch(automationGitProvider),
    ref.watch(automationIssueReaderProvider),
    ref.watch(automationClockProvider),
  ),
);
