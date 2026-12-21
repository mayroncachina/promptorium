import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/issue_host.dart';
import 'package:promptorium/data/db/app_database.dart';
import 'package:promptorium/features/bugs/bug_actions.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_dismissals.dart';
import 'package:promptorium/features/debts/debt_service.dart';
import 'package:promptorium/features/issues/issue_availability.dart';
import 'package:promptorium/features/specs/spec_file.dart';

import 'fake_bug_store.dart';
import '../../helpers/temp_dir.dart';

void main() {
  late Directory dir;
  late Workspace ws;
  late FakeBugStore store;
  late SearchableIssueHost host;
  late List<({String title, String prompt, String slug, String? base})>
  sessions;
  late List<({String title, String text})> specs;
  late List<DebtDraft> debts;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('bug-actions');
    ws = Workspace(
      id: 1,
      path: dir.path,
      name: 'calculadora',
      createdAt: DateTime(2026, 12, 5),
    );
    store = FakeBugStore()..scansById[7] = testScan();
    host = SearchableIssueHost();
    sessions = [];
    specs = [];
    debts = [];
  });
  tearDown(() => deleteTempDir(dir));

  ProviderContainer container({IssueHostClient? client}) {
    final c = ProviderContainer(
      overrides: [
        issueClientResolverProvider.overrideWithValue(
          (ref, ws) async => (
            client ?? host,
            const IssueAvailability.ok(repo: 'ana-souza/calculadora'),
          ),
        ),
        bugStoreProvider.overrideWithValue(store),
        bugFixSessionStarterProvider.overrideWithValue((
          ws, {
          required title,
          required prompt,
          required slug,
          baseBranch,
        }) async {
          sessions.add((
            title: title,
            prompt: prompt,
            slug: slug,
            base: baseBranch,
          ));
          return 'sessao-1';
        }),
        bugSpecWriterProvider.overrideWithValue((ws, title, render) async {
          specs.add((title: title, text: render('SPEC-118')));
          return 'SPEC-118';
        }),
        bugDebtWriterProvider.overrideWithValue((ws, draft) async {
          debts.add(draft);
          return 'DT-9';
        }),
        bugBaseBranchProvider.overrideWithValue((ws) async => 'main'),
        bugUserProvider.overrideWithValue((ws) async => 'Ana'),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  BugActions actions(ProviderContainer c) => c.read(bugActionsProvider);

  test('createIssues: cria uma por achado com labels-bug do config, '
      'gravidade e bug-finder; garante as labels; liga no banco', () async {
    File('${dir.path}/.promptorium/config.yml')
      ..createSync(recursive: true)
      ..writeAsStringSync('issues:\n  labels-bug: [bug, defeito]\n');
    final a = testFinding(id: 1, fingerprint: 'aaaa000000000000');
    final b = testFinding(
      id: 2,
      fingerprint: 'bbbb000000000000',
      title: 'Timer sobrevive ao dispose',
      severity: BugSeverity.high,
    );
    final c = container();
    final out = await actions(c)
        .createIssues(ws, BugIssueRequest(findings: [a, b], assignToMe: true));
    expect(out, {1: 474, 2: 475});
    expect(host.created[474]!.title, startsWith('[bug] Dois cliques'));
    expect(host.created[474]!.labels, [
      'bug',
      'defeito',
      'crítico',
      'bug-finder',
    ]);
    expect(host.created[475]!.labels, ['bug', 'defeito', 'alto', 'bug-finder']);
    expect(host.created[474]!.milestone, isNull, reason: 'sem milestone');
    expect(
      host.created[474]!.body,
      contains(bugIssueMarker('aaaa000000000000')),
    );
    expect(host.created[474]!.body, contains('fixado no SHA 8f6e0d0'));
    expect(host.ensuredLabels.toSet(), {
      'bug',
      'defeito',
      'crítico',
      'bug-finder',
      'alto',
    });
    expect(host.assigned, ['@me', '@me']);
    expect(host.markerSearches, [
      bugIssueSearchKey('aaaa000000000000'),
      bugIssueSearchKey('bbbb000000000000'),
    ]);
    expect(store.byId[1]!.state, BugFindingState.withIssue);
    expect(store.byId[1]!.issue, 474);
    expect(store.byId[2]!.issue, 475);
  });

  test(
    'sem config: labels-bug padrão [bug]; sem a caixa, sem atribuir',
    () async {
      final c = container();
      await actions(c)
          .createIssues(ws, BugIssueRequest(findings: [testFinding()]));
      expect(host.created.values.single.labels, [
        'bug',
        'crítico',
        'bug-finder',
      ]);
      expect(host.assigned, [null]);
    },
  );

  test('marcador já existe numa issue: liga, não cria outra (R15)', () async {
    host.created[455] = (
      title: '[bug] antigo',
      body: 'corpo\n${bugIssueMarker('3f9a1c0d5e6b7a81')}',
      labels: const [],
      milestone: null,
    );
    final c = container();
    final out = await actions(c)
        .createIssues(ws, BugIssueRequest(findings: [testFinding()]));
    expect(out, {1: 455});
    expect(host.createCalls, 0);
    expect(host.ensuredLabels, isEmpty);
    expect(store.byId[1]!.state, BugFindingState.withIssue);
    expect(store.byId[1]!.issue, 455);
  });

  test('comentar na #N em vez de criar (R15)', () async {
    final c = container();
    final out = await actions(c).createIssues(
      ws,
      BugIssueRequest(findings: [testFinding()], commentOn: 455),
    );
    expect(out, {1: 455});
    expect(host.createCalls, 0);
    expect(host.comments.single.$1, 455);
    expect(host.comments.single.$2, contains('### [bug] Dois cliques'));
    expect(host.comments.single.$2, contains('#L141-L144'));
    expect(store.byId[1]!.issue, 455);
  });

  test('uma com todos: uma issue, todas as seções e marcadores; os que já '
      'têm marcador só são ligados', () async {
    host.created[400] = (
      title: '[bug] antigo',
      body: bugIssueMarker('cccc000000000000'),
      labels: const [],
      milestone: null,
    );
    final fs = [
      testFinding(id: 1, fingerprint: 'aaaa000000000000'),
      testFinding(
        id: 2,
        fingerprint: 'bbbb000000000000',
        title: 'Timer sobrevive',
        severity: BugSeverity.low,
      ),
      testFinding(id: 3, fingerprint: 'cccc000000000000', title: 'Já tem'),
    ];
    final c = container();
    final out = await actions(c).createIssues(
      ws,
      BugIssueRequest(findings: fs, grouped: true, includeProof: false),
    );
    expect(out, {3: 400, 1: 474, 2: 474});
    expect(host.createCalls, 1);
    final issue = host.created[474]!;
    expect(
      issue.title,
      '[bug] 2 bugs achados pelo bug finder em lib/features/issues/',
    );
    expect(issue.labels, ['bug', 'crítico', 'bug-finder']);
    expect(issue.body, contains(bugIssueMarker('aaaa000000000000')));
    expect(issue.body, contains(bugIssueMarker('bbbb000000000000')));
    expect(issue.body, isNot(contains(bugIssueMarker('cccc000000000000'))));
    expect(issue.body, isNot(contains('Teste que prova')));
  });

  test('similarIssues: acha pelo título, ignora a do mesmo marcador e as '
      'diferentes', () async {
    host.open = [
      const GhIssue(number: 455, title: 'Erro do glab mostra glab não logado'),
      GhIssue(
        number: 460,
        title: 'Qualquer falha glab logado',
        body: 'x ${bugIssueMarker('bbbb000000000000')}',
      ),
      const GhIssue(number: 461, title: 'Cor do botão'),
    ];
    final glab = testFinding(
      id: 2,
      fingerprint: 'bbbb000000000000',
      title: 'Qualquer falha do glab vira "glab não está logado"',
    );
    final other = testFinding(id: 3, title: 'Timer do debounce sobrevive');
    final linked = testFinding(id: 4, issue: 470);
    final c = container();
    final out = await actions(c).similarIssues(ws, [glab, other, linked]);
    expect(out.keys, [2]);
    expect(out[2]!.number, 455);
    expect(host.searches.first, 'qualquer falha glab');
  });

  test('fixNow: worktree fix/bug-<fp curto> a partir da branch padrão, '
      'prompt com achado, correção e teste; achado corrigindo (R17)', () async {
    final f = testFinding();
    final c = container();
    final id = await actions(c).fixNow(ws, f);
    expect(id, 'sessao-1');
    final s = sessions.single;
    expect(s.slug, 'bug-3f9a1c0d');
    expect(bugFixBranch(f.fingerprint), 'fix/bug-3f9a1c0d');
    expect(s.base, 'main');
    expect(s.title, startsWith('Corrigir: Dois cliques'));
    expect(s.prompt, contains('fix/bug-3f9a1c0d'));
    expect(s.prompt, contains('## Dois cliques em "Criar issue"'));
    expect(
      s.prompt,
      contains('`lib/features/issues/issue_new_spec.dart:141-144`'),
    );
    expect(s.prompt, contains('### O que acontece'));
    expect(s.prompt, contains('1. Nova spec no modo perguntar'));
    expect(s.prompt, contains('### Correção sugerida\n\n```diff'));
    expect(s.prompt, contains('### Teste que prova'));
    expect(s.prompt, contains('issue_new_spec_race_test.dart'));
    expect(s.prompt, contains('falha hoje e passa com a correção'));
    expect(store.byId[1]!.state, BugFindingState.fixing);
    expect(store.byId[1]!.sessionId, 'sessao-1');

    // Again while fixing: the same session, no second worktree.
    expect(await actions(c).fixNow(ws, store.byId[1]!), 'sessao-1');
    expect(sessions, hasLength(1));
  });

  test('toSpec: spec tipo correcao, um requisito por achado (R19)', () async {
    final fs = [
      testFinding(
        id: 2,
        fingerprint: 'bbbb000000000000',
        title: 'Timer sobrevive',
        severity: BugSeverity.medium,
        startLine: 88,
        endLine: 88,
        suggestedFix: null,
      ),
      testFinding(id: 1),
    ];
    final c = container();
    final code = await actions(c).toSpec(ws, fs);
    expect(code, 'SPEC-118');
    final s = specs.single;
    expect(s.title, 'Corrigir 2 bugs achados pelo bug finder');
    final doc = SpecDocument.parse(s.text);
    expect(doc.frontmatter['tipo'], 'correcao');
    expect(doc.frontmatter['id'], 'SPEC-118');
    final reqs = doc.requirements;
    expect(reqs.map((r) => r.id), ['R1', 'R2']);
    expect(reqs[0].text, startsWith('**Dois cliques em "Criar issue"'));
    expect(
      reqs[0].text,
      contains('`lib/features/issues/issue_new_spec.dart:141-144`, crítico'),
    );
    expect(reqs[0].text, contains('A trava olha o estado'));
    expect(reqs[1].text, contains('issue_new_spec.dart:88`, médio'));
    expect(s.text, contains('  - Correção sugerida:'));
    expect(s.text, contains('    ```diff'));
    expect(s.text, contains('varredura de `lib/features/issues/` em 05/12'));
    expect(
      () => actions(c).toSpec(ws, const []),
      throwsA(isA<BugActionException>()),
    );
  });

  test('toDebt: rascunho preenchido com título, onde, motivo e origem '
      '(R18)', () async {
    final c = container();
    await actions(c).toDebt(ws, testFinding());
    final d = debts.single;
    expect(d.title, 'Dois cliques em "Criar issue" criam duas issues');
    expect(
      d.where,
      '`lib/features/issues/issue_new_spec.dart:141-144`, '
      '`IssueCreationController.start`',
    );
    expect(d.reason, contains('A trava olha o estado'));
    expect(d.reason, contains('gravidade crítico'));
    expect(d.origin, 'bug finder, fp 3f9a1c0d');
  });

  test('dismiss grava no yml e marca descartado; undismiss tira e volta '
      '(R20)', () async {
    final c = container();
    final f = testFinding();
    await actions(c).dismiss(ws, f, BugDismissReason.alreadyKnown);
    final entries = await BugDismissalsFile().entries(dir.path);
    expect(entries.single.fingerprint, '3f9a1c0d5e6b7a81');
    expect(entries.single.reason, 'ja-sabia');
    expect(entries.single.by, 'Ana');
    expect(store.byId[1]!.state, BugFindingState.dismissed);
    expect(store.byId[1]!.dismissReason, BugDismissReason.alreadyKnown);

    await actions(c).undismiss(ws, store.byId[1]!);
    expect(await BugDismissalsFile().fingerprints(dir.path), isEmpty);
    expect(store.byId[1]!.state, BugFindingState.open);
    expect(store.byId[1]!.dismissReason, isNull);

    final withIssue = testFinding(id: 5, issue: 480);
    await actions(c).dismiss(ws, withIssue, BugDismissReason.notWorth);
    await actions(c).undismiss(ws, store.byId[5]!);
    expect(store.byId[5]!.state, BugFindingState.withIssue);
  });

  test('sem hospedagem: createIssues explica o motivo', () async {
    final c = ProviderContainer(
      overrides: [
        issueClientResolverProvider.overrideWithValue(
          (ref, ws) async => (
            null,
            const IssueAvailability.unavailable(
              IssueProblem.noRemote,
              'O repositório não tem remote.',
            ),
          ),
        ),
        bugStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(c.dispose);
    expect(
      () => c
          .read(bugActionsProvider)
          .createIssues(ws, BugIssueRequest(findings: [testFinding()])),
      throwsA(
        isA<BugActionException>().having(
          (e) => e.message,
          'message',
          'O repositório não tem remote.',
        ),
      ),
    );
  });
}
