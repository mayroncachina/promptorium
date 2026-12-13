import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_actions.dart';
import 'package:promptorium/features/automations/automation_engine.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_schedule.dart';
import 'package:promptorium/features/critique/critique_service.dart';
import 'package:promptorium/features/review/ci_fixer.dart';

// --- fakes ------------------------------------------------------------------------------

class FakeApi implements BugScanApi {
  final started = <BugScanRequest>[];
  int? running;
  final _done = <int, StreamController<BugScanProgress>>{};

  @override
  Future<int> start(Workspace ws, BugScanRequest request) async {
    started.add(request);
    final id = started.length;
    _done[id] = StreamController<BugScanProgress>();
    // Finishes at once: the adapter waits for the end.
    scheduleMicrotask(() => _done[id]!.close());
    return id;
  }

  @override
  Stream<BugScanProgress> progress(int scanId) => _done[scanId]!.stream;

  @override
  int? runningScan(Workspace ws) => running;

  @override
  Future<BugEstimate> estimate(Workspace ws, BugScanRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> stop(int scanId) async {}
}

class FakeStore implements BugStore {
  final findingsOf = <int, List<BugFinding>>{};
  var tokens = 0;
  var state = BugScanState.done;

  @override
  Future<BugScan?> scan(int scanId) async => BugScan(
    id: scanId,
    workspaceId: 1,
    request: const BugScanRequest(
      scope: BugScope.repository(),
      focuses: [BugFocus.logic],
    ),
    state: state,
    tokens: tokens,
    startedAt: DateTime(2026),
    findings: findingsOf[scanId]?.length ?? 0,
    error: state == BugScanState.failed ? 'sem provedor' : null,
  );

  @override
  Future<List<BugFinding>> findings(int scanId) async =>
      findingsOf[scanId] ?? const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeGit implements BugScheduleGit {
  String? headSha = 'h9';
  String? before = 'h1';
  DateTime? askedBefore;

  @override
  Future<String?> head(String path) async => headSha;

  @override
  Future<String?> commitBefore(String path, DateTime at) async {
    askedBefore = at;
    return before;
  }

  @override
  Future<({String? local, String? remote})> defaultBranchHeads(
    String path,
  ) async => (local: headSha, remote: null);

  @override
  Future<bool> isAncestor(String path, String a, String b) async => false;
}

class FakeBell implements AutomationBell {
  final notices = <AutomationNotice>[];

  @override
  Future<void> notify(AutomationNotice notice) async => notices.add(notice);
}

class FakeCritic implements AutomationCritiquePort {
  String? text;
  final asked = <CritiqueRequest>[];
  var tokensEach = 0;
  final failOn = <String>{};

  @override
  Future<AutomationSpecText?> spec(Workspace ws, AutomationTarget t) async =>
      text == null ? null : (id: 7, code: 'SPEC-031', text: text!);

  @override
  Future<int> critique(CritiqueRequest request) async {
    asked.add(request);
    if (failOn.contains(request.itemKey)) {
      throw const CritiqueFailure('provedor fora do ar');
    }
    return tokensEach;
  }
}

class FakeReviewer implements AutomationReviewPort {
  int? spec = 7;
  final running = <int>{};
  final reviewed = <int>[];
  var tokens = 0;
  DateTime? since;

  @override
  Future<int?> reviewableSpec(Workspace ws, AutomationTarget target) async =>
      spec;

  @override
  bool isRunning(int specId) => running.contains(specId);

  var spent = 0;
  var capped = false;
  int? cap;

  @override
  Future<({int spent, bool capped})> review(
    int specId, {
    required int tokenCap,
  }) async {
    reviewed.add(specId);
    cap = tokenCap;
    return (spent: spent, capped: capped);
  }

  @override
  Future<int> tokensSince(int specId, DateTime since) async {
    this.since = since;
    return tokens;
  }
}

class FakeCi implements AutomationCiPort {
  var rec = const CiRecord();
  CiFixPhase? current;
  var blocked = false;
  String? blockReason;
  var flaky = false;
  var fixAccepted = true;
  final fixes = <bool>[];
  final reruns = <bool>[];
  final stopped = <String>[];

  @override
  CiRecord record(String sessionId) => rec;

  @override
  CiFixPhase? phase(String sessionId) => current;

  @override
  bool pushBlocked(String sessionId) => blocked;

  @override
  Future<({String? blockReason, bool flaky})> failure(String sessionId) async =>
      (blockReason: blockReason, flaky: flaky);

  @override
  Future<bool> fix(String sessionId, {required bool auto}) async {
    fixes.add(auto);
    if (fixAccepted) rec = rec.copyWith(sha: 'red1', auto: auto);
    return fixAccepted;
  }

  @override
  Future<void> rerun(String sessionId, {required bool auto}) async {
    reruns.add(auto);
    if (auto) rec = rec.copyWith(rerunSha: 'red1');
  }

  @override
  Future<void> markStopped(String sessionId, String sha) async {
    stopped.add(sha);
    rec = rec.copyWith(stopped: true);
  }

  /// The tokens the fix's turn reports as it runs.
  var turn = <int>[];

  /// The phase once the turn ends (null = the fix's own end).
  CiFixPhase? after = CiFixPhase.running;
  var ledger = 0;
  DateTime? ledgerSince;
  final stops = <String>[];

  @override
  Stream<int> fixTurn(String sessionId) async* {
    current = CiFixPhase.fixing;
    for (final t in turn) {
      yield t;
    }
    if (stops.isEmpty) current = after;
  }

  @override
  Future<void> stopFix(String sessionId, String reason) async {
    stops.add(reason);
    current = CiFixPhase.noCommit;
  }

  @override
  Future<int> fixTokensSince(String sessionId, DateTime since) async {
    ledgerSince = since;
    return ledger;
  }
}

// --- helpers ----------------------------------------------------------------------------

final ws = Workspace(
  id: 1,
  path: '/tmp/loja',
  name: 'loja',
  createdAt: DateTime(2026),
);

AutomationRunRequest request(
  AutomationRule rule,
  AutomationTarget target, {
  List<AutomationOccurrence> occurrences = const [],
  int tokenCap = 60000,
  AutomationRunOrigin origin = AutomationRunOrigin.live,
  Future<void> Function(String link)? started,
}) => AutomationRunRequest(
  workspace: ws,
  rule: rule,
  target: target,
  occurrences: occurrences,
  tokenCap: tokenCap,
  origin: origin,
  started: started,
);

BugFinding finding(BugSeverity s, BugConfidence c) => BugFinding(
  scanId: 1,
  fingerprint: '${s.key}${c.key}',
  title: 't',
  focus: BugFocus.logic,
  file: 'lib/a.dart',
  startLine: 1,
  endLine: 1,
  snippet: '',
  snippetStart: 1,
  whatHappens: '',
  howToReproduce: const [],
  severity: s,
  confidence: c,
  foundAt: DateTime(2026),
);

const prTarget = AutomationTarget(
  kind: AutomationTargetKind.pullRequest,
  sessionId: 's1',
  specCode: 'SPEC-031',
  prNumber: 12,
  to: 'red1',
);

const specTarget = AutomationTarget(
  kind: AutomationTargetKind.spec,
  specId: 7,
  specCode: 'SPEC-031',
);

void main() {
  group('bug finder', () {
    late FakeApi api;
    late FakeStore store;
    late FakeGit git;
    late FakeBell bell;
    late BugFinderAutomationAction action;

    final rule = AutomationRule.create(
      id: 'bugs-apos-merge',
      name: 'Bugs depois do merge',
      event: AutomationEvent.merge,
      action: AutomationAction.bugFinder,
    );

    setUp(() {
      api = FakeApi();
      store = FakeStore();
      git = FakeGit();
      bell = FakeBell();
      action = BugFinderAutomationAction(
        api: api,
        store: store,
        git: git,
        bell: bell,
        focuses: (_) => const [BugFocus.nulls],
        clock: () => DateTime(2026, 12, 7, 9),
      );
    });

    test(
      'merge: só as mudanças do merge, rápida, sem provar, no teto',
      () async {
        store.tokens = 41000;
        final out = await action.run(
          request(
            rule,
            const AutomationTarget(
              kind: AutomationTargetKind.commits,
              from: 'm1',
              to: 'm3',
            ),
            tokenCap: 50000,
          ),
        );
        final r = api.started.single;
        expect(r.scope, const BugScope.since('m1..m3'));
        expect(r.depth, BugScanDepth.quick);
        expect(r.prove, isFalse);
        expect(r.scheduled, isTrue);
        expect(r.tokenCap, 50000);
        expect(r.focuses, [BugFocus.nulls]);
        expect(out.result, AutomationRunResult.ran);
        expect(out.tokens, 41000);
        expect(out.link, AutomationLinks.bugScan(1));
        expect(AutomationLinks.parse(out.link), ('bugs:varredura', '1'));
      },
    );

    test('a varredura diz de qual regra veio assim que começa (R16)', () async {
      final marked = <String>[];
      await action.run(
        request(
          rule,
          const AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: 'm1',
            to: 'm3',
          ),
          started: (link) async => marked.add(link),
        ),
      );
      expect(marked, [AutomationLinks.bugScan(1)]);
    });

    test('profundidade e focos da regra valem sobre os do projeto', () async {
      final custom = rule.copyWith(
        params: const AutomationParams(
          depth: BugScanDepth.standard,
          focuses: [BugFocus.security],
        ),
      );
      await action.run(
        request(
          custom,
          const AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: 'a',
            to: 'b',
          ),
        ),
      );
      expect(api.started.single.depth, BugScanDepth.standard);
      expect(api.started.single.focuses, [BugFocus.security]);
      expect(api.started.single.prove, isFalse);
    });

    test('escopo de tag, de spec e do repositório', () async {
      final tagRule = rule.copyWith(event: AutomationEvent.newTag);
      await action.run(
        request(
          tagRule,
          const AutomationTarget(
            kind: AutomationTargetKind.tag,
            from: 'x',
            to: 'y',
            tag: 'v2',
            previousTag: 'v1',
          ),
        ),
      );
      await action.run(request(rule, specTarget));
      await action.run(
        request(
          rule,
          const AutomationTarget(kind: AutomationTargetKind.commits, to: 'c1'),
        ),
      );
      expect(
        [for (final r in api.started) r.scope],
        [
          const BugScope.since('v1..v2'),
          const BugScope.spec('SPEC-031'),
          const BugScope.repository(),
        ],
      );
    });

    test('horário: desde o commit de uma semana antes do horário', () async {
      final weekly = rule.copyWith(
        event: AutomationEvent.schedule,
        conditions: const AutomationConditions(),
      );
      final slot = DateTime(2026, 12, 7, 9);
      await action.run(
        request(
          weekly,
          AutomationTarget(kind: AutomationTargetKind.slot, slot: slot),
        ),
      );
      expect(git.askedBefore, slot.subtract(const Duration(days: 7)));
      expect(api.started.single.scope, const BugScope.since('h1'));
    });

    test('horário sem mudança: não varre', () async {
      git.before = 'h9';
      final weekly = rule.copyWith(event: AutomationEvent.schedule);
      final out = await action.run(
        request(
          weekly,
          AutomationTarget(
            kind: AutomationTargetKind.slot,
            slot: DateTime(2026, 12, 7, 9),
          ),
        ),
      );
      expect(api.started, isEmpty);
      expect(out.result, AutomationRunResult.ran);
      expect(out.detail, contains('nada mudou'));
    });

    test('sino só com achado grave e confiável', () async {
      store.findingsOf[1] = [
        finding(BugSeverity.high, BugConfidence.medium),
        finding(BugSeverity.medium, BugConfidence.high),
      ];
      await action.run(
        request(
          rule,
          const AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: 'a',
            to: 'b',
          ),
        ),
      );
      expect(bell.notices.single.title, 'Bug grave encontrado');
      expect(bell.notices.single.body, contains('Bugs depois do merge'));
      store.findingsOf[2] = [finding(BugSeverity.critical, BugConfidence.low)];
      await action.run(
        request(
          rule,
          const AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: 'b',
            to: 'c',
          ),
        ),
      );
      expect(bell.notices, hasLength(1));
    });

    test('varredura que falhou vira falha com o motivo', () async {
      store.state = BugScanState.failed;
      final out = await action.run(
        request(
          rule,
          const AutomationTarget(
            kind: AutomationTargetKind.commits,
            from: 'a',
            to: 'b',
          ),
        ),
      );
      expect(out.result, AutomationRunResult.failed);
      expect(out.detail, 'sem provedor');
    });

    test('uma varredura aberta à mão é "já em andamento"', () async {
      expect(await action.inProgress(ws, rule, specTarget), isFalse);
      api.running = 3;
      expect(await action.inProgress(ws, rule, specTarget), isTrue);
    });
  });

  group('crítica', () {
    final rule = AutomationRule.create(
      id: 'critica-nova',
      name: 'Criticar spec nova',
      event: AutomationEvent.specCreated,
      action: AutomationAction.critique,
    );
    const spec = '''
---
id: SPEC-031
---

# Frete

## Decisões

- D1 · Calcular no checkout
- D2 · Cache por CEP

## Perguntas em aberto

- P1 · Onde guardar a tabela? Recomendação: no banco
''';

    test('critica perguntas e decisões no gate specDecisions', () async {
      final critic = FakeCritic()
        ..text = spec
        ..tokensEach = 1000;
      final out = await CritiqueAutomationAction(critic)
          .run(request(rule, specTarget));
      expect([for (final r in critic.asked) r.itemKey], ['P1', 'D1', 'D2']);
      expect(critic.asked.first.gate.key, 'specDecisions');
      expect(critic.asked.first.specId, 7);
      expect(out.result, AutomationRunResult.ran);
      expect(out.tokens, 3000);
      expect(out.link, AutomationLinks.critique(7));
    });

    test('para no teto e guarda o que tem', () async {
      final critic = FakeCritic()
        ..text = spec
        ..tokensEach = 30000;
      final out = await CritiqueAutomationAction(critic)
          .run(request(rule, specTarget, tokenCap: 50000));
      expect(critic.asked, hasLength(2));
      expect(out.tokens, 60000);
      expect(out.detail, contains('parou no teto'));
    });

    test('sem decisões não roda; spec sumida falha', () async {
      final critic = FakeCritic()..text = '# Vazia\n';
      final out = await CritiqueAutomationAction(critic)
          .run(request(rule, specTarget));
      expect(critic.asked, isEmpty);
      expect(out.result, AutomationRunResult.ran);
      final gone = await CritiqueAutomationAction(FakeCritic())
          .run(request(rule, specTarget));
      expect(gone.result, AutomationRunResult.failed);
    });

    test('todas as críticas falharam: falha', () async {
      final critic = FakeCritic()
        ..text = spec
        ..failOn.addAll({'P1', 'D1', 'D2'});
      final out = await CritiqueAutomationAction(critic)
          .run(request(rule, specTarget));
      expect(out.result, AutomationRunResult.failed);
      expect(out.detail, contains('provedor fora do ar'));
    });
  });

  group('revisar de novo', () {
    final rule = AutomationRule.create(
      id: 'revisar',
      name: 'Revisar quando comentarem',
      event: AutomationEvent.prComment,
      action: AutomationAction.review,
    );

    test('roda o revisor da spec e conta os tokens dele', () async {
      final port = FakeReviewer()..tokens = 12000;
      final now = DateTime(2026, 12, 7, 10);
      final out = await ReviewAutomationAction(
        port,
        clock: () => now,
      ).run(request(rule, prTarget));
      expect(port.reviewed, [7]);
      expect(port.since, now);
      // R16: the review says which rule ran it before it runs.
      final marked = <String>[];
      await ReviewAutomationAction(
        FakeReviewer(),
        clock: () => now,
      ).run(request(rule, prTarget, started: (l) async => marked.add(l)));
      expect(marked, [AutomationLinks.review(7)]);
      expect(out.tokens, 12000);
      expect(out.link, AutomationLinks.review(7));
    });

    test('o revisor leva o teto da execução e para nele (R9)', () async {
      final port = FakeReviewer()
        ..spent = 31000
        ..capped = true;
      final out = await ReviewAutomationAction(port)
          .run(request(rule, prTarget, tokenCap: 30000));
      expect(port.cap, 30000);
      // Stopped mid-round the ledger has nothing: what the round counted.
      expect(out.tokens, 31000);
      expect(out.detail, contains('parou no teto'));
    });

    test('revisor já rodando e spec sem worktree', () async {
      final port = FakeReviewer()..running.add(7);
      final action = ReviewAutomationAction(port);
      expect(await action.inProgress(ws, rule, specTarget), isTrue);
      expect(
        (await action.run(request(rule, prTarget))).result,
        AutomationRunResult.alreadyRunning,
      );
      port.spec = null;
      expect(
        (await action.run(request(rule, prTarget))).result,
        AutomationRunResult.failed,
      );
      expect(port.reviewed, isEmpty);
    });
  });

  group('corrigir CI (R6)', () {
    final rule = AutomationRule.create(
      id: 'ci-falhou-corrigir',
      name: 'CI falhou → corrigir',
      event: AutomationEvent.ciFailed,
      action: AutomationAction.fixCi,
      mode: AutomationMode.automatic,
    );

    test('manda o log para a sessão, automática', () async {
      final ci = FakeCi();
      final marked = <String>[];
      final out = await CiFixAutomationAction(ci)
          .run(request(rule, prTarget, started: (l) async => marked.add(l)));
      expect(marked, [AutomationLinks.ci('s1')]);
      expect(ci.fixes, [true]);
      expect(out.result, AutomationRunResult.ran);
      expect(out.link, AutomationLinks.ci('s1'));
    });

    test('espera o turno e conta os tokens da sessão (R9, D3)', () async {
      final ci = FakeCi()
        ..turn = [4000, 12000, 20000]
        ..ledger = 21500;
      final now = DateTime(2026, 12, 13, 2);
      final out = await CiFixAutomationAction(
        ci,
        clock: () => now,
      ).run(request(rule, prTarget, tokenCap: 30000));
      expect(out.result, AutomationRunResult.ran);
      expect(out.tokens, 21500);
      expect(ci.ledgerSince!.isAfter(now), isFalse);
      expect(ci.stops, isEmpty);
      expect(out.detail, contains('CI rodando'));
    });

    test('para a sessão no teto da execução e registra o gasto', () async {
      final ci = FakeCi()
        ..turn = [10000, 25000, 36000, 90000]
        ..ledger = 0;
      final out = await CiFixAutomationAction(ci)
          .run(request(rule, prTarget, tokenCap: 30000));
      expect(ci.stops, hasLength(1));
      expect(ci.stops.single, contains('teto de 30000'));
      // Stopped mid-turn there is no row in the ledger: the live count.
      expect(out.tokens, 36000);
      expect(out.detail, contains('parou no teto'));
      expect(out.link, AutomationLinks.ci('s1'));
    });

    test('a sessão morreu sem terminar a correção: não fica presa', () async {
      final ci = FakeCi()
        ..turn = [5000]
        ..after = CiFixPhase.fixing;
      final out = await CiFixAutomationAction(ci)
          .run(request(rule, prTarget, tokenCap: 30000));
      expect(ci.stops.single, contains('terminou antes'));
      expect(out.tokens, 5000);
    });

    test('uma correção automática por commit vermelho', () async {
      final ci = FakeCi();
      final action = CiFixAutomationAction(ci);
      await action.run(request(rule, prTarget));
      final again = await action.run(request(rule, prTarget));
      expect(ci.fixes, [true]);
      expect(again.result, AutomationRunResult.ignored);
      expect(again.detail, contains('já recebeu uma correção'));
    });

    test('a correção também ficou vermelha: para e não corrige', () async {
      final ci = FakeCi()
        ..rec = const CiRecord(sha: 'red0', auto: true, fixSha: 'red1');
      final action = CiFixAutomationAction(ci);
      final out = await action.run(request(rule, prTarget));
      expect(ci.stopped, ['red1']);
      expect(ci.fixes, isEmpty);
      expect(out.result, AutomationRunResult.ignored);
      expect(out.detail, contains('continua vermelho'));
      // A new red commit (pushed by a person) still waits for the person.
      final next = await action.run(
        request(
          rule,
          const AutomationTarget(
            kind: AutomationTargetKind.pullRequest,
            sessionId: 's1',
            to: 'red2',
          ),
        ),
      );
      expect(next.result, AutomationRunResult.ignored);
      expect(ci.fixes, isEmpty);
    });

    test('"Rodar" do modo perguntar é uma correção à mão', () async {
      final ci = FakeCi()..rec = const CiRecord(stopped: true, auto: true);
      final out = await CiFixAutomationAction(ci)
          .run(request(rule, prTarget, origin: AutomationRunOrigin.requested));
      expect(ci.fixes, [false]);
      expect(out.result, AutomationRunResult.ran);
    });

    test('falha intermitente roda de novo uma vez antes', () async {
      final ci = FakeCi()..flaky = true;
      final action = CiFixAutomationAction(ci);
      await action.run(request(rule, prTarget));
      expect(ci.reruns, [true]);
      expect(ci.fixes, isEmpty);
      await action.run(request(rule, prTarget));
      expect(ci.fixes, [true]);
    });

    test('sem log, sem permissão ou já a caminho', () async {
      final ci = FakeCi()..blockReason = 'nenhum check com log';
      final action = CiFixAutomationAction(ci);
      expect(
        (await action.run(request(rule, prTarget))).detail,
        'nenhum check com log',
      );
      ci
        ..blockReason = null
        ..blocked = true;
      expect(
        (await action.run(request(rule, prTarget))).result,
        AutomationRunResult.failed,
      );
      ci
        ..blocked = false
        ..fixAccepted = false;
      expect(
        (await action.run(request(rule, prTarget))).result,
        AutomationRunResult.alreadyRunning,
      );
      expect(await action.inProgress(ws, rule, prTarget), isFalse);
      ci.current = CiFixPhase.fixing;
      expect(await action.inProgress(ws, rule, prTarget), isTrue);
    });
  });

  group('rodar CI de novo', () {
    final rule = AutomationRule.create(
      id: 'ci-de-novo',
      name: 'CI falhou → rodar de novo',
      event: AutomationEvent.ciFailed,
      action: AutomationAction.rerunCi,
      mode: AutomationMode.automatic,
    );

    test('só os jobs que falharam, uma vez por commit', () async {
      final ci = FakeCi();
      final action = CiRerunAutomationAction(ci);
      final out = await action.run(request(rule, prTarget));
      expect(out.result, AutomationRunResult.ran);
      final again = await action.run(request(rule, prTarget));
      expect(ci.reruns, [true]);
      expect(again.result, AutomationRunResult.ignored);
    });

    test('o erro do gh vira falha', () async {
      final out = await CiRerunAutomationAction(_FailingCi())
          .run(request(rule, prTarget));
      expect(out.result, AutomationRunResult.failed);
      expect(out.detail, 'Nenhum check com log do GitHub Actions');
    });
  });

  group('só avisar', () {
    test('um aviso no sino, sem tokens', () async {
      final bell = FakeBell();
      final rule = AutomationRule.create(
        id: 'avisar-tag',
        name: 'Avisar tag',
        event: AutomationEvent.newTag,
        action: AutomationAction.notify,
      );
      final out = await NotifyAutomationAction(bell).run(
        request(
          rule,
          const AutomationTarget(kind: AutomationTargetKind.tag, tag: 'v2'),
          occurrences: [
            AutomationOccurrence(
              workspaceId: 1,
              event: AutomationEvent.newTag,
              id: 'nova-tag:v2',
              at: DateTime(2026, 12, 7),
              target: const AutomationTarget(
                kind: AutomationTargetKind.tag,
                tag: 'v2',
              ),
              summary: 'tag v2',
            ),
          ],
        ),
      );
      expect(out.tokens, 0);
      expect(bell.notices.single.title, 'tag v2');
      expect(bell.notices.single.body, 'Avisar tag · nova tag');
    });
  });

  group('o runner', () {
    test('cada regra vai para o adaptador da sua ação', () async {
      final bell = FakeBell();
      final runner = AutomationActions([NotifyAutomationAction(bell)]);
      final notify = AutomationRule.create(
        id: 'a',
        name: 'A',
        event: AutomationEvent.merge,
        action: AutomationAction.notify,
      );
      await runner.run(request(notify, specTarget));
      expect(bell.notices, hasLength(1));
      final review = AutomationRule.create(
        id: 'b',
        name: 'B',
        event: AutomationEvent.prComment,
        action: AutomationAction.review,
      );
      final out = await runner.run(request(review, specTarget));
      expect(out.result, AutomationRunResult.failed);
    });
  });
}

class _FailingCi extends FakeCi {
  @override
  Future<void> rerun(String sessionId, {required bool auto}) async =>
      throw const CiFixException('Nenhum check com log do GitHub Actions');
}
