// SPEC-120 T2 · Fontes de evento (R2, R3, R7).
//
// One source per event. Each reads what the app already watches and says
// what happened since a cursor ([AutomationEventSource.poll]): the engine
// (T3) keeps the cursor per rule and per workspace (R8), so a poll with the
// cursor of last time is the catch-up of what happened with the app closed
// (D9). Without a cursor a source only remembers the current state: what
// existed before the rule is never news.
//
// - merge na main: the default branch moved ([defaultBranchMove], shared
//   with the bug finder's schedule, D7); one occurrence per first-parent
//   commit, with its files;
// - issue fechada: the issues of specs the issue watcher saw closed
//   (SPEC-074, SPEC-116), with their labels and the reason;
// - CI falhou / PR recebeu comentário: the PRs of the app's sessions only
//   (D11), read as the "Acompanhar PR" reads them ([PrStatus]);
// - nova tag: the tags of the repository, with the files since the
//   previous tag;
// - spec criada: the rows of the specs table (the folder watcher and the
//   issue import fill it), with `tipo:` of the frontmatter;
// - horário: the slots of a weekly or daily rule.
//
// No source runs an action, and none keeps state of its own: the cursor is
// all it needs.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/git/gh_cli.dart' show CiState, ghCliFactoryProvider;
import '../../core/git/git_service.dart';
import '../../core/git/issue_host.dart' show IssueLifecycle;
import '../../data/providers.dart';
import '../bugs/bug_schedule.dart';
import '../issues/issue_availability.dart' show issueClientOf;
import '../issues/issue_status_cache.dart' show issueStatusProvider;
import '../review/ci_fixer.dart' show CiRecord;
import '../review/pr_babysitter.dart';
import '../specs/spec_file.dart' show SpecDocument;
import 'automation_occurrence.dart';
import 'automation_rule.dart';

// --- the source -------------------------------------------------------------------

/// R7: how often each kind of source is read with the app open. PR and CI
/// ride the 2-minute tick of `main.dart`; git, tags, schedule and issues the
/// 10-minute one.
const automationPrPeriod = Duration(minutes: 2);
const automationGitPeriod = Duration(minutes: 10);

/// What happened since a cursor, for one event.
abstract class AutomationEventSource {
  AutomationEvent get event;

  /// How often the engine reads it (R7).
  Duration get period;

  /// What happened in [ws] since [cursor] (null = first read: only
  /// remember). [conditions] are the rule's: only the schedule needs them
  /// (its slots are the rule's day and hour); the others emit everything and
  /// leave the filtering to [AutomationConditionsMatch].
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  });
}

/// The clock of the sources (faked in tests).
final automationClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

// --- git --------------------------------------------------------------------------

/// A commit of the default branch, as the merge source reads it.
@immutable
class AutomationCommit {
  const AutomationCommit({
    required this.sha,
    required this.at,
    this.parent,
    this.author = '',
    this.message = '',
    this.files = const [],
  });

  final String sha;

  /// The first parent (null for the first commit).
  final String? parent;
  final DateTime at;
  final String author;
  final String message;

  /// Changed against the first parent.
  final List<String> files;
}

/// A tag of the repository.
@immutable
class AutomationTagRef {
  const AutomationTagRef(this.name, {required this.sha, this.at});

  final String name;

  /// The commit it points to (peeled).
  final String sha;

  /// `creatordate`.
  final DateTime? at;
}

/// The git the merge and tag sources need (faked in tests). The default
/// branch comes from [BugScheduleGit] (D7).
abstract class AutomationGit implements BugScheduleGit {
  /// The first-parent commits of `from..to`, oldest first (at most
  /// [automationMaxCommits]); throws [GitException] when git can't say.
  Future<List<AutomationCommit>> firstParentCommits(
    String path,
    String from,
    String to,
  );

  /// The files changed between two commits.
  Future<List<String>> changedFiles(String path, String from, String to);

  /// Every tag of the repository.
  Future<List<AutomationTagRef>> tags(String path);
}

/// The most commits one merge poll lists (a bigger jump becomes one
/// occurrence for the whole range).
const automationMaxCommits = 200;

class GitAutomationGit extends GitBugScheduleGit implements AutomationGit {
  GitAutomationGit(this._git) : super(_git);

  final GitService Function(String root) _git;

  @override
  Future<List<AutomationCommit>> firstParentCommits(
    String path,
    String from,
    String to,
  ) async {
    final out = await _git(path).git([
      'log',
      '--first-parent',
      '--diff-merges=first-parent',
      '--name-only',
      '--reverse',
      '-n',
      '$automationMaxCommits',
      '--format=%x1e%H%x1f%P%x1f%cI%x1f%an%x1f%B%x1f',
      '$from..$to',
    ]);
    return parseAutomationLog(out);
  }

  @override
  Future<List<String>> changedFiles(String path, String from, String to) async {
    final out = await _git(path).git(['diff', '--name-only', from, to]);
    return [
      for (final l in const LineSplitter().convert(out))
        if (l.trim().isNotEmpty) l.trim(),
    ];
  }

  @override
  Future<List<AutomationTagRef>> tags(String path) async {
    final out = await _git(path).git([
      'for-each-ref',
      'refs/tags',
      '--format=%(refname:short)%09%(creatordate:iso-strict)%09'
          '%(*objectname)%09%(objectname)',
    ]);
    return [
      for (final line in const LineSplitter().convert(out))
        if (line.split('\t') case [
          final name,
          final date,
          final peeled,
          final object,
        ])
          AutomationTagRef(
            name.trim(),
            sha: peeled.trim().isNotEmpty ? peeled.trim() : object.trim(),
            at: DateTime.tryParse(date.trim()),
          ),
    ];
  }
}

/// Parses the `git log` of [GitAutomationGit.firstParentCommits].
List<AutomationCommit> parseAutomationLog(String out) => [
  for (final record in out.split('\x1e'))
    if (record.split('\x1f') case [
      final sha,
      final parents,
      final date,
      final author,
      final body,
      final files,
    ])
      AutomationCommit(
        sha: sha.trim(),
        parent: parents.trim().isEmpty ? null : parents.trim().split(' ').first,
        at: DateTime.tryParse(date.trim()) ?? DateTime(1970),
        author: author.trim(),
        message: body.trim(),
        files: [
          for (final l in const LineSplitter().convert(files))
            if (l.trim().isNotEmpty) l.trim(),
        ],
      ),
];

final automationGitProvider = Provider<AutomationGit>(
  (ref) => GitAutomationGit(ref.watch(gitServiceFactoryProvider)),
);

// --- merge na main ------------------------------------------------------------------

/// The default branch moved forward. Cursor: the head of the default branch
/// last seen.
class MergeEventSource implements AutomationEventSource {
  MergeEventSource(this._git, this._clock);

  final AutomationGit _git;
  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.merge;

  @override
  Duration get period => automationGitPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final seen = cursor == null || cursor.isEmpty ? null : cursor;
    final move = await defaultBranchMove(_git, ws.path, seen);
    switch (move.kind) {
      case DefaultBranchMoveKind.absent:
      case DefaultBranchMoveKind.same:
        return AutomationPoll(const [], seen ?? '', seeded: seen == null);
      case DefaultBranchMoveKind.seed:
        return AutomationPoll(const [], move.head!, seeded: true);
      case DefaultBranchMoveKind.ahead:
        break;
    }
    final next = move.head!;
    List<AutomationCommit> commits;
    try {
      commits = await _git.firstParentCommits(ws.path, seen!, next);
    } on GitException {
      commits = const [];
    }
    // Too long a jump, or git could not list it: the whole range at once.
    if (commits.isEmpty || commits.length >= automationMaxCommits) {
      List<String>? files;
      try {
        files = await _git.changedFiles(ws.path, seen!, next);
      } on GitException {
        files = null;
      }
      return AutomationPoll([
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:$seen..$next',
          at: commits.isEmpty ? _clock() : commits.last.at,
          target: AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: seen,
            to: next,
          ),
          paths: files,
          summary: 'main avançou para ${_short(next)}',
        ),
      ], next);
    }
    return AutomationPoll([
      for (final c in commits)
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:${c.sha}',
          at: c.at,
          target: AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: c.parent,
            to: c.sha,
          ),
          paths: c.files,
          author: c.author,
          origin: automationOriginIn(c.message),
          summary: '${_short(c.sha)} · ${c.message.split('\n').first}'.trim(),
        ),
    ], next);
  }
}

String _short(String sha) => sha.substring(0, sha.length.clamp(0, 7));

// --- nova tag -------------------------------------------------------------------------

/// A new tag in the repository (after the `git fetch --tags` the app already
/// does). Cursor: the names of the tags already seen (JSON list).
class TagEventSource implements AutomationEventSource {
  TagEventSource(this._git, this._clock);

  final AutomationGit _git;
  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.newTag;

  @override
  Duration get period => automationGitPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final tags = await _git.tags(ws.path);
    final names = {for (final t in tags) t.name};
    final next = jsonEncode(names.toList()..sort());
    final seen = _decodeNames(cursor);
    if (seen == null) return AutomationPoll(const [], next, seeded: true);
    final fresh = [
      for (final t in tags)
        if (!seen.contains(t.name)) t,
    ]..sort((a, b) => _tagTime(a).compareTo(_tagTime(b)));
    final out = <AutomationOccurrence>[];
    for (final t in fresh) {
      // The previous tag: the newest one created before it.
      AutomationTagRef? previous;
      for (final o in tags) {
        if (o.name == t.name || o.sha == t.sha) continue;
        if (!_tagTime(o).isBefore(_tagTime(t))) continue;
        if (previous == null || _tagTime(o).isAfter(_tagTime(previous))) {
          previous = o;
        }
      }
      List<String>? files;
      if (previous != null) {
        try {
          files = await _git.changedFiles(ws.path, previous.sha, t.sha);
        } on GitException {
          files = null;
        }
      }
      out.add(
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:${t.name}@${t.sha}',
          at: t.at ?? _clock(),
          target: AutomationTarget(
            kind: AutomationTargetKind.tag,
            from: previous?.sha,
            to: t.sha,
            tag: t.name,
            previousTag: previous?.name,
          ),
          tag: t.name,
          paths: files,
          summary: 'tag ${t.name}',
        ),
      );
    }
    return AutomationPoll(out, next);
  }

  static DateTime _tagTime(AutomationTagRef t) => t.at ?? DateTime(1970);

  static Set<String>? _decodeNames(String? cursor) {
    if (cursor == null || cursor.isEmpty) return null;
    try {
      final j = jsonDecode(cursor);
      if (j is List) return {for (final n in j) '$n'};
    } on FormatException {
      // A broken cursor starts again.
    }
    return null;
  }
}

// --- issue fechada --------------------------------------------------------------------

/// An issue of a spec, closed (what the issue watcher stored).
@immutable
class AutomationClosedIssue {
  const AutomationClosedIssue({
    required this.specId,
    required this.number,
    required this.closedAt,
    this.specCode,
    this.lifecycle = IssueLifecycle.completed,
    this.closedBy,
  });

  final int specId;
  final String? specCode;
  final int number;
  final DateTime closedAt;
  final IssueLifecycle lifecycle;
  final String? closedBy;
}

/// What the issue source reads (faked in tests).
abstract class AutomationIssueReader {
  /// The issues of the specs of [ws] that are closed now.
  Future<List<AutomationClosedIssue>> closedIssues(Workspace ws);

  /// The labels of the issue [number] (empty when the host can't say).
  Future<List<String>> labels(Workspace ws, int number);
}

/// The issue watcher's state: the specs table (SPEC-074) and the detailed
/// state of SPEC-116; the labels from the host.
class DbAutomationIssueReader implements AutomationIssueReader {
  DbAutomationIssueReader(this._ref);

  final Ref _ref;

  @override
  Future<List<AutomationClosedIssue>> closedIssues(Workspace ws) async {
    final specs = await _ref
        .read(specsRepoProvider)
        .watchByWorkspace(ws.id)
        .first;
    return [
      for (final s in specs)
        if (s.issueNumber != null && s.issueState == IssueState.closed)
          AutomationClosedIssue(
            specId: s.id,
            specCode: s.code,
            number: s.issueNumber!,
            closedAt: s.issueClosedAt ?? DateTime(1970),
            lifecycle:
                _ref.read(issueStatusProvider(s.id))?.status.lifecycle ??
                IssueLifecycle.completed,
            closedBy: s.issueClosedBy,
          ),
    ];
  }

  @override
  Future<List<String>> labels(Workspace ws, int number) async {
    try {
      final (client, _) = await issueClientOf(_ref, ws);
      if (client == null) return const [];
      return [for (final l in (await client.view(number)).labels) l.name];
    } catch (e) {
      debugPrint('Automações: labels da issue #$number — $e');
      return const [];
    }
  }
}

final automationIssueReaderProvider = Provider<AutomationIssueReader>(
  DbAutomationIssueReader.new,
);

/// An issue of a spec closed (done or cancelled). Cursor: the issues closed
/// when last read, `número@fechada-em` (JSON list), so an issue reopened and
/// closed again is news again.
class IssueClosedEventSource implements AutomationEventSource {
  IssueClosedEventSource(this._reader);

  final AutomationIssueReader _reader;

  @override
  AutomationEvent get event => AutomationEvent.issueClosed;

  @override
  Duration get period => automationGitPeriod;

  static String _key(AutomationClosedIssue i) =>
      '${i.number}@${i.closedAt.toUtc().toIso8601String()}';

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final closed = await _reader.closedIssues(ws);
    final next = jsonEncode([for (final i in closed) _key(i)]..sort());
    final seen = TagEventSource._decodeNames(cursor);
    if (seen == null) return AutomationPoll(const [], next, seeded: true);
    final fresh = [
      for (final i in closed)
        if (!seen.contains(_key(i))) i,
    ]..sort((a, b) => a.closedAt.compareTo(b.closedAt));
    return AutomationPoll([
      for (final i in fresh)
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:${_key(i)}',
          at: i.closedAt,
          target: AutomationTarget(
            kind: AutomationTargetKind.issue,
            specId: i.specId,
            specCode: i.specCode,
            issueNumber: i.number,
          ),
          labels: await _reader.labels(ws, i.number),
          closeReason: closeReasonOf(i.lifecycle) ?? AutomationCloseReason.done,
          author: i.closedBy,
          summary: [
            ?i.specCode,
            'issue #${i.number} ${i.lifecycle.label}',
          ].join(' · '),
        ),
    ], next);
  }
}

// --- PRs: CI falhou e comentários -----------------------------------------------------

/// A PR the app knows (D11): the PR of a session, and of its spec.
@immutable
class AutomationKnownPr {
  const AutomationKnownPr({
    required this.sessionId,
    required this.url,
    this.specId,
    this.specCode,
  });

  final String sessionId;
  final String url;
  final int? specId;
  final String? specCode;

  /// `…/pull/12` or `…/merge_requests/12`.
  int? get number => int.tryParse(
    RegExp(r'/(?:pull|merge_requests)/(\d+)').firstMatch(url)?[1] ?? '',
  );
}

/// What the PR sources read (faked in tests).
abstract class AutomationPrReader {
  /// The PRs of [ws] the app knows: those of its sessions (D11).
  Future<List<AutomationKnownPr>> knownPrs(Workspace ws);

  /// The state of [pr] (null = could not read it now).
  Future<PrStatus?> status(AutomationKnownPr pr);

  /// The login of the app's user (the `gh` account; null = unknown).
  Future<String?> myLogin(Workspace ws);

  /// What the CI fix of SPEC-073 did in the PR of [sessionId].
  CiRecord ciRecord(String sessionId);
}

/// PRs of sessions older than this are not read again (their sessions are
/// long done); a PR seen closed is not read again in this run of the app.
const automationPrMaxAge = Duration(days: 60);

/// Reads the PRs as the "Acompanhar PR" does: its last status when fresh,
/// else a check of the PR (which refreshes the babysitter too).
class BabysitterAutomationPrReader implements AutomationPrReader {
  BabysitterAutomationPrReader(this._ref);

  final Ref _ref;
  final _closed = <String>{};
  final _logins = <String, String?>{};

  DateTime _now() => _ref.read(automationClockProvider)();

  @override
  Future<List<AutomationKnownPr>> knownPrs(Workspace ws) async {
    final sessions = await _ref
        .read(sessionsRepoProvider)
        .watchByWorkspace(ws.id)
        .first;
    final specs = {
      for (final s
          in await _ref.read(specsRepoProvider).watchByWorkspace(ws.id).first)
        s.id: s,
    };
    final oldest = _now().subtract(automationPrMaxAge);
    return [
      for (final s in sessions)
        if (s.prUrl != null &&
            s.prUrl!.isNotEmpty &&
            !_closed.contains(s.id) &&
            s.startedAt.isAfter(oldest))
          AutomationKnownPr(
            sessionId: s.id,
            url: s.prUrl!,
            specId: s.specId,
            specCode: specs[s.specId]?.code,
          ),
    ];
  }

  @override
  Future<PrStatus?> status(AutomationKnownPr pr) async {
    PrWatch? watch = _ref.read(prBabysitterProvider)[pr.sessionId];
    final fresh =
        watch?.checkedAt != null &&
        _now().difference(watch!.checkedAt!) < automationPrPeriod * 1.5;
    if (!fresh) {
      try {
        await _ref.read(prBabysitterProvider.notifier).check(pr.sessionId);
      } catch (e) {
        debugPrint('Automações: PR ${pr.url} — $e');
        return null;
      }
      watch = _ref.read(prBabysitterProvider)[pr.sessionId];
    }
    final status = watch?.status;
    if (status != null && !status.open) _closed.add(pr.sessionId);
    return status;
  }

  @override
  Future<String?> myLogin(Workspace ws) async {
    if (_logins.containsKey(ws.path)) return _logins[ws.path];
    try {
      final auth = await _ref
          .read(ghCliFactoryProvider)(ws.path)
          .ghAuthStatus();
      return _logins[ws.path] = auth.account;
    } catch (_) {
      return null;
    }
  }

  @override
  CiRecord ciRecord(String sessionId) => CiRecord.decode(
    _ref.read(appSettingsProvider.notifier).get(CiRecord.key(sessionId)),
  );
}

final automationPrReaderProvider = Provider<AutomationPrReader>(
  BabysitterAutomationPrReader.new,
);

String _prLabel(AutomationKnownPr pr) =>
    [?pr.specCode, pr.number == null ? 'PR' : 'PR #${pr.number}'].join(' · ');

/// A check of the PR of a session turned red on a new commit (all checks
/// finished, as SPEC-073 waits for). Cursor: per session, the last commit
/// whose CI finished (JSON map).
class CiFailedEventSource implements AutomationEventSource {
  CiFailedEventSource(this._reader, this._clock);

  final AutomationPrReader _reader;
  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.ciFailed;

  @override
  Duration get period => automationPrPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final seen = _decodeMap(cursor);
    final next = <String, String>{};
    final out = <AutomationOccurrence>[];
    for (final pr in await _reader.knownPrs(ws)) {
      final before = seen?[pr.sessionId];
      final s = await _reader.status(pr);
      if (s == null || s.headSha.isEmpty || !s.open) {
        if (before is String) next[pr.sessionId] = before;
        continue;
      }
      final finished = s.checks.isNotEmpty && !s.checks.any((c) => c.running);
      if (!finished) {
        if (before is String) next[pr.sessionId] = before;
        continue;
      }
      next[pr.sessionId] = s.headSha;
      if (seen == null || before == s.headSha) continue;
      if (s.ci != CiState.failed) continue;
      final rec = _reader.ciRecord(pr.sessionId);
      final origin = rec.fixSha == s.headSha
          ? AutomationOrigin(AutomationOriginKind.ciFix, auto: rec.auto)
          : rec.rerunSha == s.headSha
          ? const AutomationOrigin(AutomationOriginKind.ciRerun, auto: true)
          : null;
      final failed = s.failedChecks;
      out.add(
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:${pr.sessionId}:${s.headSha}',
          at: _clock(),
          target: AutomationTarget(
            kind: AutomationTargetKind.pullRequest,
            specId: pr.specId,
            specCode: pr.specCode,
            sessionId: pr.sessionId,
            prNumber: pr.number,
            prUrl: pr.url,
            to: s.headSha,
          ),
          jobs: {
            for (final c in failed) ...[
              c.name,
              if (c.workflow.isNotEmpty) c.workflow,
            ],
          }.toList(),
          origin: origin,
          summary:
              '${_prLabel(pr)} · CI falhou em ${_short(s.headSha)} '
              '(${failed.map((c) => c.name).join(', ')})',
        ),
      );
    }
    return AutomationPoll(out, jsonEncode(next), seeded: seen == null);
  }
}

/// A new comment or review on the PR of a session. Cursor: when it was last
/// read (`desde`) and, per session, the time of the newest comment seen; a
/// PR new to the cursor counts its comments after `desde`.
class PrCommentEventSource implements AutomationEventSource {
  PrCommentEventSource(this._reader, this._clock);

  final AutomationPrReader _reader;
  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.prComment;

  @override
  Duration get period => automationPrPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final now = _clock();
    final raw = _decodeMap(cursor);
    final since = DateTime.tryParse('${raw?['desde'] ?? ''}');
    final seenByPr = raw?['prs'] is Map ? raw!['prs'] as Map : const {};
    final next = <String, String>{};
    final out = <AutomationOccurrence>[];
    final prs = await _reader.knownPrs(ws);
    final me = prs.isEmpty ? null : await _reader.myLogin(ws);
    for (final pr in prs) {
      final last = DateTime.tryParse('${seenByPr[pr.sessionId] ?? ''}');
      final s = await _reader.status(pr);
      if (s == null) {
        if (last != null) next[pr.sessionId] = last.toUtc().toIso8601String();
        continue;
      }
      var newest = last;
      for (final c in s.comments) {
        if (newest == null || c.at.isAfter(newest)) newest = c.at;
      }
      if (newest != null) next[pr.sessionId] = newest.toUtc().toIso8601String();
      final threshold = last ?? since;
      if (raw == null || threshold == null) continue;
      for (final c in s.comments) {
        if (!c.at.isAfter(threshold)) continue;
        final cid =
            c.externalId ?? '${c.author}@${c.at.toUtc().toIso8601String()}';
        out.add(
          AutomationOccurrence(
            workspaceId: ws.id,
            event: event,
            id: '${event.key}:${pr.sessionId}:$cid',
            at: c.at,
            target: AutomationTarget(
              kind: AutomationTargetKind.pullRequest,
              specId: pr.specId,
              specCode: pr.specCode,
              sessionId: pr.sessionId,
              prNumber: pr.number,
              prUrl: pr.url,
              to: s.headSha.isEmpty ? null : s.headSha,
            ),
            author: c.author,
            byMe:
                me != null &&
                me.trim().toLowerCase() == c.author.trim().toLowerCase(),
            changesRequested: c.kind.toUpperCase().contains(
              'CHANGES_REQUESTED',
            ),
            origin: automationOriginIn(c.body),
            summary: '${_prLabel(pr)} · @${c.author} (${c.kind})',
          ),
        );
      }
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return AutomationPoll(
      out,
      jsonEncode({'desde': now.toUtc().toIso8601String(), 'prs': next}),
      seeded: raw == null,
    );
  }
}

Map<String, Object?>? _decodeMap(String? cursor) {
  if (cursor == null || cursor.isEmpty) return null;
  try {
    final j = jsonDecode(cursor);
    if (j is Map) return j.cast<String, Object?>();
  } on FormatException {
    // A broken cursor starts again.
  }
  return null;
}

// --- spec criada ----------------------------------------------------------------------

/// A spec of the specs table.
@immutable
class AutomationSpecRow {
  const AutomationSpecRow({
    required this.id,
    required this.code,
    this.title = '',
    this.path = '',
  });

  final int id;
  final String code;
  final String title;
  final String path;
}

/// What the spec source reads (faked in tests).
abstract class AutomationSpecReader {
  Future<List<AutomationSpecRow>> specs(Workspace ws);

  /// `tipo:` of the frontmatter of [spec] (null when absent).
  Future<String?> specType(Workspace ws, AutomationSpecRow spec);
}

class DbAutomationSpecReader implements AutomationSpecReader {
  DbAutomationSpecReader(this._ref);

  final Ref _ref;

  @override
  Future<List<AutomationSpecRow>> specs(Workspace ws) async => [
    for (final s
        in await _ref.read(specsRepoProvider).watchByWorkspace(ws.id).first)
      AutomationSpecRow(id: s.id, code: s.code, title: s.title, path: s.path),
  ];

  @override
  Future<String?> specType(Workspace ws, AutomationSpecRow spec) async {
    if (spec.path.isEmpty) return null;
    final file = File(
      p.isAbsolute(spec.path) ? spec.path : p.join(ws.path, spec.path),
    );
    try {
      final v = SpecDocument.parse(await file.readAsString())
          .frontmatter['tipo'];
      final s = v == null ? '' : '$v'.trim();
      return s.isEmpty ? null : s;
    } catch (_) {
      return null;
    }
  }
}

final automationSpecReaderProvider = Provider<AutomationSpecReader>(
  DbAutomationSpecReader.new,
);

/// A new spec in the specs folder, by the Nova spec or the issue import
/// (both end in the specs table). Cursor: the highest spec id seen.
class SpecCreatedEventSource implements AutomationEventSource {
  SpecCreatedEventSource(this._reader, this._clock);

  final AutomationSpecReader _reader;
  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.specCreated;

  @override
  Duration get period => automationPrPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final specs = await _reader.specs(ws)
      ..sort((a, b) => a.id.compareTo(b.id));
    final top = specs.isEmpty ? 0 : specs.last.id;
    final seen = int.tryParse(cursor ?? '');
    if (seen == null) return AutomationPoll(const [], '$top', seeded: true);
    final now = _clock();
    return AutomationPoll([
      for (final s in specs)
        if (s.id > seen)
          AutomationOccurrence(
            workspaceId: ws.id,
            event: event,
            id: '${event.key}:${s.id}',
            at: now,
            target: AutomationTarget(
              kind: AutomationTargetKind.spec,
              specId: s.id,
              specCode: s.code,
            ),
            specType: await _reader.specType(ws, s),
            summary: '${s.code} · ${s.title}'.trim(),
          ),
    ], '${top > seen ? top : seen}');
  }
}

// --- horário --------------------------------------------------------------------------

/// The most slots one poll lists (a daily rule closed for months).
const automationMaxSlots = 31;

/// The latest slot of [c] at or before [now] (local time).
DateTime automationSlotAtOrBefore(AutomationConditions c, DateTime now) {
  var day = DateTime(now.year, now.month, now.day, c.effectiveHour, c.minute);
  if (day.isAfter(now)) day = _dayBefore(day);
  if (c.effectiveCadence == AutomationCadence.weekly) {
    while (day.weekday != c.effectiveWeekday) {
      day = _dayBefore(day);
    }
  }
  return day;
}

/// The slot of [c] before [slot].
DateTime automationSlotBefore(AutomationConditions c, DateTime slot) {
  var day = _dayBefore(slot);
  if (c.effectiveCadence == AutomationCadence.weekly) {
    for (var i = 0; i < 6; i++) {
      day = _dayBefore(day);
    }
  }
  return day;
}

// Calendar days, not 24 hours: the hour stays across a change of DST.
DateTime _dayBefore(DateTime d) =>
    DateTime(d.year, d.month, d.day - 1, d.hour, d.minute);

/// Every week or every day, on a day and at an hour. Cursor: the last slot
/// fulfilled (ISO, local time).
class ScheduleEventSource implements AutomationEventSource {
  ScheduleEventSource(this._clock);

  final DateTime Function() _clock;

  @override
  AutomationEvent get event => AutomationEvent.schedule;

  @override
  Duration get period => automationGitPeriod;

  @override
  Future<AutomationPoll> poll(
    Workspace ws, {
    String? cursor,
    AutomationConditions conditions = const AutomationConditions(),
  }) async {
    final latest = automationSlotAtOrBefore(conditions, _clock());
    final next = latest.toIso8601String();
    final last = DateTime.tryParse(cursor ?? '');
    if (last == null) return AutomationPoll(const [], next, seeded: true);
    final slots = <DateTime>[];
    for (
      var s = latest;
      s.isAfter(last) && slots.length < automationMaxSlots;
      s = automationSlotBefore(conditions, s)
    ) {
      slots.add(s);
    }
    final weekly = conditions.effectiveCadence == AutomationCadence.weekly;
    return AutomationPoll([
      for (final s in slots.reversed)
        AutomationOccurrence(
          workspaceId: ws.id,
          event: event,
          id: '${event.key}:${s.toIso8601String()}',
          at: s,
          target: AutomationTarget(kind: AutomationTargetKind.slot, slot: s),
          summary:
              '${weekly ? 'toda semana' : 'todo dia'} às '
              '${s.hour.toString().padLeft(2, '0')}:'
              '${s.minute.toString().padLeft(2, '0')}',
        ),
    ], latest.isAfter(last) ? next : last.toIso8601String());
  }
}

// --- all of them ------------------------------------------------------------------------

/// The source of each event (R2).
final automationEventSourcesProvider =
    Provider<Map<AutomationEvent, AutomationEventSource>>((ref) {
      final git = ref.watch(automationGitProvider);
      final prs = ref.watch(automationPrReaderProvider);
      final clock = ref.watch(automationClockProvider);
      final sources = <AutomationEventSource>[
        MergeEventSource(git, clock),
        IssueClosedEventSource(ref.watch(automationIssueReaderProvider)),
        CiFailedEventSource(prs, clock),
        PrCommentEventSource(prs, clock),
        TagEventSource(git, clock),
        SpecCreatedEventSource(ref.watch(automationSpecReaderProvider), clock),
        ScheduleEventSource(clock),
      ];
      return {for (final s in sources) s.event: s};
    });
