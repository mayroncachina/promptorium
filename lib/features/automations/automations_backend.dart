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
import '../activities/quota_forecast.dart';
import '../project/project_config.dart';
import 'automation_actions.dart' show AutomationLinks;
import 'automation_engine.dart';
import 'automation_preview.dart';
import 'automation_rule.dart';
import 'automation_store.dart';
import 'automation_switches.dart';
import 'automation_migration.dart';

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
    this.origins = const {},
  });

  /// R16: link (see [AutomationLinks]) → name of the rule that started it.
  final Map<String, String> origins;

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
  final List<LegacyAutomation> legacy;

  /// The 5-hour window, 0..1 (R10); null when unknown.
  final double? quotaUsed;

  List<AutomationRule> get rules => [for (final s in statuses) ?s.entry.rule];

  int get spentTotal => spentToday.values.fold(0, (a, b) => a + b);
}

/// The seam of the screens.
abstract class AutomationsBackend {
  Future<AutomationsView> load(Workspace ws);

  /// The workspace id whenever a run is recorded or a request changes: the
  /// views re-read on it, without leaving the tab (N1) and without waiting
  /// for the minute of Atividades (N3).
  Stream<int> get changes;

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

  /// R16: link → name of the rule that started it ("por regra").
  Future<Map<String, String>> origins(int workspaceId);

  /// T4's conversion ([AutomationMigration.convert]); the CI rule keeps
  /// [fixCiMode] (D14: automatic unless the person picks Perguntar).
  Future<void> convertLegacy(Workspace ws, {required AutomationMode fixCiMode});
}

class LiveAutomationsBackend implements AutomationsBackend {
  LiveAutomationsBackend(this._ref);

  final Ref _ref;

  AutomationRulesService get _rules =>
      _ref.read(automationRulesServiceProvider);
  AutomationSwitches get _switches => _ref.read(automationSwitchesProvider);
  AutomationEngine get _engine => _ref.read(automationEngineProvider);

  @override
  Stream<int> get changes => _engine.changes;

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
      legacy: await _ref.read(automationMigrationProvider).pending(ws),
      quotaUsed: samples.isEmpty ? null : samples.last.used,
      origins: await origins(ws.id),
    );
  }

  @override
  Future<Map<String, String>> origins(int workspaceId) =>
      _engine.log.origins(workspaceId);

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
    Workspace ws, {
    required AutomationMode fixCiMode,
  }) async {
    final rules = await _ref.read(automationMigrationProvider).convert(ws);
    for (final r in rules) {
      if (r.action == AutomationAction.fixCi && r.mode != fixCiMode) {
        await _rules.save(ws, r.copyWith(mode: fixCiMode));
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
    .family<AutomationsView, Workspace>((ref, ws) {
      final backend = ref.watch(automationsBackendProvider);
      // N1: a run that ends (or a request answered elsewhere) re-reads the
      // tab while it is open.
      final sub = backend.changes.listen((id) {
        if (id == ws.id) ref.invalidateSelf();
      });
      ref.onDispose(sub.cancel);
      return backend.load(ws);
    });

/// "Pausar automáticos" as the screens read it (SPEC-076 R8, D16).
final automationsPausedViewProvider = Provider<bool>(
  (ref) => ref.watch(automationPausedProvider),
);

/// The automations of every workspace, for the bell and Atividades (R11,
/// R16). Re-read every minute (the requests expire) and at once when a
/// request is left or a run ends (N3).
final automationAllViewsProvider =
    FutureProvider.autoDispose<List<(Workspace, AutomationsView)>>((ref) async {
      final timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
      ref.onDispose(timer.cancel);
      final backend = ref.watch(automationsBackendProvider);
      final sub = backend.changes.listen((_) => ref.invalidateSelf());
      ref.onDispose(sub.cancel);
      final workspaces = ref.watch(workspacesProvider).value ?? const [];
      return [for (final ws in workspaces) (ws, await backend.load(ws))];
    });

/// The pending requests of every workspace (R16): the "precisa de você" of
/// Atividades and the bell.
final automationAllRequestsProvider =
    Provider.autoDispose<List<(Workspace, AutomationRequest)>>(
      (ref) => [
        for (final (Workspace ws, AutomationsView view)
            in ref.watch(automationAllViewsProvider).value ??
                const <(Workspace, AutomationsView)>[])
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

/// R16 · "por regra" of a workspace: link (see [AutomationLinks]) → name of
/// the rule that started it, as the actions recorded it
/// ([AutomationRunRequest.started]) — the Bugs tab and the spec read it.
final automationOriginsProvider = FutureProvider.autoDispose
    .family<Map<String, String>, int>((ref, workspaceId) async {
      try {
        return await ref.watch(automationsBackendProvider).origins(workspaceId);
      } catch (e) {
        debugPrint('Automações: origens de $workspaceId — $e');
        return const {};
      }
    });

/// R16 · "por regra" in Atividades: the sessions a rule's CI fix or rerun
/// runs in ([AutomationLinks.ci]), session id → rule name.
final automationActivityOriginsProvider =
    Provider.autoDispose<Map<String, String>>((ref) {
      final out = <String, String>{};
      for (final (Workspace _, AutomationsView view)
          in ref.watch(automationAllViewsProvider).value ??
              const <(Workspace, AutomationsView)>[]) {
        for (final MapEntry(key: link, value: rule) in view.origins.entries) {
          if (AutomationLinks.parse(link) case ('ci', final session)) {
            out[session] = rule;
          }
        }
      }
      return out;
    });
