/// The person's permission settings and the app's rules per project
/// (SPEC-118 R2, R5, R11, D5, D7).
///
/// The database one (table `PermissionRules`, migration v44) is
/// `DbPermissionRulesStore` (`lib/data/repos/permission_rules_repo.dart`),
/// the one in [permissionRulesStoreProvider]; tests use
/// [InMemoryPermissionRulesStore].
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/repos/permission_rules_repo.dart';
import 'action_category.dart';
import 'permission_level.dart';

/// The profile and the adjustments per category (R2). The factory HUMAN
/// ONLY and the internal categories cannot be adjusted.
@immutable
class PermissionSettings {
  const PermissionSettings({
    this.profile = PermissionProfile.equilibrado,
    this.adjustments = const {},
  });

  final PermissionProfile profile;

  /// Only the categories whose level differs from the profile's.
  final Map<ActionCategory, PermissionLevel> adjustments;

  /// The level of [c] with this profile and adjustments.
  PermissionLevel levelOf(ActionCategory c) => c.adjustable
      ? adjustments[c] ?? c.defaultLevel(profile)
      : c.defaultLevel(profile);

  bool get adjusted => adjustments.isNotEmpty;

  /// "Equilibrado" or "Equilibrado, com ajustes".
  String get title => profile.title(adjusted: adjusted);

  /// Another profile; the adjustments that now equal its default go away.
  PermissionSettings withProfile(PermissionProfile p) =>
      PermissionSettings(profile: p, adjustments: _clean(p, adjustments));

  /// [c] at [level]. Unchanged for a category that cannot be adjusted.
  PermissionSettings withLevel(ActionCategory c, PermissionLevel level) {
    if (!c.adjustable) return this;
    return PermissionSettings(
      profile: profile,
      adjustments: _clean(profile, {...adjustments, c: level}),
    );
  }

  /// "Restaurar padrão" of one category, or of all when [c] is null.
  PermissionSettings restore([ActionCategory? c]) => PermissionSettings(
    profile: profile,
    adjustments: c == null ? const {} : ({...adjustments}..remove(c)),
  );

  static Map<ActionCategory, PermissionLevel> _clean(
    PermissionProfile p,
    Map<ActionCategory, PermissionLevel> a,
  ) => {
    for (final e in a.entries)
      if (e.key.adjustable && e.value != e.key.defaultLevel(p)) e.key: e.value,
  };

  Map<String, Object?> toJson() => {
    'perfil': profile.key,
    'ajustes': {for (final e in adjustments.entries) e.key.id: e.value.key},
  };

  factory PermissionSettings.fromJson(Map<String, Object?> j) {
    final profile = PermissionProfile.fromKey('${j['perfil'] ?? ''}');
    final raw = j['ajustes'] is Map ? j['ajustes']! as Map : const {};
    return PermissionSettings(
      profile: profile,
      adjustments: _clean(profile, {
        for (final e in raw.entries)
          if ((
                ActionCategory.fromId('${e.key}'),
                PermissionLevel.fromKey('${e.value}'),
              )
              case (final c?, final l?))
            c: l,
      }),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PermissionSettings &&
      other.profile == profile &&
      mapEquals(other.adjustments, adjustments);

  @override
  int get hashCode => Object.hash(
    profile,
    Object.hashAllUnordered([
      for (final e in adjustments.entries) Object.hash(e.key, e.value),
    ]),
  );
}

/// Where an app rule came from.
enum AppRuleOrigin {
  /// "Sempre permitir" in an approval card (R11).
  alwaysAllow('sempre-permitir', 'Sempre permitir'),

  /// Written in Permissões.
  adjustment('ajuste', 'Ajuste');

  const AppRuleOrigin(this.key, this.label);

  final String key;
  final String label;

  static AppRuleOrigin fromKey(String? k) =>
      values.firstWhere((o) => o.key == k, orElse: () => alwaysAllow);
}

/// A rule of the app for one project (D5): this machine only, never sent
/// to the provider nor to the repository. Always AUTO: it loosens an ASK
/// (never a HUMAN ONLY), and a stricter project rule still wins (D7).
@immutable
class AppPermissionRule {
  const AppPermissionRule({
    this.id,
    required this.projectPath,
    required this.pattern,
    this.level = PermissionLevel.auto,
    this.origin = AppRuleOrigin.alwaysAllow,
    required this.createdAt,
    this.where,
    this.before,
  });

  /// Database id; null before saving.
  final int? id;
  final String projectPath;

  /// Glob (`*` = anything) matched from the start of the command.
  final String pattern;
  final PermissionLevel level;
  final AppRuleOrigin origin;
  final DateTime createdAt;

  /// Where it was created ("SPEC-031", 'sessão "subir banco"').
  final String? where;

  /// What it replaced ("ASK (Comando sem categoria)").
  final String? before;

  AppPermissionRule copyWith({int? id}) => AppPermissionRule(
    id: id ?? this.id,
    projectPath: projectPath,
    pattern: pattern,
    level: level,
    origin: origin,
    createdAt: createdAt,
    where: where,
    before: before,
  );

  @override
  bool operator ==(Object other) =>
      other is AppPermissionRule &&
      other.id == id &&
      other.projectPath == projectPath &&
      other.pattern == pattern &&
      other.level == level &&
      other.origin == origin &&
      other.createdAt == createdAt &&
      other.where == where &&
      other.before == before;

  @override
  int get hashCode => Object.hash(
    id,
    projectPath,
    pattern,
    level,
    origin,
    createdAt,
    where,
    before,
  );
}

/// Settings and app rules (`DbPermissionRulesStore` in the app).
abstract interface class PermissionRulesStore {
  Future<PermissionSettings> loadSettings();
  Future<void> saveSettings(PermissionSettings settings);

  /// The app rules of [projectPath], oldest first.
  Future<List<AppPermissionRule>> rulesFor(String projectPath);

  /// Saves [rule]; returns it with its id. A rule with the same project
  /// and pattern is replaced.
  Future<AppPermissionRule> addRule(AppPermissionRule rule);

  /// "Desfazer" (R11).
  Future<void> removeRule(int id);

  /// Fires after any change.
  Stream<void> get changes;
}

/// [PermissionRulesStore] in memory (tests).
class InMemoryPermissionRulesStore implements PermissionRulesStore {
  InMemoryPermissionRulesStore({
    PermissionSettings? settings,
    Iterable<AppPermissionRule> rules = const [],
  }) : _settings = settings ?? const PermissionSettings() {
    for (final r in rules) {
      _add(r);
    }
  }

  PermissionSettings _settings;
  final _rules = <AppPermissionRule>[];
  var _nextId = 1;
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<PermissionSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(PermissionSettings settings) async {
    _settings = settings;
    _changes.add(null);
  }

  @override
  Future<List<AppPermissionRule>> rulesFor(String projectPath) async => [
    for (final r in _rules)
      if (r.projectPath == projectPath) r,
  ];

  AppPermissionRule _add(AppPermissionRule rule) {
    final same = _rules
        .where(
          (r) => r.projectPath == rule.projectPath && r.pattern == rule.pattern,
        )
        .firstOrNull;
    _rules.remove(same);
    final saved = rule.copyWith(id: rule.id ?? same?.id ?? _nextId);
    if (saved.id! >= _nextId) _nextId = saved.id! + 1;
    _rules.add(saved);
    return saved;
  }

  @override
  Future<AppPermissionRule> addRule(AppPermissionRule rule) async {
    final saved = _add(rule);
    _changes.add(null);
    return saved;
  }

  @override
  Future<void> removeRule(int id) async {
    _rules.removeWhere((r) => r.id == id);
    _changes.add(null);
  }
}

/// The store in use: the database (tests override it with
/// [InMemoryPermissionRulesStore]). The settings go through the notifier of
/// `app_settings`, so the "alterado" dot of Configurações follows.
final permissionRulesStoreProvider = Provider<PermissionRulesStore>(
  (ref) => DbPermissionRulesStore(
    ref.watch(appDatabaseProvider),
    writeSetting: ref.read(appSettingsProvider.notifier).set,
  ),
);

/// The profile and adjustments (refreshed after each change of the store).
final permissionSettingsProvider = StreamProvider<PermissionSettings>((
  ref,
) async* {
  final store = ref.watch(permissionRulesStoreProvider);
  yield await store.loadSettings();
  await for (final _ in store.changes) {
    yield await store.loadSettings();
  }
});

/// The app rules of a project (by path).
final appPermissionRulesProvider =
    StreamProvider.family<List<AppPermissionRule>, String>((
      ref,
      projectPath,
    ) async* {
      final store = ref.watch(permissionRulesStoreProvider);
      yield await store.rulesFor(projectPath);
      await for (final _ in store.changes) {
        yield await store.rulesFor(projectPath);
      }
    });
