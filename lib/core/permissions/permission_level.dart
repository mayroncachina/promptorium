/// Levels and profiles of the permission levels (SPEC-118 R1, R2).
library;

/// What the app does with an action of the agent. The order is the rigor:
/// [auto] < [ask] < [humanOnly]; between two levels the stricter wins (D7).
/// `checked` comes with SPEC-126.
enum PermissionLevel {
  /// Runs without asking.
  auto('auto', 'AUTO'),

  /// Asks the person (the approval card).
  ask('ask', 'ASK'),

  /// The agent never does it: the app refuses and tells it why (D10).
  humanOnly('human-only', 'HUMAN ONLY');

  const PermissionLevel(this.key, this.label);

  /// Stable key (JSON of the hook, database).
  final String key;

  /// Interface name.
  final String label;

  bool isStricterThan(PermissionLevel other) => index > other.index;

  /// The stricter of [a] and [b].
  static PermissionLevel max(PermissionLevel a, PermissionLevel b) =>
      a.index >= b.index ? a : b;

  /// The strictest of [levels]; [auto] when empty.
  static PermissionLevel strictest(Iterable<PermissionLevel> levels) =>
      levels.fold(auto, max);

  static PermissionLevel? fromKey(String? key) {
    for (final l in values) {
      if (l.key == key) return l;
    }
    return null;
  }

  /// A level written by a person (`config.yml`): `AUTO`, `ask`,
  /// `HUMAN ONLY`, `human-only`, `humanOnly`… Null when unknown.
  static PermissionLevel? parse(String? text) {
    final t = (text ?? '').toUpperCase().replaceAll(RegExp(r'[\s_-]+'), '');
    return switch (t) {
      'AUTO' => auto,
      'ASK' => ask,
      'HUMANONLY' => humanOnly,
      _ => null,
    };
  }
}

/// The ready profiles (R2). The careful one comes with SPEC-126.
enum PermissionProfile {
  /// The default: the levels of R1.
  equilibrado('Equilibrado'),

  /// The categories marked † become AUTO.
  livre('Livre');

  const PermissionProfile(this.label);

  final String label;

  String get key => name;

  /// "Equilibrado" or "Equilibrado, com ajustes".
  String title({required bool adjusted}) =>
      adjusted ? '$label, com ajustes' : label;

  static PermissionProfile fromKey(String? key) =>
      values.firstWhere((p) => p.name == key, orElse: () => equilibrado);
}
