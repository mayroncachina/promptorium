import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/claude/readonly_run.dart';
import 'package:promptorium/core/codex/codex_agent_mapping.dart';
import 'package:promptorium/core/codex/codex_probe.dart';
import 'package:promptorium/core/providers/agent_event.dart' show QuotaWindow;
import 'package:promptorium/core/providers/capabilities.dart';
import 'package:promptorium/core/providers/permission_policy.dart';
import 'package:promptorium/core/providers/quota_source.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/provider_preferences.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/agents/agent_file.dart';
import 'package:promptorium/features/board/board_screen.dart';
import 'package:promptorium/features/board/orchestrator/orchestrator_rules.dart';
import 'package:promptorium/features/board/orchestrator/step_classifier.dart';
import 'package:promptorium/features/board/orchestrator/step_plan.dart';
import 'package:promptorium/features/board/widgets/run_spec_dialog.dart';
import 'package:promptorium/features/critique/critique_contract.dart';
import 'package:promptorium/features/critique/critique_service.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/sessions/agent_names.dart';
import 'package:promptorium/features/settings/settings_sections.dart';
import 'package:promptorium/features/sessions/widgets/session_style.dart';
import 'package:promptorium/ui/providers/provider_logos.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/widgets/app_dialog.dart';

import '../../helpers/test_db.dart';

const _spec = Spec(
  issueCommentPending: false,
  hasPlan: false,
  inTray: false,
  kind: SpecKind.spec,
  id: 7,
  workspaceId: 1,
  code: 'SPEC-012',
  title: 'Relatório',
  status: SpecStatus.approved,
  path: 'specs/SPEC-012.md',
  stage: SpecStage.backlog,
  requirements: [
    (id: 'R1', text: 'Renomear as constantes de status'),
    (id: 'R2', text: 'Criar a tabela de relatórios'),
    (id: 'R3', text: 'Tela de filtros do relatório'),
    (id: 'R4', text: 'Exportar para CSV'),
  ],
  dependsOn: [],
  autoAdvance: false,
  reviewRounds: 0,
  gateResends: 0,
  rejectedHunks: 0,
);

Map<String, Object?> _kinds(Map<String, String> kinds) => {
  'steps': [
    for (final e in kinds.entries)
      {'id': e.key, 'kind': e.value, 'reason': 'motivo de ${e.key}'},
  ],
};

/// Answers each classification with the next completer of [answers].
class _FakeClassifier extends StepClassifier {
  _FakeClassifier(this.answers);

  final List<Completer<Object?>> answers;
  var calls = 0;

  @override
  Future<Object?> request(
    Spec spec,
    List<ClassifierTarget> targets,
    Future<void> cancelled,
  ) {
    final c = Completer<Object?>();
    answers.add(c);
    calls++;
    return c.future;
  }

  /// A new classification of [spec] arrives with other [kinds].
  void reclassify(Spec spec, Map<String, StepKind> kinds) => state = {
    ...state,
    spec.id: StepClassifierState(
      StepClassifierResult(
        kinds: {
          for (final e in kinds.entries)
            e.key: StepClassification(
              kind: e.value,
              reason: 'motivo de ${e.key}',
              hash: stepTextHash(
                spec.requirements.firstWhere((r) => r.id == e.key).text,
              ),
            ),
        },
      ),
    ),
  };
}

class _Settings extends AppSettingsController {
  _Settings(this.initial);

  final Map<String, String> initial;

  @override
  Map<String, String> build() => initial;

  @override
  Future<void> set(String key, String value) async =>
      state = {...state, key: value};
}

void main() {
  test(
    'R5: neighbour steps with the same model and effort are one session',
    () {
      const h = StepRule('haiku', 'low');
      const s = StepRule('sonnet', 'medium');
      const o = StepRule('opus', 'high');
      expect(planSessions(const []), 0);
      expect(planSessions(const [s, s, s]), 1);
      expect(planSessions(const [h, o, s, s, h]), 4);
      expect(planSessions(const [s, StepRule('sonnet', 'high')]), 2);
      expect(planSessionsLabel(1), startsWith('1 sessão:'));
      expect(planSessionsLabel(3), startsWith('3 sessões:'));
    },
  );

  test('storeRunPlan: Automático copies the plan to spec_steps; Manual '
      'removes it', () async {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [databaseOverride(memoryDatabase())],
    );
    addTearDown(c.dispose);
    final ws = await c.read(workspacesRepoProvider).add(path: '/x', name: 'w');
    final spec = await c
        .read(specsRepoProvider)
        .insert(
          workspaceId: ws.id,
          code: 'SPEC-012',
          title: 'Relatório',
          path: 'specs/SPEC-012.md',
          requirements: _spec.requirements,
        );
    final repo = c.read(specStepsRepoProvider);
    RunSpecOptions options({required bool auto}) => (
      provider: 'claude',
      agent: '',
      model: 'haiku',
      effort: 'low',
      mode: ClaudePermissionMode.defaultMode,
      auto: auto,
      plan: auto
          ? const [
              StepPlanEntry(
                step: 'R1',
                title: 'a',
                kind: StepKind.mecanica,
                suggested: StepRule('haiku', 'low'),
                hash: 'h1',
                classReason: 'troca de nomes',
              ),
              StepPlanEntry(
                step: 'R2',
                title: 'b',
                kind: StepKind.altoRisco,
                suggested: StepRule('opus', 'high'),
                pick: StepRule('sonnet', 'high'),
                hash: 'h2',
              ),
            ]
          : const [],
      review: null,
    );
    await storeRunPlan(repo, spec.id, options(auto: true));
    final r1 = await repo.byStep(spec.id, 'R1');
    final r2 = await repo.byStep(spec.id, 'R2');
    expect(
      (r1!.kind, r1.planModel, r1.planEffort, r1.planHash, r1.userPicked),
      ('mecanica', 'haiku', 'low', 'h1', false),
    );
    expect((r1.planReason, r2!.planReason), ('troca de nomes', null));
    expect(
      (r2.kind, r2.planModel, r2.planEffort, r2.userPicked),
      ('altoRisco', 'sonnet', 'high', true),
    );

    await storeRunPlan(repo, spec.id, options(auto: false));
    for (final id in ['R1', 'R2']) {
      final r = await repo.byStep(spec.id, id);
      expect(
        (r!.kind, r.planModel, r.planReason, r.userPicked),
        (null, null, null, false),
      );
    }
  });

  group('RunSpecDialog', () {
    late List<Completer<Object?>> answers;
    late _FakeClassifier classifier;
    late ProviderContainer c;
    RunSpecOptions? result;
    var closed = false;

    Future<void> open(
      WidgetTester tester, {
      Map<String, String> settings = const {},
      ProviderAvailability claude = const ProviderAvailability(
        ProviderStatus.ready,
        'CLI instalado, autenticado e compatível.',
      ),
      bool knownAvailability = false,
      Future<ProviderAvailability>? checking,
      Workspace? workspace,
      ProviderFlows? flows,
      ProviderAvailability? codex,
      Session? previous,
      List<AgentRef> agents = const [],
      Spec spec = _spec,
      List<Override> overrides = const [],
    }) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      answers = [];
      result = null;
      closed = false;
      classifier = _FakeClassifier(answers);
      c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          appSettingsProvider.overrideWith(() => _Settings(settings)),
          stepClassifierProvider.overrideWith(() => classifier),
          specStepsProvider.overrideWith(
            (ref, ws) => Stream.value(const <SpecStep>[]),
          ),
          agentListProvider.overrideWith((ref, path) async => agents),
          providerAvailabilityProvider.overrideWith(
            (ref, id) => id == 'codex' && codex != null
                ? Future.value(codex)
                : checking ?? Future.value(claude),
          ),
          if (flows != null) providerFlowsProvider.overrideWithValue(flows),
          if (workspace != null)
            activeWorkspaceProvider.overrideWithValue(workspace),
          ...overrides,
        ],
      );
      addTearDown(c.dispose);
      if (knownAvailability) {
        // As in the app, where the footer already checked the CLI.
        c.listen(providerAvailabilityProvider('claude'), (_, _) {});
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('open'),
                  onPressed: () async {
                    result = await showAppDialog<RunSpecOptions>(
                      context: context,
                      builder: (_) =>
                          RunSpecDialog(spec: spec, previous: previous),
                    );
                    closed = true;
                  },
                  child: const Text('abrir'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // The check of the Claude Code (R15), then the classification.
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> pump(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Finder key(String k) => find.byKey(ValueKey(k));

    Future<void> answer(WidgetTester tester, Map<String, String> kinds) async {
      answers.last.complete(_kinds(kinds));
      await pump(tester);
    }

    testWidgets('SPEC-094 R11, R12: Codex · Só Claude Code por enquanto; '
        'nothing switches by itself', (tester) async {
      // A version where "Executar spec" is still locked for the Codex.
      await open(
        tester,
        settings: const {'agent.provider.default': 'codex'},
        flows: ProviderFlows.defaults.copyWith('codex', {
          AppFlow.prompt,
          AppFlow.sessions,
          AppFlow.structured,
        }),
      );
      // The saved Codex stays selected and the screen says why before the
      // click; the agent goes translated (SPEC-106 R8).
      expect(key('run-spec-flow-locked'), findsOneWidget);
      expect(find.textContaining('ainda não roda com o Codex'), findsOneWidget);
      expect(key('run-spec-agent-only'), findsNothing);
      expect(key('run-spec-agent'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isFalse);
      await tester.tap(key('run-spec-provider'));
      await pump(tester);
      expect(find.text('Codex · Só Claude Code por enquanto'), findsWidgets);
      await tester.tapAt(const Offset(5, 5));
      await pump(tester);
      // The explicit option to run with the other provider.
      await tester.tap(key('run-spec-use-claude'));
      await pump(tester);
      expect(key('run-spec-flow-locked'), findsNothing);
      expect(key('run-spec-agent'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isTrue);
      expect(result?.provider, 'claude');
    });

    final codexCache = CodexModelsCache(
      version: '0.170.0',
      readAt: DateTime(2026, 11, 20),
      models: const [
        CodexModelInfo('gpt-6.1-terra', ['low', 'medium', 'high'], ['text']),
        CodexModelInfo('gpt-5.6-luna', ['low'], ['text']),
      ],
    ).encode();

    testWidgets('SPEC-101 R1, R3–R6: the Codex of the kind "Executar spec": '
        'catalog model, Editar, YOLO, Automático and the agent (SPEC-106)', (
      tester,
    ) async {
      await open(
        tester,
        settings: {
          'agent.provider.default': 'claude',
          'agent.provider.kind.runSpec': 'codex',
          codexModelsCacheKey: codexCache,
          'codex.model.session': 'gpt-6.1-terra',
          'codex.effort.session': 'medium',
          // A Claude choice saved for Sessões never reaches the Codex.
          'claude.model.session': 'opus',
        },
        codex: const ProviderAvailability(ProviderStatus.ready, 'ok'),
      );
      expect(find.text('Codex'), findsWidgets);
      expect(find.text('Modelo · catálogo do Codex'), findsOneWidget);
      expect(find.text('gpt-6.1-terra'), findsWidgets);
      expect(find.text('opus'), findsNothing);
      expect(find.text('inherit (padrão)'), findsNothing);
      // SPEC-109 R9: the provider of the form is only of Manual.
      expect(key('run-spec-auto-only'), findsNothing);
      expect(key('run-spec-auto-fixed-hint'), findsNothing);
      // SPEC-106 R8: the agent selector comes back with the Codex.
      expect(key('run-spec-agent-only'), findsNothing);
      expect(key('run-spec-agent'), findsOneWidget);
      // R2: the provider stays until Review.
      expect(key('run-spec-fixed-provider'), findsOneWidget);
      // R4: Editar and YOLO (the spec has its worktree), never Perguntar
      // nor Planejar.
      await tester.tap(key('run-spec-mode'));
      await pump(tester);
      expect(find.textContaining('Editar ·'), findsWidgets);
      expect(find.textContaining('YOLO ·'), findsWidgets);
      expect(find.textContaining('Perguntar'), findsNothing);
      expect(find.textContaining('Planejar'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await pump(tester);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isTrue);
      expect(result!.provider, 'codex');
      expect(result!.model, 'gpt-6.1-terra');
      expect(result!.effort, 'medium');
      expect(result!.mode, ClaudePermissionMode.acceptEdits);
      // SPEC-106 R8: the spec's agent goes ('' = none here).
      expect(result!.agent, '');
      expect(result!.auto, isFalse);
    });

    testWidgets('SPEC-106 R8: the agent on the Codex shows its translation '
        'and goes with the run', (tester) async {
      final file = AgentFile.parse(
        '---\nname: flutter-dev\ndescription: d\nmodel: sonnet\n'
        'tools: Read, Edit, Bash\nmaxTurns: 40\ncolor: amber\n---\nOi.\n',
      );
      await open(
        tester,
        settings: {
          'agent.provider.default': 'codex',
          codexModelsCacheKey: codexCache,
          'codex.model.session': 'gpt-5.6-luna',
          codexAgentModelKey('sonnet'): 'gpt-6.1-terra',
        },
        codex: const ProviderAvailability(ProviderStatus.ready, 'ok'),
        agents: [AgentRef(name: 'flutter-dev', project: true, file: file)],
      );
      expect(find.text('Agente'), findsOneWidget);
      await tester.tap(key('run-spec-agent'));
      await pump(tester);
      await tester.tap(find.text('flutter-dev · projeto').last);
      await pump(tester);
      expect(key('codex-agent-summary'), findsOneWidget);
      expect(find.text('2 campos ignorados'), findsOneWidget);
      expect(
        find.textContaining('sonnet → gpt-6.1-terra · workspace-write'),
        findsOneWidget,
      );
      // The Codex fields keep the run kind's model (no Claude alias).
      expect(find.text('opus'), findsNothing);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.provider, 'codex');
      expect(result!.agent, 'flutter-dev');
      expect(result!.model, 'gpt-5.6-luna');
    });

    testWidgets('SPEC-101 R5: "Abrir Executar em Automático" with the Codex '
        'opens in Manual, without classifying', (tester) async {
      await open(
        tester,
        settings: {
          AppSettingKeys.orchestratorAutoByDefault: '1',
          'agent.provider.default': 'codex',
          codexModelsCacheKey: codexCache,
        },
        codex: const ProviderAvailability(ProviderStatus.ready, 'ok'),
      );
      // No rule uses the Codex: it stays in Manual by itself (SPEC-109 R12).
      expect(key('run-spec-model'), findsOneWidget);
      expect(key('step-plan-skeleton'), findsNothing);
      expect(classifier.calls, 0);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.provider, 'codex');
      // No `model` saved for the Codex: the first of the catalog.
      expect(result!.model, 'gpt-6.1-terra');
    });

    testWidgets('SPEC-101 R4, decision 15: without the sandbox only YOLO '
        'runs, and the dialog says why', (tester) async {
      await open(
        tester,
        settings: {
          'agent.provider.default': 'codex',
          codexModelsCacheKey: codexCache,
        },
        codex: const ProviderAvailability(
          ProviderStatus.ready,
          'ok',
          sandboxWarning: 'bwrap',
        ),
      );
      expect(key('run-spec-no-sandbox'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.mode, ClaudePermissionMode.skipPermissions);
    });

    testWidgets('SPEC-101 P4: a spec begun on the Claude Code stays there '
        'when the kind goes to the Codex', (tester) async {
      await open(
        tester,
        settings: {'agent.provider.kind.runSpec': 'codex'},
        previous: Session(
          id: 's1',
          workspaceId: 1,
          worktreePath: '/x',
          branch: 'b',
          model: 'sonnet',
          provider: 'claude',
          title: 'SPEC-012 · R1',
          status: SessionStatus.completed,
          costUsd: 0,
          tokensIn: 0,
          tokensOut: 0,
          startedAt: DateTime(2026),
          permissionMode: 'acceptEdits',
        ),
      );
      expect(key('run-spec-provider-fixed'), findsOneWidget);
      expect(find.text('Provedor: Claude Code'), findsOneWidget);
      expect(key('run-spec-running-on'), findsOneWidget);
      expect(
        find.textContaining('Esta spec está rodando no Claude Code'),
        findsOneWidget,
      );
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.provider, 'claude');
    });

    testWidgets('SPEC-115 R15: a spec with a Plano gets the critique of the '
        'plan; a serious step gets the seal; Executar stays enabled', (
      tester,
    ) async {
      final tmp = Directory.systemTemp.createTempSync('promptorium-run-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/${_spec.path}')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '# SPEC-012 · Relatório\n\n## Requisitos\n\n'
          '- R1 · Renomear as constantes de status\n'
          '- R2 · Criar a tabela de relatórios\n'
          '- R3 · Tela de filtros do relatório\n'
          '- R4 · Exportar para CSV\n\n'
          '## Plano\n\nA tela de filtros lê a tabela direto.\n',
        );
      final db = memoryDatabase();
      await tester.runAsync(() async {
        await db
            .into(db.workspaces)
            .insert(
              WorkspacesCompanion.insert(
                id: const Value(1),
                path: tmp.path,
                name: 'w',
              ),
            );
        await db
            .into(db.specs)
            .insert(
              SpecsCompanion.insert(
                id: const Value(7),
                workspaceId: 1,
                code: 'SPEC-012',
                title: 'Relatório',
                path: _spec.path,
              ),
            );
      });
      final runs = <CritiqueRun>[];
      await open(
        tester,
        settings: {
          AppSettingKeys.orchestratorAutoByDefault: '1',
          AppSettingKeys.critiqueGateMode(1, 'plan'): 'automatic',
        },
        spec: _spec.copyWith(hasPlan: true),
        workspace: Workspace(
          id: 1,
          path: tmp.path,
          name: 'w',
          createdAt: DateTime(2026),
        ),
        overrides: [
          databaseOverride(db),
          critiqueKnowledgeProvider.overrideWith(
            (ref, ws) async => KnowledgeContext.empty,
          ),
          critiqueRunnerProvider.overrideWithValue((run) async {
            runs.add(run);
            return (
              data: {
                'overall': 'A R3 pula o domínio.',
                'filesRead': <String>[],
                'options': [
                  for (final o in run.request.options)
                    {
                      'key': o.key,
                      'summary': 'Resumo ${o.key}',
                      'pros': <String>[],
                      'risks': <Object>[],
                      'principles': <Object>[],
                      'severity': o.key == 'R3' ? 'grave' : 'ok',
                    },
                ],
              },
              provider: 'claude',
              model: 'sonnet',
              tokens: 2800,
            );
          }),
        ],
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await answer(tester, {
        'R1': 'mecanica',
        'R2': 'implementacao',
        'R3': 'implementacao',
        'R4': 'implementacao',
      });
      expect(runs, hasLength(1));
      expect(runs.single.request.plan, contains('## Plano'));
      expect(key('plan-critique'), findsOneWidget);
      expect(key('plan-critique-step-R3'), findsOneWidget);
      expect(
        find.descendant(
          of: key('step-plan-R3'),
          matching: key('critique-badge-grave'),
        ),
        findsOneWidget,
      );
      expect(
        find.text('A crítica só aconselha: Executar continua liberado.'),
        findsOneWidget,
      );
      // R3: only advises.
      await tester.ensureVisible(key('run-spec-submit'));
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.auto, isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('SPEC-115 R15: no Plano, no critique (as today)', (
      tester,
    ) async {
      await open(tester);
      expect(key('plan-critique'), findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('R1: opens in Manual with the fields of today', (tester) async {
      await open(tester);
      expect(key('run-spec-provider'), findsOneWidget);
      expect(key('run-spec-agent'), findsOneWidget);
      expect(key('run-spec-model'), findsOneWidget);
      expect(key('run-spec-effort'), findsOneWidget);
      expect(key('run-spec-mode'), findsOneWidget);
      expect(key('step-plan-list'), findsNothing);
      expect(key('run-spec-rules'), findsNothing);
      // SPEC-119 R15: the policy line is only of Automático.
      expect(key('gate-policy-summary'), findsNothing);
      expect(classifier.calls, 0);

      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isTrue);
      expect(result!.auto, isFalse);
      expect(result!.plan, isEmpty);
      expect(result!.model, 'sonnet');
      expect(result!.effort, 'medium');
      await tester.pumpAndSettle();
    });

    testWidgets('R1, R3, R4, R5: with the preference on, opens in Automático; '
        'skeleton while classifying, then the plan', (tester) async {
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
      );
      expect(key('run-spec-provider'), findsNothing);
      expect(key('run-spec-model'), findsNothing);
      expect(key('run-spec-effort'), findsNothing);
      expect(key('run-spec-mode'), findsOneWidget);
      expect(key('run-spec-rules'), findsOneWidget);
      expect(key('step-plan-skeleton'), findsOneWidget);
      // SPEC-119 R15: what happens when a check fails, with "ajustar".
      expect(key('gate-policy-summary'), findsOneWidget);
      expect(find.text('Se a verificação falhar: Padrão'), findsOneWidget);
      expect(key('gate-policy-adjust'), findsOneWidget);
      expect(find.text('Classificando as etapas com Haiku…'), findsOneWidget);
      expect(key('run-spec-use-manual'), findsOneWidget);
      expect(classifier.calls, 1);

      await answer(tester, {
        'R1': 'mecanica',
        'R2': 'altoRisco',
        'R3': 'implementacao',
        'R4': 'implementacao',
      });
      expect(key('step-plan-skeleton'), findsNothing);
      for (final id in ['R1', 'R2', 'R3', 'R4']) {
        expect(key('step-plan-$id'), findsOneWidget);
      }
      expect(find.text('Mecânica: motivo de R1'), findsOneWidget);
      expect(find.text('Alto risco: motivo de R2'), findsOneWidget);
      expect(find.text('Haiku · low'), findsOneWidget);
      expect(find.text('Opus · high'), findsOneWidget);
      expect(find.text('Sonnet · medium'), findsNWidgets(2));
      // R1 | R2 | R3+R4
      expect(find.textContaining('3 sessões:'), findsOneWidget);
      expect(find.text('você escolheu'), findsNothing);

      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.auto, isTrue);
      expect(result!.provider, 'claude');
      expect(result!.model, 'haiku');
      expect(result!.effort, 'low');
      expect(result!.review, isNull);
      expect([for (final e in result!.plan) e.step], ['R1', 'R2', 'R3', 'R4']);
      expect(result!.plan[1].kind, StepKind.altoRisco);
      expect(result!.plan[1].rule, const StepRule('opus', 'high'));
      expect(
        result!.plan[1].hash,
        stepTextHash('Criar a tabela de relatórios'),
      );
      expect(result!.plan.any((e) => e.userPicked), isFalse);
      await tester.pumpAndSettle();
    });

    const codexReady = ProviderAvailability(ProviderStatus.ready, 'ok');

    /// Mecânica on the Codex (gpt-5.6-luna · low); the rest on the Claude.
    Map<String, String> mixed([Map<String, String> extra = const {}]) => {
      AppSettingKeys.orchestratorAutoByDefault: '1',
      codexModelsCacheKey: codexCache,
      AppSettingKeys.orchestratorProvider('mecanica'): 'codex',
      AppSettingKeys.orchestratorModel('mecanica'): 'gpt-5.6-luna',
      AppSettingKeys.orchestratorEffort('mecanica'): 'low',
      ...extra,
    };

    testWidgets('SPEC-109 R9, R14: the badge of the provider by step, the '
        'quotas in the header and a session per change of provider', (
      tester,
    ) async {
      final renew = DateTime.now().add(const Duration(hours: 2));
      await open(
        tester,
        settings: mixed({
          AppSettingKeys.orchestratorDivertOnQuota: '1',
          AppSettingKeys.lastRateLimit: jsonEncode({
            'type': 'rate_limit_event',
            'rate_limit_info': {
              'status': 'allowed',
              'unifiedWindows': {
                'five_hour': {
                  'utilization': 0.62,
                  'resetsAt': renew.millisecondsSinceEpoch ~/ 1000,
                },
                'seven_day': {
                  'utilization': 0.41,
                  'resetsAt': renew.millisecondsSinceEpoch ~/ 1000,
                },
              },
            },
          }),
          AppSettingKeys.codexLastRateLimit: jsonEncode(
            QuotaSnapshot(
              provider: 'codex',
              main: QuotaBucket(
                id: 'codex',
                windows: [
                  QuotaWindow(
                    id: 'primary',
                    label: '5h',
                    usedPercent: 18,
                    resetsAt: renew,
                    minutes: 300,
                  ),
                ],
              ),
            ).toJson(),
          ),
        }),
        codex: codexReady,
      );
      await answer(tester, {
        'R1': 'mecanica',
        'R2': 'altoRisco',
        'R3': 'implementacao',
        'R4': 'mecanica',
      });
      ProviderChip chip(String step) =>
          tester.widget<ProviderChip>(key('step-plan-chip-$step'));
      expect(
        [
          for (final s in ['R1', 'R2', 'R3', 'R4']) chip(s).provider,
        ],
        ['codex', 'claude', 'claude', 'codex'],
      );
      // The badge has text, not only color.
      expect(
        find.descendant(
          of: key('step-plan-chip-R1'),
          matching: find.text('Codex'),
        ),
        findsOneWidget,
      );
      expect(find.text('gpt-5.6-luna · low'), findsNWidgets(2));
      expect(find.text('5 h 62% · semana 41%'), findsOneWidget);
      expect(find.text('5 h 18%'), findsOneWidget);
      // R1 | R2 | R3 | R4.
      expect(
        find.text(
          '4 sessões · 2 no Codex, 2 no Claude · uma nova a cada troca de '
          'provedor · desvio por cota ligado: reserva do outro provedor',
        ),
        findsOneWidget,
      );
      expect(key('run-spec-codex-mode'), findsOneWidget);

      // The line moves to the other provider: the reserve of its kind.
      await tester.tap(key('step-plan-provider-R2'));
      await tester.pumpAndSettle();
      await tester.tap(key('step-plan-provider-R2-codex'));
      await tester.pumpAndSettle();
      expect(chip('R2').provider, 'codex');
      expect(find.text('gpt-6.1-terra · high'), findsOneWidget);
      expect(key('step-plan-picked-R2'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.provider, 'claude', reason: 'the mode is the Claude one');
      expect(result!.auto, isTrue);
      expect(
        [for (final e in result!.plan) e.rule],
        const [
          StepRule('gpt-5.6-luna', 'low', provider: 'codex'),
          StepRule('gpt-6.1-terra', 'high', provider: 'codex'),
          StepRule('sonnet', 'medium'),
          StepRule('gpt-5.6-luna', 'low', provider: 'codex'),
        ],
      );
      await tester.pumpAndSettle();
    });

    testWidgets('SPEC-109 R9: with the Codex unavailable the lines say it '
        'and only an explicit action changes them', (tester) async {
      await open(
        tester,
        settings: mixed(),
        codex: const ProviderAvailability(
          ProviderStatus.loginRequired,
          'rode codex login',
        ),
      );
      await answer(tester, {'R1': 'mecanica', 'R4': 'mecanica'});
      expect(find.text('Codex indisponível: login pendente'), findsNWidgets(2));
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isFalse, reason: 'nothing goes elsewhere in silence');
      await tester.tap(key('run-spec-use-claude-rule'));
      await pump(tester);
      expect(find.text('Codex indisponível: login pendente'), findsNothing);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.plan.every((e) => e.rule.isClaude), isTrue);
      expect(result!.plan.first.rule, const StepRule('haiku', 'low'));
      await tester.pumpAndSettle();
    });

    testWidgets('SPEC-109 R10: the line on the Codex says the agent stays '
        'with the Claude; a run begun in Manual on the Codex stays there', (
      tester,
    ) async {
      await open(
        tester,
        settings: mixed({'spec.7.provider': 'codex'}),
        codex: codexReady,
      );
      expect(key('run-spec-auto-fixed-hint'), findsOneWidget);
      expect(classifier.calls, 0);
    });

    testWidgets('SPEC-109 R10: on the Codex without sandbox, Automático '
        'never opens in YOLO', (tester) async {
      await open(
        tester,
        settings: mixed({
          'agent.provider.default': 'codex',
          permissionModePreferenceKey('claude'):
              ClaudePermissionMode.acceptEdits.cliValue,
        }),
        codex: const ProviderAvailability(
          ProviderStatus.ready,
          'ok',
          sandboxWarning: 'x',
        ),
      );
      await answer(tester, {'R1': 'mecanica'});
      expect(find.textContaining('sem o sandbox, só o YOLO'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.mode, ClaudePermissionMode.acceptEdits);
      await tester.pumpAndSettle();
    });

    testWidgets('R4: changing a line shows "você escolheu" and a new '
        'classification keeps the choice', (tester) async {
      await open(tester);
      await tester.tap(key('run-spec-auto'));
      await pump(tester);
      expect(classifier.calls, 1);
      await answer(tester, {
        'R1': 'mecanica',
        'R2': 'altoRisco',
        'R3': 'implementacao',
        'R4': 'implementacao',
      });

      await tester.tap(key('step-plan-model-R2-Opus · high'));
      await pump(tester);
      await tester.tap(find.text('Sonnet · medium').last);
      await pump(tester);
      expect(key('step-plan-picked-R2'), findsOneWidget);
      // R1 | R2+R3+R4
      expect(find.textContaining('2 sessões:'), findsOneWidget);

      // A new classification arrives with other kinds.
      classifier.reclassify(_spec, {
        'R1': StepKind.mecanica,
        'R2': StepKind.documentacao,
        'R3': StepKind.altoRisco,
        'R4': StepKind.implementacao,
      });
      await pump(tester);
      expect(find.text('Documentação: motivo de R2'), findsOneWidget);
      expect(key('step-plan-picked-R2'), findsOneWidget);

      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      final r2 = result!.plan[1];
      expect(r2.kind, StepKind.documentacao);
      expect(r2.rule, const StepRule('sonnet', 'medium'));
      expect(r2.userPicked, isTrue);
      expect(result!.plan[2].rule, const StepRule('opus', 'high'));
      await tester.pumpAndSettle();
    });

    testWidgets('R14: a failure shows "Tentar de novo" and "Executar com '
        '<modelo>" with the model of Sessões', (tester) async {
      await open(
        tester,
        settings: {
          AppSettingKeys.orchestratorAutoByDefault: '1',
          AppSettingKeys.runModel('session'): 'opus',
          AppSettingKeys.runEffort('session'): 'high',
        },
      );
      answers.last.completeError(
        const PlannerException('O planner terminou com erro (error).'),
      );
      await pump(tester);
      expect(key('run-spec-classify-failed'), findsOneWidget);
      expect(find.textContaining('Opus · high'), findsOneWidget);
      expect(key('run-spec-retry'), findsOneWidget);
      expect(find.text('Executar com Opus'), findsOneWidget);

      await tester.tap(key('run-spec-retry'));
      await pump(tester);
      expect(classifier.calls, 2);
      expect(key('step-plan-skeleton'), findsOneWidget);
      answers.last.completeError(const PlannerException('Falhou de novo.'));
      await pump(tester);

      await tester.tap(find.text('Executar com Opus'));
      await pump(tester);
      expect(result!.auto, isFalse);
      expect(result!.plan, isEmpty);
      expect(result!.provider, 'claude');
      expect(result!.model, 'opus');
      expect(result!.effort, 'high');
      await tester.pumpAndSettle();
    });

    testWidgets('R15: without the Claude Code, Automático is off with the '
        'reason and "Abrir Provedores"; Manual still works', (tester) async {
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
        knownAvailability: true,
        claude: const ProviderAvailability(
          ProviderStatus.missing,
          'CLI não encontrado.',
        ),
      );
      await pump(tester);
      expect(key('run-spec-auto-blocked'), findsOneWidget);
      expect(find.textContaining('CLI não encontrado.'), findsOneWidget);
      expect(key('run-spec-model'), findsOneWidget);
      expect(classifier.calls, 0);
      await tester.tap(key('run-spec-auto'));
      await pump(tester);
      expect(key('step-plan-skeleton'), findsNothing);
      expect(classifier.calls, 0);

      await tester.tap(key('run-spec-open-providers'));
      await pump(tester);
      expect(closed, isTrue);
      expect(result, isNull);
      expect(c.read(navigationProvider), AppSection.settings);
      expect(
        c.read(selectedSettingsSectionProvider),
        SettingsSection.providers,
      );
      await tester.pumpAndSettle();
    });

    testWidgets('R4: the review line comes last when the reviewer is on in '
        'the project, and is not a step', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('promptorium-run-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/${ProjectConfig.filePath}')
        ..createSync(recursive: true)
        ..writeAsStringSync('revisor:\n  ligado: true\n');
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
        workspace: Workspace(
          id: 1,
          path: tmp.path,
          name: 'w',
          createdAt: DateTime(2026),
        ),
      );
      // Skeleton: 4 steps + the review.
      await answer(tester, {'R1': 'mecanica'});
      expect(key('step-plan-review'), findsOneWidget);
      expect(
        find.text('Revisão: revisa o diff no fim, não é etapa da fila'),
        findsOneWidget,
      );
      final rows = tester.getTopLeft(key('step-plan-review')).dy;
      expect(rows, greaterThan(tester.getTopLeft(key('step-plan-R4')).dy));
      // R1 | R2+R3+R4 (the review does not count).
      expect(find.textContaining('2 sessões:'), findsOneWidget);

      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.plan.map((e) => e.step), ['R1', 'R2', 'R3', 'R4']);
      expect(result!.review, const StepRule('sonnet', 'medium'));
      await tester.pumpAndSettle();
    });

    testWidgets('SPEC-102 R3: provedor: explícito no config vence a regra do '
        'plano e a linha Revisão diz quem revisa', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('promptorium-run-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/${ProjectConfig.filePath}')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'revisor:\n  ligado: true\n  provedor: outro\n'
          '  modelo-codex: gpt-6.1-terra\n',
        );
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
        workspace: Workspace(
          id: 1,
          path: tmp.path,
          name: 'w',
          createdAt: DateTime(2026),
        ),
      );
      await answer(tester, {'R1': 'mecanica'});
      // The plan's selector leaves; the line of the config takes its place.
      expect(key('step-plan-review'), findsNothing);
      expect(key('run-spec-reviewer-line'), findsOneWidget);
      expect(
        tester.widget<Text>(key('run-spec-reviewer-why')).data,
        'segunda opinião · do config do projeto · provedor: outro',
      );
      expect(
        tester.widget<Text>(key('run-spec-reviewer-model')).data,
        'gpt-6.1-terra',
      );
      expect(find.text('Codex'), findsWidgets);
      await tester.pumpAndSettle();
    });

    testWidgets('SPEC-102 R3: em Manual, a linha Revisão segue o provedor da '
        'execução', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('promptorium-run-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/${ProjectConfig.filePath}')
        ..createSync(recursive: true)
        ..writeAsStringSync('revisor:\n  ligado: true\n  modelo: haiku\n');
      await open(
        tester,
        workspace: Workspace(
          id: 1,
          path: tmp.path,
          name: 'w',
          createdAt: DateTime(2026),
        ),
      );
      expect(key('run-spec-reviewer-line'), findsOneWidget);
      expect(key('run-spec-reviewer-why'), findsNothing);
      expect(tester.widget<Text>(key('run-spec-reviewer-model')).data, 'haiku');
      await tester.pumpAndSettle();
    });

    testWidgets('R4: the selector offers Haiku · low, Sonnet · medium and '
        'Opus · high, plus a rule changed in Configurações', (tester) async {
      await open(
        tester,
        settings: {
          AppSettingKeys.orchestratorAutoByDefault: '1',
          AppSettingKeys.orchestratorModel('implementacao'): 'sonnet',
          AppSettingKeys.orchestratorEffort('implementacao'): 'high',
        },
      );
      await answer(tester, {
        'R1': 'mecanica',
        'R2': 'altoRisco',
        'R3': 'implementacao',
        'R4': 'implementacao',
      });
      expect(
        stepPlanChoices(suggested: const StepRule('haiku', 'low')),
        stepPlanRungs,
      );
      expect(
        stepPlanChoices(
          suggested: const StepRule('sonnet', 'high'),
          current: const StepRule('opus', 'max'),
        ),
        [
          ...stepPlanRungs,
          const StepRule('sonnet', 'high'),
          const StepRule('opus', 'max'),
        ],
      );

      await tester.tap(key('step-plan-model-R3-Sonnet · high'));
      await pump(tester);
      final items = tester
          .widgetList<DropdownMenuItem<StepRule>>(
            find.byType(DropdownMenuItem<StepRule>),
          )
          .map((i) => i.value)
          .toSet();
      expect(items, {...stepPlanRungs, const StepRule('sonnet', 'high')});
      expect(find.text('Haiku · medium'), findsNothing);
      expect(find.text('Opus · max'), findsNothing);
      await tester.tap(find.text('Opus · high').last);
      await pump(tester);
      expect(key('step-plan-picked-R3'), findsOneWidget);

      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.plan[2].rule, const StepRule('opus', 'high'));
      expect(result!.plan[3].rule, const StepRule('sonnet', 'high'));
      await tester.pumpAndSettle();
    });

    testWidgets('R3: Executar works while classifying: it waits for the plan '
        'and runs with it', (tester) async {
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
      );
      expect(key('step-plan-skeleton'), findsOneWidget);
      expect(
        tester.widget<AmberButton>(key('run-spec-submit')).onTap,
        isNotNull,
      );
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(closed, isFalse);
      expect(tester.widget<AmberButton>(key('run-spec-submit')).busy, isTrue);
      expect(key('run-spec-use-manual'), findsOneWidget);

      await answer(tester, {'R1': 'mecanica', 'R2': 'altoRisco'});
      expect(closed, isTrue);
      expect(result!.auto, isTrue);
      expect(result!.plan.map((e) => e.step), ['R1', 'R2', 'R3', 'R4']);
      expect(result!.plan[1].rule, const StepRule('opus', 'high'));
      await tester.pumpAndSettle();
    });

    testWidgets('R14: a classification that fails while Executar waits shows '
        'the failure and does not run', (tester) async {
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
      );
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      answers.last.completeError(const PlannerException('Falhou.'));
      await pump(tester);
      expect(closed, isFalse);
      expect(key('run-spec-classify-failed'), findsOneWidget);
      expect(key('run-spec-retry'), findsOneWidget);
      expect(key('run-spec-submit'), findsNothing);
    });

    testWidgets('R15: with the preference on, it opens in Automático while '
        'the Claude Code is checked, never in Manual', (tester) async {
      final check = Completer<ProviderAvailability>();
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
        checking: check.future,
      );
      expect(key('run-spec-auto-checking'), findsOneWidget);
      expect(find.text('Verificando o Claude Code…'), findsOneWidget);
      expect(key('step-plan-skeleton'), findsOneWidget);
      expect(key('run-spec-rules'), findsOneWidget);
      expect(key('run-spec-model'), findsNothing);
      expect(key('run-spec-provider'), findsNothing);
      expect(key('run-spec-use-manual'), findsOneWidget);
      expect(tester.widget<AmberButton>(key('run-spec-submit')).onTap, isNull);
      // The classification waits for the CLI.
      expect(classifier.calls, 0);

      check.complete(
        const ProviderAvailability(ProviderStatus.ready, 'CLI ok.'),
      );
      await pump(tester);
      expect(key('run-spec-auto-checking'), findsNothing);
      expect(key('run-spec-auto-blocked'), findsNothing);
      expect(find.text('Classificando as etapas com Haiku…'), findsOneWidget);
      expect(classifier.calls, 1);
      await tester.tap(key('run-spec-manual'));
      await pump(tester);
      expect(key('run-spec-model'), findsOneWidget);
      await tester.tap(key('run-spec-submit'));
      await pump(tester);
      expect(result!.auto, isFalse);
      await tester.pumpAndSettle();
    });

    testWidgets('R15: when the check finds no Claude Code, it falls back to '
        'Manual with the reason and "Abrir Provedores"', (tester) async {
      final check = Completer<ProviderAvailability>();
      await open(
        tester,
        settings: {AppSettingKeys.orchestratorAutoByDefault: '1'},
        checking: check.future,
      );
      expect(key('run-spec-model'), findsNothing);
      check.complete(
        const ProviderAvailability(ProviderStatus.missing, 'CLI ausente.'),
      );
      await pump(tester);
      expect(key('run-spec-auto-blocked'), findsOneWidget);
      expect(find.textContaining('CLI ausente.'), findsOneWidget);
      expect(key('run-spec-open-providers'), findsOneWidget);
      expect(key('run-spec-model'), findsOneWidget);
      expect(key('step-plan-skeleton'), findsNothing);
      expect(classifier.calls, 0);
    });

    testWidgets('R15: in Manual, Automático is off while the Claude Code is '
        'checked', (tester) async {
      final check = Completer<ProviderAvailability>();
      await open(tester, checking: check.future);
      expect(key('run-spec-auto-checking'), findsOneWidget);
      expect(key('run-spec-model'), findsOneWidget);
      await tester.tap(key('run-spec-auto'));
      await pump(tester);
      expect(key('step-plan-skeleton'), findsNothing);
      expect(classifier.calls, 0);
      check.complete(
        const ProviderAvailability(ProviderStatus.ready, 'CLI ok.'),
      );
      await pump(tester);
      expect(key('run-spec-auto-checking'), findsNothing);
      await tester.tap(key('run-spec-auto'));
      await pump(tester);
      expect(key('step-plan-skeleton'), findsOneWidget);
      expect(classifier.calls, 1);
    });
  });
}
