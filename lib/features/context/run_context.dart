import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Groups of the record of a run (SPEC-121 R10), in display order.
enum RunContextGroup {
  instructions('instrucoes', 'Instruções'),
  spec('spec', 'Spec'),
  memory('memoria', 'Memória'),
  skills('skills', 'Skills'),
  mcp('mcp', 'MCP'),
  execution('execucao', 'Execução'),
  additions('acrescimos', 'Acréscimos do app');

  const RunContextGroup(this.key, this.label);

  /// Stable key of the JSON.
  final String key;
  final String label;

  static RunContextGroup? fromKey(Object? key) {
    for (final g in values) {
      if (g.key == key) return g;
    }
    return null;
  }
}

/// How the app knows an item was part of the run (D2). Configuration alone
/// is [planned]; only evidence of the agent makes it [loaded].
enum RunContextEvidence {
  /// The agent said it loaded it (`instructionSources`, `system/init`,
  /// `skills/list`).
  loaded('carregado'),

  /// The app's configuration says it should be there.
  planned('previsto');

  const RunContextEvidence(this.key);

  final String key;

  static RunContextEvidence fromKey(Object? key) =>
      key == loaded.key ? loaded : planned;
}

/// Keys of the [RunContextGroup.execution] items (R7).
abstract final class RunExecKeys {
  static const provider = 'provedor';
  static const cliVersion = 'versao-cli';
  static const model = 'modelo';
  static const effectiveModel = 'modelo-efetivo';
  static const effort = 'esforco';
  static const permissionMode = 'permissao';
  static const compactLimit = 'compactacao';
  static const agent = 'agente';
  static const stepKind = 'tipo-etapa';
  static const quotaDivert = 'desvio';
}

/// Keys of [RunContextItem.attrs].
abstract final class RunContextAttrs {
  /// `AgentsMdState.name` of the folder's `AGENTS.md` (SPEC-113).
  static const agentsState = 'estado';

  /// The Codex reads only the first 32 KiB of its instructions (R2).
  static const cut = 'corte';

  /// Commit of the HEAD when the run started (spec).
  static const head = 'head';

  /// The file had changes out of a commit.
  static const dirty = 'sujo';

  /// Hash of the text of the steps sent (spec, R3).
  static const stepsHash = 'etapas';

  /// Origin of a skill: `projeto`, `usuario`, `plugin`, `codex`.
  static const origin = 'origem';

  /// A skill the Codex lists disabled (`enabled: false`).
  static const enabled = 'ativa';

  /// MCP: transport, connection state, tools.
  static const transport = 'transporte';
  static const state = 'estado';
  static const tools = 'ferramentas';
}

/// One item of the record: a file, a skill, a server, a setting or a piece
/// the app added to the prompt. Only metadata and hashes, never content
/// (D1, D5).
@immutable
class RunContextItem {
  const RunContextItem({
    required this.group,
    required this.key,
    required this.label,
    this.path,
    this.size,
    this.lines,
    this.sha256,
    this.blob,
    this.summary,
    this.evidence = RunContextEvidence.planned,
    this.attrs = const {},
  });

  final RunContextGroup group;

  /// Identity inside the group (what the diff pairs): the relative path of a
  /// file, the name of a skill or server, the key of a setting
  /// ([RunExecKeys]) or the label of an addition.
  final String key;

  /// What the card shows ("AGENTS.md", "flutter-dev", "modelo").
  final String label;

  /// Relative to the workspace, or `~/…` (R9).
  final String? path;

  /// Bytes.
  final int? size;
  final int? lines;

  /// sha256 of the content (hex), or the [skillHash] of a skill folder.
  final String? sha256;

  /// Git blob of the file when it was versioned and clean (R13: "Ver diff").
  final String? blob;

  /// Short, never sensitive: the value of a setting ("opus"), "212 linhas".
  final String? summary;
  final RunContextEvidence evidence;
  final Map<String, String> attrs;

  bool get loaded => evidence == RunContextEvidence.loaded;

  /// First 7 characters of [sha256] (or of the blob).
  String? get shortHash {
    final h = sha256 ?? blob;
    if (h == null || h.isEmpty) return null;
    return h.length <= 7 ? h : h.substring(0, 7);
  }

  RunContextItem copyWith({
    String? label,
    String? path,
    String? summary,
    RunContextEvidence? evidence,
    Map<String, String>? attrs,
    bool clearPath = false,
  }) => RunContextItem(
    group: group,
    key: key,
    label: label ?? this.label,
    path: clearPath ? null : (path ?? this.path),
    size: size,
    lines: lines,
    sha256: sha256,
    blob: blob,
    summary: summary ?? this.summary,
    evidence: evidence ?? this.evidence,
    attrs: attrs ?? this.attrs,
  );

  Map<String, Object?> toJson() => {
    'grupo': group.key,
    'chave': key,
    'rotulo': label,
    if (path != null) 'caminho': path,
    if (size != null) 'bytes': size,
    if (lines != null) 'linhas': lines,
    if (sha256 != null) 'sha256': sha256,
    if (blob != null) 'blob': blob,
    if (summary != null) 'resumo': summary,
    'prova': evidence.key,
    if (attrs.isNotEmpty)
      'attrs': {for (final k in (attrs.keys.toList()..sort())) k: attrs[k]},
  };

  static RunContextItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final group = RunContextGroup.fromKey(j['grupo']);
    final key = j['chave'];
    if (group == null || key is! String) return null;
    final attrs = j['attrs'];
    return RunContextItem(
      group: group,
      key: key,
      label: '${j['rotulo'] ?? key}',
      path: j['caminho'] as String?,
      size: (j['bytes'] as num?)?.toInt(),
      lines: (j['linhas'] as num?)?.toInt(),
      sha256: j['sha256'] as String?,
      blob: j['blob'] as String?,
      summary: j['resumo'] as String?,
      evidence: RunContextEvidence.fromKey(j['prova']),
      attrs: attrs is Map
          ? {for (final e in attrs.entries) '${e.key}': '${e.value}'}
          : const {},
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RunContextItem &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;

  @override
  String toString() => 'RunContextItem(${group.key}/$key)';
}

/// The record of the context of one start of an agent process (SPEC-121
/// R1–R9): what the run received, by group, as metadata and hashes only.
@immutable
class RunContext {
  RunContext({required List<RunContextItem> items, required this.at})
    : items = List.unmodifiable(_sorted(items));

  /// Version of the JSON (`formato`). Bump when a field changes meaning.
  static const formatVersion = 1;

  final List<RunContextItem> items;

  /// When the process started (not part of [hash]).
  final DateTime at;

  static List<RunContextItem> _sorted(List<RunContextItem> items) {
    final out = [...items];
    out.sort((a, b) {
      final g = a.group.index.compareTo(b.group.index);
      return g != 0 ? g : a.key.compareTo(b.key);
    });
    return out;
  }

  List<RunContextItem> of(RunContextGroup group) => [
    for (final i in items)
      if (i.group == group) i,
  ];

  RunContextItem? item(RunContextGroup group, String key) {
    for (final i in items) {
      if (i.group == group && i.key == key) return i;
    }
    return null;
  }

  /// Value of an execution setting ([RunExecKeys]).
  String? exec(String key) => item(RunContextGroup.execution, key)?.summary;

  /// The items, without [at]: what the JSON keeps.
  List<Map<String, Object?>> get _canonical => [
    for (final i in items) i.toJson(),
  ];

  /// What [hash] covers: the items without what is not the context itself
  /// — the evidence (`prova`: the same file, planned or loaded) and the
  /// HEAD of the spec (it moves with every commit of the step; the spec's
  /// content has its own hash).
  List<Map<String, Object?>> get _identity => [
    for (final i in items) _identityOf(i),
  ];

  static Map<String, Object?> _identityOf(RunContextItem i) {
    final j = i.toJson()..remove('prova');
    final attrs = j['attrs'];
    if (attrs is Map) {
      final kept = {
        for (final e in attrs.entries)
          if (e.key != RunContextAttrs.head) e.key: e.value,
      };
      if (kept.isEmpty) {
        j.remove('attrs');
      } else {
        j['attrs'] = kept;
      }
    }
    return j;
  }

  /// sha256 of the identity of the items: two runs with the same context
  /// have the same hash, whatever the time, the HEAD or the evidence.
  String get hash =>
      sha256.convert(utf8.encode(jsonEncode(_identity))).toString();

  Map<String, Object?> toJson() => {
    'formato': formatVersion,
    'em': at.toUtc().toIso8601String(),
    'itens': _canonical,
  };

  String encode() => jsonEncode(toJson());

  /// Null when [text] is not a record (or of a newer format).
  static RunContext? decode(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final v = (j['formato'] as num?)?.toInt() ?? 0;
      if (v < 1 || v > formatVersion) return null;
      return RunContext(
        at: DateTime.tryParse('${j['em']}')?.toLocal() ?? DateTime(1970),
        items: [
          for (final i in (j['itens'] as List? ?? const []))
            ?RunContextItem.fromJson(i),
        ],
      );
    } on FormatException {
      return null;
    }
  }

  RunContext _replace(RunContextItem Function(RunContextItem) f) =>
      RunContext(at: at, items: [for (final i in items) f(i)]);

  /// Proof of the agent (D2): the items of [group] matching [where] become
  /// [RunContextEvidence.loaded].
  RunContext markLoaded(
    RunContextGroup group,
    bool Function(RunContextItem item) where,
  ) => _replace(
    (i) => i.group == group && where(i)
        ? i.copyWith(evidence: RunContextEvidence.loaded)
        : i,
  );

  /// Adds (or replaces, by group and key) [extra] items: what only the
  /// agent knows (a skill of a plugin in `system/init`, the Codex
  /// `skills/list`).
  RunContext merge(Iterable<RunContextItem> extra) {
    final byId = {for (final i in items) '${i.group.key}/${i.key}': i};
    for (final e in extra) {
      byId['${e.group.key}/${e.key}'] = e;
    }
    return RunContext(at: at, items: byId.values.toList());
  }

  /// Codex `instructionSources` (SPEC-104 R2): absolute or relative paths of
  /// the instruction files it loaded. [root] makes them relative.
  RunContext withInstructionSources(Iterable<String> sources, String root) {
    final rel = {for (final s in sources) relativeToRoot(s, root)};
    return markLoaded(RunContextGroup.instructions, (i) => rel.contains(i.key));
  }

  /// Claude `system/init`: the MCP servers (name → status) and the skills it
  /// reports. A server or skill the app did not foresee is added as loaded.
  ///
  /// [mcpTools] is the number of tools each server brought (the `tools` of
  /// the init, `mcp__<server>__<tool>`).
  RunContext withClaudeInit({
    Map<String, String> mcpServers = const {},
    Iterable<String> skills = const [],
    Map<String, int> mcpTools = const {},
  }) {
    var out = markLoaded(
      RunContextGroup.mcp,
      (i) => mcpServers.containsKey(i.key),
    ).markLoaded(RunContextGroup.skills, (i) => skills.contains(i.key));
    final extra = <RunContextItem>[
      for (final MapEntry(:key, :value) in mcpServers.entries)
        if (out.item(RunContextGroup.mcp, key) == null)
          RunContextItem(
            group: RunContextGroup.mcp,
            key: key,
            label: key,
            evidence: RunContextEvidence.loaded,
            attrs: {
              RunContextAttrs.state: value,
              if (mcpTools[key] case final n?) RunContextAttrs.tools: '$n',
            },
          ),
      for (final s in skills)
        if (out.item(RunContextGroup.skills, s) == null)
          RunContextItem(
            group: RunContextGroup.skills,
            key: s,
            label: s,
            evidence: RunContextEvidence.loaded,
            attrs: const {RunContextAttrs.origin: 'plugin'},
          ),
    ];
    // Status reported by the agent wins over the configured one.
    out = out._replace(
      (i) => i.group == RunContextGroup.mcp && mcpServers.containsKey(i.key)
          ? i.copyWith(
              attrs: {
                ...i.attrs,
                RunContextAttrs.state: mcpServers[i.key]!,
                if (mcpTools[i.key] case final n?) RunContextAttrs.tools: '$n',
              },
            )
          : i,
    );
    return extra.isEmpty ? out : out.merge(extra);
  }

  /// Codex `skills/list` (R5): name → enabled.
  RunContext withCodexSkills(Map<String, bool> skills) => merge([
    for (final MapEntry(:key, :value) in skills.entries)
      RunContextItem(
        group: RunContextGroup.skills,
        key: key,
        label: key,
        sha256: item(RunContextGroup.skills, key)?.sha256,
        evidence: RunContextEvidence.loaded,
        attrs: {
          ...?item(RunContextGroup.skills, key)?.attrs,
          RunContextAttrs.origin:
              item(
                RunContextGroup.skills,
                key,
              )?.attrs[RunContextAttrs.origin] ??
              'codex',
          RunContextAttrs.enabled: value ? 'sim' : 'nao',
        },
      ),
  ]);

  /// The model the agent really used (R7: requested vs effective).
  RunContext withEffectiveModel(String model) => merge([
    RunContextItem(
      group: RunContextGroup.execution,
      key: RunExecKeys.effectiveModel,
      label: 'modelo efetivo',
      summary: model,
      evidence: RunContextEvidence.loaded,
    ),
  ]);

  @override
  bool operator ==(Object other) =>
      other is RunContext && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// Whether [path] is absolute, on Linux (`/…`) or Windows (`C:\…`,
/// `C:/…`, `\\server\…`), whatever system reads it.
bool isAbsolutePath(String path) =>
    path.startsWith('/') ||
    path.startsWith(r'\\') ||
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

/// Whether a [relativeToRoot] result points outside the root: an absolute
/// path or one under `~`.
bool isOutsideRoot(String rel) => rel.startsWith('~') || isAbsolutePath(rel);

/// [path] relative to [root] when inside it; `~/…` under [home]; else as is
/// (the caller redacts it, R9).
String relativeToRoot(String path, String root, {String? home}) {
  var p = path.replaceAll('\\', '/');
  var r = root.replaceAll('\\', '/');
  while (r.length > 1 && r.endsWith('/')) {
    r = r.substring(0, r.length - 1);
  }
  if (p == r) return '.';
  if (p.startsWith('$r/')) return p.substring(r.length + 1);
  if (home != null && home.isNotEmpty) {
    var h = home.replaceAll('\\', '/');
    while (h.length > 1 && h.endsWith('/')) {
      h = h.substring(0, h.length - 1);
    }
    if (p == h) return '~';
    if (p.startsWith('$h/')) return '~/${p.substring(h.length + 1)}';
  }
  return p;
}
