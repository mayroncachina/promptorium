// SPEC-123 R2 · The sources of the box "Para você", one small pure function
// each. They read what the app already keeps (no copy, D1) and return the
// items of one workspace; `buildNeedsMe` joins them, dedups (R5) and sorts
// (R3).
import 'dart:convert';

import '../../data/providers.dart';
import '../../data/repos/debt_links_repo.dart';
import '../activities/activity.dart';
import '../board/board_rules.dart';
import '../board/spec_runner.dart' show WorktreePrep;
import '../bugs/bug_contract.dart';
import '../critique/critique_contract.dart';
import '../critique/critique_models.dart';
import '../issues/issue_divergence.dart';
import '../notifications/agent_alerts.dart' show requestWhat;
import '../notifications/alert_target.dart';
import '../resume/activity_journal.dart' show prNumberOf;
import '../review/conflict_resolution.dart';
import '../sessions/session_manager.dart';
import '../sessions/timeline.dart' show toolTarget;
import '../sessions/widgets/session_style.dart' show interruptedByUser;
import '../specs/spec_file.dart' show OpenQuestion, specStatusLabel;
import 'home_inbox.dart' show approvalVerb, prHasProblem, stepRef;
import 'needs_me.dart';

final _epoch = DateTime.fromMillisecondsSinceEpoch(0);

/// `etapa 3` of `R3`, `etapa 3.1` of `R3.1`, `revisão 1` of `REV1`.
String needStepLabel(String stepId) {
  final r = RegExp(r'^R(\d+(?:\.\d+)?)$').firstMatch(stepId);
  if (r != null) return 'etapa ${r[1]}';
  if (isReviewStep(stepId)) return 'revisão ${reviewStepRound(stepId)}';
  return stepId;
}

/// `SPEC-122 · etapa 3`.
String needStepRef(Spec spec, String stepId) =>
    '${spec.code} · ${needStepLabel(stepId)}';

/// The robot of what works on [spec] or on [sessionId] (SPEC-076 R5).
String _seed(int workspaceId, Spec? spec, String sessionId) =>
    spec == null ? 'session:$sessionId' : specSeed(workspaceId, spec.code);

/// The checks of a conflict resolution (SPEC-043 R1): a step stopped on
/// them is a conflict, not a choice (R2, band 2).
const _conflictChecks = {'marcadores', 'base'};

bool _isConflict(StepView st) =>
    st.gate?.failures.any((c) => _conflictChecks.contains(c.name)) ?? false;

// --- band 1 ------------------------------------------------------------------

NeedKind _approvalKind(String tool) => switch (tool) {
  'ExitPlanMode' => NeedKind.plan,
  'AskUserQuestion' => NeedKind.question,
  _ => NeedKind.approval,
};

/// The key in the box of the request [a] of the session [sessionId] or of
/// the conversation [conversationId]: the floating card of the request
/// (`GlobalApprovals`) hides while the box holds it snoozed.
String approvalNeedKey(
  PendingApproval a, {
  String? sessionId,
  int? conversationId,
}) => NeedKey.request(
  _approvalKind(a.request.toolName),
  conversationId != null
      ? 'conv:$conversationId:${a.requestId}'
      : 'session:$sessionId:${a.requestId}',
);

/// Approvals, questions and plans of the sessions and conversations of
/// [ws] (`SessionManager.approvals`, `ConversationManager`).
List<NeedItem> needsFromApprovals(NeedsMeWorkspace ws, NeedsMeLive live) {
  final specById = {for (final s in ws.specs) s.id: s};
  final out = <NeedItem>[];
  for (final s in ws.sessions) {
    final approvals = live.sessions.live[s.id]?.approvals ?? const [];
    final spec = specById[s.specId];
    for (final a in approvals) {
      final r = a.request;
      final kind = _approvalKind(r.toolName);
      final requestKey = 'session:${s.id}:${a.requestId}';
      out.add(
        NeedItem(
          key: NeedKey.request(kind, requestKey),
          kind: kind,
          workspaceId: ws.id,
          workspaceName: ws.name,
          ref: spec == null ? sessionTitle(s) : stepRef(spec, s.steps),
          title: _approvalTitle(a, root: s.worktreePath),
          reason: _approvalReason(a),
          since: a.receivedAt,
          target: AlertTarget(
            workspaceId: ws.id,
            kind: _alertKindOf(kind),
            sessionId: s.id,
            specId: spec?.id,
            requestId: a.requestId,
          ),
          seed: _seed(ws.id, spec, s.id),
          sessionId: s.id,
          specId: spec?.id,
          specCode: spec?.code,
          spec: spec,
          // A plan is answered on its screen: no Aprovar in the box.
          approval: kind == NeedKind.plan ? null : a,
          activityId: 'session:${s.id}',
          alertKey: requestKey,
        ),
      );
    }
  }
  for (final c in ws.conversations) {
    final approvals = live.conversations.live[c.id]?.approvals ?? const [];
    final spec = specById[c.specId];
    for (final a in approvals) {
      final r = a.request;
      final kind = _approvalKind(r.toolName);
      final requestKey = 'conv:${c.id}:${a.requestId}';
      out.add(
        NeedItem(
          key: NeedKey.request(kind, requestKey),
          kind: kind,
          workspaceId: ws.id,
          workspaceName: ws.name,
          ref: spec?.code ?? 'Prompt',
          title: _approvalTitle(a),
          reason: _approvalReason(a),
          since: a.receivedAt,
          target: AlertTarget(
            workspaceId: ws.id,
            kind: _alertKindOf(kind),
            conversationId: c.id,
            specId: spec?.id,
            requestId: a.requestId,
          ),
          seed: 'conv:${c.id}',
          conversationId: c.id,
          specId: spec?.id,
          specCode: spec?.code,
          spec: spec,
          // "Plano pronto" is answered on the Prompt screen (U4).
          approval: kind == NeedKind.plan ? null : a,
          activityId: 'conv:${c.id}',
          alertKey: requestKey,
        ),
      );
    }
  }
  return out;
}

AlertKind _alertKindOf(NeedKind k) => switch (k) {
  NeedKind.plan => AlertKind.plan,
  NeedKind.question => AlertKind.question,
  _ => AlertKind.approval,
};

/// `flutter test`, `lib/x.dart`, the question, "Plano pronto".
String _approvalTitle(PendingApproval a, {String? root}) {
  final r = a.request;
  switch (r.toolName) {
    case 'ExitPlanMode':
      return 'Plano pronto';
    case 'AskUserQuestion':
      final what = requestWhat(r.toolName, r.input);
      return what.startsWith('pergunta: ')
          ? what.substring('pergunta: '.length)
          : 'Pergunta do agente';
  }
  final target = toolTarget(r.toolName, r.input, root: root);
  return target.isEmpty ? r.toolName : target;
}

/// `Ada quer executar`, `tem um plano pronto para revisar`.
String _approvalReason(PendingApproval a) => switch (a.request.toolName) {
  'ExitPlanMode' => '${a.sessionTitle} tem um plano pronto para revisar',
  'AskUserQuestion' => '${a.sessionTitle} tem uma pergunta',
  final tool => '${a.sessionTitle} quer ${approvalVerb(tool)}',
};

/// Commits, pushes and PRs stopped by the Vigia de segredos (SPEC-085).
List<NeedItem> needsFromSecrets(NeedsMeWorkspace ws, NeedsMeLive live) {
  final specById = {for (final s in ws.specs) s.id: s};
  final sessionById = {for (final s in ws.sessions) s.id: s};
  return [
    for (final p in live.secrets.values)
      if (p.workspaceId == ws.id)
        () {
          final spec = specById[p.specId ?? sessionById[p.sessionId]?.specId];
          return NeedItem(
            key: NeedKey.secret(p.key),
            kind: NeedKind.secret,
            workspaceId: ws.id,
            workspaceName: ws.name,
            ref: spec?.code ?? 'Vigia de segredos',
            title: p.title,
            reason: 'Segredo encontrado · ${p.detail}',
            since: p.at,
            target: AlertTarget(
              workspaceId: ws.id,
              kind: AlertKind.secret,
              sessionId: p.sessionId,
              specId: spec?.id,
              requestId: 'secret:${p.key}',
            ),
            seed: _seed(ws.id, spec, p.sessionId ?? p.key),
            sessionId: p.sessionId,
            specId: spec?.id,
            specCode: spec?.code,
            spec: spec,
            activityId: 'secret:${p.key}',
            alertKey: 'secret:${p.key}',
          );
        }(),
  ];
}

/// Steps in `needs_input` (the gate refused them or they wait for a
/// choice) and the conflicts of a step (band 2), of the specs on the
/// Quadro (`specStepsProvider`, `boardAttentionReason`).
List<NeedItem> needsFromSteps(NeedsMeWorkspace ws) {
  final sessionById = {for (final s in ws.sessions) s.id: s};
  final out = <NeedItem>[];
  for (final spec in ws.specs) {
    if (!isOnBoard(spec) || spec.stage == SpecStage.done) continue;
    for (final st in stepsOf(spec, ws.stepRows)) {
      if (st.status != StepStatus.needsInput) continue;
      final session = st.sessionId == null ? null : sessionById[st.sessionId];
      final gate = st.gate;
      final conflict = _isConflict(st);
      final failure = gate != null && !gate.ok ? gate.summary : null;
      out.add(
        NeedItem(
          key: conflict
              ? NeedKey.stepConflict(spec.id, st.id)
              : NeedKey.step(spec.id, st.id),
          kind: conflict ? NeedKind.conflict : NeedKind.step,
          workspaceId: ws.id,
          workspaceName: ws.name,
          ref: needStepRef(spec, st.id),
          title: spec.title,
          reason: conflict
              ? 'Conflito ao trazer a base: ${failure ?? st.text}'
              : st.gateFailed
              ? (gate?.stop == null
                    ? 'Gate recusou a etapa: ${failure ?? ''} · '
                          'escolha o próximo passo'
                    // SPEC-119 R13: the real reason (cap, quota, ladder).
                    : 'A etapa parou: ${gate!.stop!.why}')
              : 'Sessão terminou sem concluir a etapa',
          since: session?.endedAt ?? session?.startedAt ?? gate?.at ?? _epoch,
          target: AlertTarget(
            workspaceId: ws.id,
            kind: AlertKind.needsInput,
            specId: spec.id,
            sessionId: st.sessionId,
            requestId: 'step:${spec.id}:${st.id}',
          ),
          seed: specSeed(ws.id, spec.code),
          stamp: '${gate?.at.toIso8601String() ?? ''}:${gate?.summary ?? ''}',
          sessionId: st.sessionId,
          specId: spec.id,
          specCode: spec.code,
          spec: spec,
          step: st,
          activityId: 'step:${spec.id}:${st.id}',
          alertKey: 'step:${spec.id}:${st.id}',
        ),
      );
    }
  }
  return out;
}

/// The A/B attempts ready to compare (`duelReady` of the Quadro).
List<NeedItem> needsFromDuels(NeedsMeWorkspace ws) {
  final specById = {for (final s in ws.specs) s.id: s};
  return [
    for (final d in ws.duels)
      if (d.state == 'pronto' && specById[d.specId] != null)
        () {
          final spec = specById[d.specId]!;
          final steps = d.steps.split(',').where((e) => e.isNotEmpty);
          return NeedItem(
            key: NeedKey.duel(d.id),
            kind: NeedKind.duel,
            workspaceId: ws.id,
            workspaceName: ws.name,
            ref: steps.isEmpty
                ? spec.code
                : needStepRef(spec, steps.first.trim()),
            title: spec.title,
            reason:
                'Comparar A/B: as duas tentativas terminaram · '
                'escolha uma',
            since: d.createdAt,
            target: AlertTarget(
              workspaceId: ws.id,
              kind: AlertKind.needsInput,
              specId: spec.id,
            ),
            seed: specSeed(ws.id, spec.code),
            badges: const [NeedBadge('duelo')],
            specId: spec.id,
            specCode: spec.code,
            spec: spec,
          );
        }(),
  ];
}

/// Marks the gates with a severe critique (SPEC-115): no item of its own
/// (D3), the gate goes to the top of the band 1 with the badge. [severe]
/// holds `specId:stepId` (see [severeCritiqueSteps]).
List<NeedItem> needsFromCritique(List<NeedItem> items, Set<String> severe) {
  if (severe.isEmpty) return items;
  return [
    for (final i in items)
      if (i.kind == NeedKind.step &&
          i.specId != null &&
          i.step != null &&
          severe.contains('${i.specId}:${i.step!.id}'))
        i.copyWith(
          boosted: true,
          badges: [
            const NeedBadge('crítica grave', tone: NeedBadgeTone.critical),
            ...i.badges,
          ],
        )
      else
        i,
  ];
}

/// `specId:stepId` of the stored critiques of the step decision whose worst
/// option is severe (`approach_critiques`, gate `stepDecision`). The item of
/// the second decision of a step (`R3·2`) counts for the step.
Set<String> severeCritiqueSteps(Iterable<ApproachCritiqueRow> rows) {
  final out = <String>{};
  for (final r in rows) {
    if (r.gate != CritiqueGate.stepDecision.key || r.specId == null) continue;
    final ApproachCritique c;
    try {
      c = ApproachCritique.fromJson(jsonDecode(r.data));
    } catch (_) {
      continue;
    }
    if (c.worst != CritiqueSeverity.serious) continue;
    out.add('${r.specId}:${r.itemKey.split('·').first}');
  }
  return out;
}

// --- band 2 ------------------------------------------------------------------

/// Watched PRs with failing checks, a conflict or changes requested
/// (`prHasProblem`, `prBabysitterProvider`).
List<NeedItem> needsFromPrs(NeedsMeWorkspace ws, NeedsMeLive live) {
  final specById = {for (final s in ws.specs) s.id: s};
  final out = <NeedItem>[];
  for (final s in ws.sessions) {
    final watch = live.prWatches[s.id];
    final status = watch?.status;
    if (status == null || !prHasProblem(status)) continue;
    final spec = specById[s.specId];
    final number = prNumberOf(s.prUrl);
    final failed = [
      for (final c in status.checks)
        if (c.state == 'FAILURE') c.name,
    ];
    final why = status.conflicting
        ? 'PR com conflito com a ${s.baseBranch ?? 'base'}'
        : status.reviewDecision == 'CHANGES_REQUESTED'
        ? 'PR com mudanças pedidas'
        : 'CI falhou em ${failed.join(', ')}';
    out.add(
      NeedItem(
        key: NeedKey.pr(ws.id, number, s.id),
        kind: NeedKind.pr,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: number == null ? 'PR' : 'PR #$number',
        title: spec == null ? sessionTitle(s) : '${spec.code} · ${spec.title}',
        reason: why,
        since: watch!.checkedAt ?? s.endedAt ?? s.startedAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.pr,
          sessionId: s.id,
          specId: spec?.id,
        ),
        stamp: [
          if (status.conflicting) 'conflito',
          if (status.reviewDecision.isNotEmpty) status.reviewDecision,
          ...failed,
        ].join(','),
        sessionId: s.id,
        specId: spec?.id,
        specCode: spec?.code,
        spec: spec,
        prNumber: number,
        activityId: 'pr:${s.id}',
      ),
    );
  }
  return out;
}

/// The resolutions of a session's conflict refused by the gate or left
/// behind by the base (SPEC-043, `conflictResolutionProvider`).
List<NeedItem> needsFromResolutions(NeedsMeWorkspace ws) {
  final specById = {for (final s in ws.specs) s.id: s};
  final out = <NeedItem>[];
  for (final s in ws.sessions) {
    final r = ws.resolutions[s.id];
    if (r == null) continue;
    if (r.state != ResolutionState.reprovada &&
        r.state != ResolutionState.desatualizada) {
      continue;
    }
    final spec = specById[s.specId];
    out.add(
      NeedItem(
        key: NeedKey.sessionConflict(s.id),
        kind: NeedKind.conflict,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: spec?.code ?? sessionTitle(s),
        title: spec?.title ?? sessionTitle(s),
        reason: r.files.isEmpty
            ? r.state.label
            : '${r.state.label} · ${r.files.length} '
                  '${r.files.length == 1 ? 'arquivo' : 'arquivos'}',
        since: r.report?.at ?? s.endedAt ?? s.startedAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.conflict,
          sessionId: s.id,
          specId: spec?.id,
        ),
        seed: _seed(ws.id, spec, s.id),
        stamp: '${r.state.name}:${r.baseSha ?? ''}',
        sessionId: s.id,
        specId: spec?.id,
        specCode: spec?.code,
        spec: spec,
      ),
    );
  }
  return out;
}

/// Sessions interrupted or failed and not running (`buildInbox`). As the
/// Atividades: only the newest session of a spec not done, or a free
/// session that ended in the last day; a session whose step waits in
/// `needs_input` is that step's item (R5).
List<NeedItem> needsFromInterrupted(
  NeedsMeWorkspace ws,
  NeedsMeLive live, {
  required DateTime now,
}) {
  final specById = {for (final s in ws.specs) s.id: s};
  final stepSessions = <String>{
    for (final r in ws.stepRows)
      if (r.status == StepStatus.needsInput && r.sessionId != null)
        r.sessionId!,
  };
  final out = <NeedItem>[];
  for (final s in ws.sessions) {
    if (s.status != SessionStatus.interrupted &&
        s.status != SessionStatus.failed) {
      continue;
    }
    if (live.sessions.isAlive(s.id) || stepSessions.contains(s.id)) continue;
    // SPEC-109 R5: the quota ended it and the step went on elsewhere.
    if (live.diverted.contains(s.id)) continue;
    final spec = specById[s.specId];
    if (spec != null) {
      if (spec.stage == SpecStage.done || !isOnBoard(spec)) continue;
      final newest = ws.sessions
          .where((x) => x.specId == spec.id)
          .fold<Session?>(
            null,
            (a, x) => a == null || x.startedAt.isAfter(a.startedAt) ? x : a,
          );
      if (newest?.id != s.id) continue;
    } else if (now.difference(s.endedAt ?? s.startedAt) >
        const Duration(days: 1)) {
      continue;
    }
    out.add(
      NeedItem(
        key: NeedKey.interrupted(s.id),
        kind: NeedKind.interrupted,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: spec == null ? sessionTitle(s) : stepRef(spec, s.steps),
        title: spec?.title ?? sessionTitle(s),
        reason: s.status == SessionStatus.interrupted
            ? (interruptedByUser(s)
                  ? 'Sessão interrompida por você'
                  : 'Sessão interrompida ao fechar o app')
            : 'Sessão falhou',
        since: s.endedAt ?? s.startedAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.interrupted,
          sessionId: s.id,
          specId: spec?.id,
        ),
        seed: _seed(ws.id, spec, s.id),
        stamp: '${s.status.name}:${s.endedAt?.toIso8601String() ?? ''}',
        sessionId: s.id,
        specId: spec?.id,
        specCode: spec?.code,
        spec: spec,
        activityId: 'session:${s.id}',
      ),
    );
  }
  return out;
}

/// The `preparar:` of a new worktree that failed (`worktreePrepProvider`).
List<NeedItem> needsFromPreps(
  NeedsMeWorkspace ws,
  NeedsMeLive live, {
  required DateTime now,
}) {
  final out = <NeedItem>[];
  for (final spec in ws.specs) {
    final WorktreePrep? p = live.preps[spec.id];
    if (p?.error == null) continue;
    out.add(
      NeedItem(
        key: NeedKey.prep(spec.id),
        kind: NeedKind.prep,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: spec.code,
        title: spec.title,
        reason: p!.command == null
            ? 'Falha ao preparar o worktree'
            : 'Falha ao preparar o worktree · ${p.command}',
        since: now,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.needsInput,
          specId: spec.id,
        ),
        seed: specSeed(ws.id, spec.code),
        specId: spec.id,
        specCode: spec.code,
        spec: spec,
      ),
    );
  }
  return out;
}

/// What the Atividades say needs the person and no source above covers (a
/// stuck "Corrigir CI", a failed release). The same request seen by the
/// Atividades and by its source is one item: the source's (R5).
List<NeedItem> needsFromActivities(
  List<Activity> activities,
  List<NeedItem> covered,
) {
  final ids = {for (final i in covered) ?i.activityId};
  final sessions = {for (final i in covered) ?i.sessionId};
  final conversations = {for (final i in covered) ?i.conversationId};
  final out = <NeedItem>[];
  for (final a in activities) {
    if (!a.needsYou) continue;
    if (ids.contains(a.id)) continue;
    if (a.sessionId != null && sessions.contains(a.sessionId)) continue;
    if (a.conversationId != null && conversations.contains(a.conversationId)) {
      continue;
    }
    // A waving agent (not an error) is stopped waiting: band 1.
    final waiting = a.pose == ActivityPose.wave && !a.error;
    out.add(
      NeedItem(
        key: NeedKey.activity(a.id),
        kind: NeedKind.activity,
        band: waiting ? NeedBand.agent : NeedBand.delivery,
        workspaceId: a.workspaceId,
        workspaceName: a.workspaceName,
        ref: a.specCode ?? a.kind.tag,
        title: a.title,
        reason: a.status,
        since: a.startedAt ?? a.lastActionAt ?? _epoch,
        target: AlertTarget(
          workspaceId: a.workspaceId,
          kind: a.sessionId != null
              ? AlertKind.interrupted
              : AlertKind.needsInput,
          sessionId: a.sessionId,
          conversationId: a.conversationId,
          specId: a.specId,
          requestId: a.id,
        ),
        seed: a.seed,
        stamp: a.status,
        sessionId: a.sessionId,
        conversationId: a.conversationId,
        specId: a.specId,
        specCode: a.specCode,
        activityId: a.id,
      ),
    );
  }
  return out;
}

// --- band 3 ------------------------------------------------------------------

/// Specs and sessions in "Aguardando review" (`reviewQueueProvider`).
List<NeedItem> needsFromReview(NeedsMeWorkspace ws) => [
  for (final r in ws.reviewQueue)
    NeedItem(
      key: NeedKey.review(r.session.id),
      kind: NeedKind.review,
      workspaceId: ws.id,
      workspaceName: ws.name,
      ref: r.spec?.code ?? sessionTitle(r.session),
      title: r.spec?.title ?? sessionTitle(r.session),
      reason: [
        'Aguardando review',
        r.session.branch,
        if ((r.spec?.reviewRounds ?? 0) > 0)
          '${r.spec!.reviewRounds} correção(ões) do revisor',
      ].join(' · '),
      since: r.session.endedAt ?? r.session.startedAt,
      target: AlertTarget(
        workspaceId: ws.id,
        kind: AlertKind.review,
        sessionId: r.session.id,
        specId: r.spec?.id,
      ),
      stamp: '${r.spec?.reviewRounds ?? 0}',
      sessionId: r.session.id,
      specId: r.spec?.id,
      specCode: r.spec?.code,
      spec: r.spec,
    ),
];

/// The open questions of the specs about to run (R4): in the queue of the
/// Autopilot, scheduled, or warned at "Executar" ([NeedsMeWorkspace.warned]).
/// A draft that is not going to run stays in the Specs panel.
List<NeedItem> needsFromOpenQuestions(NeedsMeWorkspace ws) {
  final out = <NeedItem>[];
  for (final spec in ws.specs) {
    final questions = ws.openQuestions[spec.id];
    if (questions == null || questions.questions.isEmpty) continue;
    if (spec.stage == SpecStage.done) continue;
    final queued = ws.queue[spec.id];
    final warned = ws.warned.contains(spec.id);
    if (queued == null && !warned) continue;
    final n = questions.questions.length;
    out.add(
      NeedItem(
        key: NeedKey.questions(spec.id),
        kind: NeedKind.questions,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: spec.code,
        title: spec.title,
        reason: [
          n == 1 ? '1 pergunta em aberto' : '$n perguntas em aberto',
          queued ??
              (spec.stage == SpecStage.running
                  ? 'rodando sem as respostas'
                  : 'responda antes de executar'),
        ].join(' · '),
        since: questions.since,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.questions,
          specId: spec.id,
        ),
        stamp: [for (final q in questions.questions) q.id].join(','),
        specId: spec.id,
        specCode: spec.code,
        spec: spec,
      ),
    );
  }
  return out;
}

/// Where [spec] is, for the reason of its issue item: `ainda está em
/// execução`, `está em review`, `está no Backlog do Quadro`, `está na
/// Bandeja, em rascunho`.
String needSpecWhere(Spec spec) {
  if (!isOnBoard(spec)) {
    return 'está na Bandeja, '
        '${spec.status == SpecStatus.approved ? 'aprovada' : 'em ${specStatusLabel(spec.status).toLowerCase()}'}';
  }
  return switch (spec.stage) {
    SpecStage.running => 'ainda está em execução',
    SpecStage.review => 'está em review',
    SpecStage.done => 'está em Feito',
    SpecStage.backlog => 'está no Backlog do Quadro',
  };
}

/// The issue cancelled or closed as duplicate with the spec in progress
/// (`issueDivergenceOf`, SPEC-116 R21), unless "Manter" was pressed for
/// that same state.
List<NeedItem> needsFromIssues(NeedsMeWorkspace ws, {required DateTime now}) {
  final out = <NeedItem>[];
  for (final spec in ws.specs) {
    final cached = ws.issues[spec.id];
    final d = issueDivergenceOf(spec, cached, now: now);
    if (d == null) continue;
    if (d.kind != IssueDivergenceKind.cancelled &&
        d.kind != IssueDivergenceKind.duplicate) {
      continue;
    }
    if (ws.issueKept[spec.id] == d.dismissKey) continue;
    final s = cached!.status;
    final cancelled = d.kind == IssueDivergenceKind.cancelled;
    out.add(
      NeedItem(
        key: NeedKey.issue(ws.id, d.number),
        kind: NeedKind.issue,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: '#${d.number}',
        title: spec.title,
        reason:
            'A issue foi ${cancelled ? 'cancelada' : 'fechada como duplicada'}'
            ' e a ${spec.code} ${needSpecWhere(spec)}',
        since: s.closedAt ?? s.checkedAt ?? _epoch,
        // A spec still in the Bandeja is not on the Quadro: it opens in
        // Specs, where the strip of SPEC-116 shows the warning.
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.issue,
          specId: spec.id,
          ref: '${d.number}',
          offBoard: !isOnBoard(spec),
        ),
        badges: [NeedBadge(cancelled ? 'cancelada' : 'duplicada')],
        stamp: d.dismissKey,
        specId: spec.id,
        specCode: spec.code,
        spec: spec,
        issueNumber: d.number,
      ),
    );
  }
  return out;
}

/// Whether a finding enters the box: new, high or critical, with medium or
/// high confidence (R2).
bool bugNeedsYou(BugFinding f) =>
    f.state == BugFindingState.open &&
    (f.severity == BugSeverity.critical || f.severity == BugSeverity.high) &&
    (f.confidence == BugConfidence.high ||
        f.confidence == BugConfidence.medium);

/// The new findings of the bug finder (`BugStore`, SPEC-117). A critical
/// one goes to the top of the band (R3).
List<NeedItem> needsFromBugs(NeedsMeWorkspace ws) => [
  for (final f in ws.bugs)
    if (bugNeedsYou(f))
      NeedItem(
        key: NeedKey.bug(ws.id, f.fingerprint),
        kind: NeedKind.bug,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: 'bug ${_short(f.fingerprint)}',
        title: f.title,
        reason:
            'Bug finder · ${f.file}:${f.startLine} · '
            'confiança ${f.confidence.label}',
        since: f.foundAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.bug,
          ref: f.fingerprint,
        ),
        boosted: f.severity == BugSeverity.critical,
        badges: [
          NeedBadge(
            f.severity.label,
            tone: f.severity == BugSeverity.critical
                ? NeedBadgeTone.critical
                : NeedBadgeTone.warning,
          ),
        ],
        stamp: f.severity.key,
        finding: f,
      ),
];

/// The requests of the rules in the mode "perguntar" (SPEC-120 R5, R16):
/// a rule waits for "Rodar" or "Ignorar" now, so the band 1. The expired
/// ones are left out ([now]); a new event of the same rule updates the
/// request and its [NeedItem.stamp].
List<NeedItem> needsFromAutomations(
  NeedsMeWorkspace ws, {
  required DateTime now,
}) => [
  for (final r in ws.automationRequests)
    if (!r.expired(now))
      NeedItem(
        key: NeedKey.automation(ws.id, r.id),
        kind: NeedKind.automation,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: r.target.specCode ?? 'regra',
        title: '${r.summary} · ${_capitalize(r.action.label)}?',
        reason: 'Regra "${r.ruleName}" · modo perguntar',
        since: r.createdAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.automation,
          requestId: r.id,
        ),
        badges: const [NeedBadge('por regra')],
        stamp: '${r.events}',
        specCode: r.target.specCode,
      ),
];

String _capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _short(String fp) => fp.length <= 6 ? fp : fp.substring(0, 6);

// --- band 4 ------------------------------------------------------------------

/// Whether [spec] is in progress for a DP (D8): running or in review.
bool _inProgress(Spec? spec) =>
    spec != null &&
    (spec.stage == SpecStage.running || spec.stage == SpecStage.review);

/// The pending suggestions of the agent, the "pago de carona?" to confirm
/// and the DPs of the specs in progress (`DebtBoard`, `DebtLinksRepo`).
List<NeedItem> needsFromDebts(NeedsMeWorkspace ws) {
  final specById = {for (final s in ws.specs) s.id: s};
  final specByNumber = {for (final s in ws.specs) specNumber(s.code): s};
  final out = <NeedItem>[];
  for (final l in ws.debtSuggestions) {
    if (l.suggestionState != DebtSuggestionState.pending) continue;
    final body = DebtLinksRepo.suggestionOf(l);
    final decision = l.kind == 'decisao';
    final title = '${body['titulo'] ?? body['pergunta'] ?? ''}'.trim();
    final origin = specById[l.originSpecId];
    out.add(
      NeedItem(
        key: NeedKey.debtSuggestion(l.id),
        kind: NeedKind.debtSuggestion,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: decision ? 'DP sugerida' : 'DT sugerido',
        title: title.isEmpty
            ? (decision ? 'Decisão sugerida' : 'Débito sugerido')
            : title,
        reason: [
          decision
              ? 'O agente sugeriu uma decisão'
              : 'O agente sugeriu um débito',
          ?origin?.code,
        ].join(' · '),
        since: l.createdAt,
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.debt,
          ref: '${l.id}',
        ),
        stamp: l.suggestionBody ?? '',
        specId: origin?.id,
        specCode: origin?.code,
        debtLink: l,
      ),
    );
  }
  for (final d in ws.debts) {
    if (!d.piggybackToConfirm) continue;
    final by = specById[d.link?.piggybackSpecId];
    out.add(
      NeedItem(
        key: NeedKey.piggyback(ws.id, d.item.code),
        kind: NeedKind.piggyback,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: d.item.code,
        title: d.item.title,
        reason: by == null
            ? 'Pago de carona? Confirme'
            : 'Pago de carona pela ${by.code}? Confirme',
        since: d.link?.createdAt ?? _parseDay(d.item.since),
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.debt,
          ref: d.item.code,
        ),
        stamp: '${by?.id ?? ''}',
        specId: by?.id,
        specCode: by?.code,
        debtLink: d.link,
      ),
    );
  }
  for (final d in ws.decisions) {
    if (d.item.decided) continue;
    final spec =
        d.inSpec ??
        d.originSpec ??
        specById[d.link?.originSpecId] ??
        specByNumber[d.item.originSpecNumber];
    if (!_inProgress(spec)) continue;
    out.add(
      NeedItem(
        key: NeedKey.decision(ws.id, d.item.code),
        kind: NeedKind.decision,
        workspaceId: ws.id,
        workspaceName: ws.name,
        ref: d.item.code,
        title: d.item.title,
        reason: 'Decisão pendente ligada à ${spec!.code}, em andamento',
        since: d.link?.createdAt ?? _parseDay(d.item.since),
        target: AlertTarget(
          workspaceId: ws.id,
          kind: AlertKind.debt,
          specId: spec.id,
          ref: d.item.code,
        ),
        stamp: d.item.raw,
        specId: spec.id,
        specCode: spec.code,
        spec: spec,
        debtLink: d.link,
      ),
    );
  }
  return out;
}

/// `2026-12-10` / `10/12/2026` of the files (the epoch when unreadable).
DateTime _parseDay(String text) {
  final t = text.trim();
  final iso = DateTime.tryParse(t);
  if (iso != null) return iso;
  final m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(t);
  if (m == null) return _epoch;
  return DateTime(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!));
}

/// The open questions of a spec and since when its file has them.
typedef SpecOpenQuestions = ({List<OpenQuestion> questions, DateTime since});
