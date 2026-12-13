// SPEC-120 T1 · "Ligada nesta máquina" (R17, R18) and the file API.
//
// The rules live in the repository; whether each one runs on this machine
// lives in `app_settings`, per workspace and per rule. A rule this machine
// never saw (a teammate committed it) starts off, with "Regra nova do
// projeto: ligar?" (R18, D8). A rule saved here starts with the state the
// caller asks (on, by default).
//
// SPEC-120 T3 · R18b, D15. Turning a rule on here (or saving it with the
// editor of this machine) keeps its fingerprint: the event, the conditions,
// the action with its parameters, the mode and the caps; not the name. A
// file that arrives with another fingerprint (a teammate changed the rule)
// turns the rule off here, as [AutomationLocalState.changed], with what
// changed, until the person reviews it and turns it on again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/repos/app_settings_repo.dart';
import '../project/project_config.dart';
import 'automation_rule.dart';

/// `app_settings`: `1` / `0` = the rule [ruleId] on / off on this machine
/// for the workspace; absent = never seen here.
String automationEnabledKey(int workspaceId, String ruleId) =>
    'automacoes.ligada.$workspaceId.$ruleId';

/// `app_settings`: the fingerprint ([automationFingerprint]) of the rule
/// as this machine approved it (R18b).
String automationFingerprintKey(int workspaceId, String ruleId) =>
    'automacoes.impressao.$workspaceId.$ruleId';

/// `app_settings`: the recovery cursor of the rule (R8), with the event it
/// belongs to (`{"quando": …, "cursor": …}`).
String automationCursorKey(int workspaceId, String ruleId) =>
    'automacoes.cursor.$workspaceId.$ruleId';

/// `app_settings`: the events held by "Pausar automáticos" (R11), waiting
/// for "Rodar agora" or "Descartar" (`{"n": …, "desde": …}`).
String automationWaitingKey(int workspaceId, String ruleId) =>
    'automacoes.esperando.$workspaceId.$ruleId';

/// `app_settings`: why the rule is on hold (`{"motivo": "cota"|"dia", …}`),
/// so the history and the bell say it once (R9, R10).
String automationHoldKey(int workspaceId, String ruleId) =>
    'automacoes.espera.$workspaceId.$ruleId';

// --- fingerprint (R18b) ------------------------------------------------------------

/// What R18b compares, in a stable order. The name and the id are not part
/// of it: renaming never turns a rule off.
Map<String, Object> automationFingerprintMap(AutomationRule rule) => {
  'quando': rule.event.key,
  'se': rule.conditions.toYamlMap(),
  'faca': rule.action.key,
  'com': rule.params.toYamlMap(),
  'modo': rule.mode.key,
  'teto-tokens': rule.tokenCap,
  'teto-dia': rule.dailyCap,
};

String automationFingerprint(AutomationRule rule) =>
    jsonEncode(automationFingerprintMap(rule));

/// A part of a rule that changed in the project (R18b), for "Regra alterada
/// no projeto: revisar e ligar?".
enum AutomationRuleChange {
  event('quando', 'evento'),
  conditions('se', 'condições'),
  action('faca', 'ação'),
  params('com', 'parâmetros da ação'),
  mode('modo', 'modo'),
  tokenCap('teto-tokens', 'teto por execução'),
  dailyCap('teto-dia', 'teto do dia');

  const AutomationRuleChange(this.key, this.label);

  /// The key in [automationFingerprintMap].
  final String key;
  final String label;
}

/// What differs between the fingerprint [approved] and [rule] (empty when
/// they are the same; every part when [approved] does not parse).
List<AutomationRuleChange> automationRuleChanges(
  String approved,
  AutomationRule rule,
) {
  Map<String, Object?>? before;
  try {
    final j = jsonDecode(approved);
    if (j is Map) before = j.cast<String, Object?>();
  } on FormatException {
    before = null;
  }
  final now = automationFingerprintMap(rule);
  return [
    for (final c in AutomationRuleChange.values)
      if (before == null || jsonEncode(before[c.key]) != jsonEncode(now[c.key]))
        c,
  ];
}

/// The state of a rule on this machine.
enum AutomationLocalState {
  on,
  off,

  /// Came from the repository and was never turned on or off here: off,
  /// with the "nova do projeto" notice.
  unseen,

  /// Turned on here, but the file now says something else (R18b): off,
  /// with "Regra alterada no projeto: revisar e ligar?" and
  /// [AutomationRuleStatus.changes].
  changed,
}

/// A rule of the file with its state on this machine.
@immutable
class AutomationRuleStatus {
  const AutomationRuleStatus(this.entry, this.local, {this.changes = const []});

  final AutomationEntry entry;
  final AutomationLocalState local;

  /// [AutomationLocalState.changed]: what a teammate changed (R18b).
  final List<AutomationRuleChange> changes;

  /// Runs here: valid and turned on here. An invalid rule never runs (R17).
  bool get enabledHere => entry.isValid && local == AutomationLocalState.on;

  /// "Regra nova do projeto: ligar?" (R18).
  bool get isNewFromProject =>
      entry.isValid && local == AutomationLocalState.unseen;

  /// "Regra alterada no projeto: revisar e ligar?" (R18b).
  bool get isChangedInProject =>
      entry.isValid && local == AutomationLocalState.changed;
}

/// The per-machine switches (R18).
class AutomationSwitches {
  AutomationSwitches(this._settings);

  final AppSettingsRepo _settings;

  Future<AutomationLocalState> stateOf(int workspaceId, String ruleId) async =>
      switch (await _settings.get(automationEnabledKey(workspaceId, ruleId))) {
        '1' => AutomationLocalState.on,
        '0' => AutomationLocalState.off,
        _ => AutomationLocalState.unseen,
      };

  /// Turns the rule [ruleId] on or off here. With [rule], its fingerprint
  /// becomes the approved one (R18b): pass it whenever the person turns a
  /// rule on, or a [AutomationLocalState.changed] rule stays off.
  ///
  /// Turning on a rule that was not running here (off, new, changed) forgets
  /// its recovery cursor and its waiting events: what happened while it was
  /// off is not news (R8). A rule edited while on keeps them, unless its
  /// event changed (the cursor and the events are of the old event; the
  /// editor says so before saving): the merges between the last look and
  /// "Salvar regra" are not lost.
  Future<void> setEnabled(
    int workspaceId,
    String ruleId,
    bool on, {
    AutomationRule? rule,
  }) async {
    if (on) {
      final was = await stateOf(workspaceId, ruleId);
      final approved = await _settings.get(
        automationFingerprintKey(workspaceId, ruleId),
      );
      final changes =
          rule == null ||
              approved == null ||
              approved == automationFingerprint(rule)
          ? const <AutomationRuleChange>[]
          : automationRuleChanges(approved, rule);
      if (was != AutomationLocalState.on ||
          changes.contains(AutomationRuleChange.event)) {
        await _forgetRun(workspaceId, ruleId);
      } else if (changes.contains(AutomationRuleChange.dailyCap) ||
          changes.contains(AutomationRuleChange.tokenCap)) {
        // A hold of the old caps is looked at again with the new ones.
        await _settings.remove(automationHoldKey(workspaceId, ruleId));
      }
    }
    if (rule != null) {
      await _settings.set(
        automationFingerprintKey(workspaceId, ruleId),
        automationFingerprint(rule),
      );
    }
    await _settings.set(
      automationEnabledKey(workspaceId, ruleId),
      on ? '1' : '0',
    );
  }

  Future<void> _forgetRun(int workspaceId, String ruleId) async {
    await _settings.remove(automationCursorKey(workspaceId, ruleId));
    await _settings.remove(automationWaitingKey(workspaceId, ruleId));
    await _settings.remove(automationHoldKey(workspaceId, ruleId));
  }

  /// Drops the state of a rule removed from the file.
  Future<void> forget(int workspaceId, String ruleId) async {
    await _settings.remove(automationEnabledKey(workspaceId, ruleId));
    await _settings.remove(automationFingerprintKey(workspaceId, ruleId));
    await _forgetRun(workspaceId, ruleId);
  }

  /// The state of [entry] here, comparing its fingerprint with the approved
  /// one (R18b). A rule turned on before fingerprints existed adopts the
  /// current one.
  Future<AutomationRuleStatus> statusOf(
    int workspaceId,
    AutomationEntry entry,
  ) async {
    final id = entry.id;
    if (id == null) {
      return AutomationRuleStatus(entry, AutomationLocalState.unseen);
    }
    final local = await stateOf(workspaceId, id);
    final rule = entry.rule;
    if (local != AutomationLocalState.on || rule == null) {
      return AutomationRuleStatus(entry, local);
    }
    final key = automationFingerprintKey(workspaceId, id);
    final approved = await _settings.get(key);
    final now = automationFingerprint(rule);
    if (approved == null) {
      await _settings.set(key, now);
      return AutomationRuleStatus(entry, local);
    }
    if (approved == now) return AutomationRuleStatus(entry, local);
    final changes = automationRuleChanges(approved, rule);
    // Same fingerprint by value but another spelling: nothing changed.
    if (changes.isEmpty) return AutomationRuleStatus(entry, local);
    return AutomationRuleStatus(
      entry,
      AutomationLocalState.changed,
      changes: changes,
    );
  }

  /// Every entry of [config] with its state here (entries without an id
  /// are [AutomationLocalState.unseen]; they are invalid anyway).
  Future<List<AutomationRuleStatus>> statuses(
    int workspaceId,
    AutomationsConfig config,
  ) async => [for (final e in config.entries) await statusOf(workspaceId, e)];

  /// The rules that run on this machine.
  Future<List<AutomationRule>> enabledRules(
    int workspaceId,
    AutomationsConfig config,
  ) async => [
    for (final s in await statuses(workspaceId, config))
      if (s.enabledHere) s.entry.rule!,
  ];
}

final automationSwitchesProvider = Provider(
  (ref) => AutomationSwitches(ref.watch(appSettingsRepoProvider)),
);

// --- the file -------------------------------------------------------------------

/// Reads and writes `automacoes:` of `.promptorium/config.yml` of a
/// workspace, keeping the rest of the file as it is.
abstract final class AutomationsFile {
  static File _file(String workspacePath) =>
      File('$workspacePath/${ProjectConfig.filePath}');

  /// The rules of the workspace (none when the file is absent).
  static AutomationsConfig load(String workspacePath) {
    try {
      final f = _file(workspacePath);
      return f.existsSync()
          ? AutomationsConfig.parse(f.readAsStringSync())
          : const AutomationsConfig();
    } on FileSystemException {
      return const AutomationsConfig();
    }
  }

  /// Writes [rule] (replacing the one with the same id). Throws
  /// [FormatException] when the file is not YAML.
  static Future<void> writeRule(String workspacePath, AutomationRule rule) =>
      _update(workspacePath, (t) => AutomationsYaml.upsert(t, rule));

  /// Removes the rule [id] from the file.
  static Future<void> removeRule(String workspacePath, String id) =>
      _update(workspacePath, (t) => AutomationsYaml.remove(t, id));

  static Future<void> _update(
    String workspacePath,
    String Function(String text) edit,
  ) async {
    final f = _file(workspacePath);
    final before = await f.exists() ? await f.readAsString() : '';
    final after = edit(before);
    if (after == before) return;
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(after, flush: true);
    await tmp.rename(f.path);
  }
}

/// Watches the config.yml of a workspace (M1): a rule written by hand or a
/// teammate's commit shows up in the tab without leaving the screen. A
/// cheap look at the modification time and the size every [every]: the
/// file is replaced by a rename when saved (here and by many editors),
/// which a watch on the file itself loses.
class AutomationsFileWatch {
  AutomationsFileWatch(
    String workspacePath,
    this._onChange, {
    Duration every = const Duration(seconds: 2),
  }) : _file = AutomationsFile._file(workspacePath) {
    _last = _stamp();
    _timer = Timer.periodic(every, (_) => check());
  }

  final File _file;
  final void Function() _onChange;
  late final Timer _timer;
  String? _last;

  String? _stamp() {
    try {
      final st = _file.statSync();
      if (st.type == FileSystemEntityType.notFound) return null;
      return '${st.modified.microsecondsSinceEpoch}:${st.size}';
    } on FileSystemException {
      return null;
    }
  }

  /// Calls back when the file changed since the last look.
  void check() {
    final now = _stamp();
    if (now == _last) return;
    _last = now;
    _onChange();
  }

  void dispose() => _timer.cancel();
}

/// Saving and removing a rule: the file plus the switch of this machine.
class AutomationRulesService {
  AutomationRulesService(this._switches);

  final AutomationSwitches _switches;

  /// Writes [rule] into the config.yml of the workspace and records it as
  /// [enabledHere] on this machine (a rule made here is not "nova do
  /// projeto"). What this machine saved is what it approved: its
  /// fingerprint is kept (R18b).
  Future<void> save(
    Workspace workspace,
    AutomationRule rule, {
    bool enabledHere = true,
  }) async {
    await AutomationsFile.writeRule(workspace.path, rule);
    await _switches.setEnabled(workspace.id, rule.id, enabledHere, rule: rule);
  }

  Future<void> remove(Workspace workspace, String ruleId) async {
    await AutomationsFile.removeRule(workspace.path, ruleId);
    await _switches.forget(workspace.id, ruleId);
  }

  /// The rules of the workspace with their state here.
  Future<List<AutomationRuleStatus>> load(Workspace workspace) =>
      _switches.statuses(workspace.id, AutomationsFile.load(workspace.path));
}

final automationRulesServiceProvider = Provider(
  (ref) => AutomationRulesService(ref.watch(automationSwitchesProvider)),
);
