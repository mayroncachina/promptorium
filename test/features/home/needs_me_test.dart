import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/git/issue_host.dart';
import 'package:promptorium/core/secrets/secret_rules.dart';
import 'package:promptorium/core/secrets/secret_scanner.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/debt_links_repo.dart';
import 'package:promptorium/features/activities/activity.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/debts/debt_board.dart';
import 'package:promptorium/features/debts/debt_item.dart';
import 'package:promptorium/features/home/need_actions.dart' show needOpenLabel;
import 'package:promptorium/features/home/need_readers.dart' show navBadgesOf;
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/features/prompt/conversation_manager.dart';
import 'package:promptorium/features/review/ci_fixer.dart';
import 'package:promptorium/features/review/pr_babysitter.dart';
import 'package:promptorium/features/review/review_logic.dart';
import 'package:promptorium/features/secrets/secret_blocks.dart';
import 'package:promptorium/features/sessions/session_manager.dart';
import 'package:promptorium/features/specs/spec_file.dart' show OpenQuestion;
import 'package:promptorium/ui/shell/navigation.dart';

import '../activities/activity_test.dart' show approval, session, spec, step;

/// SPEC-123 T1 · the registry `needsMe` (R1–R5): each source, the order of
/// the bands, the severe critique raising the gate, one item per thing and
/// the stable key, and the scope filter.

final now = DateTime(2026, 12, 12, 16, 10);
DateTime ago(int minutes) => now.subtract(Duration(minutes: minutes));

PendingApproval ask(String sessionId, String tool, {int minutesAgo = 14}) {
  final a = approval(sessionId, tool, input: '{"command":"flutter test"}');
  return PendingApproval(
    sessionId: a.sessionId,
    sessionTitle: 'Ada',
    request: a.request,
    receivedAt: ago(minutesAgo),
  );
}

PendingApproval convAsk(int convId, String tool) => PendingApproval(
  sessionId: 'conv-$convId',
  sessionTitle: 'Prompt',
  request:
      ClaudeEvent.parseLine(
            '{"type":"control_request","request_id":"c-$convId",'
            '"request":{"subtype":"can_use_tool","tool_name":"$tool",'
            '"input":{}}}',
          ).single
          as PermissionRequest,
  receivedAt: ago(5),
);

Conversation conversation(int id, {int? specId}) => Conversation(
  id: id,
  workspaceId: 1,
  title: 'Conversa $id',
  provider: 'claude',
  model: 'opus',
  createdAt: ago(60),
  mode: 'ask',
  tokensIn: 0,
  tokensOut: 0,
  costUsd: 0,
  messageCount: 1,
  specId: specId,
);

String gate(List<(String, bool)> checks, {int minutesAgo = 22}) => GateReport(
  checks: [for (final (n, ok) in checks) GateCheck(name: n, ok: ok)],
  at: ago(minutesAgo),
).encode();

SpecStep stoppedStep(
  int specId,
  String id, {
  String? sessionId,
  String? report,
}) => step(
  specId,
  id,
  StepStatus.needsInput,
  sessionId: sessionId,
).copyWith(gateReport: Value(report));

BugFinding finding(
  String fp, {
  BugSeverity severity = BugSeverity.high,
  BugConfidence confidence = BugConfidence.high,
  BugFindingState state = BugFindingState.open,
  int minutesAgo = 120,
}) => BugFinding(
  scanId: 1,
  fingerprint: fp,
  title: 'Divisão por zero não tratada',
  focus: BugFocus.logic,
  file: 'lib/calc/parser.dart',
  startLine: 88,
  endLine: 90,
  snippet: '',
  snippetStart: 88,
  whatHappens: '',
  howToReproduce: const [],
  severity: severity,
  confidence: confidence,
  state: state,
  foundAt: ago(minutesAgo),
);

DebtLink link(
  int id, {
  String kind = 'debito',
  String? code,
  String? suggestionState,
  Map<String, Object?>? body,
  int? originSpecId,
  int? piggybackSpecId,
  String? piggybackState,
}) => DebtLink(
  id: id,
  repoRoot: '/repo',
  kind: kind,
  code: code,
  originSpecId: originSpecId,
  suggestionState: suggestionState,
  suggestionBody: body == null ? null : jsonEncode(body),
  piggybackSpecId: piggybackSpecId,
  piggybackState: piggybackState,
  createdAt: ago(60 * 24),
);

DecisionRowView decisionRow(
  String code, {
  Spec? originSpec,
  String decision = '',
}) => DecisionRowView(
  item: DecisionItem(
    code: code,
    number: int.parse(code.split('-').last),
    since: '2026-12-10',
    origin: '',
    question: 'Arredondar com o método do banqueiro?',
    title: 'Arredondar com o método do banqueiro?',
    recommendation: '',
    decision: decision,
  ),
  origin: 'spec',
  originSpec: originSpec,
);

DebtRowView debtRow(String code, DebtLink link) => DebtRowView(
  item: DebtItem(
    code: code,
    number: int.parse(code.split('-').last),
    since: '2026-12-10',
    what: 'Parser sem testes',
    title: 'Parser sem testes de precedência',
    reason: '',
    where: 'lib/calc/parser.dart',
    toResolve: '',
    paid: false,
  ),
  state: DebtRowState.open,
  origin: 'sessão',
  link: link,
);

ApproachCritiqueRow critiqueRow(
  int specId,
  String itemKey,
  String severity, {
  String gate = 'stepDecision',
}) => ApproachCritiqueRow(
  id: 1,
  workspaceId: 1,
  specId: specId,
  gate: gate,
  itemKey: itemKey,
  inputHash: 'h',
  data: jsonEncode({
    'overall': 'o teto deixa de valer',
    'options': [
      {'key': '1', 'summary': 'refazer', 'severity': severity},
      {'key': '2', 'summary': 'aceitar', 'severity': 'ok'},
    ],
  }),
  provider: 'claude',
  tokens: 0,
  createdAt: now,
  updatedAt: now,
);

List<NeedItem> build(
  List<NeedsMeWorkspace> workspaces, [
  NeedsMeLive live = const NeedsMeLive(),
]) => buildNeedsMe(workspaces, live, now: now);

NeedsMeWorkspace ws1({
  List<Session> sessions = const [],
  List<Spec> specs = const [],
  List<SpecStep> stepRows = const [],
  List<Conversation> conversations = const [],
  List<ReviewItem> reviewQueue = const [],
  List<SpecDuel> duels = const [],
  Map<int, ({IssueStatus status, IssueHostKind kind})> issues = const {},
  Map<int, String> issueKept = const {},
  List<BugFinding> bugs = const [],
  List<DebtLink> debtSuggestions = const [],
  List<DebtRowView> debts = const [],
  List<DecisionRowView> decisions = const [],
  Map<int, SpecOpenQuestions> openQuestions = const {},
  Map<int, String> queue = const {},
  Set<int> warned = const {},
  Set<String> severeCritiques = const {},
  int id = 1,
  String name = 'calculadora',
}) => NeedsMeWorkspace(
  id: id,
  name: name,
  sessions: sessions,
  specs: specs,
  stepRows: stepRows,
  conversations: conversations,
  reviewQueue: reviewQueue,
  duels: duels,
  issues: issues,
  issueKept: issueKept,
  bugs: bugs,
  debtSuggestions: debtSuggestions,
  debts: debts,
  decisions: decisions,
  openQuestions: openQuestions,
  queue: queue,
  warned: warned,
  severeCritiques: severeCritiques,
);

void main() {
  group('fontes (R2)', () {
    test('aprovação de sessão: faixa 1, com Aprovar e o robô da spec', () {
      final s = spec(1, 'SPEC-121');
      final a = ask('ada', 'Bash');
      final items = build(
        [
          ws1(
            specs: [s],
            sessions: [session('ada', specId: 1, steps: 'R2')],
          ),
        ],
        NeedsMeLive(
          sessions: SessionManagerState(
            live: {
              'ada': LiveSession(approvals: [a]),
            },
          ),
        ),
      );
      final i = items.single;
      expect(i.kind, NeedKind.approval);
      expect(i.band, NeedBand.agent);
      expect(i.key, 'approval:session:ada:r-ada');
      expect(i.alertKey, 'session:ada:r-ada');
      expect(i.ref, 'SPEC-121 · R2');
      expect(i.title, 'flutter test');
      expect(i.reason, 'Ada quer executar');
      expect(i.since, ago(14));
      expect(i.approvable, isTrue);
      expect(i.seed, specSeed(1, 'SPEC-121'));
      expect(i.target.kind, AlertKind.approval);
      expect(i.target.sessionId, 'ada');
      expect(i.target.requestId, 'r-ada');
    });

    test('plano pronto de conversa: faixa 1, sem Aprovar (U4)', () {
      final items = build(
        [
          ws1(conversations: [conversation(7)]),
        ],
        NeedsMeLive(
          conversations: ConversationManagerState(
            live: {
              7: LiveConversation(approvals: [convAsk(7, 'ExitPlanMode')]),
            },
          ),
        ),
      );
      final i = items.single;
      expect(i.kind, NeedKind.plan);
      expect(i.key, 'plan:conv:7:c-7');
      expect(i.approvable, isFalse);
      expect(i.target.section.name, 'prompt');
      expect(i.seed, 'conv:7');
    });

    test('conversa de outro workspace não entra', () {
      final items = build(
        [ws1()],
        NeedsMeLive(
          conversations: ConversationManagerState(
            live: {
              7: LiveConversation(approvals: [convAsk(7, 'Bash')]),
            },
          ),
        ),
      );
      expect(items, isEmpty);
    });

    test('segredo encontrado: faixa 1', () {
      final items = build(
        [
          ws1(sessions: [session('a')]),
        ],
        NeedsMeLive(
          secrets: {
            'session:a': PendingSecret(
              key: 'session:a',
              workspaceId: 1,
              sessionId: 'a',
              title: 'Sessão a',
              findings: const [
                SecretFinding(
                  path: 'lib/x.dart',
                  line: 3,
                  ruleId: 'aws',
                  ruleName: 'AWS',
                  kind: SecretRuleKind.pattern,
                  masked: 'AKIA••••',
                  fingerprint: 'f',
                ),
              ],
              at: ago(3),
            ),
          },
        ),
      );
      final i = items.single;
      expect(i.kind, NeedKind.secret);
      expect(i.key, 'secret:session:a');
      expect(i.band, NeedBand.agent);
      expect(i.reason, 'Segredo encontrado · commit bloqueado · 1 achado');
    });

    test('etapa parada pelo gate: faixa 1, ref com a etapa', () {
      final s = spec(2, 'SPEC-002');
      final items = build([
        ws1(
          specs: [s],
          sessions: [
            session(
              'g',
              specId: 2,
              status: SessionStatus.completed,
              endedAt: ago(22),
            ),
          ],
          stepRows: [
            stoppedStep(
              2,
              'R3',
              sessionId: 'g',
              report: gate([('testes', false), ('lint', true)]),
            ),
          ],
        ),
      ]);
      final i = items.single;
      expect(i.kind, NeedKind.step);
      expect(i.key, 'step:2:R3');
      expect(i.ref, 'SPEC-002 · etapa 3');
      expect(i.title, s.title);
      expect(i.reason, startsWith('Gate recusou a etapa'));
      expect(i.since, ago(22));
      expect(i.step?.id, 'R3');
      expect(i.target.kind, AlertKind.needsInput);
      expect(i.target.section.name, 'tasks');
    });

    test('conflito na etapa: faixa 2, não faixa 1', () {
      final items = build([
        ws1(
          specs: [spec(2, 'SPEC-002')],
          stepRows: [
            stoppedStep(2, 'R1', report: gate([('marcadores', false)])),
          ],
        ),
      ]);
      final i = items.single;
      expect(i.kind, NeedKind.conflict);
      expect(i.key, 'conflict:2:R1');
      expect(i.band, NeedBand.delivery);
    });

    test('duelo A/B pronto: faixa 1 com o selo', () {
      final items = build([
        ws1(
          specs: [spec(4, 'SPEC-004')],
          duels: [
            SpecDuel(
              id: 9,
              specId: 4,
              steps: 'R2',
              baseSha: 'abc',
              worktreeA: '/a',
              worktreeB: '/b',
              branchA: 'a',
              branchB: 'b',
              state: 'pronto',
              createdAt: ago(6),
            ),
          ],
        ),
      ]);
      final i = items.single;
      expect(i.key, 'duel:9');
      expect(i.ref, 'SPEC-004 · etapa 2');
      expect(i.band, NeedBand.agent);
      expect(i.badges.single.label, 'duelo');
    });

    test('PR com conflito: faixa 2, chave pelo número', () {
      final s = spec(5, 'SPEC-005');
      final items = build(
        [
          ws1(
            specs: [s],
            sessions: [
              session(
                'p',
                specId: 5,
                status: SessionStatus.completed,
                prUrl: 'https://github.com/o/r/pull/41',
              ),
            ],
          ),
        ],
        NeedsMeLive(
          prWatches: {
            'p': PrWatch(
              status: const PrStatus(state: 'OPEN', mergeable: 'CONFLICTING'),
              checkedAt: ago(60),
            ),
          },
        ),
      );
      final i = items.single;
      expect(i.kind, NeedKind.pr);
      expect(i.key, 'pr:1:41');
      expect(i.ref, 'PR #41');
      expect(i.band, NeedBand.delivery);
      expect(i.reason, startsWith('PR com conflito'));
      expect(i.stamp, 'conflito');
    });

    test('PR sem problema não entra', () {
      final items = build(
        [
          ws1(sessions: [session('p', prUrl: 'https://x/pull/1')]),
        ],
        const NeedsMeLive(
          prWatches: {'p': PrWatch(status: PrStatus(state: 'OPEN'))},
        ),
      );
      expect(items, isEmpty);
    });

    test('sessão interrompida: só a mais nova da spec, faixa 2', () {
      final s = spec(3, 'SPEC-003');
      final items = build([
        ws1(
          specs: [s],
          sessions: [
            session(
              'old',
              specId: 3,
              status: SessionStatus.failed,
              startedAt: ago(300),
              endedAt: ago(290),
            ),
            session(
              'new',
              specId: 3,
              status: SessionStatus.interrupted,
              startedAt: ago(100),
              endedAt: ago(90),
            ),
          ],
        ),
      ]);
      final i = items.single;
      expect(i.key, 'interrupted:new');
      expect(i.band, NeedBand.delivery);
    });

    test('sessão da etapa parada é o item da etapa, não outro (R5)', () {
      final items = build([
        ws1(
          specs: [spec(3, 'SPEC-003')],
          sessions: [session('f', specId: 3, status: SessionStatus.failed)],
          stepRows: [stoppedStep(3, 'R1', sessionId: 'f')],
        ),
      ]);
      expect(items.map((i) => i.key), ['step:3:R1']);
    });

    test('aguardando review: faixa 3', () {
      final s = spec(6, 'SPEC-006', stage: SpecStage.review);
      final sess = session(
        'r',
        specId: 6,
        status: SessionStatus.completed,
        endedAt: ago(30),
      );
      final i = build([
        ws1(
          specs: [s],
          sessions: [sess],
          reviewQueue: [ReviewItem(session: sess, spec: s)],
        ),
      ]).single;
      expect(i.key, 'review:r');
      expect(i.band, NeedBand.decide);
    });

    test('perguntas em aberto só quando a spec vai rodar (R4)', () {
      final s = spec(9, 'SPEC-009', stage: SpecStage.backlog);
      final questions = <int, SpecOpenQuestions>{
        9: (
          questions: const [
            OpenQuestion(id: 'P1', text: 'Qual atalho?'),
            OpenQuestion(id: 'P2', text: 'E no Mac?'),
          ],
          since: ago(40),
        ),
      };
      expect(
        build([
          ws1(specs: [s], openQuestions: questions),
        ]),
        isEmpty,
        reason: 'parada no backlog, fica no painel da Specs',
      );
      final queued = build([
        ws1(
          specs: [s],
          openQuestions: questions,
          queue: {9: 'agendada · 18:00'},
        ),
      ]).single;
      expect(queued.key, 'questions:9');
      expect(queued.band, NeedBand.decide);
      expect(queued.reason, '2 perguntas em aberto · agendada · 18:00');
      expect(queued.stamp, 'P1,P2');
      expect(queued.target.section.name, 'specs');
      final warned = build([
        ws1(specs: [s], openQuestions: questions, warned: {9}),
      ]);
      expect(warned.single.key, 'questions:9');
      // "Executar" warned and the person cancelled: nothing runs (E2E 123b).
      expect(
        warned.single.reason,
        '2 perguntas em aberto · responda antes de executar',
      );
      // Started by the Autopilot with the questions open (E2E B2).
      final running = build([
        ws1(
          specs: [spec(9, 'SPEC-009')],
          openQuestions: questions,
          warned: {9},
        ),
      ]).single;
      expect(
        running.reason,
        '2 perguntas em aberto · rodando sem as respostas',
      );
    });

    test('issue cancelada com spec em andamento: faixa 3 (SPEC-116)', () {
      final s = spec(6, 'SPEC-006').copyWith(issueNumber: const Value(12));
      final cancelled = (
        status: IssueStatus(
          number: 12,
          lifecycle: IssueLifecycle.cancelled,
          closedAt: ago(180),
        ),
        kind: IssueHostKind.github,
      );
      final i = build([
        ws1(specs: [s], issues: {6: cancelled}),
      ]).single;
      expect(i.key, 'issue:1:12');
      expect(i.ref, '#12');
      expect(i.band, NeedBand.decide);
      expect(i.badges.single.label, 'cancelada');
      expect(
        i.reason,
        'A issue foi cancelada e a SPEC-006 ainda está em execução',
      );
      // "Manter" for this state: gone.
      expect(
        build([
          ws1(
            specs: [s],
            issues: {6: cancelled},
            issueKept: {6: 'cancelled:12'},
          ),
        ]),
        isEmpty,
      );
      // Completed while running: not an item of the box.
      expect(
        build([
          ws1(
            specs: [s],
            issues: {
              6: (
                status: const IssueStatus(
                  number: 12,
                  lifecycle: IssueLifecycle.merged,
                ),
                kind: IssueHostKind.github,
              ),
            },
          ),
        ]),
        isEmpty,
      );
    });

    test('E2E B1: issue cancelada de um rascunho na Bandeja abre a Specs e '
        'diz onde a spec está', () {
      final cancelled = (
        status: IssueStatus(
          number: 7,
          lifecycle: IssueLifecycle.cancelled,
          closedAt: ago(180),
        ),
        kind: IssueHostKind.github,
      );
      final draft = spec(1, 'SPEC-001', stage: SpecStage.backlog).copyWith(
        issueNumber: const Value(7),
        status: SpecStatus.draft,
        inTray: true,
      );
      final i = build([
        ws1(specs: [draft], issues: {1: cancelled}),
      ]).single;
      expect(
        i.reason,
        'A issue foi cancelada e a SPEC-001 está na Bandeja, em rascunho',
      );
      expect(i.target.offBoard, isTrue);
      expect(i.target.section, AppSection.specs);
      expect(needOpenLabel(i), 'Abrir na Specs');
      // On the Quadro, in the Backlog: the Quadro, with its own words.
      final backlog = spec(
        1,
        'SPEC-001',
        stage: SpecStage.backlog,
      ).copyWith(issueNumber: const Value(7));
      final b = build([
        ws1(specs: [backlog], issues: {1: cancelled}),
      ]).single;
      expect(
        b.reason,
        'A issue foi cancelada e a SPEC-001 está no Backlog do Quadro',
      );
      expect(b.target.offBoard, isFalse);
      expect(b.target.section, AppSection.tasks);
      expect(needOpenLabel(b), 'Abrir no Quadro');
    });

    test('achados: alto/crítico com confiança média/alta; crítico sobe', () {
      final items = build([
        ws1(
          bugs: [
            finding('aaaaaa111', minutesAgo: 300),
            finding('bbbbbb222', severity: BugSeverity.critical),
            finding('cccccc333', confidence: BugConfidence.low),
            finding('dddddd444', severity: BugSeverity.medium),
            finding('eeeeee555', state: BugFindingState.dismissed),
          ],
        ),
      ]);
      expect(items.map((i) => i.key), ['bug:1:bbbbbb222', 'bug:1:aaaaaa111']);
      expect(items.first.boosted, isTrue);
      expect(items.first.ref, 'bug bbbbbb');
      expect(items.first.badges.single.label, 'crítico');
      expect(items.first.target.kind, AlertKind.bug);
      expect(items.first.target.ref, 'bbbbbb222');
      expect(items.first.target.section.name, 'project');
    });

    test('débitos: sugestão, pago de carona e DP só de spec em andamento', () {
      final running = spec(4, 'SPEC-004');
      final backlog = spec(8, 'SPEC-008', stage: SpecStage.backlog);
      final items = build([
        ws1(
          specs: [running, backlog],
          debtSuggestions: [
            link(
              1,
              suggestionState: DebtSuggestionState.pending,
              body: {'titulo': 'Parser sem testes de precedência'},
            ),
            link(2, suggestionState: DebtSuggestionState.discarded),
          ],
          debts: [
            debtRow(
              'DT-09',
              link(
                3,
                code: 'DT-09',
                piggybackSpecId: 4,
                piggybackState: DebtPiggybackState.toConfirm,
              ),
            ),
            debtRow('DT-10', link(4, code: 'DT-10')),
          ],
          decisions: [
            decisionRow('DP-03', originSpec: running),
            decisionRow('DP-04', originSpec: backlog),
            decisionRow('DP-05', originSpec: running, decision: 'Sim'),
          ],
        ),
      ]);
      expect(items.map((i) => i.key).toSet(), {
        'debt:1',
        'piggyback:1:DT-09',
        'decision:1:DP-03',
      });
      expect(items.every((i) => i.band == NeedBand.review), isTrue);
      final dt = items.firstWhere((i) => i.key == 'debt:1');
      expect(dt.ref, 'DT sugerido');
      expect(dt.title, 'Parser sem testes de precedência');
      final dp = items.firstWhere((i) => i.key == 'decision:1:DP-03');
      expect(dp.reason, 'Decisão pendente ligada à SPEC-004, em andamento');
      expect(dp.target.section.name, 'debts');
    });

    test('atividade que nenhuma fonte cobre: CI travado vira item', () {
      final s = spec(1, 'SPEC-001', stage: SpecStage.review);
      final w = ActivityWorkspace(
        id: 1,
        name: 'calculadora',
        specs: [s],
        sessions: [session('c', specId: 1, status: SessionStatus.completed)],
      );
      final activities = buildActivities(
        [w],
        ActivityLive(
          ci: {'c': CiFixState(phase: CiFixPhase.stopped, since: ago(10))},
        ),
        now: now,
      );
      final items = build([
        ws1(specs: [s], sessions: w.sessions),
      ], NeedsMeLive(activities: activities));
      final i = items.single;
      expect(i.key, 'activity:ci:c');
      expect(i.kind, NeedKind.activity);
      expect(i.band, NeedBand.agent, reason: 'robô acenando, sem erro');
    });
  });

  group('SPEC-120: pedidos do modo perguntar', () {
    AutomationRequest request({
      String id = 'p1',
      int events = 1,
      int ttl = 60,
    }) => AutomationRequest(
      id: id,
      workspaceId: 1,
      ruleId: 'ci-falhou-corrigir',
      ruleName: 'CI falhou → corrigir',
      action: AutomationAction.fixCi,
      groupKey: 'pr:219',
      target: const AutomationTarget(
        kind: AutomationTargetKind.pullRequest,
        prNumber: 219,
        specCode: 'SPEC-031',
      ),
      createdAt: ago(20),
      expiresAt: now.add(Duration(minutes: ttl)),
      events: events,
      summaries: const ['CI falhou na SPEC-031'],
    );

    test('entram na faixa 1 com o selo "por regra" e abrem Automações', () {
      final items = build([
        const NeedsMeWorkspace(
          id: 1,
          name: 'calculadora',
        ).copyWithRequests([request()]),
      ]);
      final i = items.single;
      expect(i.kind, NeedKind.automation);
      expect(i.band, NeedBand.agent);
      expect(i.key, 'automation:1:p1');
      expect(i.title, 'CI falhou na SPEC-031 · Corrigir CI?');
      expect(i.ref, 'SPEC-031');
      expect(i.badges.single.label, 'por regra');
      expect(i.stamp, '1');
      expect(i.target.kind, AlertKind.automation);
      expect(i.target.section, AppSection.project);
      expect(needOpenLabel(i), 'Abrir em Automações');
    });

    test('expirado não entra; um evento novo muda o carimbo', () {
      final items = build([
        const NeedsMeWorkspace(id: 1, name: 'calculadora').copyWithRequests([
          request(id: 'velho', ttl: -1),
          request(id: 'p2', events: 3),
        ]),
      ]);
      expect(items.map((i) => i.key), ['automation:1:p2']);
      expect(items.single.stamp, '3');
    });

    test('contam em "Para você" das Atividades e no menu', () {
      final items = build([
        const NeedsMeWorkspace(
          id: 1,
          name: 'calculadora',
        ).copyWithRequests([request()]),
      ]);
      expect(NeedCounts.of(items).ofBand(NeedBand.agent), 1);
      expect(navBadgesOf(items, activeWorkspaceId: 1, forYou: 1), {
        AppSection.home: 1,
        AppSection.activities: 1,
      });
    });
  });

  group('um item por coisa (R5)', () {
    test('a aprovação vista pelo SessionManager e pela Activity é uma só', () {
      final s = spec(1, 'SPEC-121');
      final sess = session('ada', specId: 1, steps: 'R2');
      final a = ask('ada', 'Bash');
      final sessions = SessionManagerState(
        live: {
          'ada': LiveSession(busySince: ago(20), approvals: [a]),
        },
      );
      final activities = buildActivities(
        [
          ActivityWorkspace(
            id: 1,
            name: 'calculadora',
            specs: [s],
            sessions: [sess],
          ),
        ],
        ActivityLive(sessions: sessions),
        now: now,
      );
      expect(activities.where((x) => x.needsYou), hasLength(1));
      final items = build([
        ws1(specs: [s], sessions: [sess]),
      ], NeedsMeLive(sessions: sessions, activities: activities));
      expect(items.map((i) => i.key), ['approval:session:ada:r-ada']);
      expect(items.single.activityId, activities.single.id);
    });

    test('a etapa parada vista pela Activity é o item da etapa', () {
      final s = spec(2, 'SPEC-002');
      final rows = [
        stoppedStep(2, 'R3', report: gate([('testes', false)])),
      ];
      final activities = buildActivities(
        [
          ActivityWorkspace(
            id: 1,
            name: 'calculadora',
            specs: [s],
            stepRows: rows,
          ),
        ],
        const ActivityLive(),
        now: now,
      );
      final items = build([
        ws1(specs: [s], stepRows: rows),
      ], NeedsMeLive(activities: activities));
      expect(items.map((i) => i.key), ['step:2:R3']);
    });

    test('a mesma chave duas vezes: fica a primeira', () {
      final t = AlertTarget(workspaceId: 1, kind: AlertKind.bug);
      NeedItem item(String reason) => NeedItem(
        key: 'bug:1:x',
        kind: NeedKind.bug,
        workspaceId: 1,
        workspaceName: 'w',
        ref: 'bug x',
        title: 't',
        reason: reason,
        since: now,
        target: t,
      );
      expect(dedupNeeds([item('a'), item('b')]).single.reason, 'a');
    });
  });

  group('ordem (R3)', () {
    test('faixas 1→4; dentro da faixa, o mais antigo primeiro', () {
      final s1 = spec(1, 'SPEC-001');
      final s2 = spec(2, 'SPEC-002', stage: SpecStage.review);
      final items = build(
        [
          ws1(
            specs: [s1, s2],
            sessions: [
              session('a', specId: 1),
              session('b', specId: 1),
              session(
                'p',
                specId: 2,
                status: SessionStatus.completed,
                prUrl: 'https://x/pull/7',
              ),
            ],
            bugs: [finding('ffffff')],
            debtSuggestions: [
              link(
                1,
                suggestionState: DebtSuggestionState.pending,
                body: {'titulo': 'x'},
              ),
            ],
          ),
        ],
        NeedsMeLive(
          sessions: SessionManagerState(
            live: {
              'a': LiveSession(approvals: [ask('a', 'Bash', minutesAgo: 2)]),
              'b': LiveSession(approvals: [ask('b', 'Edit', minutesAgo: 9)]),
            },
          ),
          prWatches: {
            'p': PrWatch(
              status: const PrStatus(
                state: 'OPEN',
                reviewDecision: 'CHANGES_REQUESTED',
              ),
              checkedAt: ago(1),
            ),
          },
        ),
      );
      expect(items.map((i) => i.key), [
        'approval:session:b:r-b',
        'approval:session:a:r-a',
        'pr:1:7',
        'bug:1:ffffff',
        'debt:1',
      ]);
      expect(items.map((i) => i.band.number), [1, 1, 2, 3, 4]);
    });

    test('workspaces não mudam a ordem', () {
      final a = ws1(
        id: 1,
        name: 'calculadora',
        bugs: [finding('aaaaaa', minutesAgo: 10)],
      );
      final b = ws1(
        id: 2,
        name: 'e2e118',
        bugs: [finding('bbbbbb', minutesAgo: 50)],
      );
      expect(build([a, b]).map((i) => i.workspaceId), [2, 1]);
    });
  });

  group('crítica grave (D3)', () {
    test('as linhas guardadas viram spec:etapa só quando graves', () {
      expect(
        severeCritiqueSteps([
          critiqueRow(2, 'R3', 'grave'),
          critiqueRow(3, 'R1·2', 'grave'),
          critiqueRow(4, 'R1', 'atencao'),
          critiqueRow(5, 'R1', 'grave', gate: 'plan'),
        ]),
        {'2:R3', '3:R1'},
      );
    });

    test('sobe o gate para o topo da faixa 1, com o selo, sem item novo', () {
      final s1 = spec(1, 'SPEC-121');
      final s2 = spec(2, 'SPEC-002');
      final items = build(
        [
          ws1(
            specs: [s1, s2],
            sessions: [
              session('ada', specId: 1),
              session(
                'g',
                specId: 2,
                status: SessionStatus.completed,
                endedAt: ago(1),
              ),
            ],
            stepRows: [
              stoppedStep(
                2,
                'R3',
                sessionId: 'g',
                report: gate([('testes', false)]),
              ),
            ],
            severeCritiques: {'2:R3'},
          ),
        ],
        NeedsMeLive(
          sessions: SessionManagerState(
            live: {
              'ada': LiveSession(
                approvals: [ask('ada', 'Bash', minutesAgo: 60)],
              ),
            },
          ),
        ),
      );
      expect(items.map((i) => i.key), [
        'step:2:R3',
        'approval:session:ada:r-ada',
      ]);
      final gateItem = items.first;
      expect(gateItem.boosted, isTrue);
      expect(gateItem.badges.first.label, 'crítica grave');
      expect(gateItem.badges.first.tone, NeedBadgeTone.critical);
      expect(items.where((i) => i.specId == 2), hasLength(1));
    });
  });

  group('chave estável (R1)', () {
    test('a mesma fonte dá a mesma chave em outra montagem', () {
      NeedsMeWorkspace w() => ws1(
        specs: [spec(2, 'SPEC-002')],
        stepRows: [stoppedStep(2, 'R3')],
        bugs: [finding('a1b2c3d4')],
      );
      final first = build([w()]).map((i) => i.key).toList();
      final second = build([w()]).map((i) => i.key).toList();
      expect(first, second);
      expect(first, ['step:2:R3', 'bug:1:a1b2c3d4']);
    });

    test('o tipo sai da chave', () {
      expect(NeedKey.kindOf('approval:session:a:r1'), NeedKind.approval);
      expect(NeedKey.kindOf('step:2:R3'), NeedKind.step);
      expect(NeedKey.kindOf('debt:7'), NeedKind.debtSuggestion);
      expect(NeedKey.kindOf('decision:1:DP-03'), NeedKind.decision);
      expect(NeedKey.kindOf('outro:1'), isNull);
      expect(NeedKey.pr(1, null, 's'), 'pr:session:s');
    });

    test('a faixa diz o que se pode adiar e dispensar (R10, R11)', () {
      expect(NeedBand.agent.maxSnooze, const Duration(hours: 1));
      expect(NeedBand.delivery.maxSnooze, isNull);
      expect(NeedBand.agent.dismissible, isFalse);
      expect(NeedBand.delivery.dismissible, isFalse);
      expect(NeedBand.decide.dismissible, isTrue);
      expect(NeedBand.review.dismissible, isTrue);
    });
  });

  group('escopo e contagens (D6, R13)', () {
    final items = build([
      ws1(id: 1, name: 'calculadora', bugs: [finding('aaaaaa')]),
      ws1(
        id: 2,
        name: 'e2e118',
        bugs: [finding('bbbbbb')],
        debtSuggestions: [
          link(
            1,
            suggestionState: DebtSuggestionState.pending,
            body: {'titulo': 'x'},
          ),
        ],
      ),
    ]);

    test('todos os workspaces por padrão; o filtro deixa só um', () {
      expect(filterNeeds(items), hasLength(3));
      expect(filterNeeds(items, workspaceId: 2).map((i) => i.key), [
        'bug:2:bbbbbb',
        'debt:1',
      ]);
      expect(filterNeeds(items, workspaceId: 3), isEmpty);
    });

    test('filtro por faixa e o que T2 esconde', () {
      expect(filterNeeds(items, band: NeedBand.review).single.key, 'debt:1');
      expect(
        filterNeeds(items, hidden: (i) => i.kind == NeedKind.bug).single.key,
        'debt:1',
      );
    });

    test('contagens por faixa e por workspace', () {
      final c = NeedCounts.of(items);
      expect(c.total, 3);
      expect(c.ofBand(NeedBand.decide), 2);
      expect(c.ofBand(NeedBand.review), 1);
      expect(c.ofBand(NeedBand.agent), 0);
      expect(c.ofWorkspace(1), 1);
      expect(c.ofWorkspace(2), 2);
      expect(c, NeedCounts.of(items.reversed));
    });
  });
}

extension on NeedsMeWorkspace {
  NeedsMeWorkspace copyWithRequests(List<AutomationRequest> requests) =>
      NeedsMeWorkspace(id: id, name: name, automationRequests: requests);
}
