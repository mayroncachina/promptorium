// SPEC-120 T4 · Os modelos prontos e a conversão (R13, D7, D10, D14).
//
// The old automatics become rules:
//
// - `bugs.agendar: apos-merge` → "Bugs depois do merge" (merge na main →
//   bug finder rápido);
// - `bugs.agendar: semanal` → "Bugs toda semana" (horário semanal → bug
//   finder rápido), on the weekday and hour of the last weekly run when the
//   app knows it;
// - `review.corrigir-ci: automatico` → "CI falhou → corrigir", which stays
//   automatic (D14: the conversion respects the earlier choice).
//
// The app reads the old format (the `BugScheduler` and the babysitter keep
// running it) and offers to convert ([AutomationMigration.pending]; the
// offer on the screen is T5). Converting writes the rules into
// `automacoes:`, turns them on here (the person had chosen them), removes the
// old keys from the text of config.yml without touching the rest, and
// carries the head the after-merge schedule had already scanned, so no merge
// is scanned twice nor missed.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yaml/yaml.dart';

import '../../data/providers.dart';
import '../../data/repos/app_settings_repo.dart';
import '../bugs/bug_contract.dart' show BugSchedule, BugScanDepth;
import '../bugs/bug_schedule.dart';
import '../project/project_config.dart';
import 'automation_engine.dart' show automationCursorValue;
import 'automation_rule.dart';
import 'automation_switches.dart';

// --- the templates (R13) ----------------------------------------------------------------

abstract final class AutomationTemplates {
  static const bugsAfterMergeId = 'bugs-apos-merge';
  static const bugsWeeklyId = 'bugs-toda-semana';
  static const ciFixId = 'ci-falhou-corrigir';

  /// "Bugs depois do merge": the quick bug finder on the merge's changes.
  static AutomationRule bugsAfterMerge({
    String id = bugsAfterMergeId,
    List<String> paths = const [],
  }) => AutomationRule.create(
    id: id,
    name: 'Bugs depois do merge',
    event: AutomationEvent.merge,
    action: AutomationAction.bugFinder,
    conditions: AutomationConditions(paths: paths),
    params: const AutomationParams(depth: BugScanDepth.quick),
  );

  /// "Bugs toda semana": the quick bug finder on the week's changes, on
  /// [weekday] at [hour] (default Monday, 09:00).
  static AutomationRule bugsWeekly({
    String id = bugsWeeklyId,
    int? weekday,
    int? hour,
  }) => AutomationRule.create(
    id: id,
    name: 'Bugs toda semana',
    event: AutomationEvent.schedule,
    action: AutomationAction.bugFinder,
    conditions: AutomationConditions(
      cadence: AutomationCadence.weekly,
      weekday: weekday ?? AutomationConditions.defaultWeekday,
      hour: hour ?? AutomationConditions.defaultHour,
    ),
    params: const AutomationParams(depth: BugScanDepth.quick),
  );

  /// "CI falhou → corrigir": asks first (R5), unless converted from
  /// `review.corrigir-ci: automatico` (D14).
  static AutomationRule ciFix({
    String id = ciFixId,
    AutomationMode mode = AutomationMode.ask,
  }) => AutomationRule.create(
    id: id,
    name: mode == AutomationMode.ask
        ? 'CI falhou → corrigir (perguntar)'
        : 'CI falhou → corrigir',
    event: AutomationEvent.ciFailed,
    action: AutomationAction.fixCi,
    mode: mode,
  );

  /// The three templates of the tab (R13).
  static List<AutomationRule> get all => [
    bugsAfterMerge(),
    bugsWeekly(),
    ciFix(),
  ];
}

// --- what to convert ---------------------------------------------------------------------

/// An old automatic of config.yml.
enum LegacyAutomationKind {
  /// `bugs.agendar: apos-merge | semanal`.
  bugSchedule('bugs.agendar'),

  /// `review.corrigir-ci: automatico`.
  ciFix('review.corrigir-ci');

  const LegacyAutomationKind(this.key);

  /// The key in config.yml.
  final String key;
}

/// An old automatic and the rule that replaces it.
@immutable
class LegacyAutomation {
  const LegacyAutomation(this.kind, this.rule, {this.existing = false});

  final LegacyAutomationKind kind;
  final AutomationRule rule;

  /// `automacoes:` already has an equivalent rule: converting only removes
  /// the old key.
  final bool existing;

  /// "bugs.agendar: semanal → Bugs toda semana".
  String get label => '${kind.key} → ${rule.name}';
}

/// The old keys of config.yml and the text edits of the conversion.
abstract final class LegacyAutomations {
  /// The old automatics of [config], each with its rule. [lastWeeklyRun]
  /// (the last weekly scan) keeps its weekday and hour.
  static List<LegacyAutomation> detect(
    ProjectConfig config, {
    DateTime? lastWeeklyRun,
  }) {
    final rules = config.automations.rules;
    final ids = {for (final e in config.automations.entries) ?e.id};
    String freeId(String base) => AutomationRule.idFor(base, ids);
    final out = <LegacyAutomation>[];
    final schedule = config.bugs.schedule;
    if (schedule != BugSchedule.off) {
      final event = bugScheduleRuleEvent(schedule)!;
      final same = rules
          .where(
            (r) => r.action == AutomationAction.bugFinder && r.event == event,
          )
          .firstOrNull;
      final rule =
          same ??
          (schedule == BugSchedule.afterMerge
              ? AutomationTemplates.bugsAfterMerge(
                  id: freeId(AutomationTemplates.bugsAfterMergeId),
                )
              : AutomationTemplates.bugsWeekly(
                  id: freeId(AutomationTemplates.bugsWeeklyId),
                  weekday: lastWeeklyRun?.weekday,
                  hour: lastWeeklyRun?.hour,
                ));
      out.add(
        LegacyAutomation(
          LegacyAutomationKind.bugSchedule,
          rule,
          existing: same != null,
        ),
      );
    }
    if (config.autoFixCi) {
      final same = rules
          .where(
            (r) =>
                r.action == AutomationAction.fixCi &&
                r.event == AutomationEvent.ciFailed,
          )
          .firstOrNull;
      out.add(
        LegacyAutomation(
          LegacyAutomationKind.ciFix,
          same ??
              AutomationTemplates.ciFix(
                id: freeId(AutomationTemplates.ciFixId),
                // D14: it was automatic, it stays automatic.
                mode: AutomationMode.automatic,
              ),
          existing: same != null,
        ),
      );
    }
    return out;
  }

  /// [text] without the old keys of [kinds] (`bugs.agendar`,
  /// `review.corrigir-ci`): only their lines go, and the section header
  /// when nothing else is left in it. Comments and the other sections stay.
  static String remove(String text, Iterable<LegacyAutomationKind> kinds) {
    var out = text;
    for (final k in kinds) {
      out = switch (k) {
        LegacyAutomationKind.bugSchedule => _removeKey(out, 'bugs', 'agendar'),
        LegacyAutomationKind.ciFix => _removeKey(out, 'review', 'corrigir-ci'),
      };
    }
    return out;
  }

  static String _removeKey(String text, String section, String key) {
    final YamlNode doc;
    try {
      doc = loadYamlNode(text);
    } on YamlException {
      return text;
    }
    if (doc is! YamlMap) return text;
    YamlScalar? sectionKey;
    for (final k in doc.nodes.keys) {
      if (k is YamlScalar && k.value == section) sectionKey = k;
    }
    final body = sectionKey == null ? null : doc.nodes[section];
    if (body is! YamlMap) return text;
    YamlScalar? itemKey;
    for (final k in body.nodes.keys) {
      if (k is YamlScalar && k.value == key) itemKey = k;
    }
    if (itemKey == null) return text;
    if (body.style != CollectionStyle.BLOCK) return _rewrite(text);
    final lines = text.split('\n');
    final value = body.nodes[key]!;
    int endLine(YamlNode n) {
      final e = n.span.end;
      return e.column == 0 && e.line > n.span.start.line ? e.line : e.line + 1;
    }

    final alone = body.nodes.length == 1;
    final start = alone ? sectionKey!.span.start.line : itemKey.span.start.line;
    final end = alone ? endLine(body) : endLine(value);
    var stop = end.clamp(start, lines.length);
    // M5: the span of a block runs up to the next key, over the comments
    // (and blank lines) written above it: they belong to what follows.
    while (stop > start + 1) {
      final t = lines[stop - 1].trim();
      if (t.isNotEmpty && !t.startsWith('#')) break;
      stop--;
    }
    lines.removeRange(start, stop);
    return lines.join('\n');
  }

  /// A flow map (`bugs: {agendar: semanal}`): written again by
  /// [ProjectConfig] (rare; the comments of that file are lost).
  static String _rewrite(String text) {
    final c = ProjectConfig.parse(text);
    return c
        .copyWith(
          bugs: c.bugs.copyWith(schedule: BugSchedule.off),
          autoFixCi: false,
        )
        .toYaml();
  }
}

// --- converting ------------------------------------------------------------------------

/// The conversion of one workspace (the offer on the screen is T5).
class AutomationMigration {
  AutomationMigration(this._settings, this._switches);

  final AppSettingsRepo _settings;
  final AutomationSwitches _switches;

  static File _file(Workspace ws) =>
      File('${ws.path}/${ProjectConfig.filePath}');

  Future<DateTime?> _lastWeekly(int workspaceId) async {
    final raw = await _settings.get(bugScheduleWeeklyKey(workspaceId));
    return raw == null ? null : decodeBugScheduleWeekly(raw)?.at;
  }

  /// The old automatics of [ws] still to convert (empty: nothing to offer).
  Future<List<LegacyAutomation>> pending(Workspace ws) async {
    final f = _file(ws);
    if (!f.existsSync()) return const [];
    return LegacyAutomations.detect(
      ProjectConfig.parse(await f.readAsString()),
      lastWeeklyRun: await _lastWeekly(ws.id),
    );
  }

  /// Converts every old automatic of [ws]: writes the rules, removes the old
  /// keys and turns the rules on here. Returns the rules converted. Throws
  /// [FormatException] when config.yml is not YAML.
  Future<List<AutomationRule>> convert(Workspace ws) async {
    final todo = await pending(ws);
    if (todo.isEmpty) return const [];
    final f = _file(ws);
    var text = await f.readAsString();
    for (final t in todo) {
      if (!t.existing) text = AutomationsYaml.upsert(text, t.rule);
    }
    text = LegacyAutomations.remove(text, [for (final t in todo) t.kind]);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
    for (final t in todo) {
      // The person had turned the old automatic on: the rule runs here.
      await _switches.setEnabled(ws.id, t.rule.id, true, rule: t.rule);
      // The head the after-merge schedule already scanned: the rule goes on
      // from there (turning on forgot the cursor).
      if (t.rule.event == AutomationEvent.merge) {
        final seen = await _settings.get(bugScheduleMergeKey(ws.id));
        if (seen != null && seen.isNotEmpty) {
          await _settings.set(
            automationCursorKey(ws.id, t.rule.id),
            automationCursorValue(AutomationEvent.merge, seen),
          );
        }
      }
    }
    return [for (final t in todo) t.rule];
  }
}

final automationMigrationProvider = Provider(
  (ref) => AutomationMigration(
    ref.watch(appSettingsRepoProvider),
    ref.watch(automationSwitchesProvider),
  ),
);
