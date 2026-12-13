// SPEC-120 T5 · O que as telas das automações leem e pedem (R13–R16).
//
// One seam between the screens and the rest: the file and the switches (T1),
// the history, the requests and the waiting events of the engine (T3), the
// preview (R14) and the conversion of the old keys (T4). The live one reads
// the real things; widget tests fake it with the data of the mockups.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../activities/automation_pause.dart';
import '../bugs/bug_contract.dart' show BugSchedule;
import '../activities/quota_forecast.dart';
import '../project/project_config.dart';
import 'automation_engine.dart';
import 'automation_preview.dart';
import 'automation_rule.dart';
import 'automation_store.dart';
import 'automation_switches.dart';
import 'automation_templates.dart';

/// T4 · the conversion of `bugs.agendar` and `review.corrigir-ci` into rules
/// (D7, D10). T4 provides the in-place one (the old keys leave the file,
/// comments and the order of the rest stay); until then
/// [ProjectConfigAutomationLegacyConverter] does it with what the
/// [ProjectConfig] already writes.
abstract class AutomationLegacyConverter {
  /// Writes the rules of [items] (the CI one with [fixCiMode], D14) and
  /// takes the old keys out of the file.
  Future<void> convert(
    String workspacePath,
    List<AutomationLegacyItem> items, {
    required AutomationMode fixCiMode,
  });
}

class ProjectConfigAutomationLegacyConverter
    implements AutomationLegacyConverter {
  const ProjectConfigAutomationLegacyConverter();

  @override
  Future<void> convert(
    String workspacePath,
    List<AutomationLegacyItem> items, {
    required AutomationMode fixCiMode,
  }) async {
    for (final i in items) {
      final rule = i.kind == AutomationLegacyKind.fixCi
          ? i.rule.copyWith(mode: fixCiMode)
          : i.rule;
      await AutomationsFile.writeRule(workspacePath, rule);
    }
    final c = ProjectConfig.loadSync(workspacePath);
    await ProjectConfig.save(
      workspacePath,
      c.copyWith(
        bugs: items.any((i) => i.kind == AutomationLegacyKind.bugSchedule)
            ? c.bugs.copyWith(schedule: BugSchedule.off)
            : null,
        autoFixCi: items.any((i) => i.kind == AutomationLegacyKind.fixCi)
            ? false
            : null,
      ),
    );
  }
}

final automationLegacyConverterProvider = Provider<AutomationLegacyConverter>(
  (ref) => const ProjectConfigAutomationLegacyConverter(),
);

/// The rules of a workspace as the tab shows them.
@immutable
class AutomationsView {
  const AutomationsView({
    this.statuses = const [],
    this.lastRuns = const {},
    this.spentToday = const {},
    this.requests = const [],
    this.waiting = const [],
    this.legacy = const [],
    this.quotaUsed,
  });

  /// Every entry of `automacoes:` with its state here (R17, R18, R18b).
  final List<AutomationRuleStatus> statuses;

  /// The newest run of each rule.
  final Map<String, AutomationRunRecord> lastRuns;

  /// Tokens of today, per rule (R9).
  final Map<String, int> spentToday;

  /// The pending requests of the ask mode (R5).
  final List<AutomationRequest> requests;

  /// The events held by "Pausar automáticos" (R11).
  final List<AutomationWaiting> waiting;

  /// The old keys that can become rules (D7, D10).
  final List<AutomationLegacyItem> legacy;

  /// The 5-hour window, 0..1 (R10); null when unknown.
  final double? quotaUsed;

  List<AutomationRule> get rules => [for (final s in statuses) ?s.entry.rule];

  int get spentTotal => spentToday.values.fold(0, (a, b) => a + b);
}

/// The seam of the screens.
abstract class AutomationsBackend {
  Future<AutomationsView> load(Workspace ws);

  /// Writes [rule] and approves it here (R18b): the editor and the
  /// templates.
  Future<void> save(Workspace ws, AutomationRule rule, {bool enabledHere});

  /// Takes the rule [ruleId] out of the file.
  Future<void> remove(Workspace ws, String ruleId);

  /// The switch of a row, "Ligar nesta máquina" and "Deixar desligada".
  Future<void> setEnabled(Workspace ws, AutomationRule rule, bool on);

  /// The history (R15), newest first.
  Future<List<AutomationRunRecord>> runs(Workspace ws);

  /// "Rodar" / "Ignorar" (R5). Returns what to say, when the request could
  /// not run (busy, on hold, gone).
  Future<String?> approve(Workspace ws, String requestId);
  Future<void> ignore(Workspace ws, String requestId);

  /// "Rodar agora" / "Descartar" after the pause (R11).
  Future<void> runWaiting(Workspace ws, String ruleId);
  Future<void> discardWaiting(Workspace ws, String ruleId);

  Future<AutomationPreview> preview(Workspace ws, AutomationRule rule);

  Future<void> convertLegacy(
    Workspace ws,
    List<AutomationLegacyItem> items, {
    required AutomationMode fixCiMode,
  });
}

class LiveAutomationsBackend implements AutomationsBackend {
  LiveAutomationsBackend(this._ref);

  final Ref _ref;

  AutomationRulesService get _rules =>
      _ref.read(automationRulesServiceProvider);
  AutomationSwitches get _switches => _ref.read(automationSwitchesProvider);
  AutomationEngine get _engine => _ref.read(automationEngineProvider);

  @override
  Future<AutomationsView> load(Workspace ws) async {
    final statuses = await _rules.load(ws);
    final runs = await _engine.log.runs(ws.id);
    final last = <String, AutomationRunRecord>{};
    final spent = <String, int>{};
    final now = DateTime.now();
    for (final r in runs) {
      last.putIfAbsent(r.ruleId, () => r);
      final at = r.startedAt.toLocal();
      if (r.result.spends &&
          at.year == now.year &&
          at.month == now.month &&
          at.day == now.day) {
        spent[r.ruleId] = (spent[r.ruleId] ?? 0) + r.tokens;
      }
    }
    final samples = _ref.read(quotaSamplesProvider);
    return AutomationsView(
      statuses: statuses,
      lastRuns: last,
      spentToday: spent,
      requests: await _engine.pendingRequests(ws),
      waiting: await _engine.waiting(ws),
      legacy: automationLegacyItems(ProjectConfig.loadSync(ws.path)),
      quotaUsed: samples.isEmpty ? null : samples.last.used,
    );
  }

  @override
  Future<void> save(
    Workspace ws,
    AutomationRule rule, {
    bool enabledHere = true,
  }) => _rules.save(ws, rule, enabledHere: enabledHere);

  @override
  Future<void> remove(Workspace ws, String ruleId) => _rules.remove(ws, ruleId);

  @override
  Future<void> setEnabled(Workspace ws, AutomationRule rule, bool on) =>
      _switches.setEnabled(ws.id, rule.id, on, rule: on ? rule : null);

  @override
  Future<List<AutomationRunRecord>> runs(Workspace ws) =>
      _engine.log.runs(ws.id);

  @override
  Future<String?> approve(Workspace ws, String requestId) async {
    final out = await _engine.approve(ws, requestId);
    if (out == null) return 'O pedido não vale mais (expirou ou a regra saiu).';
    return switch (out.kind) {
      AutomationCheckKind.busy => 'A regra já está rodando. Tente de novo.',
      AutomationCheckKind.held =>
        'A regra bateu o teto do dia. O pedido continua aqui.',
      _ => null,
    };
  }

  @override
  Future<void> ignore(Workspace ws, String requestId) =>
      _engine.ignore(ws, requestId);

  Future<AutomationRule?> _rule(Workspace ws, String id) async =>
      AutomationsFile.load(ws.path).byId(id);

  @override
  Future<void> runWaiting(Workspace ws, String ruleId) async {
    final rule = await _rule(ws, ruleId);
    if (rule != null) await _engine.runWaiting(ws, rule);
  }

  @override
  Future<void> discardWaiting(Workspace ws, String ruleId) async {
    final rule = await _rule(ws, ruleId);
    if (rule != null) await _engine.discardWaiting(ws, rule);
  }

  @override
  Future<AutomationPreview> preview(Workspace ws, AutomationRule rule) =>
      _ref.read(automationPreviewerProvider).preview(ws, rule);

  @override
  Future<void> convertLegacy(
    Workspace ws,
    List<AutomationLegacyItem> items, {
    required AutomationMode fixCiMode,
  }) async {
    await _ref
        .read(automationLegacyConverterProvider)
        .convert(ws.path, items, fixCiMode: fixCiMode);
    // What this machine converted is what it approved (R18b).
    final config = AutomationsFile.load(ws.path);
    for (final i in items) {
      final rule = config.byId(i.rule.id);
      if (rule != null) {
        await _switches.setEnabled(ws.id, rule.id, true, rule: rule);
      }
    }
    _ref.invalidate(projectConfigProvider(ws.path));
  }
}

final automationsBackendProvider = Provider<AutomationsBackend>(
  LiveAutomationsBackend.new,
);

/// The tab's data of a workspace; invalidated after every change.
final automationsViewProvider = FutureProvider.autoDispose
    .family<AutomationsView, Workspace>(
      (ref, ws) => ref.watch(automationsBackendProvider).load(ws),
    );

/// "Pausar automáticos" as the screens read it (SPEC-076 R8, D16).
final automationsPausedViewProvider = Provider<bool>(
  (ref) => ref.watch(automationPausedProvider),
);

/// The automations of every workspace, for the bell and Atividades (R11,
/// R16). Re-read every minute (the requests expire).
final automationAllViewsProvider =
    StreamProvider.autoDispose<List<(Workspace, AutomationsView)>>((
      ref,
    ) async* {
      final backend = ref.watch(automationsBackendProvider);
      final workspaces = ref.watch(workspacesProvider).value ?? const [];
      Future<List<(Workspace, AutomationsView)>> read() async => [
        for (final ws in workspaces) (ws, await backend.load(ws)),
      ];
      yield await read();
      await for (final _ in Stream<void>.periodic(const Duration(minutes: 1))) {
        yield await read();
      }
    });

/// The pending requests of every workspace (R16): the "precisa de você" of
/// Atividades and the bell.
final automationAllRequestsProvider =
    Provider.autoDispose<List<(Workspace, AutomationRequest)>>(
      (ref) => [
        for (final (ws, view)
            in ref.watch(automationAllViewsProvider).value ?? const [])
          for (final r in view.requests) (ws, r),
      ],
    );

/// What the Projeto › Automações tab was asked to open from outside (the
/// bell, Atividades, the Bugs tab).
enum AutomationsPage { rules, history }

class AutomationsRequest extends Notifier<AutomationsPage?> {
  @override
  AutomationsPage? build() => null;

  void open(AutomationsPage page) => state = page;

  AutomationsPage? consume() {
    final p = state;
    if (p != null) state = null;
    return p;
  }
}

final automationsRequestProvider =
    NotifierProvider<AutomationsRequest, AutomationsPage?>(
      AutomationsRequest.new,
    );

/// R16 · "por regra": what each rule started, so Atividades marks the row.
/// The adapters of the actions (T4) mark the session of a CI fix
/// ([markSession]) when they start it.
class AutomationActivityOrigins extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  /// The session [sessionId] runs because of the rule named [ruleName].
  void markSession(String sessionId, String ruleName) =>
      state = {...state, sessionId: ruleName};

  void clearSession(String sessionId) {
    if (!state.containsKey(sessionId)) return;
    state = {...state}..remove(sessionId);
  }
}

final automationActivityOriginsProvider =
    NotifierProvider<AutomationActivityOrigins, Map<String, String>>(
      AutomationActivityOrigins.new,
    );
