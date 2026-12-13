import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/settings/settings_sections.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/provider_preferences.dart';
import 'package:promptorium/core/providers/structured_run.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/settings/provider_kind_card.dart';
import 'package:promptorium/features/settings/checker_settings.dart';
import 'package:promptorium/features/settings/permissions_view.dart';
import 'package:promptorium/core/claude/run_prefs.dart';
import 'package:promptorium/core/permissions/command_checker.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';
import 'package:promptorium/ui/theme/tokens.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/widgets/run_provider_line.dart';

import '../../helpers/test_db.dart';

void main() {
  group('R9: ordem de resolução', () {
    test('tipo > rodapé do workspace > padrão global > claude', () {
      const k = ProviderKind.planner;
      expect(providerForKind(const {}, k), 'claude');
      expect(
        providerForKind({providerPreferenceKey(null): 'codex'}, k),
        'codex',
      );
      expect(
        providerForKind(
          {
            providerPreferenceKey(null): 'codex',
            providerPreferenceKey(3): 'claude',
          },
          k,
          workspaceId: 3,
        ),
        'claude',
      );
      expect(
        providerForKind(
          {providerPreferenceKey(3): 'claude', k.settingKey: 'codex'},
          k,
          workspaceId: 3,
        ),
        'codex',
      );
      // "Seguir o rodapé" = no choice.
      expect(
        providerForKind(
          {providerPreferenceKey(3): 'claude', k.settingKey: 'follow'},
          k,
          workspaceId: 3,
        ),
        'claude',
      );
    });

    test('uma linha não editável não guarda escolha e fica no Claude Code '
        'enquanto o fluxo não roda no Codex', () {
      final s = {
        providerPreferenceKey(null): 'codex',
        ProviderKind.reviewer.settingKey: 'codex',
      };
      // SPEC-102: the reviewer runs on the Codex, but its choice is the
      // project's (`revisor: provedor:`), never saved here.
      expect(providerKindChoice(s, ProviderKind.reviewer), isNull);
      expect(providerForKind(s, ProviderKind.sessions), 'codex');
    });

    test('execução em andamento > escolha no diálogo > tipo', () async {
      final c = ProviderContainer(
        overrides: [databaseOverride(memoryDatabase())],
      );
      addTearDown(c.dispose);
      final settings = c.read(appSettingsProvider.notifier);
      await settings.load();
      await settings.set(ProviderKind.planner.settingKey, 'codex');
      await settings.set('agent.run.r1.provider', 'claude');
      String of(StructuredIntent i) =>
          c.read(Provider((ref) => structuredProviderFor(ref, i, null)));
      expect(of(const StructuredIntent(cwd: '/', prompt: 'x')), 'codex');
      expect(
        of(const StructuredIntent(cwd: '/', prompt: 'x', providerId: 'claude')),
        'claude',
      );
      expect(
        of(
          const StructuredIntent(
            cwd: '/',
            prompt: 'x',
            providerId: 'codex',
            resumeId: 'r1',
          ),
        ),
        'claude',
      );
    });
  });

  group('cartão Provedor por tipo', () {
    Future<ProviderContainer> pump(
      WidgetTester tester, {
      required ProviderStatus codex,
      Map<String, String> settings = const {},
      String? codexSandbox,
      List<PermissionLogEntry> decisions = const [],
    }) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          databaseOverride(memoryDatabase()),
          providerAvailabilityProvider.overrideWith(
            (ref, id) async => ProviderAvailability(
              id == 'codex' ? codex : ProviderStatus.ready,
              '',
              sandboxWarning: id == 'codex' ? codexSandbox : null,
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        await c.read(appSettingsProvider.notifier).load();
        for (final MapEntry(:key, :value) in settings.entries) {
          await c.read(appSettingsProvider.notifier).set(key, value);
        }
        // The app probes the Codex at startup; the card only reads it.
        await c.read(providerAvailabilityProvider('codex').future);
        for (final d in decisions) {
          await c.read(permissionDecisionsRepoProvider).add(d);
        }
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(
              body: SingleChildScrollView(child: ProviderKindCard()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('grava a escolha de Planner e assistentes; as outras linhas '
        'mostram o estado atual e a ordem', (tester) async {
      final c = await pump(tester, codex: ProviderStatus.ready);
      expect(find.text('Planner e assistentes'), findsOneWidget);
      expect(find.text('segue o rodapé:'), findsOneWidget);
      // SPEC-101 R1: "Executar spec" is editable now; SPEC-102: the reviewer
      // row shows the project's choice; only the two Claude-only flows keep
      // the tag.
      expect(find.text('Só Claude Code'), findsNWidgets(2));
      await tester.tap(find.byKey(const ValueKey('kind-runSpec-codex')));
      await tester.pumpAndSettle();
      expect(
        c.read(appSettingsProvider)[ProviderKind.runSpec.settingKey],
        'codex',
      );
      expect(
        providerForKind(c.read(appSettingsProvider), ProviderKind.runSpec),
        'codex',
      );
      expect(find.byKey(const ValueKey('provider-kind-order')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kind-planner-codex')));
      await tester.pumpAndSettle();
      expect(
        c.read(appSettingsProvider)[ProviderKind.planner.settingKey],
        'codex',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('kind-planner-model')))
            .data,
        startsWith('Codex · '),
      );
      await tester.tap(find.byKey(const ValueKey('kind-planner-follow')));
      await tester.pumpAndSettle();
      expect(
        c.read(appSettingsProvider)[ProviderKind.planner.settingKey],
        isNull,
      );
    });

    testWidgets('Conferente de comandos: linha própria, Claude Code com '
        'Haiku · low e opção Desligado (SPEC-126 R5)', (tester) async {
      final c = await pump(tester, codex: ProviderStatus.ready);
      expect(find.byKey(const ValueKey('kind-row-checker')), findsOneWidget);
      expect(find.text('Conferente de comandos'), findsOneWidget);
      expect(
        find.text('Lê as ações CHECKED antes de rodar (Permissões)'),
        findsOneWidget,
      );
      // Canvas 3: model and effort chosen in the row.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('kind-checker-model')),
          matching: find.text('Haiku'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('kind-checker-effort')),
          matching: find.text('baixo'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('kind-checker-codex')), findsOneWidget);
      // R5: Claude Code by default, even with the footer on the Codex.
      expect(find.byKey(const ValueKey('kind-checker-follow')), findsNothing);
      expect(
        providerForKind({
          providerPreferenceKey(null): 'codex',
        }, ProviderKind.checker),
        'claude',
      );
      expect(
        providerForKind({
          ProviderKind.checker.settingKey: 'codex',
        }, ProviderKind.checker),
        'codex',
      );
      await tester.tap(find.byKey(const ValueKey('kind-checker-off')));
      await tester.pumpAndSettle();
      final s = c.read(appSettingsProvider);
      expect(s[ProviderKind.checker.settingKey], providerKindOff);
      expect(providerKindIsOff(s, ProviderKind.checker), isTrue);
      expect(providerKindChoice(s, ProviderKind.checker), isNull);
      expect(find.byKey(const ValueKey('kind-checker-model')), findsNothing);
      // "Desligado" exists only on the conferente.
      expect(find.byKey(const ValueKey('kind-planner-off')), findsNothing);
    });

    testWidgets('Conferente: modelo e esforço na própria linha, cada '
        'provedor com as suas chaves (SPEC-126 E2E, M3)', (tester) async {
      final c = await pump(tester, codex: ProviderStatus.ready);
      await tester.tap(find.byKey(const ValueKey('kind-checker-model')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('kind-checker-model-sonnet')).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('kind-checker-effort')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('kind-checker-effort-medium')).last,
      );
      await tester.pumpAndSettle();
      final prefs = RunPrefs(c.read(appSettingsProvider));
      expect(prefs.model(RunKind.checker), 'sonnet');
      expect(prefs.effort(RunKind.checker), 'medium');
      // The other kinds keep theirs.
      expect(prefs.model(RunKind.bugFinder), 'opus');
    });

    testWidgets('Conferente: painel "Últimos 7 dias" com as conferências da '
        'semana e os caminhos para Permissões (canvas 3)', (tester) async {
      PermissionLogEntry e(CheckVerdict v, int tokens, {int days = 0}) =>
          PermissionLogEntry(
            tool: 'Bash',
            command: 'rm a.txt',
            categoryId: 'apagar-sessao',
            level: PermissionLevel.checked,
            decidedBy: DecidedBy.checker,
            outcome: DecisionOutcome.released,
            verdict: v,
            tokens: tokens,
            at: DateTime.now().subtract(Duration(days: days)),
          );
      final c = await pump(
        tester,
        codex: ProviderStatus.ready,
        decisions: [
          e(CheckVerdict.safe, 3000),
          e(CheckVerdict.safe, 0),
          e(CheckVerdict.dangerous, 4000),
          e(CheckVerdict.unavailable, 0),
          // Older than 7 days: out.
          e(CheckVerdict.safe, 9000, days: 9),
          // AUTO by the rule, no verdict: out.
          PermissionLogEntry(
            tool: 'Bash',
            command: 'ls',
            categoryId: 'ler',
            level: PermissionLevel.auto,
            decidedBy: DecidedBy.rule,
            outcome: DecisionOutcome.released,
            at: DateTime.now(),
          ),
        ],
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('kind-checker-overview')), findsOne);
      expect(find.text('mensagens da sessão, segredos'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('kind-checker-week-total')))
            .data,
        '4',
      );
      expect(find.text('~7 mil tokens'), findsOneWidget);
      expect(find.text('seguro · 2'), findsOneWidget);
      expect(find.text('perigoso · 1'), findsOneWidget);
      expect(find.text('indisponível · 1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('kind-checker-log')));
      await tester.pumpAndSettle();
      expect(c.read(permissionsPageProvider), PermissionsPage.log);
      expect(
        c.read(selectedSettingsSectionProvider),
        SettingsSection.permissions,
      );
    });

    testWidgets('Conferente no Codex sem sandbox avisa que vira ASK '
        '(SPEC-126 E2E, M4)', (tester) async {
      await pump(
        tester,
        codex: ProviderStatus.ready,
        codexSandbox: 'bwrap: no permissions',
        settings: {ProviderKind.checker.settingKey: 'codex'},
      );
      expect(
        tester
            .widget<SelectableText>(
              find.byKey(const ValueKey('kind-checker-sandbox')),
            )
            .data,
        allOf(
          contains('sem sandbox'),
          contains('vira ASK'),
          contains('(bwrap: no permissions):'),
        ),
      );
    });

    test('the sandbox text drops the period of the Codex message (N2)', () {
      final t = codexCheckerSandboxText(
        'bwrap: needs access to create user namespaces.',
      );
      expect(t, contains('create user namespaces): o conferente'));
      expect(t, isNot(contains('.)')));
    });

    testWidgets('Conferente no Claude Code ou com sandbox não avisa', (
      tester,
    ) async {
      await pump(
        tester,
        codex: ProviderStatus.ready,
        codexSandbox: 'bwrap: no permissions',
      );
      expect(find.byKey(const ValueKey('kind-checker-sandbox')), findsNothing);
    });

    testWidgets('"Trocar em Modelo e consumo" de Permissões abre a página na '
        'linha do conferente, marcada (SPEC-126 E2E, B2)', (tester) async {
      final c = await pump(tester, codex: ProviderStatus.ready);
      c
          .read(selectedSettingsSectionProvider.notifier)
          .select(SettingsSection.permissions);
      c.read(providerKindFocusProvider.notifier).show(ProviderKind.checker);
      await tester.pump();
      final box = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('kind-focus-checker')),
      );
      expect(
        ((box.decoration! as BoxDecoration).border! as Border).top.color,
        AppColors.amber,
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(c.read(providerKindFocusProvider), isNull);
    });

    testWidgets('Revisor automático mostra o valor do projeto e leva à '
        'Configuração do projeto, sem guardar escolha (SPEC-102 R4)', (
      tester,
    ) async {
      final c = await pump(tester, codex: ProviderStatus.ready);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('kind-reviewer-value')))
            .data,
        'do projeto: Mesmo da execução',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('kind-reviewer-models')))
            .data,
        'Claude Code haiku · Codex modelo do tipo',
      );
      expect(find.byKey(const ValueKey('kind-reviewer-codex')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('kind-reviewer-open-project')),
      );
      await tester.pumpAndSettle();
      expect(c.read(selectedSettingsSectionProvider), SettingsSection.project);
      expect(
        c.read(appSettingsProvider)[ProviderKind.reviewer.settingKey],
        isNull,
      );
    });

    testWidgets('o Codex indisponível não aparece como opção nova, e uma '
        'escolha salva continua Codex (R9, R11)', (tester) async {
      await pump(tester, codex: ProviderStatus.missing);
      expect(find.byKey(const ValueKey('kind-planner-codex')), findsNothing);
    });

    testWidgets('escolha salva no Codex fica mesmo com o Codex sem login', (
      tester,
    ) async {
      final c = await pump(
        tester,
        codex: ProviderStatus.loginRequired,
        settings: {ProviderKind.planner.settingKey: 'codex'},
      );
      expect(find.byKey(const ValueKey('kind-planner-codex')), findsOneWidget);
      expect(
        providerForKind(c.read(appSettingsProvider), ProviderKind.planner),
        'codex',
      );
    });
  });

  group('R10, R11: linha do provedor nos diálogos', () {
    Future<ProviderContainer> pumpLine(
      WidgetTester tester,
      StructuredRunInfo info, {
      VoidCallback? onRetry,
    }) async {
      final c = ProviderContainer(
        overrides: [databaseOverride(memoryDatabase())],
      );
      addTearDown(c.dispose);
      c.read(structuredRunsProvider.notifier).put('s', info);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: SizedBox(
                width: 600,
                child: RunProviderLine(slot: 's', onRetry: onRetry),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return c;
    }

    testWidgets('Codex: modelo, tokens e "custo indisponível"', (tester) async {
      await pumpLine(
        tester,
        const StructuredRunInfo(
          provider: 'codex',
          model: 'gpt-6.1-terra',
          running: false,
          tokens: 14200,
          elapsed: Duration(minutes: 1, seconds: 12),
        ),
      );
      expect(find.text('Codex'), findsOneWidget);
      expect(
        find.text(
          'gpt-6.1-terra · 14 mil tokens · custo indisponível · 1 min 12 s',
        ),
        findsOneWidget,
      );
    });

    testWidgets('Claude Code: custo em US\$ quando o provedor informa', (
      tester,
    ) async {
      await pumpLine(
        tester,
        const StructuredRunInfo(
          provider: 'claude',
          model: 'opus',
          running: false,
          tokens: 900,
          costUsd: 0.42,
        ),
      );
      expect(find.textContaining('US\$ 0,42'), findsOneWidget);
    });

    testWidgets('falha ao iniciar: diz qual e por quê e oferece o outro só '
        'desta vez', (tester) async {
      var retried = 0;
      final c = await pumpLine(
        tester,
        const StructuredRunInfo(
          provider: 'codex',
          model: null,
          running: false,
          failure: StructuredProviderFailure(
            'Falha ao iniciar Codex: sem login',
            provider: 'codex',
            reason: 'Codex sem autenticação. Execute `codex login`.',
            alternative: 'claude',
          ),
        ),
        onRetry: () => retried++,
      );
      expect(find.text('O Codex não pôde rodar esta execução'), findsOneWidget);
      expect(find.textContaining('codex login'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('run-use-other')));
      await tester.pumpAndSettle();
      expect(retried, 1);
      final once = c.read(structuredRunsProvider.notifier).peekOnce('s');
      expect(once?.provider, 'claude');
      // The saved preference does not change.
      expect(
        c.read(appSettingsProvider)[ProviderKind.planner.settingKey],
        isNull,
      );
    });

    testWidgets('modelo sem imagem: avisa e oferece enviar sem os prints '
        '(R6)', (tester) async {
      var retried = 0;
      final c = await pumpLine(
        tester,
        const StructuredRunInfo(
          provider: 'codex',
          model: 'gpt-6-luna',
          running: false,
          failure: StructuredImagesUnsupported(
            'O modelo gpt-6-luna do Codex não lê imagens.',
            provider: 'codex',
            model: 'gpt-6-luna',
            count: 2,
          ),
        ),
        onRetry: () => retried++,
      );
      expect(
        find.text('O modelo gpt-6-luna do Codex não lê imagens.'),
        findsOneWidget,
      );
      expect(find.textContaining('2 prints'), findsOneWidget);
      expect(find.text('Usar o Claude Code desta vez'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('run-send-without-prints')));
      await tester.pumpAndSettle();
      expect(retried, 1);
      expect(
        c.read(structuredRunsProvider.notifier).peekOnce('s')?.dropImages,
        isTrue,
      );
    });
  });
}
