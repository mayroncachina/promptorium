import 'dart:async';

import '../../../ui/providers/provider_logos.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/claude/claude_args.dart';
import '../../../core/claude/run_prefs.dart';
import '../../../data/providers.dart';
import '../../../data/repos/spec_steps_repo.dart';
import '../../../core/providers/agent_registry.dart';
import '../../../ui/widgets/only_provider_tag.dart';
import '../../../core/providers/permission_policy.dart';
import '../../../core/providers/provider_availability.dart';
import '../../../core/providers/provider_preferences.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../project/spec_auto_planner.dart';
import '../../project/project_config.dart';
import '../../project/widgets/gate_policy_section.dart';
import '../../project/widgets/project_config_view.dart'
    show openGatePolicySettings;
import '../../review/widgets/reviewer_run_line.dart';
import '../../review/auto_reviewer.dart' show reviewerApplies;
import '../../settings/settings_sections.dart';
import '../../agents/codex_agent.dart';
import '../../agents/widgets/codex_agent_panel.dart' show CodexAgentSummary;
import '../../sessions/agent_names.dart';
import '../../sessions/session_manager.dart';
import '../../sessions/widgets/composer.dart' show uiPermissionModes;
import '../../sessions/widgets/levels_mode_panel.dart';
import '../../sessions/widgets/session_style.dart';
import '../../critique/critique_service.dart';
import '../../critique/critique_state.dart';
import '../../critique/widgets/critique_badge.dart';
import '../../specs/spec_design.dart' show planCritiqueRequest;
import '../../specs/spec_editor_handle.dart';
import '../../specs/spec_service.dart';
import '../../home/needs_me.dart' show needRunWarningsProvider;
import '../../specs/widgets/plan_critique_section.dart';
import '../../../ui/shell/navigation.dart';
import '../board_rules.dart';
import '../board_screen.dart';
import '../orchestrator/orchestrator_rules.dart';
import '../orchestrator/step_classifier.dart';
import '../orchestrator/step_plan.dart';
import '../orchestrator/step_plan_list.dart';
import '../../../core/codex/codex_probe.dart' show codexSandboxFixCommand;
import '../../../core/providers/structured_run.dart'
    show ProviderKind, providerForKind;
import '../spec_run_provider.dart';
import '../spec_runner.dart';
import 'codex_subagents_dialog.dart';
import 'quota_widgets.dart';

/// Options of a spec run chosen in [RunSpecDialog].
///
/// In Automático (SPEC-035) [auto] is true, [provider] is `claude`, [plan]
/// has one entry per open step, in queue order, and [model] / [effort] are
/// those of the first one; [review] is the model of the automatic reviewer
/// (null when it is off in the project). In Manual, and in "Executar com"
/// the model of Sessões after a failed classification (R14), [auto] is
/// false and [plan] is empty.
typedef RunSpecOptions = ({
  String provider,
  String? agent,
  String model,
  String effort,
  ClaudePermissionMode mode,
  bool auto,
  List<StepPlanEntry> plan,
  StepRule? review,
});

/// Copies the plan of [o] to `spec_steps` (SPEC-035): in Automático each
/// step gets its kind, model, effort, hash and "você escolheu", and starts
/// from the bottom of the ladder; otherwise the plan left by an earlier run
/// in Automático is removed, so the steps run with the model of the form.
Future<void> storeRunPlan(
  SpecStepsRepo repo,
  int specId,
  RunSpecOptions o,
) async {
  if (o.auto) {
    await storePlanEntries(repo, specId, o.plan);
    return;
  }
  await clearStoredPlan(repo, specId);
}

/// Whether running a spec should warn that it has no Plano (SPEC-017 R3):
/// without it every step gets the whole spec and explores the code again,
/// which only pays off for a spec small enough for one session.
bool needsDesignWarning(String? specText, {required int maxSingleSession}) {
  if (specText == null) return false;
  final doc = SpecDocument.parse(specText);
  return doc.design == null && doc.requirements.length > maxSingleSession;
}

/// "Executar" of a card: the first run (or [ask]) opens [RunSpecDialog];
/// later runs reuse the last session's mode / model / effort. A first run of
/// a spec without Plano and with many steps warns first (SPEC-017 R3).
Future<void> runSpec(
  BuildContext context,
  WidgetRef ref,
  SpecCardData data, {
  bool ask = false,
  bool manual = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  // SPEC-037 R10, R13: every way in, not only the card's button.
  if (ref.read(specAutoPlannerProvider).lockOf(data.spec.id) case final lock?) {
    messenger
      ?..hideCurrentSnackBar()
      ..showAppToast(SnackBar(content: Text('${lock.reason}.')));
    return;
  }
  // The agents read the file: the text open in the editor (a fresh Plano,
  // say) is saved first, or "Executar" would run the old file.
  final editor = ref.read(specEditorHandleProvider);
  if (editor.unsaved(data.spec.id)) {
    if (!await editor.saveIfUnsaved(data.spec.id)) {
      messenger
        ?..hideCurrentSnackBar()
        ..showAppToast(
          SnackBar(
            content: Text(
              'Salve ${data.spec.code} antes de executar: os agentes leem o '
              'arquivo.',
            ),
          ),
        );
      return;
    }
    messenger?.showAppToast(
      SnackBar(content: Text('${data.spec.code} salva antes de executar.')),
    );
    if (!context.mounted) return;
  }
  // The card (and its `ref`) may be gone when the user taps the snackbar
  // action: it moves to another column as soon as the session starts.
  final container = ProviderScope.containerOf(context, listen: false);
  // SPEC-123 R4: open questions warn before the run; the warned spec goes
  // to the box "Para você" until answered or run anyway.
  // The workspace at hand (no IO before the dialog); the table only when
  // the list is not loaded.
  final ws =
      container
          .read(workspacesProvider)
          .value
          ?.where((w) => w.id == data.spec.workspaceId)
          .firstOrNull ??
      await container
          .read(workspacesRepoProvider)
          .getById(data.spec.workspaceId);
  if (!context.mounted) return;
  final questions = ws == null
      ? 0
      : container.read(specRunnerProvider).noteOpenQuestionsOf(ws, data.spec);
  if (questions > 0) {
    final choice = await showAppDialog<String>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (_) => _OpenQuestionsDialog(spec: data.spec, count: questions),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'answer') {
      container.read(selectedSpecProvider.notifier).select(data.spec.id);
      container.read(pendingQuestionsProvider.notifier).select(data.spec.id);
      container.read(navigationProvider.notifier).go(AppSection.specs);
      return;
    }
    // Run anyway: the person saw the warning.
    container.read(needRunWarningsProvider.notifier).clear(data.spec.id);
  }
  final max = ref.read(runPrefsProvider).singleSessionMaxSteps;
  // Only a spec with more steps than one session takes can need the
  // warning (the stored requirements say it without reading the file).
  if (data.sessions.isEmpty && data.spec.requirements.length > max) {
    final ws = await ref
        .read(workspacesRepoProvider)
        .getById(data.spec.workspaceId);
    String? text;
    try {
      text = ws == null
          ? null
          : await ref.read(specServiceProvider).read(ws, data.spec);
    } catch (_) {}
    if (!context.mounted) return;
    if (needsDesignWarning(text, maxSingleSession: max)) {
      final choice = await showAppDialog<String>(
        context: context,
        barrierColor: AppColors.scrim,
        builder: (_) => _NoDesignDialog(
          spec: data.spec,
          steps: SpecDocument.parse(text!).requirements.length,
        ),
      );
      if (choice == null || !context.mounted) return;
      if (choice == 'design') {
        container.read(selectedSpecProvider.notifier).select(data.spec.id);
        container.read(pendingDesignProvider.notifier).select(data.spec.id);
        container.read(navigationProvider.notifier).go(AppSection.specs);
        return;
      }
    }
  }
  RunSpecOptions? o;
  if (ask || data.sessions.isEmpty) {
    o = await showAppDialog<RunSpecOptions>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (_) => RunSpecDialog(
        spec: data.spec,
        // "Usar Manual" chooses the provider again (SPEC-109 R8).
        previous: manual ? null : data.sessions.lastOrNull,
        manual: manual,
      ),
    );
    if (o == null) return;
  }
  // SPEC-106 R9: subagents do not run on the Codex — said before the run
  // starts, with the choice for this run only (the provider of a begun run
  // never changes, decision 4).
  if (o != null &&
      !isClaudeCode(o.provider) &&
      recordedSpecProvider(ref.read(appSettingsProvider), data.spec.id) ==
          null) {
    final names = await specSubagentNames(ref, data.spec);
    if (!context.mounted) return;
    final agentLabel = names.isEmpty
        ? null
        : await codexAgentLabelFor(ref, data.spec, o);
    if (!context.mounted) return;
    if (names.isNotEmpty) {
      final choice = await showAppDialog<CodexSubagentsChoice>(
        context: context,
        barrierColor: AppColors.scrim,
        builder: (_) => CodexSubagentsDialog(
          spec: data.spec,
          subagents: names,
          agentLabel: agentLabel,
        ),
      );
      if (choice == null || !context.mounted) return;
      if (choice == CodexSubagentsChoice.claude) o = claudeRunOptions(ref, o);
    }
  }
  // From here on the card may be gone (it moves to another column as soon
  // as the session starts): the container, not its `ref`.
  try {
    if (o != null) {
      await storeRunPlan(
        container.read(specStepsRepoProvider),
        data.spec.id,
        o,
      );
      // The line "Revisão" of the plan, for the automatic reviewer (R4, R8).
      await storeReviewRule(
        container.read(appSettingsProvider.notifier),
        data.spec.id,
        o.auto ? o.review : null,
      );
      final settings = container.read(appSettingsProvider.notifier);
      final modeKey = AppSettingKeys.specAutoMode(data.spec.id);
      o.auto
          ? await settings.set(modeKey, o.mode.cliValue)
          : await settings.remove(modeKey);
      if (manual) {
        await settings.set(specProviderKey(data.spec.id), o.provider);
      }
    }
    final id = await container
        .read(specRunnerProvider)
        .runNext(
          data.spec.id,
          agent: o?.agent ?? data.spec.agentName ?? '',
          model: o?.model,
          effort: o?.effort,
          mode: o?.mode,
          provider: o?.provider,
        );
    if (o != null) {
      await container
          .read(appSettingsProvider.notifier)
          .set(permissionModePreferenceKey(o.provider), o.mode.cliValue);
    }
    messenger
      ?..hideCurrentSnackBar()
      ..showAppToast(
        SnackBar(
          content: Text('Sessão aberta para ${data.spec.code}.'),
          // A snackbar with an action does not go away by itself otherwise.
          persist: false,
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Ver sessão',
            onPressed: () {
              messenger.hideCurrentSnackBar();
              openSessionIn(container, id);
            },
          ),
        ),
      );
  } on SpecRunException catch (e) {
    messenger
      ?..hideCurrentSnackBar()
      ..showAppToast(SnackBar(content: Text(e.message)));
  } on SessionException catch (e) {
    messenger
      ?..hideCurrentSnackBar()
      ..showAppToast(SnackBar(content: Text(e.message)));
  }
}

/// Names of the subagents a run of [spec] would hand to the Claude Code:
/// the spec's own plus the project's defaults (SPEC-106 R9).
Future<List<String>> specSubagentNames(WidgetRef ref, Spec spec) async {
  try {
    final ws = await ref.read(workspacesRepoProvider).getById(spec.workspaceId);
    if (ws == null) return const [];
    final text = await ref.read(specServiceProvider).read(ws, spec);
    final merged = mergeSubagents(
      text == null ? const [] : SpecDocument.parse(text).subagents,
      ProjectConfig.loadSync(ws.path).subagents,
    );
    return {for (final a in merged) a.agent}.toList();
  } catch (_) {
    return const [];
  }
}

/// "flutter-dev · adaptado" of the run's agent on the Codex (null = none).
Future<String?> codexAgentLabelFor(
  WidgetRef ref,
  Spec spec,
  RunSpecOptions o,
) async {
  final name = o.agent;
  if (name == null || name.isEmpty) return null;
  try {
    final ws = await ref.read(workspacesRepoProvider).getById(spec.workspaceId);
    final agents = await ref.read(agentListProvider(ws?.path).future);
    final file = agents.where((a) => a.name == name).firstOrNull?.file;
    if (file == null) return name;
    return codexAgentPlanFrom(
      ref.read(appSettingsProvider),
      file,
      name: name,
      access: AgentAccess.fromClaudeMode(o.mode) ?? AgentAccess.edit,
      runModel: o.model,
      runEffort: effortArg(o.effort),
    ).label;
  } catch (_) {
    return name;
  }
}

/// [o] moved to the Claude Code for this run ("Executar com o Claude
/// Code", R9): the Claude defaults of model and effort, the same agent and
/// mode.
RunSpecOptions claudeRunOptions(WidgetRef ref, RunSpecOptions o) {
  final prefs = ref.read(runPrefsProvider);
  final settings = ref.read(appSettingsProvider);
  const claude = 'claude';
  return (
    provider: claude,
    agent: o.agent,
    model: providerModelFrom(prefs, settings, claude, RunKind.session),
    effort: providerEffortFrom(prefs, settings, claude, RunKind.session),
    mode: o.mode,
    auto: false,
    plan: const <StepPlanEntry>[],
    review: null,
  );
}

/// Agent, model, effort and permission mode of the step sessions of a spec.
/// In Automático (SPEC-035 R1), the plan of the Orquestrador takes the place
/// of provider, model and effort.
class RunSpecDialog extends ConsumerStatefulWidget {
  const RunSpecDialog({
    super.key,
    required this.spec,
    this.previous,
    this.manual = false,
  });

  /// "Usar Manual" (SPEC-109 R8): opens in Manual whatever the preference.
  final bool manual;

  final Spec spec;
  final Session? previous;

  @override
  ConsumerState<RunSpecDialog> createState() => _RunSpecDialogState();
}

class _RunSpecDialogState extends ConsumerState<RunSpecDialog> {
  late final Map<String, String> _settings = ref.read(appSettingsProvider);

  /// SPEC-101 R1, R2: the run's provider (a spec already begun keeps it),
  /// else the kind "Executar spec" > the footer > `claude`.
  late String _provider =
      widget.previous?.provider ??
      specRunProviderFor(
        _settings,
        widget.spec.id,
        workspaceId: widget.spec.workspaceId,
        flows: ref.read(providerFlowsProvider),
      );
  late final String _projectPath =
      ref.read(activeWorkspaceProvider)?.path ?? '';
  late String? _agent =
      widget.spec.agentName ?? ProjectConfig.loadSync(_projectPath).agent;
  late String _model = _isCodex
      ? codexRunModel(_settings, requested: widget.previous?.model)
      : widget.previous?.model ??
            providerModelFrom(
              ref.read(runPrefsProvider),
              _settings,
              _provider,
              RunKind.session,
            );
  late String _effort = _isCodex
      ? codexRunEffort(_settings, _model, requested: widget.previous?.effort)
      : widget.previous?.effort ??
            providerEffortFrom(
              ref.read(runPrefsProvider),
              _settings,
              _provider,
              RunKind.session,
            );
  late ClaudePermissionMode _mode = _auto && _isCodex
      ? _claudeMode()
      : widget.previous == null &&
            levelsDefaultMode(_settings, worktree: true) != null
      // SPEC-118 D3: "Por níveis" when the person made it the default.
      ? ClaudePermissionMode.levels
      : _initialMode(widget.previous?.permissionMode ?? _savedMode(_provider));

  /// The mode Automático opens with when the form is on the Codex: never
  /// the YOLO the Codex may be forced to (SPEC-109 R10).
  ClaudePermissionMode _claudeMode() {
    final saved = ClaudePermissionMode.fromCli(_savedMode('claude'));
    return saved != null && uiPermissionModes.contains(saved)
        ? saved
        : ClaudePermissionMode.defaultMode;
  }

  /// The mode remembered for [provider]; "Por níveis" only when it is the
  /// default (SPEC-118 E2E, D3).
  String? _savedMode(String provider) => rememberedMode(
    ClaudePermissionMode.fromCli(
      ref
          .read(appSettingsProvider.notifier)
          .get(permissionModePreferenceKey(provider)),
    ),
    ref.read(appSettingsProvider),
  )?.cliValue;

  bool _fromAgent = false;

  /// Not the Claude Code: the Codex rules of SPEC-101 (R3–R6).
  bool get _isCodex => !isClaudeCode(_provider);

  /// The OS sandbox of the Codex works on this machine (decision 15).
  bool get _codexSandbox =>
      ref.read(providerAvailabilityProvider(_provider)).value?.sandboxWarning ==
      null;

  ClaudePermissionMode _initialMode(String? stored) {
    final saved = ClaudePermissionMode.fromCli(stored);
    if (_isCodex) return codexRunMode(saved, sandbox: _codexSandbox);
    return saved != null && uiPermissionModes.contains(saved)
        ? saved
        : ClaudePermissionMode.defaultMode;
  }

  void _setProvider(String v) {
    _provider = v;
    final prefs = ref.read(runPrefsProvider);
    if (_isCodex) {
      _model = codexRunModel(_settings);
      _effort = codexRunEffort(_settings, _model);
      // SPEC-106 R8: the spec's agent goes, translated.
      _agent =
          widget.spec.agentName ?? ProjectConfig.loadSync(_projectPath).agent;
    } else {
      _model = providerModelFrom(prefs, _settings, v, RunKind.session);
      _effort = providerEffortFrom(prefs, _settings, v, RunKind.session);
      _agent =
          widget.spec.agentName ?? ProjectConfig.loadSync(_projectPath).agent;
      _fromAgent = false;
    }
    _mode = _initialMode(_savedMode(v));
  }

  /// Automático / Manual (R1): Manual unless "Abrir Executar em Automático".
  /// With the Codex chosen for "Executar spec" it only opens by itself in
  /// Automático when some rule uses the Codex (SPEC-109 R9, R12).
  late bool _auto =
      !widget.manual &&
      ref.read(orchestratorPrefsProvider).autoByDefault &&
      (!_isCodex || ref.read(orchestratorPrefsProvider).usesCodex);

  /// A run begun in Manual on another provider stays there until the Review
  /// (SPEC-101 R2).
  late final bool _fixedManual = switch (recordedSpecProvider(
    _settings,
    widget.spec.id,
  )) {
    final p? => !isClaudeCode(p),
    null => false,
  };

  /// The automatic reviewer is on in the project: last line of the plan.
  late final bool _reviewOn = reviewerApplies(
    ProjectConfig.loadSync(_projectPath),
  );

  /// `revisor:` of the project: the line Revisão (SPEC-102 R3).
  late final ReviewerConfig _reviewer = ProjectConfig.loadSync(_projectPath)
      .reviewer;

  /// What the person chose in the lines of the plan, by step id
  /// ([StepPlanList.reviewStep] for the reviewer). A new classification
  /// never touches them (R4).
  final _picks = <String, StepRule>{};

  late final StepClassifier _classifier = ref.read(
    stepClassifierProvider.notifier,
  );

  /// [StepClassifier.classify] was called and needs its [StepClassifier.cancel].
  bool _classifying = false;

  /// The picks stored by the last plan were read.
  bool _picksLoaded = false;

  /// "Executar" was tapped while classifying: the dialog confirms with the
  /// plan as soon as the classification ends (or shows the failure, R14).
  bool _waiting = false;

  /// The dialog is closing with the plan ([_waiting] ended).
  bool _confirmed = false;

  /// SPEC-115 R15: the critique of the plan, once the file is read; null
  /// for a spec without `## Plano`.
  CritiqueRequest? _critique;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCritique());
  }

  Future<void> _loadCritique() async {
    if (!widget.spec.hasPlan) return;
    final ws = ref.read(activeWorkspaceProvider);
    if (ws == null || ws.id != widget.spec.workspaceId) return;
    String? text;
    try {
      text = await ref.read(specServiceProvider).read(ws, widget.spec);
    } catch (_) {}
    if (!mounted || text == null) return;
    final request = planCritiqueRequest(
      workspace: (id: ws.id, path: ws.path),
      specId: widget.spec.id,
      specCode: widget.spec.code,
      specText: text,
    );
    if (request != null) setState(() => _critique = request);
  }

  /// "Só a base do app" (R16): the dialog closes, Projeto opens.
  void _openKnowledgeBase() {
    final container = ProviderScope.containerOf(context, listen: false);
    Navigator.of(context).pop();
    container.read(navigationProvider.notifier).go(AppSection.project);
  }

  @override
  void dispose() {
    if (_classifying) _classifier.cancel(widget.spec.id);
    super.dispose();
  }

  /// Same rule as Nova sessão: an agent with `model` runs with it; its
  /// `effort` and `permissionMode` are preselected.
  void _pick(String? name, List<AgentRef> agents) {
    _agent = name;
    final a = agents.where((x) => x.name == name).firstOrNull;
    final prefs = ref.read(runPrefsProvider);
    // SPEC-106: on the Codex the table translates model and effort.
    if (!_isCodex) {
      _model = a?.model != null ? 'inherit' : prefs.model(RunKind.session);
      _effort = ClaudeOptions.effortLevels.contains(a?.effort)
          ? a!.effort!
          : prefs.effort(RunKind.session);
    }
    final mode = ClaudePermissionMode.fromCli(a?.permissionMode);
    if (mode != null &&
        mode != ClaudePermissionMode.skipPermissions &&
        uiPermissionModes.contains(mode)) {
      _mode = mode;
    }
  }

  void _setAuto(bool on) => setState(() {
    if (_isCodex && on != _auto) {
      _mode = on ? _claudeMode() : _initialMode(_savedMode(_provider));
    }
    _auto = on;
    if (!on) _waiting = false;
    if (!on && _classifying) {
      _classifying = false;
      _classifier.cancel(widget.spec.id);
    }
  });

  /// Status of the Claude Code for Automático (R15), asked when the dialog
  /// opens (watching the provider starts the check when it is not known
  /// yet): [checking] while it runs; [blocked] is why Automático is off.
  /// Manual never waits for it.
  ({bool checking, String? blocked}) _claudeStatus() {
    final a = ref.watch(providerAvailabilityProvider('claude'));
    final value = a.value;
    if (value != null) {
      return (
        checking: false,
        blocked: value.available
            ? null
            : 'Claude Code ${value.label}. ${value.message}',
      );
    }
    if (a.hasError) {
      return (
        checking: false,
        blocked: 'Não foi possível verificar o Claude Code.',
      );
    }
    return (checking: true, blocked: null);
  }

  /// The project config of the policy line (SPEC-119 R15), read once.
  late final ProjectConfig _policyConfig = ProjectConfig.loadSync(_projectPath);

  void _adjustPolicy() {
    final container = ProviderScope.containerOf(context, listen: false);
    Navigator.of(context).pop();
    openGatePolicySettings(container);
  }

  void _openSettings(SettingsSection section) {
    final container = ProviderScope.containerOf(context, listen: false);
    Navigator.of(context).pop();
    container.read(selectedSettingsSectionProvider.notifier).select(section);
    container.read(navigationProvider.notifier).go(AppSection.settings);
  }

  /// Picks of the last confirmed plan (`user_picked`), read once.
  void _loadPicks(Iterable<SpecStep> rows) {
    if (_picksLoaded) return;
    _picksLoaded = true;
    for (final r in rows) {
      if (r.specId == widget.spec.id && r.userPicked && r.planModel != null) {
        _picks.putIfAbsent(
          r.step,
          () => StepRule(
            r.planModel!,
            r.planEffort ?? 'medium',
            provider: r.planProvider ?? 'claude',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ws = ref.watch(activeWorkspaceProvider);
    final agents =
        ref.watch(agentListProvider(ws?.path)).value ?? const <AgentRef>[];
    if (!_isCodex && !_fromAgent && _agent != null && agents.isNotEmpty) {
      _fromAgent = true;
      _pick(_agent, agents);
    }
    final steps = widget.spec.requirements.length;
    // SPEC-115 R15: a serious step gets the seal in the list of steps.
    final critique = switch (_critique) {
      final r? => ref.watch(critiqueControllerProvider(critiqueTargetOf(r))),
      null => null,
    };
    final runPrefs = ref.watch(runPrefsProvider);
    final single = steps <= runPrefs.singleSessionMaxSteps;
    final (:checking, :blocked) = _claudeStatus();
    // With Automático chosen, the dialog stays in it while the CLI is
    // checked (no Manual in between) and only falls back to Manual when the
    // Claude Code is not available (R15). The provider of the form is only
    // of Manual (SPEC-109 R9).
    final auto = _auto && blocked == null && !_fixedManual;

    Widget field<T>(
      String label,
      String key,
      T value,
      List<(T, String)> items,
      ValueChanged<T> onChanged, {
      Widget? Function(T)? leading,
    }) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          KeyedSubtree(
            key: ValueKey('$key-$value'),
            child: DropdownButtonFormField<T>(
              key: ValueKey(key),
              initialValue: value,
              isDense: true,
              isExpanded: true,
              dropdownColor: AppColors.panelSolid,
              style: const TextStyle(fontSize: 13, color: AppColors.text),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppColors.background,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: const BorderSide(color: AppColors.border),
                ),
              ),
              items: [
                for (final (v, l) in items)
                  DropdownMenuItem(
                    value: v,
                    child: Row(
                      children: [
                        if (leading?.call(v) case final w?) ...[
                          w,
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(l, overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => onChanged(v as T)),
            ),
          ),
        ],
      ),
    );

    // SPEC-101 R4: Editar and YOLO (the spec has its worktree); without
    // the OS sandbox only YOLO (decision 15).
    final codexStatus = _isCodex
        ? ref.watch(providerAvailabilityProvider(_provider)).value
        : null;
    final noSandbox = codexStatus?.sandboxWarning != null;
    // SPEC-101 R1: the Codex runs when available and compatible (SPEC-094).
    final codexUnavailable = codexStatus != null && !codexStatus.available;
    // The sandbox check answers after the dialog opened: a mode that cannot
    // run here becomes the one that can.
    if (_isCodex &&
        !auto &&
        !codexRunModes(sandbox: !noSandbox).contains(_mode)) {
      _mode = codexRunMode(_mode, sandbox: !noSandbox);
    }
    Widget modeField(String provider) => field<ClaudePermissionMode>(
      'Modo de permissão',
      'run-spec-mode',
      _mode,
      [
        for (final m
            in isClaudeCode(provider)
                ? uiPermissionModes
                : codexRunModes(sandbox: !noSandbox))
          (
            m,
            m == ClaudePermissionMode.levels
                ? levelsOptionLabel(capabilitiesFor(provider))
                : isClaudeCode(provider)
                ? permissionModeOption(m, provider: provider)
                : codexRunModeLabel(m),
          ),
      ],
      (v) => _mode = v,
    );

    // SPEC-118 R6: the profile, the project's rules and the invitation.
    Widget bypass(String provider) =>
        _mode == ClaudePermissionMode.skipPermissions
        ? Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              bypassWarning(provider),
              style: TextStyle(fontSize: 11, color: AppColors.red),
            ),
          )
        : _mode == ClaudePermissionMode.levels
        ? LevelsModePanel(projectPath: _projectPath)
        : const SizedBox.shrink();

    final caps = capabilitiesFor(_provider);
    final settingsNow = ref.watch(appSettingsProvider);
    final codexModels = codexCatalogModels(settingsNow);
    final kindProvider = providerForKind(
      settingsNow,
      ProviderKind.runSpec,
      workspaceId: widget.spec.workspaceId,
      flows: ref.watch(providerFlowsProvider),
    );
    // R12: not released for "Executar spec" = does not start, says why.
    final flowLocked =
        widget.previous == null &&
        !ref.watch(providerFlowsProvider).allows(_provider, AppFlow.runSpec);
    final manualFields = <Widget>[
      if (widget.previous != null)
        Text(
          'Provedor: ${caps.displayName}',
          key: const ValueKey('run-spec-provider-fixed'),
        ),
      if (widget.previous == null)
        field<String>(
          'Provedor',
          'run-spec-provider',
          _provider,
          // R11: a provider not released here shows up with the tag.
          [
            ('claude', 'Claude Code'),
            (
              'codex',
              ref.watch(providerFlowsProvider).allows('codex', AppFlow.runSpec)
                  ? 'Codex'
                  : flowLockedLabel('Codex'),
            ),
          ],
          _setProvider,
          leading: (v) => hasProviderIdentity(v) ? ProviderLogo(v) : null,
        ),
      if (flowLocked)
        Padding(
          key: const ValueKey('run-spec-flow-locked'),
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  ref
                      .watch(providerFlowsProvider)
                      .refusal(_provider, caps.displayName, AppFlow.runSpec),
                  style: const TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ),
              SmallButton(
                key: const ValueKey('run-spec-use-claude'),
                label: 'Usar Claude Code',
                onTap: () => setState(() => _setProvider('claude')),
              ),
            ],
          ),
        ),
      if (caps.supports(ProviderCapability.agentFiles)) ...[
        field<String?>(
          _isCodex ? 'Agente' : 'Agente (--agent)',
          'run-spec-agent',
          _agent,
          [
            (null, 'nenhum'),
            for (final a in agents)
              (a.name, a.project ? '${a.name} · projeto' : a.name),
            if (_agent != null && !agents.any((a) => a.name == _agent))
              (_agent, _agent!),
          ],
          (v) => _pick(v, agents),
        ),
        // SPEC-106 R8: the same translation as the session's.
        if (_isCodex)
          if (agents.where((a) => a.name == _agent).firstOrNull?.file
              case final file?)
            CodexAgentSummary(
              codexAgentPlanFrom(
                settingsNow,
                file,
                name: _agent!,
                access: AgentAccess.fromClaudeMode(_mode) ?? AgentAccess.edit,
                runModel: _model,
                runEffort: effortArg(_effort),
                sandboxAvailable: !noSandbox,
              ),
            ),
      ] else
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: [
              const Text(
                'Agente',
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              // SPEC-101 R6: the spec's agent, shown disabled.
              if (widget.spec.agentName ??
                      ProjectConfig.loadSync(_projectPath).agent
                  case final a? when a.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  a,
                  key: const ValueKey('run-spec-agent-disabled'),
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 12,
                    color: AppColors.textDisabled,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Flexible(
                child: OnlyProviderTag(
                  key: const ValueKey('run-spec-agent-only'),
                  provider: 'Claude Code',
                  reason: caps.reasonFor(ProviderCapability.agentFiles),
                ),
              ),
            ],
          ),
        ),
      Row(
        children: [
          Expanded(
            child: _isCodex
                // SPEC-101 R3: the Codex catalog, never a Claude alias.
                ? field<String>(
                    'Modelo · catálogo do Codex',
                    'run-spec-model',
                    _model,
                    [
                      for (final m in {...codexModels, _model})
                        (m, m == 'inherit' ? 'padrão do Codex' : m),
                    ],
                    (v) {
                      _model = v;
                      _effort = codexRunEffort(
                        settingsNow,
                        v,
                        requested: _effort,
                      );
                    },
                  )
                : field<String>('Modelo', 'run-spec-model', _model, [
                    for (final m in {...sessionModels, _model})
                      (m, m == 'inherit' ? 'inherit (padrão)' : m),
                  ], (v) => _model = v),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: field<String>('Esforço', 'run-spec-effort', _effort, [
              for (final e in {
                ...(_isCodex
                    ? codexModelEfforts(settingsNow, _model)
                    : effortChoices),
                _effort,
              })
                (e, effortLabel(e)),
            ], (v) => _effort = v),
          ),
        ],
      ),
      // In Automático the mode is the plan's, not the form's.
      if (!auto) modeField(_provider),
      bypass(_provider),
      if (codexUnavailable)
        Padding(
          key: const ValueKey('run-spec-codex-unavailable'),
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '${caps.displayName} ${codexStatus.label}. ${codexStatus.message}',
            style: const TextStyle(fontSize: 11, color: AppColors.amber),
          ),
        ),
      if (noSandbox)
        Padding(
          key: const ValueKey('run-spec-no-sandbox'),
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Sandbox do Codex indisponível nesta máquina: só o YOLO ou Por '
            'níveis roda, no worktree da spec, e o app commita no fim do '
            'turno. Para '
            'liberar: $codexSandboxFixCommand',
            style: const TextStyle(fontSize: 11, color: AppColors.amber),
          ),
        ),
      // SPEC-101 R2: the provider stays until Review.
      if (_isCodex && !flowLocked)
        _Notice(
          key: const ValueKey('run-spec-fixed-provider'),
          text: fixedProviderNotice(caps.displayName),
        ),
      // P4: begun on one provider, the kind now on another.
      if (widget.previous != null && kindProvider != _provider)
        _Notice(
          key: const ValueKey('run-spec-running-on'),
          text: runningOnNotice(caps.displayName),
        ),
      // SPEC-102 R3: who will review it.
      if (_reviewOn)
        ReviewerRunLine(
          config: _reviewer,
          executedBy: widget.previous?.provider ?? _provider,
        ),
    ];

    void submitManual() => flowLocked || codexUnavailable
        ? null
        : Navigator.of(context).pop((
            provider: _provider,
            // SPEC-106 R8: the agent goes to the Codex too, translated.
            agent: _agent ?? '',
            model: _model,
            effort: _effort,
            mode: _mode,
            auto: false,
            plan: const <StepPlanEntry>[],
            review: null,
          ));

    // --- Automático ----------------------------------------------------------
    final orchestrator = ref.watch(orchestratorPrefsProvider);
    final sessionModel = runPrefs.model(RunKind.session);
    final sessionEffort = runPrefs.effort(RunKind.session);
    final sessionLabel = sessionModel == 'inherit' || sessionModel.isEmpty
        ? 'o modelo padrão'
        : orchestratorModelLabel(sessionModel);
    var quotaProviders = const ['claude'];
    var children = manualFields;
    var actions = <Widget>[
      AmberButton(
        key: const ValueKey('run-spec-submit'),
        label: 'Executar',
        onTap: submitManual,
      ),
    ];
    if (auto && checking) {
      children = [
        const SizedBox(height: 12),
        const Text(
          'Verificando o Claude Code…',
          key: ValueKey('run-spec-auto-checking'),
          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 8),
        StepPlanSkeleton(rows: steps + (_reviewOn ? 1 : 0)),
        modeField('claude'),
        bypass('claude'),
      ];
      actions = [
        SmallButton(
          key: const ValueKey('run-spec-use-manual'),
          label: 'Usar Manual',
          onTap: () => _setAuto(false),
        ),
        const SizedBox(width: 8),
        const AmberButton(
          key: ValueKey('run-spec-submit'),
          label: 'Executar',
          onTap: null,
        ),
      ];
    } else if (auto) {
      final rowsValue = ref.watch(specStepsProvider(widget.spec.workspaceId));
      final rows = rowsValue.value;
      final views = rows == null ? null : stepsOf(widget.spec, rows);
      if (views != null && !_classifying) {
        _classifying = true;
        _loadPicks(rows!);
        unawaited(_classifier.classify(widget.spec, views, rows: rows));
      }
      final cls = ref.watch(stepClassificationProvider(widget.spec.id));
      final status = views == null ? StepClassifierStatus.loading : cls.status;
      final plan = views == null
          ? const <StepPlanEntry>[]
          : buildStepPlan(
              spec: widget.spec,
              steps: views,
              kinds: cls.result?.kinds ?? const {},
              prefs: orchestrator,
              picks: _picks,
            );
      final codexBlocked = ref.watch(planProviderBlockedProvider('codex'));
      final codexInstalled = ref
          .watch(providerAvailabilityProvider('codex'))
          .value;
      final review = _reviewOn
          ? StepPlanEntry(
              step: StepPlanList.reviewStep,
              title: 'Revisão automática do diff',
              kind: StepKind.revisao,
              reason: 'revisa o diff no fim, não é etapa da fila',
              suggested: orchestrator.rule(StepKind.revisao),
              pick: _picks[StepPlanList.reviewStep],
            )
          : null;
      final lines = [...plan, if (!_reviewer.explicitProvider) ?review];
      // R9: lines on the Codex while it cannot run.
      final blockedLines = codexBlocked == null
          ? const <StepPlanEntry>[]
          : [
              for (final e in lines)
                if (!e.rule.isClaude) e,
            ];
      final usesCodex = lines.any((e) => !e.rule.isClaude);
      quotaProviders = [
        if (lines.any((e) => e.rule.isClaude) || orchestrator.divertOnQuota)
          'claude',
        if (usesCodex || orchestrator.divertOnQuota) 'codex',
      ];
      RunSpecOptions confirm() => (
        provider: 'claude',
        agent: _agent ?? '',
        // The first session starts with the first step's plan.
        model: plan.firstOrNull?.rule.model ?? sessionModel,
        effort: plan.firstOrNull?.rule.effort ?? sessionEffort,
        mode: _mode,
        auto: true,
        plan: plan,
        review: review?.rule,
      );
      // "Executar" tapped while classifying: confirm once the plan is in;
      // a failure leaves the choice to the person (R14).
      if (_waiting && status == StepClassifierStatus.failed) _waiting = false;
      if (_waiting && plan.any(blockedLines.contains)) _waiting = false;
      if (_waiting && status == StepClassifierStatus.ready && !_confirmed) {
        _confirmed = true;
        final options = confirm();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).pop(options);
        });
      }
      final rowsCount =
          (views?.where((s) => !s.isDone).length ?? steps) +
          (_reviewOn ? 1 : 0);
      final classifier = orchestrator.classifier;
      final classifierLabel = classifier.isClaude
          ? orchestratorModelLabel(classifier.model)
          : '${planProviderLabel(classifier.provider)} · ${classifier.model}';
      children = [
        const SizedBox(height: 12),
        switch (status) {
          StepClassifierStatus.loading => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Classificando as etapas com $classifierLabel…',
                key: const ValueKey('run-spec-classifying'),
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              StepPlanSkeleton(rows: rowsCount < 1 ? 1 : rowsCount),
            ],
          ),
          StepClassifierStatus.failed => Container(
            key: const ValueKey('run-spec-classify-failed'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.background,
              border: Border.all(color: SessionColors.stopBorder),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Não deu para classificar as etapas: '
                  '${cls.result!.error}.',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 6),
                Text(
                  'Sem classificação, todas as etapas usam o modelo de '
                  'Sessões em Configurações: $sessionLabel · '
                  '${effortLabel(sessionEffort)}.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          StepClassifierStatus.ready => StepPlanList(
            entries: plan,
            // SPEC-102 R3: an explicit `provedor:` beats the plan's rule.
            review: _reviewer.explicitProvider ? null : review,
            onPick: (step, rule) => setState(() => _picks[step] = rule),
            prefs: orchestrator,
            codexBlocked: codexBlocked,
            codexOffered:
                codexInstalled != null &&
                codexInstalled.status != ProviderStatus.missing &&
                ref
                    .watch(providerFlowsProvider)
                    .allows('codex', AppFlow.runSpec),
            hasAgent: _agent != null && _agent!.isNotEmpty,
            badge: critique == null
                ? null
                : (step) => CritiqueBadge.forOption(
                    critique,
                    step,
                    key: ValueKey('step-plan-critique-$step'),
                  ),
          ),
        },
        if (status == StepClassifierStatus.ready && blockedLines.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                SmallButton(
                  key: const ValueKey('run-spec-use-claude-rule'),
                  label: 'Usar a regra do Claude nestas etapas',
                  onTap: () => setState(() {
                    for (final e in blockedLines) {
                      _picks[e.step] = stepPlanOn('claude', e, orchestrator);
                    }
                  }),
                ),
                const SizedBox(width: 8),
                SmallButton(
                  key: const ValueKey('run-spec-plan-providers'),
                  label: 'Abrir Provedores',
                  onTap: () => _openSettings(SettingsSection.providers),
                ),
              ],
            ),
          ),
        if (status == StepClassifierStatus.ready &&
            _reviewOn &&
            _reviewer.explicitProvider)
          ReviewerRunLine(config: _reviewer, executedBy: 'claude', auto: true),
        modeField('claude'),
        bypass('claude'),
        // R10: the mode a step on the Codex runs with.
        if (status == StepClassifierStatus.ready && usesCodex)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              codexInstalled?.sandboxWarning != null
                  ? 'Nas etapas do Codex, sem o sandbox, só o YOLO ou Por '
                        'níveis roda, no worktree da spec, e o app commita no '
                        'fim do turno.'
                  : 'Nas etapas do Codex: '
                        '${codexRunModeLabel(codexRunMode(_mode))}.',
              key: const ValueKey('run-spec-codex-mode'),
              style: TextStyle(
                fontSize: 11,
                color: codexInstalled?.sandboxWarning != null
                    ? AppColors.amber
                    : AppColors.textSecondary,
              ),
            ),
          ),
        if (status == StepClassifierStatus.ready && plan.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              planSessionsLabel(
                planSessions(plan.map((e) => e.rule)),
                rules: plan.map((e) => e.rule),
                divert:
                    orchestrator.divertOnQuota ||
                    orchestrator.divertAbovePercent != null,
              ),
              key: const ValueKey('run-spec-sessions'),
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ),
      ];
      actions = switch (status) {
        StepClassifierStatus.loading => [
          SmallButton(
            key: const ValueKey('run-spec-use-manual'),
            label: 'Usar Manual',
            onTap: () => _setAuto(false),
          ),
          const SizedBox(width: 8),
          // Enabled while classifying (mockup): waits for the plan.
          AmberButton(
            key: const ValueKey('run-spec-submit'),
            label: 'Executar',
            busy: _waiting,
            onTap: () => setState(() => _waiting = true),
          ),
        ],
        StepClassifierStatus.failed => [
          SmallButton(
            key: const ValueKey('run-spec-retry'),
            label: 'Tentar de novo',
            onTap: () {
              final rows = rowsValue.value ?? const <SpecStep>[];
              unawaited(
                _classifier.retry(
                  widget.spec,
                  stepsOf(widget.spec, rows),
                  rows: rows,
                ),
              );
            },
          ),
          const SizedBox(width: 8),
          AmberButton(
            key: const ValueKey('run-spec-fallback'),
            label: 'Executar com $sessionLabel',
            // R14: every step with the model of Sessões, no plan.
            onTap: () => Navigator.of(context).pop((
              provider: 'claude',
              agent: _agent ?? '',
              model: sessionModel,
              effort: sessionEffort,
              mode: _mode,
              auto: false,
              plan: const <StepPlanEntry>[],
              review: null,
            )),
          ),
        ],
        StepClassifierStatus.ready => [
          AmberButton(
            key: const ValueKey('run-spec-submit'),
            label: 'Executar',
            busy: _confirmed,
            // R9: nothing on the Codex goes elsewhere in silence.
            onTap: plan.any(blockedLines.contains)
                ? null
                : () => Navigator.of(context).pop(confirm()),
          ),
        ],
      };
    }

    return Align(
      alignment: const Alignment(0, -0.4),
      child: Material(
        key: const ValueKey('run-spec-dialog'),
        color: AppColors.panel,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: AppColors.border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: SizedBox(
          width: auto ? 800 : (_isCodex ? 560 : 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Executar ${widget.spec.code}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  auto
                      ? '$steps etapas no worktree da spec: cada etapa roda '
                            'com o provedor e o modelo do plano.'
                      : _isCodex
                      ? '$steps etapas no worktree da spec, no '
                            '${caps.displayName}: etapas vizinhas seguem na '
                            'mesma sessão enquanto o contexto deixar.'
                      : single
                      ? '$steps etapas: roda inteira numa sessão, no worktree '
                            'da spec.'
                      : '$steps etapas: uma sessão por etapa, em sequência, '
                            'no worktree da spec. Cada sessão começa com '
                            'contexto limpo.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _RunModeSwitch(
                      auto: auto,
                      autoEnabled:
                          !checking && blocked == null && !_fixedManual,
                      onChanged: _setAuto,
                    ),
                    if (checking && !auto) ...[
                      const SizedBox(width: 10),
                      const Flexible(
                        flex: 4,
                        child: Text(
                          'Verificando o Claude Code…',
                          key: ValueKey('run-spec-auto-checking'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (auto)
                      SmallButton(
                        key: const ValueKey('run-spec-rules'),
                        label: 'Regras em Configurações',
                        onTap: () =>
                            _openSettings(SettingsSection.orchestrator),
                      ),
                  ],
                ),
                if (_fixedManual)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      autoFixedManualHint,
                      key: ValueKey('run-spec-auto-fixed-hint'),
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                // SPEC-109 R9: the quota of the providers of the plan.
                if (auto)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: PlanQuotaHeader(providers: quotaProviders),
                  ),
                // SPEC-119 R15: the policy when a check fails, with
                // "ajustar".
                if (auto)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: GatePolicySummary(
                      config: _policyConfig,
                      onAdjust: _adjustPolicy,
                    ),
                  ),
                if (blocked != null)
                  Container(
                    key: const ValueKey('run-spec-auto-blocked'),
                    margin: const EdgeInsets.only(top: 10),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      border: Border.all(color: AppColors.border),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Automático indisponível: $blocked',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SmallButton(
                          key: const ValueKey('run-spec-open-providers'),
                          label: 'Abrir Provedores',
                          onTap: () => _openSettings(SettingsSection.providers),
                        ),
                      ],
                    ),
                  ),
                ...children,
                // SPEC-115 R15: only advises; Executar stays enabled (R3).
                if (_critique case final request?)
                  Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: PlanCritiqueSection(
                      request: request,
                      onOpenKnowledgeBase: _openKnowledgeBase,
                      advice:
                          'A crítica só aconselha: Executar continua liberado.',
                    ),
                  ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SmallButton(
                      label: 'Cancelar',
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    ...actions,
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A line of information under the form (SPEC-101 R2, P4).
class _Notice extends StatelessWidget {
  const _Notice({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 12),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: AppColors.background,
      border: Border.all(color: AppColors.border),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.info_outline,
          size: 14,
          color: AppColors.textSecondary,
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
      ],
    ),
  );
}

/// Automático / Manual of [RunSpecDialog] (R1, R15).
class _RunModeSwitch extends StatelessWidget {
  const _RunModeSwitch({
    required this.auto,
    required this.autoEnabled,
    required this.onChanged,
  });

  final bool auto;
  final bool autoEnabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget segment(String label, String key, bool on, VoidCallback? onTap) =>
        Semantics(
          button: true,
          selected: on,
          enabled: onTap != null,
          child: Material(
            color: on ? SessionColors.selectedBg : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              key: ValueKey(key),
              borderRadius: BorderRadius.circular(6),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    color: on
                        ? AppColors.text
                        : onTap == null
                        ? AppColors.textDisabled
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.background,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment(
            'Automático',
            'run-spec-auto',
            auto,
            autoEnabled ? () => onChanged(true) : null,
          ),
          const SizedBox(width: 2),
          segment('Manual', 'run-spec-manual', !auto, () => onChanged(false)),
        ],
      ),
    );
  }
}

/// "SPEC-NNN não tem Plano" (SPEC-017 R3): returns `design`, `run` or null.
/// "Executar" with open questions (SPEC-123 R4): answer first, or run
/// anyway. Cancelar and "Responder perguntas" leave the spec in the box.
class _OpenQuestionsDialog extends StatelessWidget {
  const _OpenQuestionsDialog({required this.spec, required this.count});

  final Spec spec;
  final int count;

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const ValueKey('run-open-questions-dialog'),
    backgroundColor: AppColors.panel,
    title: Text(
      count == 1
          ? '${spec.code} tem 1 pergunta em aberto'
          : '${spec.code} tem $count perguntas em aberto',
      style: const TextStyle(fontSize: 16),
    ),
    content: const SizedBox(
      width: 460,
      child: Text(
        'Sem as respostas, o agente decide sozinho o que a spec deixou em '
        'aberto. A spec fica em Para você até as perguntas serem '
        'respondidas.',
        style: TextStyle(fontSize: 13),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancelar'),
      ),
      TextButton(
        key: const ValueKey('run-open-questions-run'),
        onPressed: () => Navigator.of(context).pop('run'),
        child: const Text('Executar mesmo assim'),
      ),
      TextButton(
        key: const ValueKey('run-open-questions-answer'),
        onPressed: () => Navigator.of(context).pop('answer'),
        child: const Text('Responder perguntas'),
      ),
    ],
  );
}

class _NoDesignDialog extends StatelessWidget {
  const _NoDesignDialog({required this.spec, required this.steps});

  final Spec spec;
  final int steps;

  @override
  Widget build(BuildContext context) => AlertDialog(
    key: const ValueKey('run-no-design-dialog'),
    backgroundColor: AppColors.panel,
    title: Text(
      '${spec.code} não tem Plano',
      style: const TextStyle(fontSize: 16),
    ),
    content: SizedBox(
      width: 460,
      child: Text(
        'Sem Plano, cada etapa recebe a spec inteira e explora o código do '
        'zero. Com $steps etapas, isso se repete $steps vezes.\n\n'
        '"Planejar" lê o repositório uma vez e escreve o que já existe e '
        'os arquivos de cada etapa; as sessões passam a receber só o trecho '
        'delas.',
        style: const TextStyle(fontSize: 13),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancelar'),
      ),
      TextButton(
        key: const ValueKey('run-no-design-run'),
        onPressed: () => Navigator.of(context).pop('run'),
        child: const Text('Executar mesmo assim'),
      ),
      TextButton(
        key: const ValueKey('run-no-design-generate'),
        onPressed: () => Navigator.of(context).pop('design'),
        child: const Text('Planejar'),
      ),
    ],
  );
}
