// SPEC-124 R4, R8, R9, R11 · O parecer do juiz da comparação.
//
// O juiz lê os lados como "1" e "2" (R4); o parecer guardado já vem
// traduzido para A e B, com a ordem sorteada junto (R10, R11). Tudo aqui é
// JSON estável: o Prompt guarda no evento `compare` (campo `verdict`) e o
// Quadro em `spec_duels.verdict`.
import 'package:flutter/foundation.dart';

/// Where the comparison happens: the Prompt's Comparar (R5) or the
/// Quadro's Comparar A/B (R6).
enum JudgeContext {
  prompt,
  board;

  static JudgeContext fromName(String? n) =>
      values.asNameMap()[n] ?? JudgeContext.prompt;
}

/// The verdict of one side on one criterion (R8).
enum JudgeMark {
  meets('atende', 'atende'),
  fails('nao_atende', 'não atende'),
  unknown('nao_sei', 'não dá para saber');

  const JudgeMark(this.key, this.label);

  /// Value in the schema and in the stored JSON.
  final String key;
  final String label;

  static JudgeMark fromKey(Object? k) =>
      values.where((m) => m.key == k).firstOrNull ?? JudgeMark.unknown;
}

/// What the judge recommends (R9).
enum JudgeCall {
  a('A'),
  b('B'),
  tie('empate');

  const JudgeCall(this.key);

  final String key;

  /// The letter of the recommended side; null on a tie.
  String? get side => switch (this) {
    JudgeCall.a => 'A',
    JudgeCall.b => 'B',
    JudgeCall.tie => null,
  };

  static JudgeCall fromKey(Object? k) =>
      values.where((c) => c.key == k).firstOrNull ?? JudgeCall.tie;

  /// The call for the side [letter] (`A` / `B`).
  static JudgeCall ofSide(String? letter) => switch (letter) {
    'A' => JudgeCall.a,
    'B' => JudgeCall.b,
    _ => JudgeCall.tie,
  };
}

/// How sure the judge is (R9). Ordered: `low < medium < high`.
enum JudgeConfidence {
  low('baixa', 'baixa'),
  medium('media', 'média'),
  high('alta', 'alta');

  const JudgeConfidence(this.key, this.label);

  final String key;
  final String label;

  static JudgeConfidence fromKey(Object? k) =>
      values.where((c) => c.key == k).firstOrNull ?? JudgeConfidence.low;

  /// The lower of [a] and [b].
  static JudgeConfidence min(JudgeConfidence a, JudgeConfidence b) =>
      a.index <= b.index ? a : b;
}

/// The drawn order of the sides (R4, D5): which side is "1".
enum JudgeOrder {
  /// 1 = A · 2 = B.
  ab('AB'),

  /// 1 = B · 2 = A.
  ba('BA');

  const JudgeOrder(this.key);

  final String key;

  /// The other order (the second reading of "Leitura dupla", D5).
  JudgeOrder get swapped => this == ab ? ba : ab;

  /// The side (`A` / `B`) shown to the judge as [number] (`1` / `2`).
  String sideOf(String number) => switch ((this, number)) {
    (JudgeOrder.ab, '1') || (JudgeOrder.ba, '2') => 'A',
    _ => 'B',
  };

  /// The number (`1` / `2`) of the side [letter] (`A` / `B`).
  String numberOf(String letter) => switch ((this, letter)) {
    (JudgeOrder.ab, 'A') || (JudgeOrder.ba, 'B') => '1',
    _ => '2',
  };

  /// "1 = B · 2 = A" (R10).
  String get label => '1 = ${sideOf('1')} · 2 = ${sideOf('2')}';

  static JudgeOrder fromKey(Object? k) =>
      values.where((o) => o.key == k).firstOrNull ?? JudgeOrder.ab;
}

/// What a row of the verdict is about (R8).
enum JudgeRowKind {
  /// An acceptance criterion of the spec (Quadro) or a reading criterion
  /// of the Prompt (adherence, correctness, completeness, clarity).
  criterion,

  /// Measured by the app (D2): the judge only comments.
  gate,
  diff,
  security,
  cost;

  bool get measured => this != criterion;

  static JudgeRowKind fromName(String? n) =>
      values.asNameMap()[n] ?? JudgeRowKind.criterion;
}

/// The app's measure of a row (R6, R8, D2), already per side (A, B).
@immutable
class JudgeMeasure {
  const JudgeMeasure({required this.a, required this.b, this.okA, this.okB});

  /// What the row shows for each side ("verde", "4 · +82 −20", "0 achados",
  /// "2min10s · 41 mil").
  final String a;
  final String b;

  /// Whether each side passes the measure, when it is a pass/fail one
  /// (gate, secrets); null when the measure is only a number (diff, cost).
  final bool? okA;
  final bool? okB;

  bool? okOf(String letter) => letter == 'A' ? okA : okB;

  Map<String, Object?> toJson() => {'a': a, 'b': b, 'okA': ?okA, 'okB': ?okB};

  static JudgeMeasure? fromJson(Object? j) {
    if (j is! Map) return null;
    return JudgeMeasure(
      a: '${j['a'] ?? ''}',
      b: '${j['b'] ?? ''}',
      okA: j['okA'] is bool ? j['okA'] as bool : null,
      okB: j['okB'] is bool ? j['okB'] as bool : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is JudgeMeasure &&
      other.a == a &&
      other.b == b &&
      other.okA == okA &&
      other.okB == okB;

  @override
  int get hashCode => Object.hash(a, b, okA, okB);
}

/// One row of the verdict (R8): the marks of A and B and the reason.
@immutable
class JudgeCriterion {
  const JudgeCriterion({
    required this.key,
    required this.label,
    required this.a,
    required this.b,
    this.kind = JudgeRowKind.criterion,
    this.reason = '',
    this.measure,
    this.diverged = false,
  });

  /// Stable key (`c1`, `gate`, `aderencia`).
  final String key;

  /// "Cupom expirado é recusado no checkout", "Gate".
  final String label;
  final JudgeRowKind kind;

  /// What the judge said of each side.
  final JudgeMark a;
  final JudgeMark b;

  /// One sentence, with file and line when there is one.
  final String reason;

  /// The app's measure (D2), on measured rows.
  final JudgeMeasure? measure;

  /// The judge contradicted [measure] (R8: "o juiz divergiu da medida").
  /// The row shows the measure, not the judge's word.
  final bool diverged;

  /// The mark that counts for [letter]: the measure's on a pass/fail
  /// measured row, else the judge's.
  JudgeMark effective(String letter) {
    final ok = measure?.okOf(letter);
    if (ok != null) return ok ? JudgeMark.meets : JudgeMark.fails;
    return letter == 'A' ? a : b;
  }

  /// Only one side meets this row (R9: what high confidence requires).
  bool get separates {
    final ea = effective('A'), eb = effective('B');
    return (ea == JudgeMark.meets && eb == JudgeMark.fails) ||
        (ea == JudgeMark.fails && eb == JudgeMark.meets);
  }

  JudgeCriterion copyWith({
    JudgeMark? a,
    JudgeMark? b,
    String? reason,
    JudgeMeasure? measure,
    bool? diverged,
  }) => JudgeCriterion(
    key: key,
    label: label,
    kind: kind,
    a: a ?? this.a,
    b: b ?? this.b,
    reason: reason ?? this.reason,
    measure: measure ?? this.measure,
    diverged: diverged ?? this.diverged,
  );

  Map<String, Object?> toJson() => {
    'key': key,
    'label': label,
    'kind': kind.name,
    'a': a.key,
    'b': b.key,
    'reason': reason,
    if (measure != null) 'measure': measure!.toJson(),
    if (diverged) 'diverged': true,
  };

  static JudgeCriterion? fromJson(Object? j) {
    if (j is! Map || j['key'] is! String) return null;
    return JudgeCriterion(
      key: j['key'] as String,
      label: '${j['label'] ?? j['key']}',
      kind: JudgeRowKind.fromName(j['kind'] as String?),
      a: JudgeMark.fromKey(j['a']),
      b: JudgeMark.fromKey(j['b']),
      reason: '${j['reason'] ?? ''}',
      measure: JudgeMeasure.fromJson(j['measure']),
      diverged: j['diverged'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is JudgeCriterion &&
      other.key == key &&
      other.label == label &&
      other.kind == kind &&
      other.a == a &&
      other.b == b &&
      other.reason == reason &&
      other.measure == measure &&
      other.diverged == diverged;

  @override
  int get hashCode =>
      Object.hash(key, label, kind, a, b, reason, measure, diverged);
}

/// One reading of the judge, in one drawn order (D5: "Leitura dupla" has
/// two).
@immutable
class JudgeReading {
  const JudgeReading({
    required this.order,
    required this.call,
    required this.confidence,
    this.reason = '',
    this.criteria = const [],
    this.downgraded = false,
  });

  final JudgeOrder order;
  final JudgeCall call;
  final JudgeConfidence confidence;
  final String reason;
  final List<JudgeCriterion> criteria;

  /// The judge said "alta" without a row that separates the sides, and
  /// the app lowered it to "média" (R9).
  final bool downgraded;

  Map<String, Object?> toJson() => {
    'order': order.key,
    'call': call.key,
    'confidence': confidence.key,
    'reason': reason,
    'criteria': [for (final c in criteria) c.toJson()],
    if (downgraded) 'downgraded': true,
  };

  static JudgeReading? fromJson(Object? j) {
    if (j is! Map) return null;
    return JudgeReading(
      order: JudgeOrder.fromKey(j['order']),
      call: JudgeCall.fromKey(j['call']),
      confidence: JudgeConfidence.fromKey(j['confidence']),
      reason: '${j['reason'] ?? ''}',
      criteria: [
        for (final c in (j['criteria'] as List?) ?? const [])
          ?JudgeCriterion.fromJson(c),
      ],
      downgraded: j['downgraded'] == true,
    );
  }
}

/// A file (or text) left out of the material by the ceiling (R7).
@immutable
class JudgeLeftOut {
  const JudgeLeftOut({required this.path, this.side});

  /// `A` / `B`; null when it is not of one side.
  final String? side;

  /// Relative path, or the name of the part ("texto final").
  final String path;

  /// `lib/x.dart (B)`.
  String get label => side == null ? path : '$path ($side)';

  Map<String, Object?> toJson() => {'path': path, 'side': ?side};

  static JudgeLeftOut? fromJson(Object? j) => j is! Map || j['path'] is! String
      ? null
      : JudgeLeftOut(path: j['path'] as String, side: j['side'] as String?);

  @override
  bool operator ==(Object other) =>
      other is JudgeLeftOut && other.path == path && other.side == side;

  @override
  int get hashCode => Object.hash(path, side);
}

/// The verdict of the judge (R8–R11), already in A and B.
@immutable
class JudgeVerdict {
  const JudgeVerdict({
    required this.context,
    required this.call,
    required this.confidence,
    required this.order,
    this.reason = '',
    this.criteria = const [],
    this.readings = const [],
    this.partial = false,
    this.leftOut = const [],
    this.materialTokens = 0,
    this.ceilingTokens = 0,
    this.provider,
    this.model,
    this.effort,
    this.tokens = 0,
    this.elapsed = Duration.zero,
    this.createdAt,
    this.followed,
  });

  final JudgeContext context;
  final JudgeCall call;
  final JudgeConfidence confidence;

  /// Up to three sentences (R9).
  final String reason;

  /// The rows of the verdict (R8): of the first reading.
  final List<JudgeCriterion> criteria;

  /// One reading, or two with "Leitura dupla" (D5).
  final List<JudgeReading> readings;

  /// The order of the first reading (R4, R10).
  final JudgeOrder order;

  /// The material was cut by the ceiling (R7).
  final bool partial;
  final List<JudgeLeftOut> leftOut;

  /// Estimated tokens of the whole material, before the cut, and the
  /// ceiling (R7: "~212 mil tokens e o teto é 150 mil").
  final int materialTokens;
  final int ceilingTokens;

  /// Who judged (R10).
  final String? provider;
  final String? model;
  final String? effort;

  /// Tokens spent by every reading (R10, R12).
  final int tokens;
  final Duration elapsed;
  final DateTime? createdAt;

  /// Whether the person's choice followed the verdict (R11); null before
  /// choosing.
  final bool? followed;

  /// "Leitura dupla" ran (D5).
  bool get doubleRead => readings.length > 1;

  /// The two readings disagreed (D5): the verdict is a tie with low
  /// confidence.
  bool get readingsDisagree =>
      readings.length > 1 && readings.first.call != readings.last.call;

  /// Some row contradicted the app's measure (R8).
  bool get diverged => criteria.any((c) => c.diverged);

  /// The app lowered the confidence (R9).
  bool get downgraded => readings.any((r) => r.downgraded);

  /// The verdict with the person's choice of [letter] (`A` / `B`, R11). A
  /// tie is never "followed".
  JudgeVerdict choose(String letter) =>
      copyWith(followed: call != JudgeCall.tie && call.side == letter);

  JudgeVerdict copyWith({bool? followed, DateTime? createdAt}) => JudgeVerdict(
    context: context,
    call: call,
    confidence: confidence,
    order: order,
    reason: reason,
    criteria: criteria,
    readings: readings,
    partial: partial,
    leftOut: leftOut,
    materialTokens: materialTokens,
    ceilingTokens: ceilingTokens,
    provider: provider,
    model: model,
    effort: effort,
    tokens: tokens,
    elapsed: elapsed,
    createdAt: createdAt ?? this.createdAt,
    followed: followed ?? this.followed,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'context': context.name,
    'call': call.key,
    'confidence': confidence.key,
    'order': order.key,
    'reason': reason,
    'criteria': [for (final c in criteria) c.toJson()],
    'readings': [for (final r in readings) r.toJson()],
    if (partial) 'partial': true,
    if (leftOut.isNotEmpty) 'leftOut': [for (final l in leftOut) l.toJson()],
    if (materialTokens > 0) 'materialTokens': materialTokens,
    if (ceilingTokens > 0) 'ceilingTokens': ceilingTokens,
    'provider': ?provider,
    'model': ?model,
    'effort': ?effort,
    'tokens': tokens,
    'elapsedMs': elapsed.inMilliseconds,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    'followed': ?followed,
  };

  /// Null when [j] is not a verdict (old events have none, T2).
  static JudgeVerdict? fromJson(Object? j) {
    if (j is! Map || j['call'] is! String) return null;
    int i(Object? v) => v is num ? v.toInt() : 0;
    return JudgeVerdict(
      context: JudgeContext.fromName(j['context'] as String?),
      call: JudgeCall.fromKey(j['call']),
      confidence: JudgeConfidence.fromKey(j['confidence']),
      order: JudgeOrder.fromKey(j['order']),
      reason: '${j['reason'] ?? ''}',
      criteria: [
        for (final c in (j['criteria'] as List?) ?? const [])
          ?JudgeCriterion.fromJson(c),
      ],
      readings: [
        for (final r in (j['readings'] as List?) ?? const [])
          ?JudgeReading.fromJson(r),
      ],
      partial: j['partial'] == true,
      leftOut: [
        for (final l in (j['leftOut'] as List?) ?? const [])
          ?JudgeLeftOut.fromJson(l),
      ],
      materialTokens: i(j['materialTokens']),
      ceilingTokens: i(j['ceilingTokens']),
      provider: j['provider'] as String?,
      model: j['model'] as String?,
      effort: j['effort'] as String?,
      tokens: i(j['tokens']),
      elapsed: Duration(milliseconds: i(j['elapsedMs'])),
      createdAt: j['createdAt'] is String
          ? DateTime.tryParse(j['createdAt'] as String)
          : null,
      followed: j['followed'] is bool ? j['followed'] as bool : null,
    );
  }
}
