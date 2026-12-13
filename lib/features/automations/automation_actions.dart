// SPEC-120 T4 · As ações (R4, R6, R9, R12).
//
// The six adapters behind [AutomationActionRunner]. Each one calls a flow
// that already exists (D6) through a small port, so the tests fake only the
// edge:
//
// - bug finder: `BugScanApi.start` with `scheduled: true`, quick or
//   standard, never proving (SPEC-117 R21); the scope comes from the event
//   (the merge's range, the changes since the previous tag, the files of the
//   spec, the changes since the slot before). The scan stops at the cap of
//   the run (SPEC-117 R8) and rings the bell only for a serious finding;
// - crítica de abordagem: `CritiqueService.critique` on the gate
//   `specDecisions`, item by item, stopping at the cap with what it has;
// - revisar de novo: `AutoReviewer.review(specId)`;
// - corrigir CI: `CiFixer.fix` of SPEC-073, with its limit (R6): one
//   automatic fix per red commit, and stopped when the fix's own commit is
//   red too, until the CI is green or the person acts;
// - rodar CI de novo: `CiFixer.rerun`, once per red commit when automatic;
// - só avisar: a notice in the bell, no agent, no tokens.
//
// R6: no adapter merges, closes an issue, deletes a branch, force-pushes or
// dismisses a finding. The only commit a rule can cause is the CI fix's,
// made by the session of the spec through SPEC-073.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../bugs/bug_contract.dart';
import '../bugs/bug_schedule.dart';
import '../critique/critique_service.dart';
import '../project/project_config.dart';
import '../review/auto_reviewer.dart';
import '../review/ci_fixer.dart';
import '../review/pr_babysitter.dart';
import '../review/review_service.dart';
import '../sessions/session_manager.dart';
import '../specs/spec_decisions.dart';
import '../specs/spec_service.dart';
import 'automation_engine.dart';
import 'automation_events.dart' show automationClockProvider;
import 'automation_occurrence.dart';
import 'automation_rule.dart';
import 'automation_store.dart';

// --- links (R15) ----------------------------------------------------------------------

/// What an action produced, as the history keeps it ([AutomationRunRecord.link]):
/// `bugs:varredura:<id>`, `critica:<specId>`, `revisao:<specId>`,
/// `ci:<sessão>`. The history screen opens each one where it lives.
abstract final class AutomationLinks {
  static String bugScan(int scanId) => 'bugs:varredura:$scanId';
  static String critique(int specId) => 'critica:$specId';
  static String review(int specId) => 'revisao:$specId';
  static String ci(String sessionId) => 'ci:$sessionId';

  /// `(tipo, valor)` of a link (`('ci', 's1')`); null when unknown.
  static (String, String)? parse(String? link) {
    if (link == null) return null;
    for (final kind in const ['bugs:varredura', 'critica', 'revisao', 'ci']) {
      if (link.startsWith('$kind:')) {
        return (kind, link.substring(kind.length + 1));
      }
    }
    return null;
  }
}

// --- the runner -----------------------------------------------------------------------

/// R16: tells the engine that [request] started [link] (see
/// [AutomationRunRequest.started]); a failure here never stops the action.
Future<void> automationMarkStarted(
  AutomationRunRequest request,
  String link,
) async {
  try {
    await request.started?.call(link);
  } catch (e) {
    debugPrint('Automações (${request.rule.id}): origem de $link — $e');
  }
}

/// One action (R4).
abstract class AutomationActionAdapter {
  AutomationAction get action;

  /// R12: the action is already running for [target] by another path.
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  );

  Future<AutomationActionResult> run(AutomationRunRequest request);
}

/// The [AutomationActionRunner] of the app: each rule goes to the adapter
/// of its action.
class AutomationActions implements AutomationActionRunner {
  AutomationActions(Iterable<AutomationActionAdapter> adapters)
    : _byAction = {for (final a in adapters) a.action: a};

  final Map<AutomationAction, AutomationActionAdapter> _byAction;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async =>
      await _byAction[rule.action]?.inProgress(ws, rule, target) ?? false;

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final adapter = _byAction[request.rule.action];
    if (adapter == null) {
      return const AutomationActionResult(
        result: AutomationRunResult.failed,
        detail: 'ação ainda não disponível',
      );
    }
    return adapter.run(request);
  }
}

final automationActionRunnerProvider = Provider<AutomationActionRunner>(
  (ref) => AutomationActions([
    BugFinderAutomationAction(
      api: ref.watch(bugScanApiProvider),
      store: ref.watch(bugStoreProvider),
      git: ref.watch(bugScheduleGitProvider),
      bell: ref.watch(automationBellProvider),
      clock: ref.watch(automationClockProvider),
    ),
    CritiqueAutomationAction(RefAutomationCritiquePort(ref)),
    ReviewAutomationAction(RefAutomationReviewPort(ref)),
    CiFixAutomationAction(RefAutomationCiPort(ref)),
    CiRerunAutomationAction(RefAutomationCiPort(ref)),
    NotifyAutomationAction(ref.watch(automationBellProvider)),
  ]),
);

AutomationActionResult _failed(String detail) =>
    AutomationActionResult(result: AutomationRunResult.failed, detail: detail);

/// Skipped by a limit of the action (R6), not a failure: no tokens.
AutomationActionResult _skipped(String detail) =>
    AutomationActionResult(result: AutomationRunResult.ignored, detail: detail);

// --- bug finder ---------------------------------------------------------------------------

/// The project's focuses (`bugs.focos`) of the workspace at a path.
List<BugFocus> projectBugFocuses(String workspacePath) {
  try {
    return ProjectConfig.loadSync(workspacePath).bugs.focuses;
  } catch (_) {
    return BugFocus.defaults;
  }
}

/// Bug finder (SPEC-117) with the scope of the event. Never proves (R4).
class BugFinderAutomationAction implements AutomationActionAdapter {
  BugFinderAutomationAction({
    required this._api,
    required this._store,
    required this._git,
    required this._bell,
    this._focuses = projectBugFocuses,
    this._clock = DateTime.now,
  });

  final BugScanApi _api;
  final BugStore _store;
  final BugScheduleGit _git;
  final AutomationBell _bell;
  final List<BugFocus> Function(String workspacePath) _focuses;
  final DateTime Function() _clock;

  @override
  AutomationAction get action => AutomationAction.bugFinder;

  /// A scan of the workspace is running (one opened by hand, R12).
  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => _api.runningScan(ws) != null;

  /// What the run scans; null when nothing changed (a slot with the same
  /// head as the slot before).
  Future<BugScope?> scope(AutomationRunRequest request) async {
    final t = request.target;
    switch (t.kind) {
      case AutomationTargetKind.commits:
        if (t.to == null) return const BugScope.repository();
        // The first commit of the repository: everything up to it.
        return t.from == null
            ? const BugScope.repository()
            : BugScope.since('${t.from}..${t.to}');
      case AutomationTargetKind.tag:
        if (t.previousTag != null && t.tag != null) {
          return BugScope.since('${t.previousTag}..${t.tag}');
        }
        if (t.from != null && t.to != null) {
          return BugScope.since('${t.from}..${t.to}');
        }
        return const BugScope.repository();
      case AutomationTargetKind.spec:
      case AutomationTargetKind.issue:
      case AutomationTargetKind.pullRequest:
        final code = t.specCode;
        return code == null ? const BugScope.repository() : BugScope.spec(code);
      case AutomationTargetKind.slot:
        // The changes since the slot before the first one the run covers
        // (a missed week runs once, for everything it missed: R8).
        final first =
            request.occurrences.firstOrNull?.target.slot ?? t.slot ?? _clock();
        final daily =
            request.rule.conditions.effectiveCadence == AutomationCadence.daily;
        final period = daily ? const Duration(days: 1) : bugScheduleWeek;
        final ws = request.workspace;
        final head = await _git.head(ws.path);
        if (head == null) return null;
        final since = await _git.commitBefore(ws.path, first.subtract(period));
        if (since == head) return null;
        return since == null
            ? const BugScope.repository()
            : BugScope.since(since);
    }
  }

  BugScanRequest scanRequest(AutomationRunRequest request, BugScope scope) {
    final params = request.rule.params;
    final focuses = params.focuses.isNotEmpty
        ? params.focuses
        : _focuses(request.workspace.path);
    return BugScanRequest(
      scope: scope,
      focuses: focuses.isEmpty ? BugFocus.defaults : focuses,
      depth: params.effectiveDepth,
      prove: false,
      tokenCap: request.tokenCap,
      scheduled: true,
    );
  }

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final ws = request.workspace;
    final scope = await this.scope(request);
    if (scope == null) {
      return const AutomationActionResult(
        detail: 'nada mudou desde a última varredura',
      );
    }
    final id = await _api.start(ws, scanRequest(request, scope));
    await automationMarkStarted(request, AutomationLinks.bugScan(id));
    try {
      await _api.progress(id).drain<void>();
    } catch (e) {
      debugPrint('Automações (${request.rule.id}): varredura $id — $e');
    }
    BugScan? scan;
    try {
      scan = await _store.scan(id);
    } catch (e) {
      debugPrint('Automações (${request.rule.id}): varredura $id — $e');
    }
    final tokens = scan?.tokens ?? 0;
    final link = AutomationLinks.bugScan(id);
    if (scan?.state == BugScanState.failed) {
      return AutomationActionResult(
        result: AutomationRunResult.failed,
        tokens: tokens,
        link: link,
        detail: scan?.error ?? 'a varredura falhou',
      );
    }
    var serious = 0;
    try {
      serious = notifiableFindings(await _store.findings(id)).length;
    } catch (e) {
      debugPrint('Automações (${request.rule.id}): achados de $id — $e');
    }
    if (serious > 0) {
      await _bell.notify(
        AutomationNotice(
          title: serious == 1
              ? 'Bug grave encontrado'
              : 'Bugs graves encontrados',
          body:
              '${ws.name}: $serious '
              '${serious == 1 ? 'achado alto ou crítico' : 'achados altos ou críticos'} '
              'na varredura de ${request.rule.name}',
          workspaceId: ws.id,
          ruleId: request.rule.id,
        ),
      );
    }
    final capped = scan?.state == BugScanState.capped;
    return AutomationActionResult(
      result: capped ? AutomationRunResult.capped : AutomationRunResult.ran,
      tokens: tokens,
      link: link,
      detail: [
        if (capped) 'parou no teto',
        scope.label,
        if (scan != null) '${scan.findings} achados',
      ].join(' · '),
    );
  }
}

// --- crítica de abordagem ----------------------------------------------------------------

/// A spec of the event, read.
typedef AutomationSpecText = ({int id, String code, String text});

/// What the critique adapter needs (faked in tests).
abstract class AutomationCritiquePort {
  /// The spec of [target] with its text (null when it is gone).
  Future<AutomationSpecText?> spec(Workspace ws, AutomationTarget target);

  /// Critiques [request]; the tokens spent (0 when reused, R5 of SPEC-115).
  Future<int> critique(CritiqueRequest request);
}

class RefAutomationCritiquePort implements AutomationCritiquePort {
  RefAutomationCritiquePort(this._ref);

  final Ref _ref;

  @override
  Future<AutomationSpecText?> spec(
    Workspace ws,
    AutomationTarget target,
  ) async {
    final spec = await _specOf(_ref, ws, target);
    if (spec == null) return null;
    final text = await _ref.read(specServiceProvider).read(ws, spec);
    if (text == null) return null;
    return (id: spec.id, code: spec.code, text: text);
  }

  @override
  Future<int> critique(CritiqueRequest request) async {
    final out = await _ref.read(critiqueServiceProvider).critique(request);
    return out.reused ? 0 : out.critique.tokens;
  }
}

Future<Spec?> _specOf(Ref ref, Workspace ws, AutomationTarget t) async {
  final specs = ref.read(specsRepoProvider);
  if (t.specId case final id?) return specs.getById(id);
  if (t.specCode case final code?) return specs.getByCode(ws.id, code);
  return null;
}

/// The Decisions of the event's spec (SPEC-115 R13, D12): the open
/// questions (with the spec's recommendation) and the decisions taken,
/// one critique per item, stopping at the cap with what it has (R9).
class CritiqueAutomationAction implements AutomationActionAdapter {
  CritiqueAutomationAction(this._port);

  final AutomationCritiquePort _port;

  /// `ws/spec` being critiqued by a rule.
  final _running = <String>{};

  @override
  AutomationAction get action => AutomationAction.critique;

  static String _key(int ws, AutomationTarget t) =>
      '$ws/${t.specId ?? t.specCode}';

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => _running.contains(_key(ws.id, target));

  /// The requests of the gate for the spec, in the order of the file.
  static List<CritiqueRequest> requests(Workspace ws, AutomationSpecText spec) {
    final doc = SpecDocument.parse(spec.text);
    final workspace = (id: ws.id, path: ws.path);
    return [
      for (final q in doc.openQuestions)
        openQuestionCritiqueRequest(
          workspace: workspace,
          specId: spec.id,
          specCode: spec.code,
          specText: spec.text,
          q: q,
        ),
      for (final d in decidedItems(doc))
        decidedCritiqueRequest(
          workspace: workspace,
          specId: spec.id,
          specCode: spec.code,
          specText: spec.text,
          d: d,
        ),
    ];
  }

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final ws = request.workspace;
    final key = _key(ws.id, request.target);
    if (!_running.add(key)) {
      return const AutomationActionResult(
        result: AutomationRunResult.alreadyRunning,
        detail: 'a crítica desta spec já está rodando',
      );
    }
    try {
      final spec = await _port.spec(ws, request.target);
      if (spec == null) return _failed('spec não encontrada');
      final items = requests(ws, spec);
      final link = AutomationLinks.critique(spec.id);
      if (items.isEmpty) {
        return AutomationActionResult(
          link: link,
          detail: '${spec.code} não tem decisões para criticar',
        );
      }
      await automationMarkStarted(request, link);
      var spent = 0;
      var done = 0;
      final failures = <String>[];
      for (final item in items) {
        if (spent >= request.tokenCap) break;
        try {
          spent += await _port.critique(item);
          done++;
        } on CritiqueFailure catch (e) {
          failures.add('${item.itemKey}: ${e.reason}');
        }
      }
      if (done == 0 && failures.isNotEmpty) {
        return AutomationActionResult(
          result: AutomationRunResult.failed,
          tokens: spent,
          link: link,
          detail: 'não consegui criticar: ${failures.first}',
        );
      }
      final capped = done + failures.length < items.length;
      return AutomationActionResult(
        result: capped ? AutomationRunResult.capped : AutomationRunResult.ran,
        tokens: spent,
        link: link,
        detail: [
          if (capped) 'parou no teto de ${request.tokenCap} tokens',
          '${spec.code}: $done de ${items.length} '
              '${items.length == 1 ? 'item criticado' : 'itens criticados'}',
          if (failures.isNotEmpty) '${failures.length} sem crítica',
        ].join(' · '),
      );
    } finally {
      _running.remove(key);
    }
  }
}

// --- revisar de novo ----------------------------------------------------------------------

/// What the review adapter needs (faked in tests).
abstract class AutomationReviewPort {
  /// The id of the spec of [target] that can be reviewed (it has a
  /// worktree); null when it cannot.
  Future<int?> reviewableSpec(Workspace ws, AutomationTarget target);

  bool isRunning(int specId);

  /// Runs the automatic reviewer of [specId] (a round) up to [tokenCap]
  /// (R9); completes when it ends with what the round spent as it ran and
  /// whether it stopped at the cap.
  Future<({int spent, bool capped})> review(
    int specId, {
    required int tokenCap,
  });

  /// Tokens of the reviewer of [specId] since [since] (the usage ledger).
  Future<int> tokensSince(int specId, DateTime since);
}

class RefAutomationReviewPort implements AutomationReviewPort {
  RefAutomationReviewPort(this._ref);

  final Ref _ref;

  @override
  Future<int?> reviewableSpec(Workspace ws, AutomationTarget target) async {
    final spec = await _specOf(_ref, ws, target);
    return spec?.worktreePath == null ? null : spec!.id;
  }

  @override
  bool isRunning(int specId) =>
      _ref.read(autoReviewerProvider).isRunning(specId);

  @override
  Future<({int spent, bool capped})> review(
    int specId, {
    required int tokenCap,
  }) async {
    final budget = AutoReviewBudget(tokenCap);
    await _ref.read(autoReviewerProvider).review(specId, budget: budget);
    return (spent: budget.spent, capped: budget.capped);
  }

  @override
  Future<int> tokensSince(int specId, DateTime since) async {
    final entries = await _ref
        .read(usageEntriesRepoProvider)
        .bySpec(specId)
        .first;
    var n = 0;
    for (final e in entries) {
      if (e.source != UsageSource.revisor || e.at.isBefore(since)) continue;
      n += e.tokensIn + e.tokensCacheWrite + e.tokensCacheRead + e.tokensOut;
    }
    return n;
  }
}

/// The automatic reviewer of the event's spec (`AutoReviewer.review`).
class ReviewAutomationAction implements AutomationActionAdapter {
  ReviewAutomationAction(this._port, {this._clock = DateTime.now});

  final AutomationReviewPort _port;
  final DateTime Function() _clock;

  @override
  AutomationAction get action => AutomationAction.review;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async {
    final id = target.specId;
    return id != null && _port.isRunning(id);
  }

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final specId = await _port.reviewableSpec(
      request.workspace,
      request.target,
    );
    if (specId == null) {
      return _failed('a spec não tem worktree para revisar');
    }
    if (_port.isRunning(specId)) {
      return const AutomationActionResult(
        result: AutomationRunResult.alreadyRunning,
        detail: 'o revisor já está rodando nesta spec',
      );
    }
    final started = _clock();
    await automationMarkStarted(request, AutomationLinks.review(specId));
    final round = await _port.review(specId, tokenCap: request.tokenCap);
    final recorded = await _port.tokensSince(specId, started);
    return AutomationActionResult(
      result: round.capped
          ? AutomationRunResult.capped
          : AutomationRunResult.ran,
      tokens: recorded > round.spent ? recorded : round.spent,
      link: AutomationLinks.review(specId),
      detail: round.capped
          ? 'parou no teto de ${request.tokenCap} tokens'
          : null,
    );
  }
}

// --- CI ---------------------------------------------------------------------------------

/// What the CI adapters need of the SPEC-073 fixer (faked in tests).
abstract class AutomationCiPort {
  CiRecord record(String sessionId);
  CiFixPhase? phase(String sessionId);

  /// A PR brought in without write permission (SPEC-073 R10).
  bool pushBlocked(String sessionId);

  /// The failure of the PR's head: why it cannot go to the agent (P6) and
  /// whether it looks intermittent (P5).
  Future<({String? blockReason, bool flaky})> failure(String sessionId);

  Future<bool> fix(String sessionId, {required bool auto});
  Future<void> rerun(String sessionId, {required bool auto});
  Future<void> markStopped(String sessionId, String sha);

  /// The fix of [sessionId] while it is on its way (R9): the tokens its
  /// turn has spent so far, until the fix leaves the session (pushed, no
  /// commit, external…) or the session ends without it.
  Stream<int> fixTurn(String sessionId);

  /// Stops the session of a fix on its way ([reason] goes to the card):
  /// nothing is pushed and the automatic stops.
  Future<void> stopFix(String sessionId, String reason);

  /// Tokens of the CI fixer's turns of [sessionId] since [since] (the usage
  /// ledger, SPEC-081 P6).
  Future<int> fixTokensSince(String sessionId, DateTime since);
}

class RefAutomationCiPort implements AutomationCiPort {
  RefAutomationCiPort(this._ref, {this.poll = const Duration(seconds: 2)});

  final Ref _ref;

  /// How often [fixTurn] looks at the session.
  final Duration poll;

  CiFixer get _fixer => _ref.read(ciFixerProvider.notifier);

  @override
  CiRecord record(String sessionId) => _fixer.record(sessionId);

  @override
  CiFixPhase? phase(String sessionId) =>
      _ref.read(ciFixerProvider)[sessionId]?.phase;

  @override
  bool pushBlocked(String sessionId) => _fixer.pushBlocked(sessionId);

  @override
  Future<({String? blockReason, bool flaky})> failure(String sessionId) async {
    final status =
        _ref.read(prBabysitterProvider)[sessionId]?.status ??
        await _ref.read(reviewServiceProvider).prView(sessionId);
    if (status == null) throw const CiFixException('A sessão não tem PR.');
    final f = await _fixer.failure(sessionId, status);
    return (blockReason: f.blockReason, flaky: f.excerpt.flaky != null);
  }

  @override
  Future<bool> fix(String sessionId, {required bool auto}) =>
      _fixer.fix(sessionId, auto: auto);

  @override
  Future<void> rerun(String sessionId, {required bool auto}) =>
      _fixer.rerun(sessionId, auto: auto);

  @override
  Future<void> markStopped(String sessionId, String sha) =>
      _fixer.markStopped(sessionId, sha);

  @override
  Stream<int> fixTurn(String sessionId) async* {
    while (true) {
      final phase = this.phase(sessionId);
      if (phase != CiFixPhase.queued && phase != CiFixPhase.fixing) return;
      // The process died without the `result`: the fix will not end.
      if (!_ref.read(sessionManagerProvider).isAlive(sessionId)) return;
      // Only the fix's own turn: one that started after the message went
      // (a queued fix waits for the turn before it, which is not its).
      final since = _ref.read(ciFixerProvider)[sessionId]?.since;
      final busy = _ref.read(sessionManagerProvider).live[sessionId]?.busySince;
      if (phase == CiFixPhase.fixing &&
          since != null &&
          busy != null &&
          !busy.isBefore(since)) {
        yield _ref.read(sessionManagerProvider.notifier).turnTokens(sessionId);
      }
      await Future<void>.delayed(poll);
    }
  }

  @override
  Future<void> stopFix(String sessionId, String reason) async {
    if (_ref.read(sessionManagerProvider).isAlive(sessionId)) {
      await _ref.read(sessionManagerProvider.notifier).interrupt(sessionId);
    }
    await _fixer.abandon(sessionId, reason);
  }

  @override
  Future<int> fixTokensSince(String sessionId, DateTime since) async {
    final entries = await _ref
        .read(usageEntriesRepoProvider)
        .bySession(sessionId)
        .first;
    var n = 0;
    for (final e in entries) {
      if (e.source != UsageSource.ci || e.at.isBefore(since)) continue;
      n += e.tokensIn + e.tokensCacheWrite + e.tokensCacheRead + e.tokensOut;
    }
    return n;
  }
}

const _ciBusy = {
  CiFixPhase.queued,
  CiFixPhase.fixing,
  CiFixPhase.running,
  CiFixPhase.rerunning,
};

/// A fix or a rerun on its way for the session of [target] (R12).
bool _ciInProgress(AutomationCiPort port, AutomationTarget target) {
  final id = target.sessionId;
  return id != null && _ciBusy.contains(port.phase(id));
}

/// "Corrigir CI" (SPEC-073 `CiFixer.fix`), with its limit (R6): one
/// automatic fix per red commit, stopped when the fix's own commit is red
/// too. A run the person approved ("Rodar" of the ask mode) is a fix by
/// hand: it gives the automatic back, as the button does.
class CiFixAutomationAction implements AutomationActionAdapter {
  CiFixAutomationAction(this._port, {this._clock = DateTime.now});

  final AutomationCiPort _port;
  final DateTime Function() _clock;

  @override
  AutomationAction get action => AutomationAction.fixCi;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => _ciInProgress(_port, target);

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final id = request.target.sessionId;
    final head = request.target.to;
    if (id == null) return _failed('o evento não tem a sessão do PR');
    final auto = request.origin != AutomationRunOrigin.requested;
    final link = AutomationLinks.ci(id);
    final rec = _port.record(id);
    if (_port.pushBlocked(id)) {
      return _failed('PR sem permissão de escrita: a correção ficaria local');
    }
    if (auto && head != null && rec.auto && rec.fixSha == head) {
      // The automatic fix's own commit is red (R6): stop and say so.
      if (!rec.stopped) await _port.markStopped(id, head);
      return AutomationActionResult(
        result: AutomationRunResult.ignored,
        link: link,
        detail:
            'o CI continua vermelho depois da correção automática: parou '
            'até o CI ficar verde ou você agir',
      );
    }
    if (auto && rec.stopped) {
      return _skipped(
        'correção automática parada até o CI ficar verde ou você agir',
      );
    }
    if (head != null && rec.sha == head) {
      return _skipped('este commit vermelho já recebeu uma correção');
    }
    DateTime started;
    try {
      final failure = await _port.failure(id);
      if (failure.blockReason case final reason?) return _failed(reason);
      // SPEC-073 P5: an intermittent failure runs again once first.
      await automationMarkStarted(request, link);
      if (auto && failure.flaky && rec.rerunSha != head) {
        await _port.rerun(id, auto: true);
        return AutomationActionResult(
          link: link,
          detail: 'falha intermitente: rodou o CI de novo antes de corrigir',
        );
      }
      // A second earlier, so the ledger's row of the turn is never lost
      // to the clock's resolution.
      started = _clock().subtract(const Duration(seconds: 1));
      if (!await _port.fix(id, auto: auto)) {
        return AutomationActionResult(
          result: AutomationRunResult.alreadyRunning,
          link: link,
          detail: 'uma correção já estava a caminho',
        );
      }
    } on CiFixException catch (e) {
      return _failed(e.message);
    }
    return _follow(request, id, link, started);
  }

  /// R9, D3: the fix's turn runs to its end, measured against the cap of
  /// the run; at the cap the session stops. The tokens go to the history
  /// and to the day's spend.
  Future<AutomationActionResult> _follow(
    AutomationRunRequest request,
    String id,
    String link,
    DateTime started,
  ) async {
    final cap = request.tokenCap;
    var live = 0;
    var capped = false;
    try {
      await for (final t in _port.fixTurn(id)) {
        if (t > live) live = t;
        if (live >= cap) {
          capped = true;
          await _port.stopFix(
            id,
            'Parou no teto de $cap tokens da automação '
            '"${request.rule.name}": nada foi enviado ao PR.',
          );
          break;
        }
      }
      // The session ended without the end of the fix: it will not come.
      final after = _port.phase(id);
      if (!capped &&
          (after == CiFixPhase.queued || after == CiFixPhase.fixing)) {
        await _port.stopFix(
          id,
          'A sessão terminou antes de concluir a correção.',
        );
      }
    } catch (e) {
      debugPrint('Automações (${request.rule.id}): correção de $id — $e');
    }
    var recorded = 0;
    try {
      recorded = await _port.fixTokensSince(id, started);
    } catch (e) {
      debugPrint('Automações (${request.rule.id}): tokens de $id — $e');
    }
    final tokens = recorded > live ? recorded : live;
    if (capped) {
      return AutomationActionResult(
        result: AutomationRunResult.capped,
        tokens: tokens,
        link: link,
        detail: 'parou no teto de $cap tokens: a sessão foi parada',
      );
    }
    final phase = _port.phase(id);
    return AutomationActionResult(
      tokens: tokens,
      link: link,
      detail: switch (phase) {
        CiFixPhase.running => 'commit da correção enviado · CI rodando',
        CiFixPhase.noCommit => 'o agente terminou sem commit',
        CiFixPhase.external => 'falha externa, segundo o agente',
        CiFixPhase.pushRefused => 'o push foi recusado',
        CiFixPhase.local => 'a correção ficou local',
        _ => 'o log foi para a sessão da spec',
      },
    );
  }
}

/// "Rodar CI de novo" (SPEC-073 `CiFixer.rerun`): only the failed jobs;
/// automatic once per red commit.
class CiRerunAutomationAction implements AutomationActionAdapter {
  CiRerunAutomationAction(this._port);

  final AutomationCiPort _port;

  @override
  AutomationAction get action => AutomationAction.rerunCi;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => _ciInProgress(_port, target);

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final id = request.target.sessionId;
    final head = request.target.to;
    if (id == null) return _failed('o evento não tem a sessão do PR');
    final auto = request.origin != AutomationRunOrigin.requested;
    if (auto && head != null && _port.record(id).rerunSha == head) {
      return _skipped('este commit já rodou de novo');
    }
    try {
      await automationMarkStarted(request, AutomationLinks.ci(id));
      await _port.rerun(id, auto: auto);
    } on CiFixException catch (e) {
      return _failed(e.message);
    }
    return AutomationActionResult(
      link: AutomationLinks.ci(id),
      detail: 'os jobs que falharam rodam de novo',
    );
  }
}

// --- só avisar ---------------------------------------------------------------------------

/// Only a notice in the bell: no agent, no tokens.
class NotifyAutomationAction implements AutomationActionAdapter {
  NotifyAutomationAction(this._bell);

  final AutomationBell _bell;

  @override
  AutomationAction get action => AutomationAction.notify;

  @override
  Future<bool> inProgress(
    Workspace ws,
    AutomationRule rule,
    AutomationTarget target,
  ) async => false;

  @override
  Future<AutomationActionResult> run(AutomationRunRequest request) async {
    final events = request.occurrences;
    final title = switch (events.length) {
      0 => request.rule.name,
      1 => events.single.summary,
      final n => '$n eventos · ${events.last.summary}',
    };
    await _bell.notify(
      AutomationNotice(
        title: title.isEmpty ? request.rule.name : title,
        body: '${request.rule.name} · ${request.rule.event.label}',
        workspaceId: request.workspace.id,
        ruleId: request.rule.id,
      ),
    );
    return const AutomationActionResult(detail: 'aviso no sino');
  }
}
