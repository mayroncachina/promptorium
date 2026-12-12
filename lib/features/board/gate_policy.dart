import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'step_gate.dart';

/// What the app does when a step check fails (SPEC-119 R2).
enum GateReaction {
  /// `rerodar`: runs the failed command again, without the agent.
  rerun('rerodar'),

  /// `corrigir`: sends the failure to the same session.
  fix('corrigir'),

  /// `refazer`: rewinds the step and opens a new session.
  redo('refazer'),

  /// `escalar`: climbs the model ladder (SPEC-035/109).
  escalate('escalar'),

  /// `parar`: the step waits for the person.
  stop('parar'),

  /// `seguir`: the step is done, with the "seguiu com falha" badge.
  proceed('seguir');

  const GateReaction(this.key);

  /// Word used in `config.yml`.
  final String key;

  /// Reactions that take a count (`corrigir 2`).
  bool get counted => this == rerun || this == fix || this == redo;

  /// Reactions that end a ladder (R3).
  bool get terminal => this == stop || this == proceed;

  /// Reactions that call the agent (checked against the cap and the quota).
  bool get callsAgent => this == fix || this == redo || this == escalate;

  static GateReaction? fromKey(String key) {
    for (final r in values) {
      if (r.key == key) return r;
    }
    return null;
  }
}

/// One rung of a ladder: a reaction and how many times it is tried.
@immutable
class GateRung {
  const GateRung(this.reaction, [this.times = 1]);

  final GateReaction reaction;

  /// 1–5 for the counted reactions; 1 for the others. The default ladder may
  /// carry `corrigir 0` when `tentativas: 0` (no resend, as today).
  final int times;

  /// `corrigir 2` / `escalar`.
  String get text => reaction.counted ? '${reaction.key} $times' : reaction.key;

  @override
  bool operator ==(Object other) =>
      other is GateRung && other.reaction == reaction && other.times == times;

  @override
  int get hashCode => Object.hash(reaction, times);

  @override
  String toString() => text;
}

/// Ladder keys of `verificacao.quando-falhar` (R1).
abstract final class GateKeys {
  static const tests = 'testes';
  static const count = 'contagem';
  static const lint = 'lint';
  static const build = 'build';
  static const verify = 'verificar';
  static const commit = 'commit';
  static const tree = 'arvore';
  static const conflict = 'conflito';
  static const fallback = 'padrao';

  static const all = [
    tests,
    count,
    lint,
    build,
    verify,
    commit,
    tree,
    conflict,
    fallback,
  ];

  /// Where `seguir` is allowed (D5).
  static const proceedAllowed = {lint, build, count, verify};

  /// Where `rerodar` is allowed (R2: commands only).
  static const rerunAllowed = {tests, lint, build};

  /// The only reactions of the `conflito` ladder (R6).
  static const conflictReactions = {
    GateReaction.fix,
    GateReaction.redo,
    GateReaction.stop,
  };

  /// Ladder key of a failed check. In a conflict resolution (SPEC-043) every
  /// check (`marcadores`, `base`, `testes`) answers to `conflito`.
  static String of(String checkName, {bool conflict = false}) {
    if (conflict) return GateKeys.conflict;
    return all.contains(checkName) && checkName != fallback
        ? checkName
        : fallback;
  }
}

/// Ready-made policies of the Configuration (R14).
enum GatePreset { cautious, standard, autonomous, custom }

/// The parsed `verificacao.quando-falhar`: one ladder per check, as written.
///
/// Keys absent here use `padrao` or the default of today (R4); see
/// [GatePolicy.ladderFor].
@immutable
class GatePolicy {
  const GatePolicy({
    this.ladders = const {},
    this.errors = const {},
    this.warnings = const {},
    this.raw = const {},
  });

  /// Valid ladders written in `config.yml`, by key.
  final Map<String, List<GateRung>> ladders;

  /// Keys whose ladder was invalid and fell back (R17), with the reason.
  final Map<String, String> errors;

  /// Keys that were fixed while reading (ladder without end, R3).
  final Map<String, String> warnings;

  /// The text of each key in [errors], as written: saving the Configuration
  /// writes it back instead of dropping the line (R17).
  final Map<String, String> raw;

  /// This policy with [ladder] for [keys] (the Configuration's editor):
  /// their errors, warnings and raw text go away.
  GatePolicy withLadder(List<String> keys, List<GateRung> ladder) {
    Map<String, T> without<T>(Map<String, T> m) => Map.unmodifiable({
      for (final MapEntry(:key, :value) in m.entries)
        if (!keys.contains(key)) key: value,
    });
    return GatePolicy(
      ladders: Map.unmodifiable({
        ...ladders,
        for (final k in keys) k: List<GateRung>.unmodifiable(ladder),
      }),
      errors: without(errors),
      warnings: without(warnings),
      raw: without(raw),
    );
  }

  bool get isEmpty => ladders.isEmpty;

  /// The default ladder of today: `[corrigir <tentativas>, escalar, parar]`
  /// (R4). `conflito` keeps its own of today: one fix, then stop (R6).
  static List<GateRung> defaultLadder(String key, {required int attempts}) {
    if (key == GateKeys.conflict) {
      return const [GateRung(GateReaction.fix), GateRung(GateReaction.stop)];
    }
    return [
      GateRung(GateReaction.fix, attempts),
      const GateRung(GateReaction.escalate),
      const GateRung(GateReaction.stop),
    ];
  }

  /// The ladder in force for [key]: the one written, else `padrao` (when it
  /// is valid for the key), else the default of today.
  List<GateRung> ladderFor(String key, {required int attempts}) {
    if (ladders[key] case final l?) return l;
    if (key != GateKeys.conflict) {
      final fallback = ladders[GateKeys.fallback];
      if (fallback != null && validate(key, fallback) == null) return fallback;
    }
    if (key == GateKeys.conflict) {
      return defaultLadder(key, attempts: attempts);
    }
    return defaultLadder(GateKeys.fallback, attempts: attempts);
  }

  /// The ladder of [key] comes from `config.yml` (its own or `padrao`), not
  /// from the default of today.
  bool isWritten(String key) =>
      ladders.containsKey(key) ||
      (key != GateKeys.conflict &&
          ladders[GateKeys.fallback] != null &&
          validate(key, ladders[GateKeys.fallback]!) == null);

  /// Why [ladder] is not valid for [key] (null = valid). Unknown reactions
  /// and counts out of 1–5 are caught by the parser.
  static String? validate(String key, List<GateRung> ladder) {
    for (final r in ladder) {
      if (key == GateKeys.conflict &&
          !GateKeys.conflictReactions.contains(r.reaction)) {
        return '`${r.reaction.key}` não vale em conflito '
            '(só corrigir, refazer e parar)';
      }
      if (r.reaction == GateReaction.proceed &&
          !GateKeys.proceedAllowed.contains(key)) {
        return '`seguir` só vale em lint, build, contagem e verificar';
      }
      if (r.reaction == GateReaction.rerun &&
          !GateKeys.rerunAllowed.contains(key)) {
        return '`rerodar` só vale em testes, lint e build';
      }
    }
    return null;
  }

  /// Reads `quando-falhar:` (a map of key → list of `reação [N]`). Never
  /// throws: a bad key is left out and recorded in [errors].
  factory GatePolicy.parse(Object? node) {
    if (node is! Map) return const GatePolicy();
    final ladders = <String, List<GateRung>>{};
    final errors = <String, String>{};
    final warnings = <String, String>{};
    final raw = <String, String>{};
    for (final MapEntry(:key, :value) in node.entries) {
      final k = '$key'.trim();
      if (!GateKeys.all.contains(k)) {
        errors[k] = 'verificação desconhecida';
        raw[k] = _rawText(value);
        continue;
      }
      final items = value is List ? value : [value];
      final rungs = <GateRung>[];
      String? error;
      for (final item in items) {
        final parts = '${item ?? ''}'.trim().split(RegExp(r'\s+'));
        final reaction = GateReaction.fromKey(parts.first);
        if (reaction == null) {
          error = 'reação desconhecida: `${parts.first}`';
          break;
        }
        var times = 1;
        if (parts.length > 2) {
          error = 'degrau inválido: `$item`';
          break;
        }
        if (parts.length == 2) {
          final n = int.tryParse(parts[1]);
          if (!reaction.counted || n == null || n < 1 || n > 5) {
            error = reaction.counted
                ? '`${reaction.key}` aceita N de 1 a 5'
                : '`${reaction.key}` não leva número';
            break;
          }
          times = n;
        }
        rungs.add(GateRung(reaction, times));
      }
      if (error == null && rungs.isEmpty) error = 'escada vazia';
      String? warning;
      if (error == null) {
        // R3: everything after the first end is unreachable (cut before the
        // check, so a rung that never runs does not void the ladder); a
        // ladder without end gets `parar`.
        final end = rungs.indexWhere((r) => r.reaction.terminal);
        if (end == -1) {
          rungs.add(const GateRung(GateReaction.stop));
          warning = 'escada sem fim: ganhou `parar`';
        } else if (end < rungs.length - 1) {
          rungs.removeRange(end + 1, rungs.length);
          warning =
              'degraus depois de `${rungs.last.reaction.key}` '
              'nunca rodam';
        }
      }
      error ??= validate(k, rungs);
      if (error != null) {
        errors[k] = error;
        raw[k] = _rawText(value);
        continue;
      }
      if (warning != null) warnings[k] = warning;
      ladders[k] = List.unmodifiable(rungs);
    }
    return GatePolicy(
      ladders: Map.unmodifiable(ladders),
      errors: Map.unmodifiable(errors),
      warnings: Map.unmodifiable(warnings),
      raw: Map.unmodifiable(raw),
    );
  }

  /// [value] of a key back as YAML text (a flow list or a scalar).
  static String _rawText(Object? value) {
    String item(Object? v) {
      final t = '${v ?? ''}';
      return RegExp(r'''[:#,\[\]{}"'&*!|>%@`]''').hasMatch(t) || t.isEmpty
          ? jsonEncode(t)
          : t;
    }

    return value is List ? '[${value.map(item).join(', ')}]' : item(value);
  }

  static String _rawKey(String k) =>
      RegExp(r'^[\w-]+$').hasMatch(k) ? k : jsonEncode(k);

  /// `quando-falhar:` lines (indented 2 spaces under `verificacao:`), in
  /// the order of [GateKeys.all], then the invalid keys as written ([raw]).
  /// Empty when nothing is written.
  List<String> toYamlLines() => [
    if (ladders.isNotEmpty || raw.isNotEmpty) '  quando-falhar:',
    for (final k in GateKeys.all)
      if (ladders[k] case final l?)
        '    $k: [${l.map((r) => r.text).join(', ')}]',
    for (final MapEntry(:key, :value) in raw.entries)
      '    ${_rawKey(key)}: $value',
  ];

  // ---- Presets (R14, R16, D10) ----

  static const cautious = GatePolicy(
    ladders: {
      GateKeys.tests: [
        GateRung(GateReaction.rerun),
        GateRung(GateReaction.stop),
      ],
      GateKeys.fallback: [GateRung(GateReaction.stop)],
      GateKeys.conflict: [GateRung(GateReaction.stop)],
    },
  );

  static const autonomous = GatePolicy(
    ladders: {
      GateKeys.tests: [
        GateRung(GateReaction.rerun),
        GateRung(GateReaction.fix, 2),
        GateRung(GateReaction.redo),
        GateRung(GateReaction.escalate),
        GateRung(GateReaction.stop),
      ],
      GateKeys.lint: [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.proceed),
      ],
      GateKeys.build: [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.proceed),
      ],
      GateKeys.count: [GateRung(GateReaction.fix), GateRung(GateReaction.stop)],
      GateKeys.verify: [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.stop),
      ],
      GateKeys.commit: [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.stop),
      ],
      GateKeys.tree: [GateRung(GateReaction.fix), GateRung(GateReaction.stop)],
      GateKeys.conflict: [
        GateRung(GateReaction.fix),
        GateRung(GateReaction.redo),
        GateRung(GateReaction.stop),
      ],
    },
  );

  /// The preset this policy matches, comparing the ladder in force for every
  /// key (so `{}` and the explicit default are both [GatePreset.standard]).
  GatePreset presetOf({required int attempts}) {
    bool same(GatePolicy other) => GateKeys.all.every(
      (k) => listEquals(
        ladderFor(k, attempts: attempts),
        other.ladderFor(k, attempts: attempts),
      ),
    );
    if (same(const GatePolicy())) return GatePreset.standard;
    if (same(cautious)) return GatePreset.cautious;
    if (same(autonomous)) return GatePreset.autonomous;
    return GatePreset.custom;
  }

  static GatePolicy ofPreset(GatePreset preset) => switch (preset) {
    GatePreset.cautious => cautious,
    GatePreset.autonomous => autonomous,
    GatePreset.standard || GatePreset.custom => const GatePolicy(),
  };

  @override
  bool operator ==(Object other) =>
      other is GatePolicy &&
      mapEquals(other.errors, errors) &&
      mapEquals(other.raw, raw) &&
      other.ladders.length == ladders.length &&
      ladders.entries.every((e) => listEquals(other.ladders[e.key], e.value));

  @override
  int get hashCode => Object.hashAll([
    for (final k in GateKeys.all)
      if (ladders[k] case final l?) Object.hash(k, Object.hashAll(l)),
    ...errors.keys,
  ]);
}

/// One automatic attempt already made in a step, as [nextReaction] needs it.
@immutable
class GateAttempt {
  const GateAttempt({
    required this.reaction,
    required this.key,
    required this.fingerprint,
    this.tokens = 0,
  });

  /// What was done.
  final GateReaction reaction;

  /// Ladder key of the failure it answered.
  final String key;

  /// [failureFingerprint] of the failure it answered.
  final String fingerprint;

  /// Tokens spent by the attempt (0 for `rerodar`).
  final int tokens;
}

/// What [nextReaction] decided.
@immutable
class GateDecision {
  const GateDecision({
    required this.reaction,
    required this.key,
    required this.fingerprint,
    this.round = 1,
    this.of = 1,
    this.sameFailure = false,
    this.skipped = const [],
  });

  final GateReaction reaction;

  /// Ladder key that decided (the first failed check).
  final String key;

  /// Fingerprint of the failure being answered.
  final String fingerprint;

  /// "corrigir [round] de [of]".
  final int round;
  final int of;

  /// The failure is the same as the one the last attempt answered (R5).
  final bool sameFailure;

  /// Rungs passed over: the rest of a `corrigir` on the same failure (R5) or
  /// those that do not act in Manual (R6a), for the timeline.
  final List<GateReaction> skipped;

  /// "corrigir 1 de 2" / "parar".
  String get label =>
      reaction.counted ? '${reaction.key} $round de $of' : reaction.key;
}

/// Decides the next rung for a failed [report], given the [history] of the
/// step's automatic attempts, oldest first (SPEC-119 R1–R6a). Pure.
///
/// - The deciding check is the first failure of the report.
/// - Each past attempt on the same key consumes its rung, in order.
/// - Same fingerprint as the last `corrigir` attempt, on a `corrigir` rung of a ladder
///   written in `config.yml`: the rest of it is skipped (R5).
/// - [manual]: `refazer`, `seguir` and `escalar` are skipped and the ladder
///   ends in `parar` (R6a). [canEscalate] false (no next model) also skips
///   `escalar`.
GateDecision nextReaction({
  required GatePolicy policy,
  required GateReport report,
  required int attempts,
  List<GateAttempt> history = const [],
  bool conflict = false,
  bool manual = false,
  bool canEscalate = true,
}) {
  final failed = report.failures.firstOrNull;
  if (failed == null) {
    throw ArgumentError('nextReaction: report without failures');
  }
  final key = GateKeys.of(failed.name, conflict: conflict);
  final fingerprint = failureFingerprint(failed);
  final ladder = policy.ladderFor(key, attempts: attempts);
  final mine = [
    for (final a in history)
      if (a.key == key) a,
  ];

  // Replays the attempts made on this key over the ladder.
  var pos = 0;
  var used = 0;
  for (final a in mine) {
    var p = pos;
    while (p < ladder.length && ladder[p].reaction != a.reaction) {
      p++;
    }
    if (p == ladder.length) continue; // Policy changed; ignore.
    if (p != pos) used = 0;
    pos = p;
    used++;
    if (used >= ladder[pos].times) {
      pos++;
      used = 0;
    }
  }

  // R5 only on ladders written in `config.yml`: the default stays exactly
  // as today (R4), resending `tentativas` times whatever the failure.
  // Compared with the last `corrigir` only: a `rerodar` that fails the
  // same way must not skip the `corrigir` that follows it.
  GateAttempt? lastFix;
  for (final a in mine) {
    if (a.reaction == GateReaction.fix) lastFix = a;
  }
  final same =
      policy.isWritten(key) &&
      lastFix != null &&
      lastFix.fingerprint == fingerprint;
  final skipped = <GateReaction>[];
  while (pos < ladder.length) {
    final rung = ladder[pos];
    final r = rung.reaction;
    final skip =
        (rung.times == 0 && r.counted) ||
        (same && r == GateReaction.fix) ||
        (manual &&
            (r == GateReaction.redo ||
                r == GateReaction.proceed ||
                r == GateReaction.escalate)) ||
        (!canEscalate && r == GateReaction.escalate);
    if (!skip) break;
    if (rung.times > 0) skipped.add(r);
    pos++;
    used = 0;
  }
  if (pos >= ladder.length) {
    return GateDecision(
      reaction: GateReaction.stop,
      key: key,
      fingerprint: fingerprint,
      sameFailure: same,
      skipped: skipped,
    );
  }
  final rung = ladder[pos];
  return GateDecision(
    reaction: rung.reaction,
    key: key,
    fingerprint: fingerprint,
    round: used + 1,
    of: rung.times,
    sameFailure: same,
    skipped: skipped,
  );
}

/// Why no new attempt that calls the agent may start (R7, R8); null = go.
///
/// [spentTokens] sums the step's automatic attempts (not the first run).
/// [quotaPercent] is the 5 h window of the provider about to run (null = no
/// reading: only the cap applies); [resetsAt], its renewal.
GateStop? gateBudgetStopOf({
  required GateReaction next,
  required int spentTokens,
  required int stepTokenCap,
  required int quotaMax,
  int? quotaPercent,
  DateTime? resetsAt,
}) {
  if (!next.callsAgent) return null;
  if (stepTokenCap > 0 && spentTokens > stepTokenCap) {
    return GateStop(GateStopKind.cap, spent: spentTokens, cap: stepTokenCap);
  }
  if (quotaMax > 0 && quotaPercent != null && quotaPercent >= quotaMax) {
    return GateStop(
      GateStopKind.quota,
      percent: quotaPercent,
      limit: quotaMax,
      resetsAt: resetsAt,
    );
  }
  return null;
}

/// The text of [gateBudgetStopOf] ("teto de 400 mil tokens da etapa (412
/// mil gastos)"); null = go.
String? gateBudgetStop({
  required GateReaction next,
  required int spentTokens,
  required int stepTokenCap,
  required int quotaMax,
  int? quotaPercent,
}) => gateBudgetStopOf(
  next: next,
  spentTokens: spentTokens,
  stepTokenCap: stepTokenCap,
  quotaMax: quotaMax,
  quotaPercent: quotaPercent,
)?.why;

/// "rerodou 1×, corrigiu 2×, refez 1×; a falha de `testes` não mudou"
/// (R13): what the ladder tried in a step, for the stop note and the modal.
String gateTrailSummary(
  List<GateAttempt> attempts,
  GateReport report, {
  bool sameFailure = false,
}) {
  const verbs = {
    GateReaction.rerun: 'rerodou',
    GateReaction.fix: 'corrigiu',
    GateReaction.redo: 'refez',
    GateReaction.escalate: 'escalou',
  };
  final parts = [
    for (final MapEntry(:key, :value) in verbs.entries)
      if (attempts.where((a) => a.reaction == key).length case final n
          when n > 0)
        '$value $n×',
  ];
  final failed = report.failures.firstOrNull;
  final tail = failed == null
      ? ''
      : sameFailure
      ? 'a falha de `${failed.name}` não mudou'
      : 'última falha: `${failed.name}`';
  return [
    if (parts.isNotEmpty) parts.join(', '),
    if (tail.isNotEmpty && parts.isNotEmpty) tail,
  ].join('; ');
}

final _noise = [
  // ISO dates and times, clock times, durations.
  RegExp(r'\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?Z?'),
  RegExp(r'\b\d{1,2}:\d{2}(:\d{2})?(\.\d+)?\b'),
  RegExp(r'\b\d+(\.\d+)?\s?(ms|s|sec|seconds|segundos)\b'),
  // Temporary paths.
  RegExp(r'(/tmp|/var/folders|/private/var)/[^\s:]+'),
  RegExp(r'[A-Za-z]:\\[^\s:]*\\Temp\\[^\s:]+'),
];

/// Same check, same last 40 lines of output (without times and temporary
/// paths) = same fingerprint (R5).
String failureFingerprint(GateCheck check) {
  var lines = check.output.trimRight().split('\n');
  if (lines.length > 40) lines = lines.sublist(lines.length - 40);
  var text = lines.join('\n');
  for (final r in _noise) {
    text = text.replaceAll(r, '·');
  }
  final digest = sha1.convert(utf8.encode('${check.name}\n$text'));
  return digest.toString().substring(0, 16);
}
