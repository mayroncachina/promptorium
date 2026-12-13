// SPEC-124 R4–R8, R12, D2, D3 · O material cego do juiz.
//
// Monta o que o juiz lê nos dois contextos (Prompt e Quadro): tira nomes de
// provedor, modelo, esforço, branches e worktrees, assinaturas conhecidas e
// segredos (R4, D3); põe os lados na ordem sorteada (1 e 2); mede o que o
// app sabe medir (D2) e corta pelo teto, por arquivo e por prioridade (R7).
import 'package:flutter/foundation.dart';

import '../../core/secrets/secret_scanner.dart';
import '../board/step_gate.dart';
import '../cost/cost_format.dart' show formatTokenWords;
import '../prompt/compare/compare_handoff.dart' show maskHandoffSecrets;
import 'judge_models.dart';

/// Default ceiling of one verdict (R12, `comparar.juiz.teto-tokens`).
const judgeDefaultCeilingTokens = 150000;

/// `app_settings` key of the ceiling (R12).
const judgeCeilingKey = 'comparar.juiz.teto-tokens';

/// Tokens kept out of the material for the answer and for reading the code
/// around (R6): the ceiling covers the whole verdict, not only the input.
const judgeReserveTokens = 18000;

/// The lowest ceiling the settings take (M2 do E2E): the reserve plus a
/// little room for the material. A lower one would cut everything.
const judgeMinCeilingTokens = judgeReserveTokens + 2000;

/// `950`, `18 mil`, `1,2 mi`.
String _tokenWords(int n) {
  if (n < 1000) return '$n';
  if (n < 999500) return '${(n / 1000).round()} mil';
  return '${(n / 1e6).toStringAsFixed(1).replaceAll('.', ',')} mi';
}

/// Why a verdict came partial (R7, M2 do E2E): the ceiling minus the fixed
/// reserve is what was left for the material. "O material tinha ~212 mil
/// tokens. Do teto de 150 mil, 18 mil ficam para a resposta e a leitura do
/// código; sobraram ~132 mil para o material."
String judgePartialBudgetText({
  required int materialTokens,
  required int ceilingTokens,
}) {
  final left = ceilingTokens - judgeReserveTokens;
  return [
    if (materialTokens > 0)
      'O material tinha ~${_tokenWords(materialTokens)} tokens.',
    if (ceilingTokens > 0)
      'Do teto de ${_tokenWords(ceilingTokens)}, '
          '${_tokenWords(judgeReserveTokens)} ficam para a resposta e a '
          'leitura do código; '
          '${left <= 0 ? 'não sobrou nada para o material.' : 'sobraram ~${_tokenWords(left)} para o material.'}',
  ].join(' ');
}

/// Last lines of a failing gate check that go to the judge (R6).
const judgeGateTailLines = 12;

/// Estimated tokens of [text] (~4 characters per token).
int judgeTokensOf(String text) => (text.length / 4).ceil();

/// One check of a side's gate (R6): the command, green or red, and the
/// last lines of the failure.
@immutable
class JudgeGateCheck {
  const JudgeGateCheck({
    required this.name,
    required this.ok,
    this.command,
    this.tail = '',
  });

  final String name;
  final bool ok;
  final String? command;

  /// Last lines of the output when it failed; empty when green.
  final String tail;
}

/// The gate of one attempt (R6), from its [GateReport].
@immutable
class JudgeGate {
  const JudgeGate({required this.checks});

  factory JudgeGate.fromReport(GateReport r) => JudgeGate(
    checks: [
      for (final c in r.checks)
        JudgeGateCheck(
          name: c.label,
          ok: c.ok,
          command: c.command,
          tail: c.ok ? '' : _tail(c.output, judgeGateTailLines),
        ),
    ],
  );

  final List<JudgeGateCheck> checks;

  bool get ok => checks.every((c) => c.ok);

  int get passed => checks.where((c) => c.ok).length;

  /// "verde · 4/4", "vermelho · testes".
  String get summary => ok
      ? 'verde · $passed/${checks.length}'
      : 'vermelho · ${[for (final c in checks)
          if (!c.ok) c.name].join(', ')}';
}

String _tail(String text, int lines) {
  final all = text.trimRight().split('\n');
  return all.length <= lines
      ? all.join('\n')
      : all.sublist(all.length - lines).join('\n');
}

/// One side of the comparison, as the app has it (still with names): the
/// material blinds it (R4).
@immutable
class JudgeSide {
  const JudgeSide({
    this.text = '',
    this.plan,
    this.filesRead = const [],
    this.diff = '',
    this.gate,
    this.secrets = const [],
    this.durationMs = 0,
    this.tokens = 0,
  });

  /// Prompt (R5): the final text of the side.
  final String text;

  /// Prompt (R5): the plan, when the side is in Planejar.
  final String? plan;

  /// Prompt (R5): the files the side read.
  final List<String> filesRead;

  /// Quadro (R6): the unified diff of the attempt against `baseSha`.
  final String diff;

  /// Quadro (R6): the gate of the attempt.
  final JudgeGate? gate;

  /// Quadro (R6): what the Vigia de segredos found (already masked).
  final List<SecretFinding> secrets;

  /// Time and tokens of the side (R5, R6: facts).
  final int durationMs;
  final int tokens;
}

/// What must not reach the judge (R4): the names of the sides.
@immutable
class JudgeHidden {
  const JudgeHidden({
    this.providers = const [],
    this.models = const [],
    this.efforts = const [],
    this.branches = const [],
    this.worktrees = const [],
  });

  /// Provider ids and names (`claude`, `Codex`).
  final List<String> providers;

  /// Model ids and aliases (`opus`, `gpt-6.2-sol`).
  final List<String> models;

  /// Effort values (`high`, `alto`).
  final List<String> efforts;

  /// `branchA` / `branchB` of the duel.
  final List<String> branches;

  /// `worktreeA` / `worktreeB` of the duel.
  final List<String> worktrees;
}

/// What the material is built from (R5, R6).
@immutable
class JudgeInput {
  const JudgeInput({
    required this.context,
    required this.a,
    required this.b,
    this.prompt = '',
    this.handoff,
    this.title = '',
    this.criteria = const [],
    this.steps = '',
    this.hidden = const JudgeHidden(),
  });

  final JudgeContext context;
  final JudgeSide a;
  final JudgeSide b;

  /// Prompt (R5): the person's prompt.
  final String prompt;

  /// Prompt (R5): the starting context (SPEC-108 R4), when there was one.
  final String? handoff;

  /// Quadro: "R3 · Cupons expirados".
  final String title;

  /// Quadro (R6): the acceptance criteria of the spec (`parseCriteria`).
  final List<String> criteria;

  /// Quadro (R6): the text of the steps of the duel.
  final String steps;
  final JudgeHidden hidden;

  JudgeSide side(String letter) => letter == 'A' ? a : b;
}

/// One row the judge must answer (R8), with the app's measure when it is
/// a measured one (D2).
@immutable
class JudgeRowSpec {
  const JudgeRowSpec({
    required this.key,
    required this.label,
    this.kind = JudgeRowKind.criterion,
    this.hint = '',
    this.measure,
  });

  final String key;
  final String label;
  final JudgeRowKind kind;

  /// What to judge in this row, for the judge.
  final String hint;
  final JudgeMeasure? measure;
}

/// One file of a unified diff.
@immutable
class JudgeDiffFile {
  const JudgeDiffFile({
    required this.path,
    required this.patch,
    this.added = 0,
    this.removed = 0,
  });

  final String path;
  final String patch;
  final int added;
  final int removed;
}

/// Splits a unified diff (`git diff`) by file. A diff without the
/// `diff --git` headers is one file, named by its `+++ b/` line.
List<JudgeDiffFile> splitDiff(String diff) {
  if (diff.trim().isEmpty) return const [];
  final header = RegExp(r'^diff --git a/(.+?) b/(.+)$');
  final lines = diff.split('\n');
  if (!lines.any(header.hasMatch)) {
    final path = lines.map(_plusPath).nonNulls.firstOrNull ?? '(diff)';
    return [_fileOf(path, lines)];
  }
  final out = <JudgeDiffFile>[];
  String? path;
  var current = <String>[];
  for (final line in lines) {
    final h = header.firstMatch(line);
    if (h != null) {
      if (path != null) out.add(_fileOf(path, current));
      path = h.group(2);
      current = [];
    }
    if (path != null) current.add(line);
  }
  if (path != null) out.add(_fileOf(path, current));
  return out;
}

JudgeDiffFile _fileOf(String path, List<String> lines) => JudgeDiffFile(
  path: path,
  patch: lines.join('\n').trimRight(),
  added: lines.where((l) => l.startsWith('+') && !l.startsWith('+++')).length,
  removed: lines.where((l) => l.startsWith('-') && !l.startsWith('---')).length,
);

String? _plusPath(String line) =>
    line.startsWith('+++ b/') ? line.substring(6).trim() : null;

/// Priority of a diff file under the ceiling (R7): `0` cited by the
/// criteria or the steps, `1` code, `2` tests and generated files.
int judgeFilePriority(String path, String citations) {
  final lower = citations.toLowerCase();
  final p = path.toLowerCase();
  final base = p.split('/').last;
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  if (lower.contains(p) ||
      lower.contains(base) ||
      (stem.length >= 4 && lower.contains(stem))) {
    return 0;
  }
  if (_testOrGenerated.hasMatch(p)) return 2;
  return 1;
}

final _testOrGenerated = RegExp(
  r'(^|/)(test|tests|spec|specs|__tests__|fixtures?|testdata|gen|generated|'
  r'build|dist|vendor)/|'
  r'(_test|\.test|_spec|\.spec)\.\w+$|'
  r'\.(g|freezed|mocks|pb|gr|config)\.dart$|'
  r'\.(lock|snap|min\.js|min\.css|map)$|'
  r'(^|/)(pubspec\.lock|package-lock\.json|yarn\.lock|pnpm-lock\.yaml)$',
);

// Known signatures and tool headers (R4): also as a diff line (`+`) or a
// code comment (`//`, `#`).
const _lead = r'^[+\- ]?\s*(//+|#+|\*|--|;+)?\s*';
final _signatureLines = [
  RegExp(
    '$_lead'
    r'co-authored-by:.*$',
    caseSensitive: false,
  ),
  RegExp(
    '$_lead'
    r'(🤖\s*)?generated (with|by)\b.*$',
    caseSensitive: false,
  ),
  RegExp(
    '$_lead'
    r'(🤖\s*)?(gerado|feito|escrito) (com|pelo|pela|por)\b.*'
    r'(claude|codex|gpt|openai|anthropic).*$',
    caseSensitive: false,
  ),
  RegExp(
    '$_lead'
    r'[│╭╰>*✻]*\s*(welcome to\s+)?(openai\s+)?'
    r'(claude code|codex( cli)?)\b.*(v?\d+\.\d+|model|modelo|workdir).*$',
    caseSensitive: false,
  ),
];

// Provider and model families (R4, D3): any provider of the judge.
final _modelNames = RegExp(
  r'\b(claude-(?!code\b)[\w.-]*\w|gpt-[\w.-]*\w|'
  r'(opus|sonnet|haiku)(-[\w.-]*\w)?)\b',
  caseSensitive: false,
);
final _providerNames = RegExp(
  r'\b(claude[ -]code|claude|anthropic|openai|codex)\b',
  caseSensitive: false,
);
final _effortWords = RegExp(
  r'\b(esforço|esforco|effort|reasoning[_ ]effort|model_reasoning_effort)'
  r'\s*[:=·]?\s*"?(mínimo|minimo|baixo|médio|medio|alto|máximo|maximo|'
  r'minimal|low|medium|high|xhigh|max)\b"?',
  caseSensitive: false,
);

/// [text] without the names of [hidden], the provider and model families,
/// the known signatures and the secrets (R4, D3).
String blindText(String text, JudgeHidden hidden) {
  if (text.isEmpty) return text;
  var out = maskHandoffSecrets(text);
  out = [
    for (final l in out.split('\n'))
      if (!_signatureLines.any((r) => r.hasMatch(l))) l,
  ].join('\n');
  // Whole paths first, then the branches, then the worktree folder names
  // (a branch may hold one).
  final worktrees = _longestFirst(hidden.worktrees);
  for (final w in worktrees) {
    out = out.replaceAll(w, '[worktree da tentativa]');
  }
  for (final b in _longestFirst(hidden.branches)) {
    out = out.replaceAll(b, '[branch da tentativa]');
  }
  for (final w in worktrees) {
    final base = w.split('/').where((p) => p.isNotEmpty).lastOrNull;
    if (base != null && base.length >= 6) {
      out = out.replaceAll(base, '[worktree da tentativa]');
    }
  }
  for (final m in _longestFirst(hidden.models)) {
    out = out.replaceAll(_word(m), '[modelo]');
  }
  out = out.replaceAll(_effortWords, '[esforço]');
  for (final e in _longestFirst(hidden.efforts)) {
    out = out.replaceAll(
      RegExp(
        '\\b(esforço|effort)\\s*[:=·]?\\s*${RegExp.escape(e)}\\b',
        caseSensitive: false,
      ),
      '[esforço]',
    );
  }
  out = out.replaceAll(_modelNames, '[modelo]');
  out = out.replaceAll(_providerNames, '[agente]');
  for (final p in _longestFirst(hidden.providers)) {
    out = out.replaceAll(_word(p), '[agente]');
  }
  return out;
}

List<String> _longestFirst(List<String> xs) => [
  for (final x in xs)
    if (x.trim().length >= 2) x.trim(),
]..sort((a, b) => b.length.compareTo(a.length));

RegExp _word(String w) =>
    RegExp('(?<![\\w-])${RegExp.escape(w)}(?![\\w-])', caseSensitive: false);

/// "2min10s", "52s".
String judgeDuration(int ms) {
  final s = (ms / 1000).round();
  if (s < 60) return '${s}s';
  final m = s ~/ 60, r = s % 60;
  return r == 0 ? '${m}min' : '${m}min${r.toString().padLeft(2, '0')}s';
}

/// The rows of [input] (R8): the measured ones carry the app's measure
/// (D2).
List<JudgeRowSpec> judgeRows(JudgeInput input) {
  final a = input.a, b = input.b;
  final cost = JudgeRowSpec(
    key: 'custo',
    label: 'Custo',
    kind: JudgeRowKind.cost,
    hint: 'Tempo e tokens, medidos pelo app: só comente.',
    measure: JudgeMeasure(
      a: '${judgeDuration(a.durationMs)} · ${formatTokenWords(a.tokens)}',
      b: '${judgeDuration(b.durationMs)} · ${formatTokenWords(b.tokens)}',
    ),
  );
  if (input.context == JudgeContext.prompt) {
    final plan =
        (a.plan?.trim().isNotEmpty ?? false) ||
        (b.plan?.trim().isNotEmpty ?? false);
    return [
      const JudgeRowSpec(
        key: 'aderencia',
        label: 'Aderência ao pedido',
        hint: 'Responde ao que a pessoa pediu, sem desviar.',
      ),
      const JudgeRowSpec(
        key: 'correcao',
        label: 'Correção',
        hint: 'Os arquivos e símbolos citados existem no repositório.',
      ),
      if (plan)
        const JudgeRowSpec(
          key: 'completude',
          label: 'Completude do plano',
          hint: 'O plano cobre o pedido inteiro, com testes.',
        ),
      const JudgeRowSpec(
        key: 'clareza',
        label: 'Clareza',
        hint: 'Dá para seguir sem reler.',
      ),
      cost,
    ];
  }
  final fa = splitDiff(a.diff), fb = splitDiff(b.diff);
  String diffOf(List<JudgeDiffFile> fs) =>
      '${fs.length} · +${fs.fold(0, (s, f) => s + f.added)} '
      '−${fs.fold(0, (s, f) => s + f.removed)}';
  String secretsOf(List<SecretFinding> s) =>
      s.length == 1 ? '1 achado' : '${s.length} achados';
  return [
    for (final (i, c) in input.criteria.indexed)
      JudgeRowSpec(key: 'c${i + 1}', label: c),
    JudgeRowSpec(
      key: 'gate',
      label: 'Gate',
      kind: JudgeRowKind.gate,
      hint: 'Resultado do gate, medido pelo app: só comente.',
      measure: JudgeMeasure(
        a: a.gate?.summary ?? 'sem gate',
        b: b.gate?.summary ?? 'sem gate',
        okA: a.gate?.ok,
        okB: b.gate?.ok,
      ),
    ),
    JudgeRowSpec(
      key: 'diff',
      label: 'Diff',
      kind: JudgeRowKind.diff,
      hint:
          'Tamanho medido pelo app; comente se o diff fica no pedido da '
          'etapa.',
      measure: JudgeMeasure(a: diffOf(fa), b: diffOf(fb)),
    ),
    JudgeRowSpec(
      key: 'seguranca',
      label: 'Segurança',
      kind: JudgeRowKind.security,
      hint: 'Achados do vigia de segredos, medidos pelo app: só comente.',
      measure: JudgeMeasure(
        a: secretsOf(a.secrets),
        b: secretsOf(b.secrets),
        okA: a.secrets.isEmpty,
        okB: b.secrets.isEmpty,
      ),
    ),
    cost,
  ];
}

/// One piece of a side in the material, for the cut (R7).
class _Piece {
  _Piece({
    required this.side,
    required this.name,
    required this.text,
    required this.priority,
    this.truncatable = false,
  });

  final String side;
  final String name;
  String text;
  final int priority;

  /// Prompt texts are shortened; Quadro files go whole or not at all.
  final bool truncatable;
  bool kept = true;
  bool cut = false;

  int get tokens => judgeTokensOf(text);
}

/// The blind material of one reading (R4–R7).
@immutable
class JudgeMaterial {
  const JudgeMaterial({
    required this.prompt,
    required this.order,
    required this.rows,
    this.leftOut = const [],
    this.fullTokens = 0,
    this.ceilingTokens = judgeDefaultCeilingTokens,
  });

  /// What the judge reads (already blind).
  final String prompt;
  final JudgeOrder order;
  final List<JudgeRowSpec> rows;

  /// What the ceiling cut (R7), in A and B.
  final List<JudgeLeftOut> leftOut;

  /// Estimated tokens of the material before the cut.
  final int fullTokens;
  final int ceilingTokens;

  bool get partial => leftOut.isNotEmpty;

  /// Estimated tokens of [prompt].
  int get tokens => judgeTokensOf(prompt);
}

/// Builds the blind material of [input] in [order], cut to [ceilingTokens]
/// (R4–R7, R12).
JudgeMaterial buildJudgeMaterial(
  JudgeInput input, {
  required JudgeOrder order,
  int ceilingTokens = judgeDefaultCeilingTokens,
}) {
  final hidden = input.hidden;
  String blind(String t) => blindText(t, hidden);
  final rows = judgeRows(input);
  final board = input.context == JudgeContext.board;
  final citations = '${input.criteria.join('\n')}\n${input.steps}';

  // The head: what is common to both sides.
  final head = StringBuffer()
    ..writeln(
      '# Juiz da comparação · '
      '${board ? 'Comparar A/B do Quadro' : 'Comparar do Prompt'}',
    )
    ..writeln();
  if (board) {
    if (input.title.trim().isNotEmpty) {
      head
        ..writeln('Etapa: ${blind(input.title.trim())}')
        ..writeln();
    }
    if (input.steps.trim().isNotEmpty) {
      head
        ..writeln('## Texto das etapas')
        ..writeln(blind(input.steps.trim()))
        ..writeln();
    }
  } else {
    head
      ..writeln('## Pedido da pessoa')
      ..writeln(blind(input.prompt.trim()))
      ..writeln();
  }
  head
    ..writeln('## Critérios a avaliar')
    ..writeln(
      'Responda cada key com o veredito do lado 1 e do lado 2: atende, '
      'nao_atende ou nao_sei.',
    );
  for (final r in rows) {
    head.writeln(
      '- [${r.key}] ${blind(r.label)}'
      '${r.kind.measured ? ' (medido pelo app)' : ''}'
      '${r.hint.isEmpty ? '' : ' · ${r.hint}'}',
    );
  }
  head
    ..writeln()
    ..writeln('## Medidas do app (fatos: não reconte, só comente)');
  for (final r in rows) {
    final m = r.measure;
    if (m == null) continue;
    final one = order.sideOf('1'), two = order.sideOf('2');
    head.writeln(
      '- ${r.label}: lado 1 ${_measureOf(m, one)}; '
      'lado 2 ${_measureOf(m, two)}',
    );
  }
  if (board) {
    for (final n in ['1', '2']) {
      final side = input.side(order.sideOf(n));
      final gate = side.gate;
      if (gate != null) {
        for (final c in gate.checks) {
          if (c.ok) continue;
          head
            ..writeln()
            ..writeln(
              '### Falha do gate no lado $n: ${c.name}'
              '${c.command == null ? '' : ' (`${blind(c.command!)}`)'}',
            )
            ..writeln('```')
            ..writeln(blind(c.tail))
            ..writeln('```');
        }
      }
      if (side.secrets.isNotEmpty) {
        head
          ..writeln()
          ..writeln('### Achados do vigia de segredos no lado $n');
        for (final s in side.secrets) {
          head.writeln('- ${blind(s.where)}: ${s.ruleName} (${s.masked})');
        }
      }
    }
  }
  final handoff = input.handoff?.trim() ?? '';

  // The pieces of each side, already blind.
  final pieces = <_Piece>[];
  if (!board && handoff.isNotEmpty) {
    pieces.add(
      _Piece(
        side: '',
        name: 'contexto de partida',
        text: blind(handoff),
        priority: 2,
        truncatable: true,
      ),
    );
  }
  for (final n in ['1', '2']) {
    final letter = order.sideOf(n);
    final side = input.side(letter);
    if (board) {
      for (final f in splitDiff(side.diff)) {
        pieces.add(
          _Piece(
            side: letter,
            name: f.path,
            text: blind(f.patch),
            priority: judgeFilePriority(f.path, citations),
          ),
        );
      }
    } else {
      if (side.filesRead.isNotEmpty) {
        pieces.add(
          _Piece(
            side: letter,
            name: 'arquivos lidos',
            text: blind(side.filesRead.join('\n')),
            priority: 0,
          ),
        );
      }
      if (side.plan?.trim().isNotEmpty ?? false) {
        pieces.add(
          _Piece(
            side: letter,
            name: 'plano',
            text: blind(side.plan!.trim()),
            priority: 1,
            truncatable: true,
          ),
        );
      }
      pieces.add(
        _Piece(
          side: letter,
          name: 'texto final',
          text: blind(side.text.trim()),
          priority: 1,
          truncatable: true,
        ),
      );
    }
  }

  final headTokens = judgeTokensOf(head.toString());
  final fullTokens = headTokens + pieces.fold<int>(0, (s, p) => s + p.tokens);
  final budget = ceilingTokens - judgeReserveTokens - headTokens;
  _cut(pieces, budget < 0 ? 0 : budget);

  final out = StringBuffer(head.toString());
  if (handoff.isNotEmpty && !board) {
    final p = pieces.first;
    if (p.kept) {
      out
        ..writeln()
        ..writeln('## Contexto de partida (o mesmo nos dois lados)')
        ..writeln(p.text);
    }
  }
  for (final n in ['1', '2']) {
    final letter = order.sideOf(n);
    out
      ..writeln()
      ..writeln('## Lado $n');
    final mine = [
      for (final p in pieces)
        if (p.side == letter && p.kept) p,
    ];
    if (board) {
      out.writeln('### Diff contra a base');
      if (mine.isEmpty) out.writeln('(nenhum arquivo no material)');
      for (final p in mine) {
        out
          ..writeln('```diff')
          ..writeln(p.text)
          ..writeln('```');
      }
    } else {
      for (final p in mine) {
        out
          ..writeln('### ${_capitalize(p.name)}${p.cut ? ' (cortado)' : ''}')
          ..writeln(p.text);
      }
    }
  }
  final leftOut = [
    for (final p in pieces)
      if (!p.kept || p.cut)
        JudgeLeftOut(
          path: p.cut ? '${p.name} (cortado)' : p.name,
          side: p.side.isEmpty ? null : p.side,
        ),
  ];
  if (leftOut.isNotEmpty) {
    out
      ..writeln()
      ..writeln(
        '## Fora do material (teto de tokens): diga "nao_sei" quando o '
        'critério depender disso',
      );
    for (final l in leftOut) {
      out.writeln(
        '- ${blind(l.path)}'
        '${l.side == null ? '' : ' (lado ${order.numberOf(l.side!)})'}',
      );
    }
  }
  out
    ..writeln()
    ..writeln(
      'Devolva em criteria uma entrada para cada key: '
      '${rows.map((r) => r.key).join(', ')}.',
    );
  return JudgeMaterial(
    prompt: out.toString(),
    order: order,
    rows: rows,
    leftOut: leftOut,
    fullTokens: fullTokens,
    ceilingTokens: ceilingTokens,
  );
}

String _measureOf(JudgeMeasure m, String letter) => letter == 'A' ? m.a : m.b;

String _capitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Keeps the pieces in [budget] tokens (R7): by priority (cited, code,
/// tests and generated), whole files first; Prompt texts are shortened
/// evenly instead of dropped.
void _cut(List<_Piece> pieces, int budget) {
  final total = pieces.fold<int>(0, (s, p) => s + p.tokens);
  if (total <= budget) return;
  final whole = [
    for (final p in pieces)
      if (!p.truncatable) p,
  ];
  final shrink = [
    for (final p in pieces)
      if (p.truncatable) p,
  ];
  // Whole pieces: by priority, then the original order; a later, smaller
  // file may still fit.
  final ordered = [...whole]
    ..sort((x, y) {
      final c = x.priority.compareTo(y.priority);
      return c != 0 ? c : pieces.indexOf(x).compareTo(pieces.indexOf(y));
    });
  var left = budget;
  for (final p in ordered) {
    if (p.tokens <= left) {
      left -= p.tokens;
    } else {
      p.kept = false;
    }
  }
  // Shortened pieces: each gets an even share of what is left; a short
  // one gives the rest of its share to the others.
  final bySize = [...shrink]..sort((x, y) => x.tokens.compareTo(y.tokens));
  for (var i = 0; i < bySize.length; i++) {
    final p = bySize[i];
    final share = left ~/ (bySize.length - i);
    if (p.tokens <= share) {
      left -= p.tokens;
      continue;
    }
    final chars = share * 4;
    if (chars < 200) {
      p.kept = false;
      continue;
    }
    p
      ..text = '${p.text.substring(0, chars)}\n[… cortado pelo teto]'
      ..cut = true;
    left -= share;
  }
}
