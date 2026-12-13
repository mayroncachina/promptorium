/// Levels and profiles of the permission levels (SPEC-118 R1, R2).
library;

/// What the app does with an action of the agent. The order is the rigor:
/// [auto] < [checked] < [ask] < [humanOnly]; between two levels the
/// stricter wins (D7). Only [key] is stored (hook JSON, database,
/// settings): the declaration order may change.
enum PermissionLevel {
  /// Runs without asking.
  auto('auto', 'AUTO'),

  /// The conferente reads it first: runs when it says safe, the card when
  /// it says dangerous or cannot answer (SPEC-126 R1, R3).
  checked('checked', 'CHECKED'),

  /// Asks the person (the approval card).
  ask('ask', 'ASK'),

  /// The agent never does it: the app refuses and tells it why (D10).
  humanOnly('human-only', 'HUMAN ONLY');

  const PermissionLevel(this.key, this.label);

  /// Stable key (JSON of the hook, database).
  final String key;

  /// Interface name.
  final String label;

  /// The rigor, explicit so it never depends on the declaration order.
  int get rank => switch (this) {
    auto => 0,
    checked => 1,
    ask => 2,
    humanOnly => 3,
  };

  bool isStricterThan(PermissionLevel other) => rank > other.rank;

  /// The stricter of [a] and [b].
  static PermissionLevel max(PermissionLevel a, PermissionLevel b) =>
      a.rank >= b.rank ? a : b;

  /// The strictest of [levels]; [auto] when empty.
  static PermissionLevel strictest(Iterable<PermissionLevel> levels) =>
      levels.fold(auto, max);

  static PermissionLevel? fromKey(String? key) {
    for (final l in values) {
      if (l.key == key) return l;
    }
    return null;
  }

  /// A level written by a person (`config.yml`): `AUTO`, `checked`, `ask`,
  /// `HUMAN ONLY`, `human-only`, `humanOnly`… Null when unknown.
  static PermissionLevel? parse(String? text) {
    final t = (text ?? '').toUpperCase().replaceAll(RegExp(r'[\s_-]+'), '');
    return switch (t) {
      'AUTO' => auto,
      'CHECKED' => checked,
      'ASK' => ask,
      'HUMANONLY' => humanOnly,
      _ => null,
    };
  }
}

/// The ready profiles (SPEC-118 R2, SPEC-126 R2). HUMAN ONLY is the same
/// in all three.
enum PermissionProfile {
  /// CHECKED becomes ASK.
  cuidadoso('Cuidadoso'),

  /// The default: the levels of R1 (the categories marked † are CHECKED).
  equilibrado('Equilibrado'),

  /// CHECKED becomes AUTO and ASK becomes CHECKED.
  livre('Livre');

  const PermissionProfile(this.label);

  final String label;

  String get key => name;

  /// [balanced] (the Equilibrado level) in this profile.
  PermissionLevel apply(PermissionLevel balanced) => switch ((this, balanced)) {
    (cuidadoso, PermissionLevel.checked) => PermissionLevel.ask,
    (livre, PermissionLevel.checked) => PermissionLevel.auto,
    (livre, PermissionLevel.ask) => PermissionLevel.checked,
    _ => balanced,
  };

  /// "Equilibrado" or "Equilibrado, com ajustes".
  String title({required bool adjusted}) =>
      adjusted ? '$label, com ajustes' : label;

  static PermissionProfile fromKey(String? key) =>
      values.firstWhere((p) => p.name == key, orElse: () => equilibrado);
}
