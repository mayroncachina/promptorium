import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/claude/managed_hooks.dart';
import 'package:promptorium/core/codex/codex_hooks.dart';
import 'package:promptorium/core/providers/agent_registry.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/core/providers/permission_policy.dart'
    show permissionModePreferenceKey;
import 'package:promptorium/core/providers/provider_preferences.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/sessions/new_session_dialog.dart';
import 'package:promptorium/features/sessions/widgets/levels_mode_panel.dart'
    show levelsDefaultKey;
import 'package:promptorium/features/sessions/widgets/session_style.dart'
    show AmberButton;
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

Future<ProviderContainer> _open(
  WidgetTester tester, {
  ProviderFlows flows = ProviderFlows.defaults,
  String? sandboxWarning,
  Map<String, String> settings = const {},
}) async {
  tester.view.physicalSize = const Size(1600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = ProviderContainer(
    overrides: [
      providerFlowsProvider.overrideWithValue(flows),
      databaseOverride(memoryDatabase()),
      providerAvailabilityProvider.overrideWith(
        (ref, id) async => ProviderAvailability(
          ProviderStatus.ready,
          'Pronto',
          sandboxWarning: id == 'codex' ? sandboxWarning : null,
        ),
      ),
    ],
  );
  addTearDown(c.dispose);
  await c.read(appSettingsProvider.notifier).load();
  await c
      .read(appSettingsProvider.notifier)
      .set(providerPreferenceKey(null), 'codex');
  for (final MapEntry(:key, :value) in settings.entries) {
    await c.read(appSettingsProvider.notifier).set(key, value);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: NewSessionDialog()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

Finder _key(String k) => find.byKey(ValueKey(k));

ClaudePermissionMode? _mode(WidgetTester tester) => tester
    .widget<DropdownButtonFormField<ClaudePermissionMode>>(
      _key('new-session-mode'),
    )
    .initialValue;

void main() {
  testWidgets('SPEC-106 R8: with the Codex the agent selector comes back', (
    tester,
  ) async {
    await _open(
      tester,
      flows: ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions}),
    );
    expect(_key('new-session-agent'), findsOneWidget);
    expect(_key('new-session-agent-only'), findsNothing);
    expect(find.text('Agente'), findsOneWidget);
    expect(_key('new-session-flow-locked'), findsNothing);
  });

  testWidgets('SPEC-094 R12: a locked flow never starts and offers Claude', (
    tester,
  ) async {
    // Codex switched off ("Desligar o Codex", SPEC-096 P1).
    await _open(tester, flows: ProviderFlows.defaults.copyWith('codex', {}));
    expect(_key('new-session-flow-locked'), findsOneWidget);
    expect(find.textContaining('Sessões ainda não roda com o Codex'), findsOne);
    await tester.tap(_key('new-session-provider'));
    await tester.pumpAndSettle();
    expect(find.text('Codex · Só Claude Code por enquanto'), findsWidgets);
    await tester.tap(find.text('Claude Code').last);
    await tester.pumpAndSettle();
    expect(_key('new-session-flow-locked'), findsNothing);
    expect(_key('new-session-agent'), findsOneWidget);
  });

  testWidgets('SPEC-094 R7a: without sandbox only YOLO in a worktree, with '
      'the command and "Verificar de novo"', (tester) async {
    final c = await _open(
      tester,
      flows: ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions}),
      sandboxWarning: 'bubblewrap sem user namespaces',
    );
    expect(_key('new-session-no-sandbox'), findsOneWidget);
    expect(
      find.textContaining('Sandbox do Codex indisponível'),
      findsOneWidget,
    );
    expect(
      find.textContaining('apparmor_restrict_unprivileged_userns=0'),
      findsOneWidget,
    );
    await tester.tap(_key('new-session-mode'));
    await tester.pumpAndSettle();
    // Perguntar / Editar / Planejar are not offered; YOLO is.
    expect(
      find.textContaining('editar — escreve com confirmação'),
      findsNothing,
    );
    expect(find.textContaining('planejar — o sandbox'), findsNothing);
    await tester.tap(find.textContaining('YOLO').last);
    await tester.pumpAndSettle();
    final mode = tester.widget<DropdownButtonFormField<ClaudePermissionMode>>(
      _key('new-session-mode'),
    );
    expect(mode.initialValue, ClaudePermissionMode.skipPermissions);
    // "Verificar de novo" redoes the detection (no quota: no turn).
    var checks = 0;
    c.listen(
      providerAvailabilityProvider('codex'),
      (_, _) => checks++,
      fireImmediately: false,
    );
    await tester.tap(find.text('Verificar de novo'));
    await tester.pumpAndSettle();
    expect(checks, greaterThan(0));
  });

  testWidgets('SPEC-096 R9, R10: Codex in a worktree shows the writable roots '
      '(the slice of the git common dir) and none without a worktree', (
    tester,
  ) async {
    await _open(tester);
    expect(_key('new-session-flow-locked'), findsNothing);
    expect(_key('new-session-writable-roots'), findsOneWidget);
    expect(
      find.textContaining('worktrees/<wt>, objects, refs, logs'),
      findsOneWidget,
    );
    await tester.tap(_key('new-session-worktree'));
    await tester.pumpAndSettle();
    expect(_key('new-session-writable-roots'), findsNothing);
  });

  testWidgets('SPEC-103 R7: Codex YOLO without native hooks warns before '
      'starting; with native hooks it does not', (tester) async {
    final c = await _open(
      tester,
      flows: ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions}),
    );
    expect(_key('new-session-yolo-no-hooks'), findsNothing);
    await tester.tap(_key('new-session-mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('YOLO').last);
    await tester.pumpAndSettle();
    expect(_key('new-session-yolo-no-hooks'), findsOneWidget);
    expect(
      find.textContaining('No Codex sem hooks, o YOLO não bloqueia comandos'),
      findsOneWidget,
    );
    c
        .read(codexHookStatusProvider.notifier)
        .set(
          'outra',
          CodexHookStatus(
            mode: CodexHookMode.native,
            planned: ManagedHook.values.toSet(),
            active: ManagedHook.values.toSet(),
            at: DateTime.now(),
          ),
        );
    await tester.pumpAndSettle();
    expect(_key('new-session-yolo-no-hooks'), findsNothing);
  });

  testWidgets('SPEC-118 E2E: without the sandbox "Por níveis" starts the '
      'Codex too (R6: full access + untrusted, no sandbox needed)', (
    tester,
  ) async {
    await _open(
      tester,
      flows: ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions}),
      sandboxWarning: 'bubblewrap sem user namespaces',
    );
    expect(find.textContaining('(YOLO ou Por níveis)'), findsOneWidget);
    await tester.tap(_key('new-session-mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Por níveis').last);
    await tester.pumpAndSettle();
    expect(_mode(tester), ClaudePermissionMode.levels);
    expect(
      tester.widget<AmberButton>(_key('new-session-submit')).onTap,
      isNotNull,
    );
  });

  testWidgets('SPEC-118 E2E (D3): a remembered "Por níveis" is not '
      'preselected unless it is the default', (tester) async {
    final flows = ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions});
    final saved = <String, String>{
      permissionModePreferenceKey('codex'):
          ClaudePermissionMode.levels.cliValue,
    };
    await _open(tester, flows: flows, settings: saved);
    expect(_mode(tester), ClaudePermissionMode.defaultMode);
  });

  testWidgets('SPEC-118 E2E (D3): with "Usar como padrão" it is', (
    tester,
  ) async {
    await _open(
      tester,
      flows: ProviderFlows.defaults.copyWith('codex', {AppFlow.sessions}),
      settings: {
        permissionModePreferenceKey('codex'):
            ClaudePermissionMode.levels.cliValue,
        levelsDefaultKey: '1',
      },
    );
    expect(_mode(tester), ClaudePermissionMode.levels);
  });
}
