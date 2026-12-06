// SPEC-117 T4 · R14, R15: título, labels e corpo das issues dos achados.
import '../../core/git/issue_host.dart';
import 'bug_contract.dart';

/// The label every issue of the bug finder carries (R14).
const bugFinderLabel = 'bug-finder';

/// `[bug] <title>` (R14).
String bugIssueTitle(BugFinding f) => '[bug] ${f.title.trim()}';

/// The title of one issue with all of [findings] (R14 "uma com todos").
String bugGroupedIssueTitle(List<BugFinding> findings, {BugScan? scan}) {
  final scope = scan?.request.scope;
  final where = scope != null && scope.kind == BugScopeKind.folder
      ? ' em ${scope.value}'
      : '';
  return '[bug] ${findings.length} bugs achados pelo bug finder$where';
}

/// `issues.labels-bug` + the severity + `bug-finder`, without repeats
/// (R14). A grouped issue takes the worst severity of its findings.
List<String> bugIssueLabels(
  List<String> bugLabels,
  Iterable<BugFinding> findings,
) {
  final worst = findings
      .map((f) => f.severity)
      .reduce((a, b) => a.rank <= b.rank ? a : b);
  final out = <String>[];
  for (final l in [...bugLabels, worst.label, bugFinderLabel]) {
    final t = l.trim();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }
  return out;
}

/// `#L141-L144` on GitHub, `#L141-144` on GitLab; `#L141` for one line.
String bugLineAnchor(IssueHostKind kind, int start, int end) {
  if (end <= start) return '#L$start';
  return kind == IssueHostKind.gitlab ? '#L$start-$end' : '#L$start-L$end';
}

/// Link of the lines of [f], pinned at the scan's [headSha] (R14). Without
/// a SHA, at `HEAD` (and the body does not say "fixado").
String bugLineUrl(IssueHostClient client, BugFinding f, String? headSha) =>
    client.blobUrl(headSha ?? 'HEAD', f.file) +
    bugLineAnchor(client.kind, f.startLine, f.endLine);

/// What goes in the body (the boxes of the dialog, R14).
class BugIssueOptions {
  const BugIssueOptions({this.includeFix = true, this.includeProof = true});

  final bool includeFix;
  final bool includeProof;
}

String _ddmm(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';

/// A fence that the content cannot close.
String _fence(String content, String lang) {
  var ticks = '```';
  while (content.contains(ticks)) {
    ticks += '`';
  }
  return '$ticks$lang\n${content.trimRight()}\n$ticks';
}

String _langOf(String path) {
  final ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'dart' => 'dart',
    'py' => 'python',
    'ts' || 'tsx' => 'ts',
    'js' || 'jsx' || 'mjs' => 'js',
    'go' => 'go',
    'rs' => 'rust',
    'rb' => 'ruby',
    'java' => 'java',
    'kt' => 'kotlin',
    'swift' => 'swift',
    'php' => 'php',
    'cs' => 'csharp',
    'c' || 'h' => 'c',
    'cpp' || 'cc' || 'hpp' => 'cpp',
    'sh' => 'bash',
    _ => '',
  };
}

String _short(String sha) => sha.length > 7 ? sha.substring(0, 7) : sha;

/// The header line: "Achado pelo bug finder em 05/12 · foco … · gravidade
/// **crítico** · confiança **alta**".
String bugFindingHeader(BugFinding f) =>
    '**Achado pelo bug finder** em ${_ddmm(f.foundAt)} · foco '
    '${f.focus.label} · gravidade **${f.severity.label}** · confiança '
    '**${f.confidence.label}**';

/// The sections of one finding (R14), with headings of [level] (`###` in
/// an issue of one finding, `####` inside a grouped one). Ends with the
/// hidden marker.
String bugFindingSections(
  IssueHostClient client,
  BugFinding f, {
  String? headSha,
  BugIssueOptions options = const BugIssueOptions(),
  int level = 3,
}) {
  final h = '#' * level;
  final b = StringBuffer()
    ..writeln(bugFindingHeader(f))
    ..writeln()
    ..writeln('$h O que acontece')
    ..writeln()
    ..writeln(f.whatHappens.trim())
    ..writeln();
  final steps = [
    for (final s in f.howToReproduce)
      if (s.trim().isNotEmpty) s.trim(),
  ];
  if (steps.isNotEmpty) {
    b
      ..writeln('$h Como reproduzir')
      ..writeln();
    for (final s in steps) {
      b.writeln('- $s');
    }
    b.writeln();
  }
  final anchor = bugLineAnchor(client.kind, f.startLine, f.endLine);
  final symbol = f.symbol == null || f.symbol!.trim().isEmpty
      ? ''
      : ', em `${f.symbol!.trim()}`';
  b
    ..writeln('$h Onde')
    ..writeln()
    ..writeln(
      '[${f.file}$anchor](${bugLineUrl(client, f, headSha)})$symbol'
      '${headSha == null ? '' : ' (fixado no SHA ${_short(headSha)})'}',
    )
    ..writeln();
  final fix = f.suggestedFix?.trim();
  if (options.includeFix && fix != null && fix.isNotEmpty) {
    b
      ..writeln('$h Correção sugerida')
      ..writeln()
      ..writeln(_fence(fix, 'diff'))
      ..writeln();
  }
  final proof = f.proof;
  if (options.includeProof && proof != null) {
    final name = proof.testPath.split('/').last;
    final verdict = proof.proves
        ? 'falha hoje e passa com a correção'
        : proof.failsBefore
        ? 'falha hoje'
        : 'não falhou hoje';
    b
      ..writeln('<details>')
      ..writeln(
        '<summary><b>Teste que prova</b> · <code>$name</code>, $verdict'
        '</summary>',
      )
      ..writeln()
      ..writeln('`${proof.testPath}`')
      ..writeln()
      ..writeln(_fence(proof.testSource, _langOf(proof.testPath)))
      ..writeln()
      ..writeln('</details>')
      ..writeln();
  }
  b.write(bugIssueMarker(f.fingerprint));
  return b.toString();
}

/// The body of the issue of one finding (R14).
String bugIssueBody(
  IssueHostClient client,
  BugFinding f, {
  BugScan? scan,
  BugIssueOptions options = const BugIssueOptions(),
}) {
  final b = StringBuffer()
    ..writeln(
      bugFindingSections(
        client,
        f,
        headSha: scan?.headSha,
        options: options,
      ).replaceFirst(bugIssueMarker(f.fingerprint), '').trimRight(),
    )
    ..writeln();
  if (scan != null) {
    final others = scan.findings - 1;
    b
      ..writeln('### Contexto')
      ..writeln()
      ..writeln(
        'Varredura de `${scan.request.scope.label}`'
        '${others > 0 ? ' · outros $others achados ficaram no Promptorium' : ''}'
        '. Cada achado tem a sua issue; esta não depende das outras.',
      )
      ..writeln();
  }
  b.write(bugIssueMarker(f.fingerprint));
  return b.toString();
}

/// One issue with all of [findings] (R14): a section per finding, each with
/// its marker, so [IssueHostClient.findByMarker] finds any of them.
String bugGroupedIssueBody(
  IssueHostClient client,
  List<BugFinding> findings, {
  Map<int, BugScan> scans = const {},
  BugIssueOptions options = const BugIssueOptions(),
}) {
  final sorted = [...findings]
    ..sort((a, b) => a.severity.rank.compareTo(b.severity.rank));
  final b = StringBuffer()
    ..writeln(
      '**${findings.length} achados do bug finder**. Cada seção é um bug, '
      'com o seu marcador; dá para separar em issues depois.',
    )
    ..writeln();
  for (final (i, f) in sorted.indexed) {
    b
      ..writeln('## ${i + 1} · ${f.title.trim()}')
      ..writeln()
      ..writeln(
        bugFindingSections(
          client,
          f,
          headSha: scans[f.scanId]?.headSha,
          options: options,
          level: 4,
        ),
      )
      ..writeln();
  }
  return '${b.toString().trimRight()}\n';
}

/// The comment on an issue that seems to be the same bug (R15): the
/// finding in the same format as the body.
String bugIssueComment(
  IssueHostClient client,
  List<BugFinding> findings, {
  Map<int, BugScan> scans = const {},
  BugIssueOptions options = const BugIssueOptions(),
}) {
  final b = StringBuffer()
    ..writeln(
      findings.length == 1
          ? 'O bug finder do Promptorium achou o que parece ser este mesmo bug:'
          : 'O bug finder do Promptorium achou ${findings.length} bugs que '
                'parecem ser este:',
    )
    ..writeln();
  for (final f in findings) {
    b
      ..writeln('### ${bugIssueTitle(f)}')
      ..writeln()
      ..writeln(
        bugFindingSections(
          client,
          f,
          headSha: scans[f.scanId]?.headSha,
          options: options,
          level: 4,
        ),
      )
      ..writeln();
  }
  return '${b.toString().trimRight()}\n';
}

// --- issue parecida (R15) ------------------------------------------------------

const _stopwords = {
  'a',
  'o',
  'as',
  'os',
  'um',
  'uma',
  'uns',
  'umas',
  'de',
  'do',
  'da',
  'dos',
  'das',
  'em',
  'no',
  'na',
  'nos',
  'nas',
  'por',
  'para',
  'pra',
  'com',
  'sem',
  'e',
  'ou',
  'que',
  'se',
  'ao',
  'aos',
  'à',
  'às',
  'é',
  'mas',
  'quando',
  'depois',
  'antes',
  'vira',
  'fica',
  'mesmo',
  'mesma',
  'outra',
  'outro',
  'duas',
  'dois',
  'não',
  'está',
  'estão',
  'ser',
  'bug',
  'the',
  'and',
  'for',
  'with',
  'not',
  'from',
  'when',
};

/// The words of [title] that say what it is about, in order: lower case,
/// without stopwords, at least 3 letters.
List<String> bugTitleKeywords(String title) {
  final words = title
      .toLowerCase()
      .replaceAll(RegExp(r'\[bug\]'), ' ')
      .split(RegExp(r'[^a-z0-9à-ú_]+'))
      .where((w) => w.length >= 3 && !_stopwords.contains(w));
  final out = <String>[];
  for (final w in words) {
    if (!out.contains(w)) out.add(w);
  }
  return out;
}

/// How much of [finding]'s keywords [other] shares (0–1).
double bugTitleSimilarity(String finding, String other) {
  final a = bugTitleKeywords(finding).toSet();
  final b = bugTitleKeywords(other).toSet();
  if (a.isEmpty || b.isEmpty) return 0;
  final shared = a.intersection(b).length;
  final smaller = a.length < b.length ? a.length : b.length;
  return shared / smaller;
}
