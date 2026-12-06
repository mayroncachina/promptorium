// SPEC-117 T4 · R14–R20: o que fazer com os achados.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/git/git_service.dart';
import '../../core/git/issue_host.dart';
import '../../data/db/app_database.dart' show Workspace;
import '../../data/providers.dart' show appSettingsProvider;
import '../debts/debt_service.dart';
import '../debts/debt_table.dart' show DebtKind;
import '../issues/issue_availability.dart';
import '../issues/issue_new_spec.dart'
    show issueCreationProvider, newSpecIssueChoice, wantsIssueForNewSpec;
import '../project/project_config.dart';
import '../review/review_service.dart' show reviewServiceProvider;
import '../sessions/session_manager.dart';
import '../specs/spec_file.dart' show newSpecMarkdown;
import '../specs/spec_service.dart' show specServiceProvider;
import 'bug_contract.dart';
import 'bug_issue.dart';

/// Why an action could not run, in words for a toast.
class BugActionException implements Exception {
  const BugActionException(this.message);
  final String message;

  @override
  String toString() => message;
}

// --- dependências trocáveis nos testes ------------------------------------------

/// Opens the session of "Corrigir agora" (R17) in a new worktree on
/// `fix/<slug>` from [baseBranch]; returns the session id.
typedef BugFixSessionStarter = Future<String> Function(
  Workspace ws, {
  required String title,
  required String prompt,
  required String slug,
  String? baseBranch,
});

/// Creates the spec of "Virar uma spec" (R19) and returns its code.
typedef BugSpecWriter = Future<String> Function(
  Workspace ws,
  String title,
  String Function(String code) render,
);

/// Writes the debt of [draft] without the dialog and returns its code.
typedef BugDebtWriter = Future<String> Function(Workspace ws, DebtDraft draft);

/// The branch the fix starts from (R17): the default branch.
typedef BugBaseBranchOf = Future<String?> Function(Workspace ws);

/// Who dismisses (R20): the git `user.name` of the repository.
typedef BugUserOf = Future<String?> Function(Workspace ws);

final bugFixSessionStarterProvider = Provider<BugFixSessionStarter>(
  (ref) =>
      (ws, {required title, required prompt, required slug, baseBranch}) =>
          _startFixSession(
            ref,
            ws,
            title: title,
            prompt: prompt,
            slug: slug,
            baseBranch: baseBranch,
          ),
);

final bugSpecWriterProvider = Provider<BugSpecWriter>(
  (ref) => (ws, title, render) async {
    final spec = await ref
        .read(specServiceProvider)
        .create(ws, title: title, render: render);
    // R19: with the SPEC-116 on, the spec gets its issue like any new one.
    try {
      final config = ProjectConfig.loadSync(ws.path).issues;
      final checked = newSpecIssueChoice(ref.read(appSettingsProvider), ws.id);
      if (wantsIssueForNewSpec(
        config.createOnNewSpec,
        checked: checked,
        spec: spec,
      )) {
        unawaited(ref.read(issueCreationProvider.notifier).start(ws, spec));
      }
    } catch (e) {
      debugPrint('Issue da spec do bug finder: $e');
    }
    return spec.code;
  },
);

final bugDebtWriterProvider = Provider<BugDebtWriter>(
  (ref) =>
      (ws, draft) async =>
          (await ref.read(debtServiceProvider).create(ws.path, draft)).code,
);

final bugBaseBranchProvider = Provider<BugBaseBranchOf>(
  (ref) => (ws) async {
    try {
      final b = await ref.read(reviewServiceProvider).defaultBranchOf(ws);
      if (b != null) return b;
    } catch (_) {
      /* falls to the current branch */
    }
    try {
      return await ref.read(gitServiceFactoryProvider)(ws.path).currentBranch();
    } catch (_) {
      return null;
    }
  },
);

final bugUserProvider = Provider<BugUserOf>(
  (ref) => (ws) async {
    try {
      final n = (await ref.read(gitServiceFactoryProvider)(ws.path).git([
        'config',
        'user.name',
      ])).trim();
      return n.isEmpty ? null : n;
    } catch (_) {
      return null;
    }
  },
);

/// The real "Corrigir agora": `git worktree add -b fix/<slug>` from the
/// default branch, the worktree setup of the project and a session there.
Future<String> _startFixSession(
  Ref ref,
  Workspace ws, {
  required String title,
  required String prompt,
  required String slug,
  String? baseBranch,
}) async {
  final git = ref.read(gitServiceFactoryProvider)(ws.path);
  final manager = ref.read(sessionManagerProvider.notifier);
  final CreatedWorktree wt;
  try {
    wt = await git.addWorktree(slug, baseBranch: baseBranch, prefix: 'fix');
  } on GitException catch (e) {
    throw BugActionException('Não deu para criar a worktree: $e');
  }
  Future<void> undo() async {
    try {
      await git.removeWorktree(wt.path, force: true);
      await git.deleteBranch(wt.branch, force: true);
    } on GitException catch (e) {
      debugPrint('worktree ${wt.path} não removido — $e');
    }
  }

  try {
    await manager.setupWorktree(ws.path, wt);
    return await manager.create(
      NewSessionRequest(
        workspace: ws,
        title: title,
        prompt: prompt,
        worktreePath: wt.path,
        branch: wt.branch,
        baseBranch: baseBranch,
        origin: 'Correção de um achado do bug finder (SPEC-117).',
      ),
    );
  } on Object {
    await undo();
    rethrow;
  }
}

// --- textos puros ----------------------------------------------------------------

/// `bug-<8 primeiros da fp>`: the slug of the worktree of "Corrigir agora".
String bugFixSlug(String fingerprint) =>
    'bug-${fingerprint.length > 8 ? fingerprint.substring(0, 8) : fingerprint}';

/// `fix/bug-<fp curto>` (R17).
String bugFixBranch(String fingerprint) => 'fix/${bugFixSlug(fingerprint)}';

String _lines(BugFinding f) => f.endLine > f.startLine
    ? '${f.file}:${f.startLine}-${f.endLine}'
    : '${f.file}:${f.startLine}';

String _fenced(String content, String lang) {
  var ticks = '```';
  while (content.contains(ticks)) {
    ticks += '`';
  }
  return '$ticks$lang\n${content.trimRight()}\n$ticks';
}

/// The first message of the session of "Corrigir agora" (R17): the finding,
/// the suggested fix and the test that proves it.
String bugFixPrompt(BugFinding f) {
  final b = StringBuffer()
    ..writeln(
      'Corrija este bug, achado pelo bug finder do Promptorium. Não há spec: '
      'o PR sai pelo Review, desta branch (${bugFixBranch(f.fingerprint)}).',
    )
    ..writeln()
    ..writeln('## ${f.title.trim()}')
    ..writeln()
    ..writeln(
      '- Onde: `${_lines(f)}`'
      '${f.symbol == null ? '' : ', em `${f.symbol}`'}',
    )
    ..writeln(
      '- Foco: ${f.focus.label} · gravidade ${f.severity.label} · confiança '
      '${f.confidence.label}',
    )
    ..writeln()
    ..writeln('### O que acontece')
    ..writeln()
    ..writeln(f.whatHappens.trim())
    ..writeln();
  final steps = [
    for (final s in f.howToReproduce)
      if (s.trim().isNotEmpty) s.trim(),
  ];
  if (steps.isNotEmpty) {
    b
      ..writeln('### Como reproduzir')
      ..writeln();
    for (final (i, s) in steps.indexed) {
      b.writeln('${i + 1}. $s');
    }
    b.writeln();
  }
  if (f.snippet.trim().isNotEmpty) {
    b
      ..writeln('### Trecho (a partir da linha ${f.snippetStart})')
      ..writeln()
      ..writeln(_fenced(f.snippet, ''))
      ..writeln();
  }
  final fix = f.suggestedFix?.trim();
  if (fix != null && fix.isNotEmpty) {
    b
      ..writeln('### Correção sugerida')
      ..writeln()
      ..writeln(_fenced(fix, 'diff'))
      ..writeln();
  }
  final proof = f.proof;
  if (proof != null) {
    b
      ..writeln('### Teste que prova')
      ..writeln()
      ..writeln(
        'Arquivo `${proof.testPath}`'
        '${proof.proves ? ': falha hoje e passa com a correção sugerida.' : '.'}',
      )
      ..writeln()
      ..writeln(_fenced(proof.testSource, ''))
      ..writeln();
  }
  b
    ..writeln('### O que fazer')
    ..writeln()
    ..writeln('1. Confirme o bug lendo o código em volta.')
    ..writeln(
      proof != null
          ? '2. Adicione o teste que prova e veja ele falhar.'
          : '2. Escreva um teste que falhe hoje por causa do bug.',
    )
    ..writeln(
      '3. Corrija (a correção sugerida ou uma melhor) e veja o teste passar.',
    )
    ..writeln('4. Rode os testes da área afetada e faça commit nesta branch.');
  return b.toString().trimRight();
}

/// The form of "Virar débito" (R18): the title, the file and line in
/// "Onde", the motive and the finding as context.
DebtDraft bugDebtDraft(BugFinding f) {
  final fix = f.suggestedFix?.trim();
  return DebtDraft(
    kind: DebtKind.debt,
    title: f.title.trim(),
    reason:
        '${f.whatHappens.trim()} (gravidade ${f.severity.label}, confiança '
        '${f.confidence.label})',
    where: [
      '`${_lines(f)}`',
      if (f.symbol != null && f.symbol!.trim().isNotEmpty)
        '`${f.symbol!.trim()}`',
    ].join(', '),
    toResolve: fix == null || fix.isEmpty
        ? 'Corrigir o bug (${f.focus.label}).'
        : 'Aplicar a correção sugerida pelo bug finder em `${f.file}`.',
    origin:
        'bug finder, ${bugFixSlug(f.fingerprint).replaceFirst('bug-', 'fp ')}',
  );
}

String _ddmm(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';

/// The title of the spec of "Virar uma spec" (R19).
String bugSpecTitle(List<BugFinding> findings) => findings.length == 1
    ? 'Corrigir: ${findings.single.title.trim()}'
    : 'Corrigir ${findings.length} bugs achados pelo bug finder';

/// The spec of tipo `correcao` with one requirement per finding (R19).
String bugSpecMarkdown(
  String code,
  List<BugFinding> findings, {
  BugScan? scan,
}) {
  final sorted = [...findings]
    ..sort((a, b) => a.severity.rank.compareTo(b.severity.rank));
  final requirements = [for (final f in sorted) _requirement(f)];
  final when = scan == null ? '' : ' em ${_ddmm(scan.startedAt)}';
  final where = scan == null
      ? ''
      : ' na varredura de `${scan.request.scope.label}`';
  return newSpecMarkdown(
    code: code,
    title: bugSpecTitle(findings),
    type: 'correcao',
    objective:
        'Corrigir ${findings.length == 1 ? 'o bug achado' : 'os ${findings.length} bugs achados'} '
        'pelo bug finder$where$when. Cada requisito é um achado, com o '
        'arquivo, a linha, o que acontece e a correção sugerida. Cada '
        'correção vem com um teste que falha antes dela.',
    requirements: requirements,
    outOfScope: const [
      'Refatorações além do necessário para corrigir os achados.',
    ],
  );
}

String _requirement(BugFinding f) {
  final b = StringBuffer(
    '**${f.title.trim()}** (`${_lines(f)}`, ${f.severity.label}). '
    '${f.whatHappens.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ')}',
  );
  final fix = f.suggestedFix?.trim();
  if (fix != null && fix.isNotEmpty) {
    b
      ..write('\n  - Correção sugerida:\n\n')
      ..write(_fenced(fix, 'diff').split('\n').map((l) => '    $l').join('\n'))
      ..write('\n');
  }
  final proof = f.proof;
  if (proof != null && proof.proves) {
    b.write('\n  - Teste que prova: `${proof.testPath}`.');
  }
  return b.toString();
}

/// [f] in [state], with [reason] as the dismiss reason (null clears it,
/// which `copyWith` cannot do).
BugFinding bugFindingWithState(
  BugFinding f,
  BugFindingState state, {
  BugDismissReason? reason,
  int? issue,
  String? sessionId,
}) => BugFinding(
  id: f.id,
  scanId: f.scanId,
  fingerprint: f.fingerprint,
  title: f.title,
  focus: f.focus,
  file: f.file,
  symbol: f.symbol,
  startLine: f.startLine,
  endLine: f.endLine,
  snippet: f.snippet,
  snippetStart: f.snippetStart,
  whatHappens: f.whatHappens,
  howToReproduce: f.howToReproduce,
  severity: f.severity,
  confidence: f.confidence,
  suggestedFix: f.suggestedFix,
  verification: f.verification,
  proof: f.proof,
  state: state,
  issue: issue ?? f.issue,
  sessionId: sessionId ?? f.sessionId,
  dismissReason: reason,
  foundAt: f.foundAt,
);

// --- o serviço ---------------------------------------------------------------------

class BugActionService implements BugActions {
  BugActionService(this._ref);

  final Ref _ref;

  BugStore get _store => _ref.read(bugStoreProvider);

  Future<IssueHostClient> _client(Workspace ws) async {
    final (client, a) = await issueClientOf(_ref, ws);
    if (client == null) {
      throw BugActionException(a.reason ?? 'Issues indisponíveis.');
    }
    return client;
  }

  Future<Map<int, BugScan>> _scans(Iterable<BugFinding> findings) async {
    final out = <int, BugScan>{};
    for (final id in findings.map((f) => f.scanId).toSet()) {
      try {
        final s = await _store.scan(id);
        if (s != null) out[id] = s;
      } catch (e) {
        debugPrint('Varredura $id: $e');
      }
    }
    return out;
  }

  @override
  Future<Map<int, ({int number, String title})>> similarIssues(
    Workspace ws,
    List<BugFinding> findings,
  ) async {
    final client = await _client(ws);
    final out = <int, ({int number, String title})>{};
    for (final f in findings) {
      if (f.id == null || f.issue != null) continue;
      try {
        final hit = await _similar(client, f);
        if (hit != null) out[f.id!] = hit;
      } catch (e) {
        // A failed search only means no warning (R15 is advice).
        debugPrint('Issue parecida: $e');
      }
    }
    return out;
  }

  Future<({int number, String title})?> _similar(
    IssueHostClient client,
    BugFinding f,
  ) async {
    final words = bugTitleKeywords(f.title);
    if (words.isEmpty) return null;
    final key = bugIssueSearchKey(f.fingerprint);
    // The host ANDs the words: the first three, then the two longest
    // alone (the most telling), and the titles are compared here.
    final byLength = [...words]..sort((a, b) => b.length.compareTo(a.length));
    final queries = {words.take(3).join(' '), ...byLength.take(2)};
    for (final q in queries) {
      final page = await client.list(search: q);
      final candidates = [
        for (final i in page.issues)
          // Same marker: linked by createIssues, not "parecida".
          if (!i.body.contains(key))
            (issue: i, score: bugTitleSimilarity(f.title, i.title)),
      ]..sort((a, b) => b.score.compareTo(a.score));
      final best = candidates.firstOrNull;
      if (best != null && best.score >= .5) {
        return (number: best.issue.number, title: best.issue.title);
      }
    }
    return null;
  }

  @override
  Future<Map<int, int>> createIssues(
    Workspace ws,
    BugIssueRequest request,
  ) async {
    final findings = request.findings;
    if (findings.isEmpty) return const {};
    final client = await _client(ws);
    final config = ProjectConfig.loadSync(ws.path).issues;
    final scans = await _scans(findings);
    final options = BugIssueOptions(
      includeFix: request.includeFix,
      includeProof: request.includeProof,
    );
    final out = <int, int>{};

    Future<void> link(BugFinding f, int number) async {
      await _store.updateFinding(
        bugFindingWithState(f, BugFindingState.withIssue, issue: number),
      );
      if (f.id != null) out[f.id!] = number;
    }

    // R15 · "Comentar na #N".
    if (request.commentOn case final n?) {
      await client.comment(
        n,
        bugIssueComment(client, findings, scans: scans, options: options),
      );
      for (final f in findings) {
        await link(f, n);
      }
      return out;
    }

    // R15 · the same marker: link, never a second issue.
    final pending = <BugFinding>[];
    for (final f in findings) {
      final existing = await client.findByMarker(
        bugIssueSearchKey(f.fingerprint),
      );
      if (existing != null) {
        await link(f, existing);
      } else {
        pending.add(f);
      }
    }
    if (pending.isEmpty) return out;

    final assignee = request.assignToMe ? '@me' : null;
    final ensured = <String>{};
    Future<void> ensure(List<String> labels) async {
      final missing = labels.where((l) => !ensured.contains(l)).toList();
      if (missing.isEmpty) return;
      await client.ensureLabels(missing);
      ensured.addAll(missing);
    }

    if (request.grouped && pending.length > 1) {
      final labels = bugIssueLabels(config.bugLabels, pending);
      await ensure(labels);
      final scan = scans.length == 1 ? scans.values.single : null;
      final n = await client.create(
        title: bugGroupedIssueTitle(pending, scan: scan),
        body: bugGroupedIssueBody(
          client,
          pending,
          scans: scans,
          options: options,
        ),
        labels: labels,
        assignee: assignee,
      );
      for (final f in pending) {
        await link(f, n);
      }
      return out;
    }

    for (final f in pending) {
      final labels = bugIssueLabels(config.bugLabels, [f]);
      await ensure(labels);
      final n = await client.create(
        title: bugIssueTitle(f),
        body: bugIssueBody(client, f, scan: scans[f.scanId], options: options),
        labels: labels,
        assignee: assignee,
      );
      // Stored right away: a failure in the next one keeps this link.
      await link(f, n);
    }
    return out;
  }

  @override
  Future<String> fixNow(Workspace ws, BugFinding finding) async {
    if (finding.state == BugFindingState.fixing && finding.sessionId != null) {
      return finding.sessionId!;
    }
    final base = await _ref.read(bugBaseBranchProvider)(ws);
    final id = await _ref.read(bugFixSessionStarterProvider)(
      ws,
      title: 'Corrigir: ${finding.title.trim()}',
      prompt: bugFixPrompt(finding),
      slug: bugFixSlug(finding.fingerprint),
      baseBranch: base,
    );
    await _store.updateFinding(
      bugFindingWithState(finding, BugFindingState.fixing, sessionId: id),
    );
    return id;
  }

  /// R18 without the dialog: writes the debt of [bugDebtDraft] straight to
  /// the file of the main checkout (no commit). The screens open the
  /// prefilled dialog with `openBugDebtForm` instead.
  @override
  Future<void> toDebt(Workspace ws, BugFinding finding) =>
      _ref.read(bugDebtWriterProvider)(ws, bugDebtDraft(finding));

  @override
  Future<String> toSpec(Workspace ws, List<BugFinding> findings) async {
    if (findings.isEmpty) {
      throw const BugActionException('Marque ao menos um achado.');
    }
    final scans = await _scans(findings);
    final scan = scans.length == 1 ? scans.values.single : null;
    return _ref.read(bugSpecWriterProvider)(
      ws,
      bugSpecTitle(findings),
      (code) => bugSpecMarkdown(code, findings, scan: scan),
    );
  }

  @override
  Future<void> dismiss(
    Workspace ws,
    BugFinding finding,
    BugDismissReason why,
  ) async {
    final by = await _ref.read(bugUserProvider)(ws);
    await _ref
        .read(bugDismissalsProvider)
        .add(
          ws.path,
          finding.fingerprint,
          reason: why,
          title: finding.title,
          by: by,
        );
    await _store.updateFinding(
      bugFindingWithState(finding, BugFindingState.dismissed, reason: why),
    );
  }

  @override
  Future<void> undismiss(Workspace ws, BugFinding finding) async {
    await _ref.read(bugDismissalsProvider).remove(ws.path, finding.fingerprint);
    await _store.updateFinding(
      bugFindingWithState(
        finding,
        finding.issue != null
            ? BugFindingState.withIssue
            : BugFindingState.open,
      ),
    );
  }
}
