// SPEC-120 T1 · Modelo e config (R1–R4, R17).
//
// A rule is "quando [evento] · se [condições] · faça [ação] · [modo] · até
// [teto]", kept in `automacoes:` of `.promptorium/config.yml`:
//
// ```yaml
// automacoes:
//   - id: bugs-apos-merge
//     nome: Bugs depois do merge
//     quando: merge-na-main
//     se: { caminhos: ["lib/**"] }
//     faca: bug-finder
//     com: { profundidade: rapida }
//     modo: automatico
//     teto-tokens: 60000
//     teto-dia: 200000
// ```
//
// Reading isolates each rule: one that does not parse becomes an
// [AutomationEntry] with its error and line, and the others still load
// (R17). Writing ([AutomationsYaml]) edits only the text of the rule, so the
// comments and the order of the rest of the file stay as they are.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';

import '../bugs/bug_contract.dart' show BugFocus, BugScanDepth;

// --- events ---------------------------------------------------------------------

/// The seven events (R2): all taken from what the app already watches.
enum AutomationEvent {
  /// The default branch (local or the remote's) moved forward.
  merge('merge-na-main', 'merge na main', {'caminhos'}),

  /// An issue linked to a spec closed (done or cancelled).
  issueClosed('issue-fechada', 'issue fechada', {
    'labels',
    'motivo',
  }, hasSpec: true),

  /// A check of the PR of a spec turned red on a new commit.
  ciFailed('ci-falhou', 'CI falhou', {'jobs'}, hasSpec: true),

  /// A new comment or review on the PR of a spec, by someone else.
  prComment('pr-comentario', 'PR recebeu comentário', {
    'autor',
    'pede-mudanca',
  }, hasSpec: true),

  /// A new tag in the repository.
  newTag('nova-tag', 'nova tag', {'caminhos', 'tag'}),

  /// A new spec in the specs folder.
  specCreated('spec-criada', 'spec criada', {'tipo'}, hasSpec: true),

  /// Every week or every day, on a day and at an hour.
  schedule('horario', 'horário', {'frequencia', 'dia', 'hora'});

  const AutomationEvent(
    this.key,
    this.label,
    this.conditionKeys, {
    this.hasSpec = false,
  });

  /// Written in `quando:`.
  final String key;
  final String label;

  /// The keys of `se:` that make sense for the event (R3).
  final Set<String> conditionKeys;

  /// The event carries a spec (its PR, its issue, its file).
  final bool hasSpec;

  static const _aliases = {
    'merge': merge,
    'merge-main': merge,
    'pr-comentou': prComment,
    'comentario-no-pr': prComment,
    'tag': newTag,
    'tag-nova': newTag,
    'nova-spec': specCreated,
  };

  static AutomationEvent? fromKey(String? key) {
    final k = key?.trim().toLowerCase();
    for (final e in values) {
      if (e.key == k) return e;
    }
    return _aliases[k];
  }
}

// --- actions --------------------------------------------------------------------

/// The six actions (R4); each calls a service that already exists (D6).
enum AutomationAction {
  /// Bug finder (SPEC-117), scope from the event; never proves.
  bugFinder('bug-finder', 'bug finder', {'profundidade', 'focos'}),

  /// Critique of the Decisions of the event's spec (SPEC-115); only on
  /// "spec criada" (D12).
  critique('critica', 'crítica de abordagem', {}),

  /// The automatic reviewer of the event's spec.
  review('revisar', 'revisar de novo', {}),

  /// `CiFixer.fix` of SPEC-073: touches the PR.
  fixCi('corrigir-ci', 'corrigir CI', {}, touchesPr: true),

  /// `CiFixer.rerun` of the failed jobs: touches the PR.
  rerunCi('rodar-ci', 'rodar CI de novo', {}, touchesPr: true),

  /// Only a notification in the bell: no agent, no tokens.
  notify('avisar', 'só avisar', {});

  const AutomationAction(
    this.key,
    this.label,
    this.paramKeys, {
    this.touchesPr = false,
  });

  /// Written in `faca:`.
  final String key;
  final String label;

  /// The keys of `com:` the action takes.
  final Set<String> paramKeys;

  /// Writes to the PR (a commit, a new CI run): starts in ask mode (R5, D4).
  final bool touchesPr;

  /// Spends tokens (all but [notify]).
  bool get usesTokens => this != notify;

  /// The mode of a new rule (R5): ask for what touches the PR. The rule
  /// converted from `review.corrigir-ci: automatico` stays automatic (D14),
  /// which the conversion writes explicitly.
  AutomationMode get defaultMode =>
      touchesPr ? AutomationMode.ask : AutomationMode.automatic;

  /// The events where the action makes sense (R4): the editor only offers
  /// these combinations.
  Set<AutomationEvent> get events => switch (this) {
    // The scope comes from the event: the merge's changes, the changes since
    // the previous tag, the files of the spec, the week's changes.
    bugFinder => const {
      AutomationEvent.merge,
      AutomationEvent.newTag,
      AutomationEvent.schedule,
      AutomationEvent.issueClosed,
      AutomationEvent.specCreated,
    },
    critique => const {AutomationEvent.specCreated},
    // Needs a spec with something implemented to review.
    review => const {
      AutomationEvent.issueClosed,
      AutomationEvent.ciFailed,
      AutomationEvent.prComment,
    },
    fixCi || rerunCi => const {AutomationEvent.ciFailed},
    notify => AutomationEvent.values.toSet(),
  };

  bool allows(AutomationEvent event) => events.contains(event);

  static const _aliases = {
    'bugs': bugFinder,
    'bug-finder-rapido': bugFinder,
    'critica-de-abordagem': critique,
    'revisao': review,
    'revisar-de-novo': review,
    'rodar-ci-de-novo': rerunCi,
    'so-avisar': notify,
    'só-avisar': notify,
  };

  static AutomationAction? fromKey(String? key) {
    final k = key?.trim().toLowerCase();
    for (final a in values) {
      if (a.key == k) return a;
    }
    return _aliases[k];
  }
}

// --- mode -----------------------------------------------------------------------

/// R5. Automatic runs without asking; ask leaves a request (Rodar /
/// Ignorar) in the bell and in Atividades, which expires in 24 hours.
enum AutomationMode {
  automatic('automatico', 'Automático'),
  ask('perguntar', 'Perguntar');

  const AutomationMode(this.key, this.label);
  final String key;
  final String label;

  static AutomationMode? fromKey(String? key) =>
      switch (key?.trim().toLowerCase()) {
        'automatico' || 'automático' => automatic,
        'perguntar' => ask,
        _ => null,
      };
}

// --- conditions -----------------------------------------------------------------

/// How often a [AutomationEvent.schedule] rule fires.
enum AutomationCadence {
  weekly('semanal'),
  daily('diaria');

  const AutomationCadence(this.key);
  final String key;

  static AutomationCadence? fromKey(String? key) =>
      switch (key?.trim().toLowerCase()) {
        'semanal' || 'toda-semana' => weekly,
        'diaria' || 'diária' || 'todo-dia' => daily,
        _ => null,
      };
}

/// How an issue closed (R3).
enum AutomationCloseReason {
  done('concluida'),
  cancelled('cancelada');

  const AutomationCloseReason(this.key);
  final String key;

  static AutomationCloseReason? fromKey(String? key) =>
      switch (key?.trim().toLowerCase()) {
        'concluida' || 'concluída' => done,
        'cancelada' => cancelled,
        _ => null,
      };
}

/// `se:` of a rule (R3): filters per event, all optional. Only the keys of
/// [AutomationEvent.conditionKeys] are accepted for each event.
@immutable
class AutomationConditions {
  const AutomationConditions({
    this.paths = const [],
    this.tagPattern,
    this.labels = const [],
    this.closeReason,
    this.jobs = const [],
    this.author = authorNotMe,
    this.changesRequested,
    this.specTypes = const [],
    this.cadence,
    this.weekday,
    this.hour,
    this.minute = 0,
  });

  /// `autor: nao-eu` (default): anyone but the app's own user.
  static const authorNotMe = 'nao-eu';

  /// `autor: qualquer`.
  static const authorAnyone = 'qualquer';

  /// Days of `dia:`, Monday first ([DateTime.monday] = 1).
  static const weekdays = [
    'segunda',
    'terca',
    'quarta',
    'quinta',
    'sexta',
    'sabado',
    'domingo',
  ];

  /// Schedule defaults: every Monday, 09:00.
  static const defaultWeekday = DateTime.monday;
  static const defaultHour = 9;

  /// Merge and tag: `caminhos:` globs (empty = any change).
  final List<String> paths;

  /// Tag: `tag:` pattern (`v*`).
  final String? tagPattern;

  /// Issue: `labels:` (any of them).
  final List<String> labels;

  /// Issue: `motivo:`.
  final AutomationCloseReason? closeReason;

  /// CI: `jobs:` names of the job or workflow (any of them).
  final List<String> jobs;

  /// Comment: `autor:` [authorNotMe], [authorAnyone] or a login.
  final String author;

  /// Comment: `pede-mudanca:` only a review requesting changes.
  final bool? changesRequested;

  /// Spec: `tipo:` (`recurso`, `correcao`…).
  final List<String> specTypes;

  /// Schedule: `frequencia:` (default weekly).
  final AutomationCadence? cadence;

  /// Schedule: `dia:` of a weekly rule, [DateTime.monday]…[DateTime.sunday].
  final int? weekday;

  /// Schedule: `hora:` (`"09:00"`).
  final int? hour;
  final int minute;

  AutomationCadence get effectiveCadence => cadence ?? AutomationCadence.weekly;
  int get effectiveWeekday => weekday ?? defaultWeekday;
  int get effectiveHour => hour ?? defaultHour;

  bool get isEmpty => toYamlMap().isEmpty;

  /// The keys written in `se:` (only what differs from the defaults), in a
  /// stable order.
  Map<String, Object> toYamlMap() => {
    if (paths.isNotEmpty) 'caminhos': paths,
    'tag': ?tagPattern,
    if (labels.isNotEmpty) 'labels': labels,
    if (closeReason != null) 'motivo': closeReason!.key,
    if (jobs.isNotEmpty) 'jobs': jobs,
    if (author != authorNotMe) 'autor': author,
    'pede-mudanca': ?changesRequested,
    if (specTypes.isNotEmpty) 'tipo': specTypes,
    if (cadence != null) 'frequencia': cadence!.key,
    if (weekday != null) 'dia': weekdays[weekday! - 1],
    if (hour != null)
      'hora':
          '${hour.toString().padLeft(2, '0')}:'
          '${minute.toString().padLeft(2, '0')}',
  };

  AutomationConditions copyWith({
    List<String>? paths,
    String? Function()? tagPattern,
    List<String>? labels,
    AutomationCloseReason? Function()? closeReason,
    List<String>? jobs,
    String? author,
    bool? Function()? changesRequested,
    List<String>? specTypes,
    AutomationCadence? Function()? cadence,
    int? Function()? weekday,
    int? Function()? hour,
    int? minute,
  }) => AutomationConditions(
    paths: paths ?? this.paths,
    tagPattern: tagPattern == null ? this.tagPattern : tagPattern(),
    labels: labels ?? this.labels,
    closeReason: closeReason == null ? this.closeReason : closeReason(),
    jobs: jobs ?? this.jobs,
    author: author ?? this.author,
    changesRequested: changesRequested == null
        ? this.changesRequested
        : changesRequested(),
    specTypes: specTypes ?? this.specTypes,
    cadence: cadence == null ? this.cadence : cadence(),
    weekday: weekday == null ? this.weekday : weekday(),
    hour: hour == null ? this.hour : hour(),
    minute: minute ?? this.minute,
  );

  @override
  bool operator ==(Object other) =>
      other is AutomationConditions &&
      mapEquals(
        other.toYamlMap().map((k, v) => MapEntry(k, '$v')),
        toYamlMap().map((k, v) => MapEntry(k, '$v')),
      );

  @override
  int get hashCode => Object.hashAll(
    toYamlMap().entries.map((e) => Object.hash(e.key, '${e.value}')),
  );
}

/// `com:` of a rule: the parameters of the action (only the bug finder has
/// any today).
@immutable
class AutomationParams {
  const AutomationParams({this.depth, this.focuses = const []});

  /// Bug finder: `profundidade:` rápida or padrão (R4); null = rápida.
  final BugScanDepth? depth;

  /// Bug finder: `focos:`; empty = the project's (`bugs.focos`).
  final List<BugFocus> focuses;

  BugScanDepth get effectiveDepth => depth ?? BugScanDepth.quick;

  bool get isEmpty => toYamlMap().isEmpty;

  Map<String, Object> toYamlMap() => {
    if (depth != null) 'profundidade': depth!.key,
    if (focuses.isNotEmpty) 'focos': [for (final f in focuses) f.key],
  };

  @override
  bool operator ==(Object other) =>
      other is AutomationParams &&
      other.depth == depth &&
      listEquals(other.focuses, focuses);

  @override
  int get hashCode => Object.hash(depth, Object.hashAll(focuses));
}

// --- the rule -------------------------------------------------------------------

/// A valid rule (R1). Its [id] is stable: the history and the recovery
/// cursors use it, and so does the per-machine switch ([automation_switches]).
@immutable
class AutomationRule {
  const AutomationRule({
    required this.id,
    required this.name,
    required this.event,
    required this.action,
    this.conditions = const AutomationConditions(),
    this.params = const AutomationParams(),
    required this.mode,
    this.tokenCap = defaultTokenCap,
    this.dailyCap = defaultDailyCap,
  });

  /// A new rule as the editor makes it: the mode is the action's default
  /// (ask for what touches the PR, R5).
  factory AutomationRule.create({
    required String id,
    required String name,
    required AutomationEvent event,
    required AutomationAction action,
    AutomationConditions conditions = const AutomationConditions(),
    AutomationParams params = const AutomationParams(),
    AutomationMode? mode,
    int tokenCap = defaultTokenCap,
    int dailyCap = defaultDailyCap,
  }) {
    if (!action.allows(event)) {
      throw ArgumentError(
        'A ação ${action.label} não vale para o evento ${event.label}.',
      );
    }
    return AutomationRule(
      id: id,
      name: name,
      event: event,
      action: action,
      conditions: conditions,
      params: params,
      mode: mode ?? action.defaultMode,
      tokenCap: tokenCap,
      dailyCap: dailyCap,
    );
  }

  /// R9: per run and per day.
  static const defaultTokenCap = 60000;
  static const defaultDailyCap = 200000;

  /// The smallest cap accepted (D3: no rule without a cap).
  static const minTokenCap = 1000;

  final String id;
  final String name;
  final AutomationEvent event;
  final AutomationAction action;
  final AutomationConditions conditions;
  final AutomationParams params;
  final AutomationMode mode;

  /// `teto-tokens`: per run.
  final int tokenCap;

  /// `teto-dia`.
  final int dailyCap;

  /// Ids: letters, digits, `.`, `_` and `-` (they go into settings keys).
  static final idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

  /// An id for a rule named [name] not in [taken] (`bugs-apos-merge`,
  /// `bugs-apos-merge-2`…).
  static String idFor(String name, Iterable<String> taken) {
    const from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
    const to = 'aaaaaeeeeiiiiooooouuuucn';
    final b = StringBuffer();
    for (final ch in name.toLowerCase().split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    var base = b
        .toString()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (base.isEmpty) base = 'regra';
    final used = taken.toSet();
    var id = base;
    for (var n = 2; used.contains(id); n++) {
      id = '$base-$n';
    }
    return id;
  }

  AutomationRule copyWith({
    String? id,
    String? name,
    AutomationEvent? event,
    AutomationAction? action,
    AutomationConditions? conditions,
    AutomationParams? params,
    AutomationMode? mode,
    int? tokenCap,
    int? dailyCap,
  }) => AutomationRule(
    id: id ?? this.id,
    name: name ?? this.name,
    event: event ?? this.event,
    action: action ?? this.action,
    conditions: conditions ?? this.conditions,
    params: params ?? this.params,
    mode: mode ?? this.mode,
    tokenCap: tokenCap ?? this.tokenCap,
    dailyCap: dailyCap ?? this.dailyCap,
  );

  /// The item of `automacoes:`, the dash at column [indent].
  List<String> toYamlLines({int indent = 2}) {
    final pad = ' ' * (indent + 2);
    return [
      '${' ' * indent}- id: ${yamlScalar(id)}',
      '${pad}nome: ${yamlScalar(name)}',
      '${pad}quando: ${event.key}',
      if (!conditions.isEmpty)
        '${pad}se: ${yamlFlowMap(conditions.toYamlMap())}',
      '${pad}faca: ${action.key}',
      if (!params.isEmpty) '${pad}com: ${yamlFlowMap(params.toYamlMap())}',
      '${pad}modo: ${mode.key}',
      '${pad}teto-tokens: $tokenCap',
      '${pad}teto-dia: $dailyCap',
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is AutomationRule &&
      other.id == id &&
      other.name == name &&
      other.event == event &&
      other.action == action &&
      other.conditions == conditions &&
      other.params == params &&
      other.mode == mode &&
      other.tokenCap == tokenCap &&
      other.dailyCap == dailyCap;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    event,
    action,
    conditions,
    params,
    mode,
    tokenCap,
    dailyCap,
  );

  @override
  String toString() => 'AutomationRule($id: ${event.key} → ${action.key})';
}

// --- entries --------------------------------------------------------------------

/// One item of `automacoes:` as read: a valid [rule], or the [error] that
/// turned it off (R17). Either way [source] keeps its text, so writing the
/// file back never loses a rule the person still has to fix.
@immutable
class AutomationEntry {
  const AutomationEntry._({
    this.rule,
    this.error,
    this.id,
    this.name,
    required this.line,
    required this.source,
  });

  final AutomationRule? rule;

  /// Short, for the UI: "ação inválida: deploy".
  final String? error;

  /// As written (null when absent or not text).
  final String? id;
  final String? name;

  /// 1-based line of the item in config.yml (0 = not from a file).
  final int line;

  /// The item's text, the dash at column 0 (`- id: …`, continuation lines
  /// indented from it).
  final String source;

  bool get isValid => rule != null;

  /// The error with the line, for the banner of the tab.
  String? get errorWithLine => error == null
      ? null
      : line > 0
      ? 'Linha $line: $error'
      : error;
}

/// `automacoes:` of the config: every entry in the file's order.
@immutable
class AutomationsConfig {
  const AutomationsConfig([this.entries = const []]);

  final List<AutomationEntry> entries;

  /// The valid rules.
  List<AutomationRule> get rules => [for (final e in entries) ?e.rule];

  /// The entries with an error (off until fixed).
  List<AutomationEntry> get invalid => [
    for (final e in entries)
      if (!e.isValid) e,
  ];

  bool get isEmpty => entries.isEmpty;

  AutomationRule? byId(String id) {
    for (final r in rules) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Reads `automacoes:` from the whole text of a config.yml. A file that is
  /// not YAML has no rules (ProjectConfig falls back to the defaults too).
  static AutomationsConfig parse(String text) {
    final YamlNode doc;
    try {
      doc = loadYamlNode(text);
    } catch (_) {
      return const AutomationsConfig();
    }
    if (doc is! YamlMap) return const AutomationsConfig();
    return fromNode(doc.nodes['automacoes'], text);
  }

  /// Reads the value node of `automacoes:` ([text] = the file, for sources).
  static AutomationsConfig fromNode(YamlNode? node, String text) {
    if (node == null || (node is YamlScalar && node.value == null)) {
      return const AutomationsConfig();
    }
    if (node is! YamlList) {
      return AutomationsConfig([
        AutomationEntry._(
          error: 'automacoes: precisa ser uma lista de regras',
          line: node.span.start.line + 1,
          source: '',
        ),
      ]);
    }
    final lines = text.split('\n');
    final ranges = _itemRanges(node, lines, lines.length);
    final seen = <String>{};
    return AutomationsConfig([
      for (var i = 0; i < node.nodes.length; i++)
        _entry(node.nodes[i], _itemSource(node, i, lines, ranges), seen),
    ]);
  }

  static AutomationEntry _entry(
    YamlNode node,
    String source,
    Set<String> seen,
  ) {
    final line = node.span.start.line + 1;
    AutomationEntry fail(String error, {String? id, String? name}) =>
        AutomationEntry._(
          error: error,
          id: id,
          name: name,
          line: line,
          source: source,
        );
    if (node is! YamlMap) return fail('a regra precisa ser um mapa de chaves');
    final m = node.value;
    String? text(String key) {
      final v = m[key];
      final s = v == null || v is Map || v is List ? '' : '$v'.trim();
      return s.isEmpty ? null : s;
    }

    final id = text('id');
    final name = text('nome');
    AutomationEntry err(String e) => fail(e, id: id, name: name);

    const known = {
      'id',
      'nome',
      'quando',
      'se',
      'faca',
      'faça',
      'com',
      'modo',
      'teto-tokens',
      'teto-dia',
    };
    for (final k in m.keys) {
      if (!known.contains('$k')) return err('chave desconhecida: $k');
    }
    if (id == null) return err('falta o id');
    if (!AutomationRule.idPattern.hasMatch(id)) return err('id inválido: $id');
    if (!seen.add(id)) return err('id repetido: $id');

    final eventKey = text('quando');
    if (eventKey == null) return err('falta o evento (quando:)');
    final event = AutomationEvent.fromKey(eventKey);
    if (event == null) return err('evento inválido: $eventKey');

    final actionKey = text('faca') ?? text('faça');
    if (actionKey == null) return err('falta a ação (faca:)');
    final action = AutomationAction.fromKey(actionKey);
    if (action == null) return err('ação inválida: $actionKey');
    if (!action.allows(event)) {
      return err('a ação ${action.key} não vale para o evento ${event.key}');
    }

    final AutomationConditions conditions;
    switch (_conditions(m['se'], event)) {
      case (final c?, null):
        conditions = c;
      case (_, final e):
        return err(e!);
    }
    final AutomationParams params;
    switch (_params(m['com'], action)) {
      case (final p?, null):
        params = p;
      case (_, final e):
        return err(e!);
    }

    final modeKey = text('modo');
    final mode = modeKey == null
        ? action.defaultMode
        : AutomationMode.fromKey(modeKey);
    if (mode == null) return err('modo inválido: $modeKey');

    int? cap(String key, int fallback) {
      final v = m[key];
      if (v == null) return fallback;
      final n = v is int ? v : int.tryParse('$v'.replaceAll('_', '').trim());
      return n != null && n >= AutomationRule.minTokenCap ? n : null;
    }

    final tokenCap = cap('teto-tokens', AutomationRule.defaultTokenCap);
    if (tokenCap == null) {
      return err(
        'teto-tokens inválido: ${m['teto-tokens']} '
        '(mínimo ${AutomationRule.minTokenCap})',
      );
    }
    final dailyCap = cap('teto-dia', AutomationRule.defaultDailyCap);
    if (dailyCap == null) {
      return err(
        'teto-dia inválido: ${m['teto-dia']} '
        '(mínimo ${AutomationRule.minTokenCap})',
      );
    }

    return AutomationEntry._(
      rule: AutomationRule(
        id: id,
        name: name ?? id,
        event: event,
        action: action,
        conditions: conditions,
        params: params,
        mode: mode,
        tokenCap: tokenCap,
        dailyCap: dailyCap,
      ),
      id: id,
      name: name,
      line: line,
      source: source,
    );
  }

  static List<String> _strings(Object? v) => v is List
      ? [
          for (final e in v)
            if ('${e ?? ''}'.trim() case final s when s.isNotEmpty) s,
        ]
      : [if ('${v ?? ''}'.trim() case final s when s.isNotEmpty) s];

  static (AutomationConditions?, String?) _conditions(
    Object? v,
    AutomationEvent event,
  ) {
    if (v == null) return (const AutomationConditions(), null);
    if (v is! Map) return (null, 'se: precisa ser um mapa');
    for (final k in v.keys) {
      if (!event.conditionKeys.contains('$k')) {
        return (null, 'a condição $k não vale para o evento ${event.key}');
      }
    }
    String? text(String key) {
      final s = v[key] == null ? '' : '${v[key]}'.trim();
      return s.isEmpty ? null : s;
    }

    AutomationCloseReason? reason;
    if (text('motivo') case final k?) {
      reason = AutomationCloseReason.fromKey(k);
      if (reason == null) return (null, 'motivo inválido: $k');
    }
    bool? changes;
    if (v.containsKey('pede-mudanca')) {
      changes = switch (v['pede-mudanca']) {
        true || 'sim' || 'true' => true,
        false || 'nao' || 'não' || 'false' => false,
        _ => null,
      };
      if (changes == null) {
        return (null, 'pede-mudanca inválido: ${v['pede-mudanca']}');
      }
    }
    AutomationCadence? cadence;
    if (text('frequencia') case final k?) {
      cadence = AutomationCadence.fromKey(k);
      if (cadence == null) return (null, 'frequencia inválida: $k');
    }
    int? weekday;
    if (text('dia') case final k?) {
      final d = k
          .toLowerCase()
          .replaceAll('ç', 'c')
          .replaceAll('á', 'a')
          .replaceAll('-feira', '');
      final i = AutomationConditions.weekdays.indexOf(d);
      if (i < 0) return (null, 'dia inválido: $k');
      if (cadence == AutomationCadence.daily) {
        return (null, 'dia: não vale para uma regra diária');
      }
      weekday = i + 1;
    }
    int? hour;
    var minute = 0;
    if (v['hora'] case final h? when '$h'.trim().isNotEmpty) {
      // `hora: 9`, `"09:00"`; YAML 1.1 sexagesimal (9:30 → 570) does not
      // apply here: package:yaml reads it as text.
      final mt = RegExp(r'^(\d{1,2})(?::(\d{2}))?$').firstMatch('$h'.trim());
      final hh = mt == null ? null : int.parse(mt.group(1)!);
      final mm = mt?.group(2) == null ? 0 : int.parse(mt!.group(2)!);
      if (hh == null || hh > 23 || mm > 59) return (null, 'hora inválida: $h');
      hour = hh;
      minute = mm;
    }
    return (
      AutomationConditions(
        paths: _strings(v['caminhos']),
        tagPattern: text('tag'),
        labels: _strings(v['labels']),
        closeReason: reason,
        jobs: _strings(v['jobs']),
        author: text('autor') ?? AutomationConditions.authorNotMe,
        changesRequested: changes,
        specTypes: [for (final t in _strings(v['tipo'])) t.toLowerCase()],
        cadence: cadence,
        weekday: weekday,
        hour: hour,
        minute: minute,
      ),
      null,
    );
  }

  static (AutomationParams?, String?) _params(
    Object? v,
    AutomationAction action,
  ) {
    if (v == null) return (const AutomationParams(), null);
    if (v is! Map) return (null, 'com: precisa ser um mapa');
    for (final k in v.keys) {
      if (!action.paramKeys.contains('$k')) {
        return (null, 'o parâmetro $k não vale para a ação ${action.key}');
      }
    }
    BugScanDepth? depth;
    if (v['profundidade'] case final d? when '$d'.trim().isNotEmpty) {
      depth = BugScanDepth.fromKey('$d'.trim().toLowerCase());
      // R4: quick or standard; the deep scan is not for rules.
      if (depth == null || depth == BugScanDepth.deep) {
        return (null, 'profundidade inválida: $d (rapida ou padrao)');
      }
    }
    final focuses = <BugFocus>[];
    for (final k in _strings(v['focos'])) {
      final f = BugFocus.fromKey(k.toLowerCase());
      if (f == null) return (null, 'foco inválido: $k');
      if (!focuses.contains(f)) focuses.add(f);
    }
    return (AutomationParams(depth: depth, focuses: focuses), null);
  }

  /// Line ranges `[start, end)` of each item of a block list: from the line
  /// of its dash to the next item's (or [sectionEnd]), without the blank and
  /// comment lines at the end (they belong to what follows).
  static List<(int, int)> _itemRanges(
    YamlList list,
    List<String> lines,
    int sectionEnd,
  ) {
    if (list.style != CollectionStyle.BLOCK) return const [];
    final starts = [for (final n in list.nodes) _dashLine(n, lines)];
    final last = list.nodes.last.span.end;
    final lastEnd = last.column == 0 ? last.line : last.line + 1;
    return [
      for (var i = 0; i < starts.length; i++)
        (
          starts[i],
          _trimTail(
            lines,
            starts[i] + 1,
            i + 1 < starts.length
                ? starts[i + 1]
                : (lastEnd < sectionEnd ? lastEnd : sectionEnd),
          ),
        ),
    ];
  }

  static String _itemSource(
    YamlList list,
    int i,
    List<String> lines,
    List<(int, int)> ranges,
  ) {
    final node = list.nodes[i];
    if (ranges.isEmpty) {
      // Flow list: the item's own text, on one line.
      return '- ${node.span.text.split('\n').map((l) => l.trim()).join(' ')}';
    }
    final (start, end) = ranges[i];
    final dash = lines[start].indexOf('-');
    return [
      for (final l in lines.sublist(start, end))
        l.length >= dash && l.substring(0, dash).trim().isEmpty
            ? l.substring(dash)
            : l.trimLeft(),
    ].join('\n');
  }

  /// The line of the dash of a block list item (the content may start on
  /// the next line: `-\n  id: …`).
  static int _dashLine(YamlNode item, List<String> lines) {
    final start = item.span.start;
    final before = lines[start.line].substring(
      0,
      start.column.clamp(0, lines[start.line].length),
    );
    if (before.contains('-')) return start.line;
    for (var l = start.line - 1; l >= 0; l--) {
      final t = lines[l].trim();
      if (t == '-') return l;
      if (t.isNotEmpty && !t.startsWith('#')) break;
    }
    return start.line;
  }

  /// [end] moved back over blank and comment-only lines, not below [min].
  static int _trimTail(List<String> lines, int min, int end) {
    var e = end;
    while (e > min) {
      final t = lines[e - 1].trim();
      if (t.isEmpty || t.startsWith('#')) {
        e--;
      } else {
        break;
      }
    }
    return e;
  }

  /// The section as ProjectConfig writes it (valid rules regenerated, the
  /// invalid ones as they were written). Empty when there is no rule.
  List<String> toYamlLines() {
    if (entries.isEmpty) return const [];
    return [
      'automacoes:',
      for (final e in entries)
        if (e.rule case final r?)
          ...r.toYamlLines()
        else if (e.source.isNotEmpty)
          for (final l in e.source.split('\n')) '  $l',
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is AutomationsConfig &&
      listEquals(other.toYamlLines(), toYamlLines());

  @override
  int get hashCode => Object.hashAll(toYamlLines());
}

// --- writing --------------------------------------------------------------------

/// Edits `automacoes:` in the text of a config.yml, touching only the
/// rule's lines: comments, the other rules and the other sections stay as
/// they are (R17). The API the editor and the conversion of `bugs.agendar`
/// / `review.corrigir-ci` (T4) use.
abstract final class AutomationsYaml {
  /// The header of a config.yml created only for a rule.
  static const header =
      '# Configuração do projeto no Promptorium (versionada com o repositório).';

  /// [text] with [rule] written: replaces the item with the same id (valid
  /// or not), else appends it to the list (creating `automacoes:` at the
  /// end of the file when absent). Throws [FormatException] when [text] is
  /// not YAML (a broken file is not rewritten).
  static String upsert(String text, AutomationRule rule) =>
      _edit(text, rule.id, rule);

  /// [text] without the item of [id] (unchanged when absent).
  static String remove(String text, String id) => _edit(text, id, null);

  static String _edit(String text, String id, AutomationRule? rule) {
    final YamlNode doc;
    try {
      doc = loadYamlNode(text);
    } on YamlException catch (e) {
      throw FormatException('config.yml inválido: ${e.message}');
    }
    final lines = text.trim().isEmpty ? <String>[] : text.split('\n');
    // A trailing newline leaves an empty last element: keep it out of the
    // ranges and put it back at the end.
    final endsWithNewline = text.endsWith('\n');
    if (endsWithNewline && lines.isNotEmpty) lines.removeLast();
    String join(List<String> ls) => ls.isEmpty
        ? ''
        : '${ls.join('\n')}${endsWithNewline || text.isEmpty ? '\n' : ''}';

    if (doc is YamlScalar && doc.value == null) {
      if (rule == null) return text;
      return join([
        ...lines,
        if (lines.every((l) => l.trim().isEmpty)) header,
        'automacoes:',
        ...rule.toYamlLines(),
      ]);
    }
    if (doc is! YamlMap) {
      throw const FormatException('config.yml precisa ser um mapa de chaves');
    }

    YamlScalar? key;
    for (final k in doc.nodes.keys) {
      if (k is YamlScalar && k.value == 'automacoes') key = k;
    }
    if (key == null) {
      if (rule == null) return text;
      final body = _trimTail(lines, 0, lines.length);
      return join([
        ...lines.sublist(0, body),
        'automacoes:',
        ...rule.toYamlLines(),
        ...lines.sublist(body),
      ]);
    }

    final keyLine = key.span.start.line;
    var next = lines.length;
    for (final k in doc.nodes.keys) {
      if (k is YamlNode && k.span.start.line > keyLine) {
        next = k.span.start.line < next ? k.span.start.line : next;
      }
    }
    final sectionEnd = AutomationsConfig._trimTail(lines, keyLine + 1, next);
    final value = doc.nodes['automacoes']!;

    if (value is YamlList &&
        value.style == CollectionStyle.BLOCK &&
        value.nodes.isNotEmpty) {
      final ranges = AutomationsConfig._itemRanges(value, lines, sectionEnd);
      final config = AutomationsConfig.fromNode(value, text);
      final dash = lines[ranges.first.$1].indexOf('-');
      final at = config.entries.indexWhere((e) => e.id == id);
      final out = [...lines];
      if (at >= 0) {
        var (start, end) = ranges[at];
        // Removing: the comment lines right above the item go with it.
        while (rule == null &&
            start - 1 > keyLine &&
            lines[start - 1].trim().startsWith('#')) {
          start--;
        }
        out.replaceRange(start, end, [
          if (rule != null) ...rule.toYamlLines(indent: dash),
        ]);
      } else if (rule != null) {
        final end = ranges.last.$2;
        out.insertAll(end, rule.toYamlLines(indent: dash));
      } else {
        return text;
      }
      return join(out);
    }

    // Flow list, empty value or something else: the section is rewritten
    // with the entries it had (as written) and the change.
    final config = AutomationsConfig.fromNode(value, text);
    if (rule == null && !config.entries.any((e) => e.id == id)) return text;
    var replaced = false;
    final items = <String>[];
    for (final e in config.entries) {
      if (e.id == id) {
        replaced = true;
        if (rule != null) items.addAll(rule.toYamlLines());
      } else if (e.source.isNotEmpty) {
        items.addAll([for (final l in e.source.split('\n')) '  $l']);
      }
    }
    if (!replaced && rule != null) items.addAll(rule.toYamlLines());
    final out = [...lines]
      ..replaceRange(keyLine, sectionEnd, [
        items.isEmpty ? 'automacoes: []' : 'automacoes:',
        ...items,
      ]);
    return join(out);
  }

  static int _trimTail(List<String> lines, int min, int end) =>
      AutomationsConfig._trimTail(lines, min, end);
}

// --- YAML scalars ---------------------------------------------------------------

final _plain = RegExp(r'^[A-Za-z0-9À-ÿ_./(][^\n]*$');
final _special = RegExp(
  r'^(true|false|yes|no|on|off|null|~|sim|nao|não|[-+]?[0-9][0-9_.:eE+-]*)$',
  caseSensitive: false,
);

/// [s] plain when YAML reads it back as the same text, else double-quoted.
String yamlScalar(String s) =>
    _plain.hasMatch(s) &&
        !_special.hasMatch(s) &&
        !s.contains(': ') &&
        !s.contains(' #') &&
        !s.endsWith(':') &&
        !s.contains(
          RegExp(
            r'[{}\[\],&*!|>%@`"'
            "']",
          ),
        ) &&
        s.trim() == s
    ? s
    : jsonEncode(s);

/// `{ caminhos: ["lib/**"], autor: nao-eu }`: lists as JSON arrays (glob
/// characters stay quoted), text plain when safe.
String yamlFlowMap(Map<String, Object> m) {
  String value(Object v) => switch (v) {
    List l => jsonEncode([for (final e in l) '$e']),
    bool b => '$b',
    int n => '$n',
    _ => yamlScalar('$v'),
  };
  return '{ ${[for (final e in m.entries) '${e.key}: ${value(e.value)}'].join(', ')} }';
}
