// SPEC-120 T3 · O histórico, o gasto do dia e os pedidos (R5, R9, R15).
//
// Kept in `app_settings`, per workspace, as JSON lists: the history keeps
// the last [AutomationRunLog.keep] runs (enough for the day's spend of every
// rule and for the history screen), and the requests of the ask mode live
// until they run, are ignored or expire (24 h).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/repos/app_settings_repo.dart';
import 'automation_occurrence.dart';
import 'automation_rule.dart';

/// `app_settings`: the history of the rules of a workspace (R15).
String automationRunsKey(int workspaceId) =>
    'automacoes.execucoes.$workspaceId';

/// `app_settings`: what each run of the rules started, written as soon as it
/// exists (a scan still running, a critique, a CI fix), so the screens show
/// "por regra" on it (R16). A list of `{link, ruleId, ruleName}`.
String automationOriginsKey(int workspaceId) =>
    'automacoes.origens.$workspaceId';

/// `app_settings`: the pending requests of the ask mode of a workspace (R5).
String automationRequestsKey(int workspaceId) =>
    'automacoes.pedidos.$workspaceId';

/// How long a request of the ask mode waits (R5).
const automationRequestTtl = Duration(hours: 24);

/// Where a run came from (R15).
enum AutomationRunOrigin {
  live('ao-vivo', 'ao vivo'),
  recovered('recuperada', 'recuperada'),
  requested('pedida', 'pedida');

  const AutomationRunOrigin(this.key, this.label);
  final String key;
  final String label;

  static AutomationRunOrigin fromKey(String? k) =>
      values.firstWhere((v) => v.key == k, orElse: () => live);
}

/// What became of a run (R15).
enum AutomationRunResult {
  ran('rodou', 'rodou'),

  /// It ran and was cut at the cap of the run (N5 of the re-E2E): it
  /// spends like [ran], but the history says so.
  capped('parou-no-teto', 'parou no teto'),
  ignored('ignorada', 'ignorada'),
  held('em-espera', 'em espera'),
  alreadyRunning('ja-em-andamento', 'já em andamento'),
  lost('perdida', 'perdida'),
  failed('falhou', 'falhou');

  const AutomationRunResult(this.key, this.label);
  final String key;
  final String label;

  /// Counts in the day's spend (R9).
  bool get spends => this == ran || this == capped || this == failed;

  static AutomationRunResult fromKey(String? k) =>
      values.firstWhere((v) => v.key == k, orElse: () => failed);
}

// --- target codec ---------------------------------------------------------------

Map<String, Object?> automationTargetToJson(AutomationTarget t) => {
  'tipo': t.kind.name,
  'de': ?t.from,
  'ate': ?t.to,
  'spec': ?t.specId,
  'codigo': ?t.specCode,
  'sessao': ?t.sessionId,
  'pr': ?t.prNumber,
  'prUrl': ?t.prUrl,
  'issue': ?t.issueNumber,
  'tag': ?t.tag,
  'tagAnterior': ?t.previousTag,
  'horario': ?t.slot?.toIso8601String(),
};

AutomationTarget automationTargetFromJson(Map<String, Object?> j) =>
    AutomationTarget(
      kind: AutomationTargetKind.values.firstWhere(
        (k) => k.name == j['tipo'],
        orElse: () => AutomationTargetKind.commits,
      ),
      from: j['de'] as String?,
      to: j['ate'] as String?,
      specId: (j['spec'] as num?)?.toInt(),
      specCode: j['codigo'] as String?,
      sessionId: j['sessao'] as String?,
      prNumber: (j['pr'] as num?)?.toInt(),
      prUrl: j['prUrl'] as String?,
      issueNumber: (j['issue'] as num?)?.toInt(),
      tag: j['tag'] as String?,
      previousTag: j['tagAnterior'] as String?,
      slot: DateTime.tryParse('${j['horario'] ?? ''}'),
    );

// --- the history ------------------------------------------------------------------

/// One run of a rule (R15).
@immutable
class AutomationRunRecord {
  const AutomationRunRecord({
    required this.id,
    required this.workspaceId,
    required this.ruleId,
    required this.ruleName,
    required this.event,
    required this.action,
    required this.origin,
    required this.mode,
    required this.result,
    required this.startedAt,
    this.finishedAt,
    this.events = 1,
    this.tokens = 0,
    this.summary = '',
    this.target,
    this.link,
    this.detail,
  });

  final String id;
  final int workspaceId;
  final String ruleId;
  final String ruleName;
  final AutomationEvent event;
  final AutomationAction action;
  final AutomationRunOrigin origin;
  final AutomationMode mode;
  final AutomationRunResult result;
  final DateTime startedAt;
  final DateTime? finishedAt;

  /// How many events the run covered (R8: one run for all of them).
  final int events;
  final int tokens;
  final String summary;
  final AutomationTarget? target;

  /// What the action produced (the scan, the critique, the review round,
  /// the CI fix), as the action said it.
  final String? link;

  /// Why (on hold, already running, the error…).
  final String? detail;

  Map<String, Object?> toJson() => {
    'id': id,
    'ws': workspaceId,
    'regra': ruleId,
    'nome': ruleName,
    'quando': event.key,
    'faca': action.key,
    'origem': origin.key,
    'modo': mode.key,
    'resultado': result.key,
    'inicio': startedAt.toIso8601String(),
    'fim': ?finishedAt?.toIso8601String(),
    'eventos': events,
    'tokens': tokens,
    'resumo': summary,
    'alvo': ?(target == null ? null : automationTargetToJson(target!)),
    'link': ?link,
    'detalhe': ?detail,
  };

  static AutomationRunRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, Object?>();
    final event = AutomationEvent.fromKey(j['quando'] as String?);
    final action = AutomationAction.fromKey(j['faca'] as String?);
    final started = DateTime.tryParse('${j['inicio'] ?? ''}');
    if (event == null || action == null || started == null) return null;
    final alvo = j['alvo'];
    return AutomationRunRecord(
      id: '${j['id']}',
      workspaceId: (j['ws'] as num?)?.toInt() ?? 0,
      ruleId: '${j['regra']}',
      ruleName: '${j['nome'] ?? j['regra']}',
      event: event,
      action: action,
      origin: AutomationRunOrigin.fromKey(j['origem'] as String?),
      mode:
          AutomationMode.fromKey(j['modo'] as String?) ??
          AutomationMode.automatic,
      result: AutomationRunResult.fromKey(j['resultado'] as String?),
      startedAt: started,
      finishedAt: DateTime.tryParse('${j['fim'] ?? ''}'),
      events: (j['eventos'] as num?)?.toInt() ?? 1,
      tokens: (j['tokens'] as num?)?.toInt() ?? 0,
      summary: '${j['resumo'] ?? ''}',
      target: alvo is Map
          ? automationTargetFromJson(alvo.cast<String, Object?>())
          : null,
      link: j['link'] as String?,
      detail: j['detalhe'] as String?,
    );
  }
}

/// Serializes the read-modify-write of the JSON lists of one key.
class _KeyQueue {
  final _tails = <String, Future<void>>{};

  Future<T> run<T>(String key, Future<T> Function() body) {
    final prev = _tails[key] ?? Future<void>.value();
    final next = prev.then((_) => body());
    _tails[key] = next.then((_) {}, onError: (_) {});
    return next;
  }
}

List<Object?> _decodeList(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final j = jsonDecode(raw);
    return j is List ? j : const [];
  } on FormatException {
    return const [];
  }
}

/// The history and the day's spend (R9, R15).
class AutomationRunLog {
  AutomationRunLog(this._settings);

  final AppSettingsRepo _settings;
  final _queue = _KeyQueue();
  final _changes = StreamController<int>.broadcast();

  /// The workspace id each time a run is recorded: the screens re-read on
  /// it instead of waiting for the next poll (N1, N3 of the re-E2E).
  Stream<int> get changes => _changes.stream;

  /// Runs kept per workspace.
  static const keep = 300;

  /// The runs of [workspaceId], newest first (only of [ruleId], if given).
  Future<List<AutomationRunRecord>> runs(
    int workspaceId, {
    String? ruleId,
  }) async {
    final all = [
      for (final r in _decodeList(
        await _settings.get(automationRunsKey(workspaceId)),
      ))
        ?AutomationRunRecord.fromJson(r),
    ];
    return [
      for (final r in all.reversed)
        if (ruleId == null || r.ruleId == ruleId) r,
    ];
  }

  Future<void> add(AutomationRunRecord record) {
    final key = automationRunsKey(record.workspaceId);
    return _queue.run(key, () async {
      final list = [..._decodeList(await _settings.get(key)), record.toJson()];
      final kept = list.length > keep ? list.sublist(list.length - keep) : list;
      await _settings.set(key, jsonEncode(kept));
      _changes.add(record.workspaceId);
    });
  }

  /// R16: [link] (see `AutomationLinks`) was started by [rule]. Written by
  /// the action as soon as the thing exists, before the run ends.
  Future<void> markOrigin(int workspaceId, String link, AutomationRule rule) {
    final key = automationOriginsKey(workspaceId);
    return _queue.run(key, () async {
      final list = [
        for (final o in _decodeList(await _settings.get(key)))
          if (o is Map && o['link'] != link) o,
        {'link': link, 'ruleId': rule.id, 'ruleName': rule.name},
      ];
      final kept = list.length > keep ? list.sublist(list.length - keep) : list;
      await _settings.set(key, jsonEncode(kept));
    });
  }

  /// R16: link → name of the rule that started it: what [markOrigin] wrote
  /// and the links of the history.
  Future<Map<String, String>> origins(int workspaceId) async {
    final out = <String, String>{};
    for (final r in (await runs(workspaceId)).reversed) {
      if (r.link case final link?) out[link] = r.ruleName;
    }
    for (final o in _decodeList(
      await _settings.get(automationOriginsKey(workspaceId)),
    )) {
      if (o is Map && o['link'] is String && o['ruleName'] is String) {
        out[o['link'] as String] = o['ruleName'] as String;
      }
    }
    return out;
  }

  /// Tokens spent by [ruleId] on the local day of [day] (R9).
  Future<int> spentOn(int workspaceId, String ruleId, DateTime day) async {
    var sum = 0;
    for (final r in await runs(workspaceId, ruleId: ruleId)) {
      if (!r.result.spends) continue;
      final at = r.startedAt.toLocal();
      final d = day.toLocal();
      if (at.year == d.year && at.month == d.month && at.day == d.day) {
        sum += r.tokens;
      }
    }
    return sum;
  }

  /// What a run of [rule] probably costs: the mean of its last runs, or its
  /// cap when it never ran (R10, shown in the request of the ask mode).
  Future<int> estimate(int workspaceId, AutomationRule rule) async {
    if (!rule.action.usesTokens) return 0;
    final last = [
      for (final r in await runs(workspaceId, ruleId: rule.id))
        if ((r.result == AutomationRunResult.ran ||
                r.result == AutomationRunResult.capped) &&
            r.tokens > 0)
          r.tokens,
    ].take(5).toList();
    if (last.isEmpty) return rule.tokenCap;
    final mean = last.reduce((a, b) => a + b) ~/ last.length;
    return mean > rule.tokenCap ? rule.tokenCap : mean;
  }
}

// --- the requests of the ask mode ------------------------------------------------------

/// "CI falhou na SPEC-031 · Corrigir CI?": what an ask rule would run, with
/// "Rodar" and "Ignorar", until [expiresAt] (R5).
@immutable
class AutomationRequest {
  const AutomationRequest({
    required this.id,
    required this.workspaceId,
    required this.ruleId,
    required this.ruleName,
    required this.action,
    required this.groupKey,
    required this.target,
    required this.createdAt,
    required this.expiresAt,
    this.events = 1,
    this.summaries = const [],
    this.estimate = 0,
    this.origin = AutomationRunOrigin.live,
  });

  final String id;
  final int workspaceId;
  final String ruleId;
  final String ruleName;
  final AutomationAction action;

  /// The same rule and key update the request instead of making another
  /// (one per rule and target, SPEC-086).
  final String groupKey;
  final AutomationTarget target;
  final DateTime createdAt;
  final DateTime expiresAt;
  final int events;

  /// One line per event (the last ones).
  final List<String> summaries;

  /// Tokens, as [AutomationRunLog.estimate] says (R10).
  final int estimate;

  /// Live, or recovered at the opening of the app.
  final AutomationRunOrigin origin;

  bool expired(DateTime now) => !expiresAt.isAfter(now);

  /// "SPEC-031 · PR #12 · CI falhou em abc1234 (test)": the newest event.
  String get summary => summaries.isEmpty ? ruleName : summaries.last;

  AutomationRequest merge({
    required AutomationTarget target,
    required int events,
    required List<String> summaries,
    required DateTime now,
    required int estimate,
  }) => AutomationRequest(
    id: id,
    workspaceId: workspaceId,
    ruleId: ruleId,
    ruleName: ruleName,
    action: action,
    groupKey: groupKey,
    target: target,
    createdAt: createdAt,
    expiresAt: now.add(automationRequestTtl),
    events: this.events + events,
    summaries: [
      ...this.summaries,
      ...summaries,
    ].reversed.take(10).toList().reversed.toList(),
    estimate: estimate,
    origin: origin,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'ws': workspaceId,
    'regra': ruleId,
    'nome': ruleName,
    'faca': action.key,
    'grupo': groupKey,
    'alvo': automationTargetToJson(target),
    'criado': createdAt.toIso8601String(),
    'expira': expiresAt.toIso8601String(),
    'eventos': events,
    'resumos': summaries,
    'estimativa': estimate,
    'origem': origin.key,
  };

  static AutomationRequest? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, Object?>();
    final action = AutomationAction.fromKey(j['faca'] as String?);
    final created = DateTime.tryParse('${j['criado'] ?? ''}');
    final expires = DateTime.tryParse('${j['expira'] ?? ''}');
    final alvo = j['alvo'];
    if (action == null || created == null || expires == null || alvo is! Map) {
      return null;
    }
    return AutomationRequest(
      id: '${j['id']}',
      workspaceId: (j['ws'] as num?)?.toInt() ?? 0,
      ruleId: '${j['regra']}',
      ruleName: '${j['nome'] ?? j['regra']}',
      action: action,
      groupKey: '${j['grupo'] ?? ''}',
      target: automationTargetFromJson(alvo.cast<String, Object?>()),
      createdAt: created,
      expiresAt: expires,
      events: (j['eventos'] as num?)?.toInt() ?? 1,
      summaries: [for (final s in (j['resumos'] as List?) ?? const []) '$s'],
      estimate: (j['estimativa'] as num?)?.toInt() ?? 0,
      origin: AutomationRunOrigin.fromKey(j['origem'] as String?),
    );
  }
}

/// The pending requests of each workspace (R5).
class AutomationRequestStore {
  AutomationRequestStore(this._settings);

  final AppSettingsRepo _settings;
  final _queue = _KeyQueue();
  final _changes = StreamController<int>.broadcast();

  /// The workspace id each time a request is left, updated or taken.
  Stream<int> get changes => _changes.stream;

  Future<List<AutomationRequest>> all(int workspaceId) async => [
    for (final r in _decodeList(
      await _settings.get(automationRequestsKey(workspaceId)),
    ))
      ?AutomationRequest.fromJson(r),
  ];

  Future<T> _edit<T>(
    int workspaceId,
    (List<AutomationRequest>, T) Function(List<AutomationRequest>) edit,
  ) {
    final key = automationRequestsKey(workspaceId);
    return _queue.run(key, () async {
      final before = await all(workspaceId);
      final (next, out) = edit(before);
      if (identical(next, before)) return out;
      await _settings.set(key, jsonEncode([for (final r in next) r.toJson()]));
      _changes.add(workspaceId);
      return out;
    });
  }

  /// Adds [request], or merges it into the pending one of the same rule and
  /// group. Returns the stored request and whether it is new.
  Future<(AutomationRequest, bool)> upsert(
    AutomationRequest request,
    DateTime now,
  ) => _edit(request.workspaceId, (list) {
    final i = list.indexWhere(
      (r) => r.ruleId == request.ruleId && r.groupKey == request.groupKey,
    );
    if (i < 0) return ([...list, request], (request, true));
    final merged = list[i].merge(
      target: request.target,
      events: request.events,
      summaries: request.summaries,
      now: now,
      estimate: request.estimate,
    );
    return ([...list]..[i] = merged, (merged, false));
  });

  /// Takes the request [id] out (null when it is gone).
  Future<AutomationRequest?> take(int workspaceId, String id) =>
      _edit(workspaceId, (list) {
        final i = list.indexWhere((r) => r.id == id);
        if (i < 0) return (list, null);
        return ([...list]..removeAt(i), list[i]);
      });

  /// Takes out the requests expired at [now].
  Future<List<AutomationRequest>> takeExpired(int workspaceId, DateTime now) =>
      _edit(workspaceId, (list) {
        final gone = [
          for (final r in list)
            if (r.expired(now)) r,
        ];
        if (gone.isEmpty) return (list, const <AutomationRequest>[]);
        return (
          [
            for (final r in list)
              if (!r.expired(now)) r,
          ],
          gone,
        );
      });
}
