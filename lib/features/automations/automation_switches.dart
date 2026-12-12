// SPEC-120 T1 · "Ligada nesta máquina" (R17, R18) and the file API.
//
// The rules live in the repository; whether each one runs on this machine
// lives in `app_settings`, per workspace and per rule. A rule this machine
// never saw (a teammate committed it) starts off, with "Regra nova do
// projeto: ligar?" (R18, D8). A rule saved here starts with the state the
// caller asks (on, by default).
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

/// The state of a rule on this machine.
enum AutomationLocalState {
  on,
  off,

  /// Came from the repository and was never turned on or off here: off,
  /// with the "nova do projeto" notice.
  unseen,
}

/// A rule of the file with its state on this machine.
@immutable
class AutomationRuleStatus {
  const AutomationRuleStatus(this.entry, this.local);

  final AutomationEntry entry;
  final AutomationLocalState local;

  /// Runs here: valid and turned on here. An invalid rule never runs (R17).
  bool get enabledHere => entry.isValid && local == AutomationLocalState.on;

  /// "Regra nova do projeto: ligar?" (R18).
  bool get isNewFromProject =>
      entry.isValid && local == AutomationLocalState.unseen;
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

  Future<void> setEnabled(int workspaceId, String ruleId, bool on) =>
      _settings.set(automationEnabledKey(workspaceId, ruleId), on ? '1' : '0');

  /// Drops the state of a rule removed from the file.
  Future<void> forget(int workspaceId, String ruleId) =>
      _settings.remove(automationEnabledKey(workspaceId, ruleId));

  /// Every entry of [config] with its state here (entries without an id
  /// are [AutomationLocalState.unseen]; they are invalid anyway).
  Future<List<AutomationRuleStatus>> statuses(
    int workspaceId,
    AutomationsConfig config,
  ) async => [
    for (final e in config.entries)
      AutomationRuleStatus(
        e,
        e.id == null
            ? AutomationLocalState.unseen
            : await stateOf(workspaceId, e.id!),
      ),
  ];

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

/// Saving and removing a rule: the file plus the switch of this machine.
class AutomationRulesService {
  AutomationRulesService(this._switches);

  final AutomationSwitches _switches;

  /// Writes [rule] into the config.yml of the workspace and records it as
  /// [enabledHere] on this machine (a rule made here is not "nova do
  /// projeto").
  Future<void> save(
    Workspace workspace,
    AutomationRule rule, {
    bool enabledHere = true,
  }) async {
    await AutomationsFile.writeRule(workspace.path, rule);
    await _switches.setEnabled(workspace.id, rule.id, enabledHere);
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
