// SPEC-120 T2 · Fontes de evento (R2, R3, R7, R12).
//
// What a source says happened, in one shape for the seven events: the
// workspace, the event, the target (commits, an issue, a PR, a tag, a spec or
// a time slot), when, a stable id (dedup and history) and the data the
// conditions of `se:` read. The matching of [AutomationConditions] against
// an occurrence lives here too, so the engine (T3) and the preview of the
// editor (R14) read the same rule.
import 'package:flutter/foundation.dart';

import '../../core/git/issue_host.dart' show IssueLifecycle;
import '../../core/secrets/secret_rules.dart' show secretGlob;
import 'automation_rule.dart';

// --- target ---------------------------------------------------------------------

/// What an occurrence is about.
enum AutomationTargetKind {
  /// A range of commits of the default branch ([AutomationTarget.from]..
  /// [AutomationTarget.to]).
  commits,

  /// The issue of a spec.
  issue,

  /// The PR of a session (and of its spec, when it has one).
  pullRequest,

  /// A tag, with the commits since the previous one.
  tag,

  /// A spec of the specs folder.
  spec,

  /// A time slot of a schedule rule.
  slot,
}

/// What the action of a rule acts on: the scope of the bug finder, the spec
/// of the critique and of the review, the session of the CI fix.
@immutable
class AutomationTarget {
  const AutomationTarget({
    required this.kind,
    this.from,
    this.to,
    this.specId,
    this.specCode,
    this.sessionId,
    this.prNumber,
    this.prUrl,
    this.issueNumber,
    this.tag,
    this.previousTag,
    this.slot,
  });

  final AutomationTargetKind kind;

  /// Commits: the start of the range (exclusive; null = the repository's
  /// first commit) and its end. A tag: the previous tag's commit and the
  /// tag's. A PR: [to] is the head commit the event saw.
  final String? from;
  final String? to;

  final int? specId;
  final String? specCode;

  /// The session of the PR (D11: only PRs the app knows).
  final String? sessionId;
  final int? prNumber;
  final String? prUrl;

  final int? issueNumber;
  final String? tag;
  final String? previousTag;

  /// Schedule: the slot fulfilled (local time).
  final DateTime? slot;

  /// `from..to`, the git range of the commits (null without [to]).
  String? get range => to == null
      ? null
      : from == null
      ? to
      : '$from..$to';

  @override
  bool operator ==(Object other) =>
      other is AutomationTarget &&
      other.kind == kind &&
      other.from == from &&
      other.to == to &&
      other.specId == specId &&
      other.specCode == specCode &&
      other.sessionId == sessionId &&
      other.prNumber == prNumber &&
      other.prUrl == prUrl &&
      other.issueNumber == issueNumber &&
      other.tag == tag &&
      other.previousTag == previousTag &&
      other.slot == slot;

  @override
  int get hashCode => Object.hash(
    kind,
    from,
    to,
    specId,
    specCode,
    sessionId,
    prNumber,
    prUrl,
    issueNumber,
    tag,
    previousTag,
    slot,
  );

  @override
  String toString() =>
      'AutomationTarget(${kind.name}, ${[?range, ?specCode, if (prNumber != null) 'PR #$prNumber', if (issueNumber != null) 'issue #$issueNumber', ?tag, ?slot].join(', ')})';
}

// --- origin (R12) ----------------------------------------------------------------

/// Who caused an event when it was the app itself (R12).
enum AutomationOriginKind {
  /// Carries [automationOriginMark] of a rule (a commit message, a comment).
  rule,

  /// The red commit is the one a CI fix pushed (SPEC-073, `CiRecord.fixSha`).
  ciFix,

  /// The red commit is one the app ran again (`CiRecord.rerunSha`).
  ciRerun,

  /// Written by the app (a `<!-- promptorium:… -->` comment: the issue
  /// progress, a bug's issue…), not by a person.
  app,
}

/// The mark of origin of an event (R12). The engine (T3) uses it so an
/// event caused by a rule's action never fires the same rule again.
@immutable
class AutomationOrigin {
  const AutomationOrigin(this.kind, {this.ruleId, this.auto = false});

  final AutomationOriginKind kind;

  /// The rule named by the mark, when the event says it.
  final String? ruleId;

  /// The app's action ran by itself (the automatic CI fix), not at a click.
  final bool auto;

  bool causedByRule(String id) => ruleId == id;

  @override
  bool operator ==(Object other) =>
      other is AutomationOrigin &&
      other.kind == kind &&
      other.ruleId == ruleId &&
      other.auto == auto;

  @override
  int get hashCode => Object.hash(kind, ruleId, auto);

  @override
  String toString() =>
      'AutomationOrigin(${kind.name}${ruleId == null ? '' : ', $ruleId'}'
      '${auto ? ', auto' : ''})';
}

/// The mark an action of the rule [ruleId] leaves in what it writes (a
/// commit message, a comment), so the event it causes is recognized (R12).
String automationOriginMark(String ruleId) => 'promptorium:regra=$ruleId';

final _ruleMark = RegExp(r'promptorium:regra=([A-Za-z0-9][A-Za-z0-9._-]*)');
final _appMark = RegExp(r'<!--\s*promptorium[:\s]');

/// The origin written in [text]: the mark of a rule, or an app comment;
/// null for a person's text.
AutomationOrigin? automationOriginIn(String? text) {
  if (text == null || text.isEmpty) return null;
  final m = _ruleMark.firstMatch(text);
  if (m != null) {
    return AutomationOrigin(AutomationOriginKind.rule, ruleId: m[1]);
  }
  if (_appMark.hasMatch(text)) {
    return const AutomationOrigin(AutomationOriginKind.app);
  }
  return null;
}

// --- the occurrence ----------------------------------------------------------------

/// One event that happened (R2), as every source emits it.
@immutable
class AutomationOccurrence {
  const AutomationOccurrence({
    required this.workspaceId,
    required this.event,
    required this.id,
    required this.at,
    required this.target,
    this.paths,
    this.tag,
    this.labels = const [],
    this.closeReason,
    this.jobs = const [],
    this.author,
    this.byMe = false,
    this.changesRequested = false,
    this.specType,
    this.origin,
    this.summary = '',
  });

  final int workspaceId;
  final AutomationEvent event;

  /// Stable across reads: `<event>:<…>` (the commit, the tag and its commit,
  /// the issue and its closing time, the PR and its commit or comment, the
  /// spec, the slot). The engine dedups and keys the history by it.
  final String id;

  /// When it happened (the commit, the tag, the closing, the comment, the
  /// slot); the time it was seen when the host does not say.
  final DateTime at;
  final AutomationTarget target;

  // --- what the conditions read (R3) ---

  /// Merge and tag: the files changed. Null = unknown (the first tag of the
  /// repository): every `caminhos:` passes.
  final List<String>? paths;

  /// Tag: its name.
  final String? tag;

  /// Issue: its labels.
  final List<String> labels;

  /// Issue: how it closed.
  final AutomationCloseReason? closeReason;

  /// CI: the names of the failed checks and of their workflows.
  final List<String> jobs;

  /// Comment: the login of the author. Merge: the author of the commit.
  final String? author;

  /// Comment: written by the app's user (the `gh` account).
  final bool byMe;

  /// Comment: a review requesting changes.
  final bool changesRequested;

  /// Spec: `tipo:` of the frontmatter.
  final String? specType;

  /// R12: the app caused it (null = someone else did).
  final AutomationOrigin? origin;

  /// One line for the history and the bell ("SPEC-031 · PR #12 · CI falhou").
  final String summary;

  @override
  bool operator ==(Object other) =>
      other is AutomationOccurrence &&
      other.workspaceId == workspaceId &&
      other.event == event &&
      other.id == id;

  @override
  int get hashCode => Object.hash(workspaceId, event, id);

  @override
  String toString() => 'AutomationOccurrence($id, $target)';
}

/// What a source read since a cursor: the occurrences, oldest first, and
/// the cursor to keep for next time (the engine persists it, per rule and
/// per workspace: R8).
@immutable
class AutomationPoll {
  const AutomationPoll(this.occurrences, this.cursor, {this.seeded = false});

  final List<AutomationOccurrence> occurrences;
  final String cursor;

  /// No cursor came in: only the current state was remembered, so what
  /// existed before the rule is never news.
  final bool seeded;
}

// --- matching (R3) -----------------------------------------------------------------

/// The reason of an issue's lifecycle (duplicate counts as cancelled; null
/// while open).
AutomationCloseReason? closeReasonOf(IssueLifecycle l) => switch (l) {
  IssueLifecycle.merged ||
  IssueLifecycle.completed => AutomationCloseReason.done,
  IssueLifecycle.cancelled ||
  IssueLifecycle.duplicate => AutomationCloseReason.cancelled,
  _ => null,
};

/// [path] matches the glob [glob] (`lib/**`, `*.dart`, `docs/`). A glob
/// without `/` matches the base name in any folder, like `.gitignore`.
bool automationGlobMatches(String glob, String path) {
  var g = glob.trim();
  if (g.isEmpty) return false;
  if (g.endsWith('/')) g = '$g**';
  final (:re, :base) = secretGlob(g);
  final p = path.startsWith('./') ? path.substring(2) : path;
  return RegExp(re).hasMatch(base ? p.split('/').last : p);
}

bool _sameName(String a, String b) =>
    a.trim().toLowerCase() == b.trim().toLowerCase();

/// A name or glob of `jobs:` / `tipo:` / `labels:` against a value, case
/// ignored.
bool _nameMatches(String pattern, String value) {
  final p = pattern.trim().toLowerCase();
  final v = value.trim().toLowerCase();
  if (!p.contains('*') && !p.contains('?')) return p == v;
  final b = StringBuffer('^');
  for (final ch in p.split('')) {
    b.write(switch (ch) {
      '*' => '.*',
      '?' => '.',
      _ => RegExp.escape(ch),
    });
  }
  b.write(r'$');
  return RegExp(b.toString()).hasMatch(v);
}

/// R3: the conditions of `se:` against an occurrence.
extension AutomationConditionsMatch on AutomationConditions {
  /// Why [o] does not pass these conditions (Portuguese, for the history
  /// and the preview); null when it passes. Only the keys of the event of
  /// [o] are read.
  String? mismatch(AutomationOccurrence o) {
    final keys = o.event.conditionKeys;
    switch (o.event) {
      case AutomationEvent.merge:
      case AutomationEvent.newTag:
        if (keys.contains('caminhos') && paths.isNotEmpty) {
          final touched = o.paths;
          if (touched != null &&
              !touched.any(
                (f) => paths.any((g) => automationGlobMatches(g, f)),
              )) {
            return 'não toca ${paths.join(', ')}';
          }
        }
        if (o.event == AutomationEvent.newTag && tagPattern != null) {
          final t = o.tag ?? o.target.tag ?? '';
          if (!_nameMatches(tagPattern!, t)) {
            return 'a tag $t não é $tagPattern';
          }
        }
      case AutomationEvent.issueClosed:
        if (labels.isNotEmpty &&
            !o.labels.any((l) => labels.any((w) => _nameMatches(w, l)))) {
          return 'a issue não tem ${labels.join(', ')}';
        }
        if (closeReason != null && o.closeReason != closeReason) {
          return 'a issue não foi ${closeReason!.key}';
        }
      case AutomationEvent.ciFailed:
        if (jobs.isNotEmpty &&
            !o.jobs.any((j) => jobs.any((w) => _nameMatches(w, j)))) {
          return 'não falhou ${jobs.join(', ')}';
        }
      case AutomationEvent.prComment:
        // R2: a comment of the app itself is never the event.
        if (o.origin != null) return 'comentário do próprio app';
        final who = author.trim();
        if (who == AutomationConditions.authorNotMe && o.byMe) {
          return 'comentário seu';
        }
        if (who != AutomationConditions.authorNotMe &&
            who != AutomationConditions.authorAnyone &&
            who.isNotEmpty &&
            !_sameName(who.replaceFirst('@', ''), o.author ?? '')) {
          return 'o autor não é $who';
        }
        if (changesRequested != null &&
            changesRequested != o.changesRequested) {
          return changesRequested!
              ? 'não é review pedindo mudança'
              : 'é review pedindo mudança';
        }
      case AutomationEvent.specCreated:
        if (specTypes.isNotEmpty &&
            !specTypes.any((t) => _nameMatches(t, o.specType ?? ''))) {
          return 'a spec não é ${specTypes.join(', ')}';
        }
      case AutomationEvent.schedule:
        final slot = o.target.slot ?? o.at;
        if (slot.hour != effectiveHour || slot.minute != minute) {
          return 'fora do horário';
        }
        if (effectiveCadence == AutomationCadence.weekly &&
            slot.weekday != effectiveWeekday) {
          return 'fora do dia';
        }
    }
    return null;
  }

  bool matches(AutomationOccurrence o) => mismatch(o) == null;
}

/// R3 for a whole rule: its event and its conditions. The origin (R12) is
/// the engine's: see [AutomationOccurrence.origin].
extension AutomationRuleMatch on AutomationRule {
  String? mismatch(AutomationOccurrence o) =>
      o.event != event ? 'outro evento' : conditions.mismatch(o);

  bool matches(AutomationOccurrence o) => mismatch(o) == null;
}
