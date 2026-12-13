import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/widgets/bug_finding_detail.dart';
import 'package:promptorium/features/bugs/widgets/bug_issues_dialog.dart';
import 'package:promptorium/features/bugs/widgets/bug_scan_form.dart'
    show bugAgentModelLabel;
import 'package:promptorium/features/bugs/widgets/bugs_tab.dart';
import 'package:promptorium/features/settings/settings_sections.dart';
import 'package:promptorium/ui/shell/navigation.dart';

import 'bug_fakes.dart';

/// SPEC-117 T3: the screens of the bug finder (R1, R9, R11–R13) with fakes
/// of the contract.
void main() {
  test('o modelo e o esforço mostrados são os de Configurações (M9)', () {
    expect(bugAgentModelLabel(const {}, 'claude'), 'opus · esforço alto');
    expect(
      bugAgentModelLabel(const {
        'claude.model.bugFinder': 'haiku',
        'claude.effort.bugFinder': 'low',
      }, 'claude'),
      'haiku · esforço baixo',
    );
    expect(
      bugAgentModelLabel(const {}, 'codex'),
      'modelo padrão · esforço padrão',
    );
  });

  Finder key(String k) => find.byKey(ValueKey(k));

  BugHarness withFindings() => BugHarness(
    store: FakeStore(
      scans: [
        mockScan(),
        mockScan(id: 3, scope: const BugScope.repository(), findings: 19),
      ],
      findings: {7: mockFindings(), 3: const []},
    ),
  );

  group('form (screen 1)', () {
    testWidgets('no scan yet: the form with the estimate; a folder scope '
        'shows its size and "Procurar bugs" starts the scan', (tester) async {
      final h = BugHarness();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      expect(key('bug-scan-form'), findsOneWidget);
      expect(key('bug-form-side'), findsOneWidget);
      expect(find.text('Como ele trabalha'.toUpperCase()), findsOneWidget);
      expect(
        tester.widget<Text>(key('bug-estimate')).data,
        'estimativa: ~7 min · ~210 mil tokens · Uso 5h vai para ~41%',
      );

      await tester.tap(key('bug-scope-pasta'));
      await tester.pump();
      expect(find.text('Escolha a pasta.'), findsOneWidget);
      await tester.enterText(key('bug-scope-folder'), 'lib/features/issues/');
      await tester.pump(const Duration(milliseconds: 500));
      await settle(tester);
      expect(find.text('38 arquivos · 6.140 linhas'), findsOneWidget);

      // Performance is off by default (R3); turning it on goes in.
      await tester.tap(key('bug-focus-desempenho'));
      await tester.tap(key('bug-depth-profunda'));
      await tester.pump();
      expect(
        tester.widget<Text>(key('bug-depth-hint')).data,
        startsWith('profunda:'),
      );
      await tester.tap(key('bug-scan-start'));
      await settle(tester);
      final r = h.api.requests.single;
      expect(r.scope, const BugScope.folder('lib/features/issues/'));
      expect(r.focuses, BugFocus.values);
      expect(r.depth, BugScanDepth.deep);
      expect(r.prove, isTrue);
      expect(r.tokenCap, defaultBugTokenCap);
      expect(key('bug-scan-progress'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('R7: without a test command "Provar" is off and says why', (
      tester,
    ) async {
      final h = BugHarness(prover: FakeProver(ok: false));
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      final box = tester.widget<Checkbox>(key('bug-prove'));
      expect(box.value, isFalse);
      expect(box.onChanged, isNull);
      expect(
        find.textContaining('sem comando de teste', findRichText: true),
        findsOneWidget,
      );
      await tester.enterText(key('bug-token-cap'), '120');
      await tester.pump();
      await tester.tap(key('bug-scan-start'));
      await settle(tester);
      expect(h.api.requests.single.prove, isFalse);
      expect(h.api.requests.single.tokenCap, 120000);
    });

    testWidgets('E2E da T6: o link do agente abre Modelo e consumo, onde '
        'fica a linha "Bug finder"', (tester) async {
      final h = BugHarness();
      final c = await h.pump(tester, BugsTab(workspace: testWorkspace));
      expect(
        find.text('trocar em Configurações › Modelo e consumo'),
        findsOneWidget,
      );
      await tester.tap(key('bug-agent-providers'));
      await tester.pump();
      expect(
        c.read(selectedSettingsSectionProvider),
        SettingsSection.consumption,
      );
      expect(c.read(navigationProvider), AppSection.settings);
    });

    testWidgets('no focus marked: no start', (tester) async {
      final h = BugHarness();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      for (final f in BugFocus.defaults) {
        await tester.tap(key('bug-focus-${f.key}'));
      }
      await tester.pump();
      expect(find.text('Marque ao menos um foco.'), findsOneWidget);
      await tester.tap(key('bug-scan-start'));
      await settle(tester);
      expect(h.api.requests, isEmpty);
    });
  });

  group('progress (screen 2)', () {
    BugScanProgress progress({BugScanState state = BugScanState.running}) =>
        BugScanProgress(
          scanId: 9,
          stage: BugScanStage.hunt,
          fraction: .58,
          focus: BugFocus.swallowedErrors,
          focusIndex: 2,
          focusCount: 6,
          remaining: const Duration(minutes: 3),
          tokens: 84000,
          state: state,
          activity: const [
            'Read lib/core/git/glab_cli.dart',
            'Grep "catch (_)" lib/features/issues',
          ],
          suspicions: const [
            BugSuspicion(
              title: 'Dois cliques em "Criar issue" criam duas issues',
              focus: BugFocus.concurrency,
              file: 'lib/features/issues/issue_new_spec.dart',
              line: 142,
            ),
            BugSuspicion(
              title: 'firstWhere sem orElse em lista de labels',
              focus: BugFocus.nulls,
              file: 'lib/features/issues/issue_body.dart',
              line: 88,
              refutedBecause: 'o chamador já filtra',
            ),
          ],
        );

    testWidgets('R9: stages, struck refuted suspicion, activity, Parar; the '
        'end shows the findings', (tester) async {
      final api = FakeScanApi()
        ..running = 9
        ..initial = progress();
      final h = BugHarness(
        api: api,
        store: FakeStore(
          scans: [mockScan(id: 9, state: BugScanState.running)],
          findings: {9: mockFindings()},
        ),
      );
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      expect(key('bug-scan-progress'), findsOneWidget);
      expect(find.text('58%'), findsOneWidget);
      expect(find.text('Caçar · Erros engolidos'), findsOneWidget);
      expect(find.text('foco 3 de 6'), findsOneWidget);
      expect(find.text('começa quando a caça termina'), findsOneWidget);
      expect(
        find.text('● Erros engolidos · lendo glab_cli.dart…'),
        findsOneWidget,
      );
      expect(find.text('✓ Concorrência e async · 1 suspeita'), findsOneWidget);
      expect(find.text('SUSPEITAS ATÉ AGORA · 2'), findsOneWidget);
      expect(key('bug-suspicion-1-refuted'), findsOneWidget);
      final struck = tester.widget<Text>(
        find.text('firstWhere sem orElse em lista de labels'),
      );
      expect(struck.style!.decoration, TextDecoration.lineThrough);
      expect(find.text('84 mil tokens · opus'), findsOneWidget);
      expect(key('bug-progress-leave'), findsOneWidget);

      await tester.tap(key('bug-scan-stop'));
      await settle(tester);
      expect(api.stopped, [9]);

      api.running = null;
      api.progressController.add(progress(state: BugScanState.stopped));
      await settle(tester);
      expect(key('bug-findings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('findings (screen 3)', () {
    testWidgets('R11: rows, filters, dimmed low confidence, issue badge and '
        'the selection bar', (tester) async {
      final h = withFindings();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      expect(key('bug-findings'), findsOneWidget);
      expect(
        find.text('7 achados em lib/features/issues/', findRichText: true),
        findsOneWidget,
      );
      // The dismissed one is out of "Todos".
      expect(key('bug-finding-8'), findsNothing);
      for (var i = 1; i <= 7; i++) {
        expect(key('bug-finding-$i'), findsOneWidget);
      }
      expect(key('bug-dimmed-7'), findsOneWidget);
      expect(key('bug-dimmed-1'), findsNothing);
      expect(key('bug-issue-badge-4'), findsOneWidget);
      expect(find.text('#482 · aberta'), findsOneWidget);
      expect(key('bug-proved-1'), findsOneWidget);
      // R13 states.
      expect(key('bug-not-found-6'), findsOneWidget);
      expect(key('bug-fixing-5'), findsOneWidget);
      // Side summary.
      expect(find.text('4 suspeitas derrubadas'), findsOneWidget);
      expect(key('bug-summary-issues'), findsOneWidget);
      // History: the other scan.
      expect(key('bug-history-3'), findsOneWidget);

      await tester.tap(key('bug-filter-critico'));
      await tester.pump();
      expect(key('bug-finding-1'), findsOneWidget);
      expect(key('bug-finding-2'), findsNothing);
      await tester.tap(key('bug-filter-all'));
      await tester.pump();

      for (final i in [1, 2, 3]) {
        await tester.tap(key('bug-select-$i'));
      }
      await tester.pump();
      expect(find.text('3 selecionados'), findsOneWidget);
      expect(find.text('os três provados por teste'), findsOneWidget);
      expect(find.text('Criar 3 issues'), findsOneWidget);

      await tester.ensureVisible(key('bug-selection-spec'));
      await tester.tap(key('bug-selection-spec'));
      await settle(tester);
      expect(h.actions.calls, ['spec:1,2,3']);
      expect(find.text('SPEC-118 criada com 3 requisitos.'), findsOneWidget);
      expect(key('bug-selection-bar'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('R13/R20: Descartados shows the dismissed one with "Desfazer '
        'descarte"; the selection bar dismisses with a reason', (tester) async {
      final h = withFindings();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(key('bug-filter-dismissed'));
      await tester.pump();
      expect(key('bug-finding-8'), findsOneWidget);
      expect(key('bug-finding-1'), findsNothing);
      await tester.tap(key('bug-undismiss-8'));
      await settle(tester);
      expect(h.actions.calls, ['undismiss:8']);

      await tester.tap(key('bug-filter-dismissed'));
      await tester.pump();
      await tester.tap(key('bug-select-7'));
      await tester.pump();
      await tester.ensureVisible(find.text('Descartar'));
      await tester.tap(find.text('Descartar'));
      await settle(tester);
      await tester.tap(key('bug-dismiss-nao-vale'));
      await settle(tester);
      expect(h.actions.dismissed, [(7, BugDismissReason.notWorth)]);
    });

    testWidgets('"Ver por quê" lists the refuted with the reason', (
      tester,
    ) async {
      final h = withFindings();
      h.store.refutedList = const [
        BugSuspicion(
          title: 'firstWhere sem orElse em lista de labels',
          focus: BugFocus.nulls,
          file: 'lib/features/issues/issue_body.dart',
          line: 88,
          refutedBecause: 'a lista nunca chega vazia: o chamador já filtra',
        ),
      ];
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(key('bug-refuted-why'));
      await settle(tester);
      expect(key('bug-refuted-dialog'), findsOneWidget);
      expect(
        find.text('Por quê: a lista nunca chega vazia: o chamador já filtra'),
        findsOneWidget,
      );
    });

    testWidgets('an action that throws shows the reason', (tester) async {
      final h = withFindings();
      h.actions.error = Exception('sem rede');
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(key('bug-select-1'));
      await tester.pump();
      await tester.ensureVisible(key('bug-selection-spec'));
      await tester.tap(key('bug-selection-spec'));
      await settle(tester);
      expect(find.text('Não deu para criar a spec: sem rede'), findsOneWidget);
    });

    testWidgets('E2E da T6: "Virar débito" abre um formulário preenchido '
        'por achado (R18); cancelar um para', (tester) async {
      final h = withFindings();
      h.debtFormResult = (f) => f.id == 2 ? null : 'DT-0${f.id}';
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      for (final id in [1, 2, 3]) {
        await tester.tap(key('bug-select-$id'));
        await tester.pump();
      }
      await tester.ensureVisible(key('bug-selection-debt'));
      await tester.tap(key('bug-selection-debt'));
      await settle(tester);
      expect(h.debtForms, [1, 2]);
      expect(h.actions.calls, isEmpty);
      expect(find.text('DT-01 registrado.'), findsOneWidget);
    });
  });

  testWidgets('E2E da T6: abrir a aba confere as issues dos achados (R16), '
      'sem depender do Quadro', (tester) async {
    final h = withFindings();
    await h.pump(tester, BugsTab(workspace: testWorkspace));
    expect(h.issueChecks, [testWorkspace.id]);
  });

  testWidgets('E2E da T6: na rápida o painel não fala de uma conferência '
      'que não houve (R4)', (tester) async {
    final quick = BugScan(
      id: 7,
      workspaceId: 1,
      request: const BugScanRequest(
        scope: BugScope.folder('pedidos/'),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
      ),
      state: BugScanState.done,
      startedAt: DateTime(2026, 12, 6, 2, 31),
      finishedAt: DateTime(2026, 12, 6, 2, 32),
      findings: 7,
    );
    final h = BugHarness(
      store: FakeStore(scans: [quick], findings: {7: mockFindings()}),
    );
    await h.pump(tester, BugsTab(workspace: testWorkspace));
    expect(
      find.textContaining(
        'A profundidade rápida não confere',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('A conferência não derrubou', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('E2E da T6: a varredura que parou no teto mostra as suspeitas '
      'não conferidas (R8)', (tester) async {
    final capped = BugScan(
      id: 8,
      workspaceId: 1,
      request: const BugScanRequest(
        scope: BugScope.folder('pedidos/'),
        focuses: [BugFocus.logic],
        tokenCap: 120000,
      ),
      state: BugScanState.capped,
      startedAt: DateTime(2026, 12, 6, 2, 43),
      finishedAt: DateTime(2026, 12, 6, 2, 45),
      tokens: 120477,
    );
    final store = FakeStore(scans: [capped], findings: {8: const []})
      ..unverifiedList = const [
        BugSuspicion(
          title: 'item_mais_caro dá IndexError com lista vazia',
          focus: BugFocus.nulls,
          file: 'pedidos/estoque.py',
          line: 9,
        ),
      ];
    final h = BugHarness(store: store);
    await h.pump(tester, BugsTab(workspace: testWorkspace));
    expect(find.byKey(const ValueKey('bug-unverified')), findsOneWidget);
    expect(find.text('Não conferidas · 1'), findsOneWidget);
    expect(
      find.text('item_mais_caro dá IndexError com lista vazia'),
      findsOneWidget,
    );
  });

  group('detail (screen 4)', () {
    testWidgets('E2E da T6: o aviso "Abrir sessão" some sozinho e não '
        'segura os avisos seguintes', (tester) async {
      final h = withFindings();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(
        find.text('Dois cliques em "Criar issue" criam duas issues'),
      );
      await settle(tester);
      await tester.tap(key('bug-detail-fix-now'));
      await settle(tester);
      expect(find.text('Abrir sessão'), findsOneWidget);
      await tester.tap(key('bug-detail-debt'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(find.text('Abrir sessão'), findsNothing);
      expect(find.text('DT-01 registrado.'), findsOneWidget);
    });

    testWidgets('R12: snippet with the lines highlighted, fix, proof and the '
        'actions', (tester) async {
      final h = withFindings();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(
        find.text('Dois cliques em "Criar issue" criam duas issues'),
      );
      await settle(tester);
      expect(key('bug-detail'), findsOneWidget);
      expect(find.text('1 de 7'), findsOneWidget);
      expect(
        find.text('lib/features/issues/issue_new_spec.dart:142'),
        findsOneWidget,
      );
      expect(find.text('✓ teste falha hoje'), findsOneWidget);
      for (final n in [142, 143, 144]) {
        expect(key('bug-snippet-hit-$n'), findsOneWidget);
      }
      expect(key('bug-snippet-line-141'), findsOneWidget);
      expect(key('bug-snippet-line-145'), findsOneWidget);
      expect(key('bug-detail-fix'), findsOneWidget);
      expect(key('bug-detail-proof'), findsOneWidget);
      expect(
        find.textContaining('O conferente tentou derrubar'),
        findsOneWidget,
      );

      await tester.tap(key('bug-detail-fix-now'));
      await settle(tester);
      await tester.tap(key('bug-detail-debt'));
      await settle(tester);
      // R18 (E2E da T6): the prefilled form opens; nothing written behind.
      expect(h.actions.calls, ['fix:1']);
      expect(h.debtForms, [1]);
      expect(find.text('Abrir sessão'), findsOneWidget);

      await tester.tap(find.text('Descartar ▾'));
      await settle(tester);
      expect(find.text('Falso positivo'), findsOneWidget);
      expect(find.text('Não vale a pena'), findsOneWidget);
      expect(find.text('Já sabia'), findsOneWidget);
      await tester.tap(find.text('Já sabia'));
      await settle(tester);
      expect(h.actions.dismissed, [(1, BugDismissReason.alreadyKnown)]);

      await tester.tap(key('bug-detail-next'));
      await settle(tester);
      expect(find.text('2 de 7'), findsOneWidget);
      await tester.tap(key('bug-detail-back'));
      await settle(tester);
      expect(key('bug-findings'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a finding with an issue has the badge and no "Criar issue"', (
      tester,
    ) async {
      final h = withFindings();
      await h.pump(tester, BugsTab(workspace: testWorkspace));
      await tester.tap(
        find.text('firstWhere sem orElse quebra com o filtro vazio'),
      );
      await settle(tester);
      expect(key('bug-issue-badge-4'), findsOneWidget);
      expect(key('bug-detail-issue'), findsNothing);
    });
  });

  group('proof line', () {
    test('E2E da T6: "falha hoje" mostra o erro do teste antes da correção, '
        'não a última linha da saída ("OK" do depois)', () {
      const out = '''Antes da correção (falhou):
…
  File "/tmp/w/tests/test_x.py", line 36, in test_dois
    self.assertEqual(gateway.chamadas, 1)
AssertionError: 2 != 1

----------------------------------------------------------------------
Ran 2 tests in 0.074s

FAILED (failures=1)

Depois da correção (passou):
..
----------------------------------------------------------------------
Ran 2 tests in 0.064s

OK''';
      expect(bugProofFailureLine(out), 'AssertionError: 2 != 1');
      expect(
        bugProofFailureLine(
          'Antes da correção (falhou):\nRan 1 test\n\nFAILED (failures=1)\n\n'
          'A correção sugerida não se aplica: patch failed',
        ),
        'FAILED (failures=1)',
      );
      expect(
        bugProofFailureLine('create chamado 2 vezes'),
        'create chamado 2 vezes',
      );
      expect(bugProofFailureLine(null), isNull);
      expect(bugProofFailureLine('  '), isNull);
    });
  });

  group('issues dialog (screen 5)', () {
    Future<void> open(WidgetTester tester, BugHarness h) async {
      await h.pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showBugIssuesDialog(
              context,
              workspace: testWorkspace,
              findings: mockFindings().take(3).toList(),
            ),
            child: const Text('abrir'),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await settle(tester);
    }

    testWidgets('R14/R15: a preview per finding, the similar warning, '
        '"Comentar na #N" and the creation', (tester) async {
      final h = BugHarness()
        ..actions.similar = {
          2: (number: 455, title: 'Erro do glab mostra login'),
        };
      await open(tester, h);
      expect(key('bug-issues-dialog'), findsOneWidget);
      expect(
        find.text('mayroncachina/promptorium', findRichText: true),
        findsNothing,
      ); // inside a rich text with "em … · GitHub"
      expect(key('bug-issues-repo'), findsOneWidget);
      for (final i in [1, 2, 3]) {
        expect(key('bug-issue-preview-$i'), findsOneWidget);
      }
      expect(
        find.text('[bug] Dois cliques em "Criar issue" criam duas issues'),
        findsOneWidget,
      );
      expect(find.text('bug-finder'), findsNWidgets(3));
      expect(find.text('sem milestone'), findsNWidgets(3));
      expect(key('bug-issue-similar-2'), findsOneWidget);
      expect(key('bug-issue-similar-1'), findsNothing);
      expect(find.text('Criar 3 issues'), findsNWidgets(2));

      await tester.tap(key('bug-issue-comment-2'));
      await tester.pump();
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: key('bug-issues-create'),
                matching: find.byType(Text),
              ),
            )
            .data,
        'Criar 2 issues',
      );
      await tester.tap(key('bug-issues-assign'));
      await tester.tap(key('bug-issues-create'));
      await settle(tester);
      expect(h.actions.issueRequests, hasLength(2));
      final comment = h.actions.issueRequests.first;
      expect(comment.commentOn, 455);
      expect(comment.findings.single.id, 2);
      final create = h.actions.issueRequests.last;
      expect(create.findings.map((f) => f.id), [1, 3]);
      expect(create.grouped, isFalse);
      expect(create.assignToMe, isTrue);
      expect(create.includeFix && create.includeProof, isTrue);
      expect(key('bug-issues-dialog'), findsNothing);
    });

    testWidgets('"Uma issue com os 3" creates one grouped issue', (
      tester,
    ) async {
      final h = BugHarness(store: FakeStore(scans: [mockScan()]));
      await open(tester, h);
      await tester.tap(key('bug-issues-group-one'));
      await settle(tester);
      expect(key('bug-issue-preview-grouped'), findsOneWidget);
      // E2E da T6: the title follows the button and the preview shows the
      // title the issue gets.
      expect(find.text('Criar 1 issue'), findsNWidgets(2));
      expect(find.text('Criar 3 issues'), findsNothing);
      expect(
        find.text(
          '[bug] 3 bugs achados pelo bug finder em '
          'lib/features/issues/',
        ),
        findsOneWidget,
      );
      await tester.tap(key('bug-issues-proof'));
      await tester.tap(key('bug-issues-create'));
      await settle(tester);
      final r = h.actions.issueRequests.single;
      expect(r.grouped, isTrue);
      expect(r.findings, hasLength(3));
      expect(r.includeProof, isFalse);
    });
  });

  group('layout', () {
    for (final size in const [
      Size(1366, 768),
      Size(1100, 700),
      Size(820, 640),
    ]) {
      testWidgets(
        'no overflow at ${size.width.toInt()}×${size.height.toInt()}',
        (tester) async {
          // Form.
          var h = BugHarness();
          await h.pump(
            tester,
            BugsTab(key: UniqueKey(), workspace: testWorkspace),
            size: size,
          );
          expect(tester.takeException(), isNull);
          // Findings, selection bar and detail.
          h = withFindings();
          await h.pump(
            tester,
            BugsTab(key: UniqueKey(), workspace: testWorkspace),
            size: size,
          );
          for (final i in [1, 2, 3]) {
            await tester.ensureVisible(key('bug-select-$i'));
            await tester.tap(key('bug-select-$i'));
          }
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(key('bug-finding-1'));
          await tester.tap(
            find.text('Dois cliques em "Criar issue" criam duas issues'),
          );
          await settle(tester);
          expect(key('bug-detail'), findsOneWidget);
          expect(tester.takeException(), isNull);
          // Progress.
          final api = FakeScanApi()
            ..running = 9
            ..initial = const BugScanProgress(
              scanId: 9,
              stage: BugScanStage.verify,
              fraction: .8,
              suspicions: [
                BugSuspicion(
                  title:
                      'Uma suspeita com um título bem comprido para ver se '
                      'quebra a linha da tabela de suspeitas',
                  focus: BugFocus.resources,
                  file: 'lib/features/issues/issue_sync.dart',
                  line: 57,
                ),
              ],
            );
          h = BugHarness(
            api: api,
            store: FakeStore(
              scans: [mockScan(id: 9, state: BugScanState.running)],
            ),
          );
          await h.pump(
            tester,
            BugsTab(key: UniqueKey(), workspace: testWorkspace),
            size: size,
          );
          expect(key('bug-scan-progress'), findsOneWidget);
          expect(tester.takeException(), isNull);
          // No text was cut by an overflow.
          expect(
            tester.renderObjectList<RenderParagraph>(find.byType(RichText)),
            isNotEmpty,
          );
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(milliseconds: 50));
        },
      );
    }
  });

  testWidgets('SPEC-120 N2: a varredura que uma regra começa com a aba aberta '
      'entra na lista e vira a atual', (tester) async {
    final h = BugHarness(
      store: FakeStore(
        scans: [mockScan(id: 2, findings: 0), mockScan(id: 1, findings: 0)],
        findings: {2: const [], 1: const [], 3: const []},
      ),
    );
    await h.pump(tester, BugsTab(workspace: testWorkspace));
    expect(key('bug-findings-2'), findsOneWidget);
    expect(key('bug-history-1'), findsOneWidget);

    h.store.scanList.insert(0, mockScan(id: 3, findings: 0));
    h.store.emitScans();
    await settle(tester);

    expect(key('bug-findings-3'), findsOneWidget);
    expect(key('bug-history-2'), findsOneWidget);
    expect(key('bug-history-1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
