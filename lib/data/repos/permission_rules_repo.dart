import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/permissions/permission_level.dart';
import '../../core/permissions/permission_rules_store.dart';
import '../db/app_database.dart';
import 'app_settings_repo.dart';

/// Keys of the permission levels in `app_settings` (SPEC-118).
abstract final class PermissionSettingKeys {
  /// JSON of `PermissionSettings` (profile and adjustments, R2).
  static const settings = 'permissoes.perfil';
}

/// [PermissionRulesStore] over the database (schema v44): the app rules in
/// `permission_rules`, the profile and adjustments as JSON in
/// `app_settings` ([PermissionSettingKeys.settings]).
class DbPermissionRulesStore implements PermissionRulesStore {
  DbPermissionRulesStore(this._db, {this.writeSetting});

  final AppDatabase _db;

  /// How the settings are written (the app passes the notifier of
  /// `app_settings`, so its cache follows); default: straight to the table.
  final Future<void> Function(String key, String value)? writeSetting;
  final _changes = StreamController<void>.broadcast();

  $PermissionRulesTable get _t => _db.permissionRules;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<PermissionSettings> loadSettings() async => parsePermissionSettings(
    await AppSettingsRepo(_db).get(PermissionSettingKeys.settings),
  );

  @override
  Future<void> saveSettings(PermissionSettings settings) async {
    final json = jsonEncode(settings.toJson());
    final write = writeSetting;
    if (write != null) {
      await write(PermissionSettingKeys.settings, json);
    } else {
      await AppSettingsRepo(_db).set(PermissionSettingKeys.settings, json);
    }
    _changes.add(null);
  }

  @override
  Future<List<AppPermissionRule>> rulesFor(String projectPath) async => [
    for (final r
        in await (_db.select(_t)
              ..where((r) => r.projectPath.equals(projectPath))
              ..orderBy([
                (r) => OrderingTerm.asc(r.createdAt),
                (r) => OrderingTerm.asc(r.id),
              ]))
            .get())
      ruleOf(r),
  ];

  static AppPermissionRule ruleOf(PermissionRuleRow r) => AppPermissionRule(
    id: r.id,
    projectPath: r.projectPath,
    pattern: r.pattern,
    level: PermissionLevel.fromKey(r.level) ?? PermissionLevel.auto,
    origin: AppRuleOrigin.fromKey(r.origin),
    createdAt: r.createdAt,
    where: r.createdWhere,
    before: r.replaced,
  );

  @override
  Future<AppPermissionRule> addRule(AppPermissionRule rule) async {
    final saved = await _db.transaction(() async {
      final same =
          await (_db.select(_t)..where(
                (r) =>
                    r.projectPath.equals(rule.projectPath) &
                    r.pattern.equals(rule.pattern),
              ))
              .getSingleOrNull();
      final row = PermissionRulesCompanion(
        projectPath: Value(rule.projectPath),
        pattern: Value(rule.pattern),
        level: Value(rule.level.key),
        origin: Value(rule.origin.key),
        createdWhere: Value(rule.where),
        replaced: Value(rule.before),
        createdAt: Value(rule.createdAt),
      );
      if (same != null) {
        await (_db.update(_t)..where((r) => r.id.equals(same.id))).write(row);
        return rule.copyWith(id: same.id);
      }
      final id = await _db.into(_t).insert(row);
      return rule.copyWith(id: id);
    });
    _changes.add(null);
    return saved;
  }

  @override
  Future<void> removeRule(int id) async {
    await (_db.delete(_t)..where((r) => r.id.equals(id))).go();
    _changes.add(null);
  }
}

/// [PermissionSettings] from the JSON of `app_settings`; the default for
/// none or a broken value.
PermissionSettings parsePermissionSettings(String? json) {
  if (json == null || json.trim().isEmpty) return const PermissionSettings();
  try {
    final j = jsonDecode(json);
    if (j is Map) return PermissionSettings.fromJson(j.cast<String, Object?>());
  } on FormatException {
    // falls through
  }
  return const PermissionSettings();
}
