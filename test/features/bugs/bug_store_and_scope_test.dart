import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_estimate.dart';
import 'package:promptorium/features/bugs/bug_scan_service.dart';
import 'package:promptorium/features/bugs/bug_scope_files.dart';
import 'package:promptorium/features/bugs/bug_store.dart';

import '../../core/git/git_test_utils.dart';
import '../../helpers/test_db.dart';
import 'bug_test_helpers.dart';

void main() {
  group('impressão digital (R10)', () {
    test('não depende da linha, da caixa nem da pontuação', () {
      final a = bugFingerprint(
        file: 'lib/a.dart',
        symbol: 'Repo.save',
        focus: BugFocus.concurrency,
        title: 'Dois cliques criam duas issues',
      );
      expect(a, hasLength(16));
      expect(
        bugFingerprint(
          file: 'lib\\a.dart',
          symbol: 'repo.save',
          focus: BugFocus.concurrency,
          title: '  Dois cliques, criam duas issues!',
        ),
        a,
      );
      expect(
        bugFingerprint(
          file: 'lib/a.dart',
          symbol: 'Repo.save',
          focus: BugFocus.logic,
          title: 'Dois cliques criam duas issues',
        ),
        isNot(a),
      );
    });

    test('a suspeita em outra linha tem a mesma impressão', () {
      BugCandidate at(int line) => BugCandidate.fromJson(
        suspicion(BugFocus.nulls, line: line),
        repoRoot: '/r',
        allowed: const [BugFocus.nulls],
        fallback: BugFocus.nulls,
      )!;
      expect(at(10).fingerprint, at(42).fingerprint);
    });

    test('caminho absoluto vira relativo; fora do repositório some', () {
      final c = BugCandidate.fromJson(
        suspicion(BugFocus.security, file: '/r/lib/x.dart'),
        repoRoot: '/r',
        allowed: const [BugFocus.nulls],
        fallback: BugFocus.nulls,
      )!;
      expect(c.file, 'lib/x.dart');
      // Focus outside the pass → the pass's focus.
      expect(c.focus, BugFocus.nulls);
      expect(
        BugCandidate.fromJson(
          suspicion(BugFocus.nulls, file: '../fora.dart'),
          repoRoot: '/r',
          allowed: const [BugFocus.nulls],
          fallback: BugFocus.nulls,
        ),
        isNull,
      );
    });
  });

  group('store (P1)', () {
    test('ida e volta de varredura, achado e suspeitas', () async {
      final db = memoryDatabase();
      addTearDown(db.close);
      final ws = await db
          .into(db.workspaces)
          .insert(WorkspacesCompanion.insert(path: '/r', name: 'r'));
      final store = DriftBugStore(db);
      await store.ready;
      const req = BugScanRequest(
        scope: BugScope.since('v0.26.0'),
        focuses: [BugFocus.security, BugFocus.logic],
        depth: BugScanDepth.deep,
        prove: false,
        tokenCap: 120000,
        scheduled: true,
      );
      final id = await store.createScan(ws, req, headSha: 'abc');
      final scan = (await store.scan(id))!;
      expect(scan.request.scope, const BugScope.since('v0.26.0'));
      expect(scan.request.focuses, req.focuses);
      expect(scan.request.depth, BugScanDepth.deep);
      expect(
        (scan.request.prove, scan.request.tokenCap, scan.request.scheduled),
        (false, 120000, true),
      );
      expect((scan.state, scan.headSha), (BugScanState.running, 'abc'));

      const proof = BugProof(
        testPath: 'test/a_test.dart',
        testSource: 'void main() {}',
        failsBefore: true,
        passesAfter: true,
        output: 'ok',
      );
      final f = await store.insertFinding(
        BugFinding(
          scanId: id,
          fingerprint: 'fp1',
          title: 'Título',
          focus: BugFocus.security,
          file: 'lib/a.dart',
          symbol: 'A.b',
          startLine: 3,
          endLine: 4,
          snippet: 'x\ny',
          snippetStart: 1,
          whatHappens: 'quebra',
          howToReproduce: const ['um', 'dois'],
          severity: BugSeverity.critical,
          confidence: BugConfidence.medium,
          suggestedFix: '--- a\n+++ b',
          verification: 'resistiu',
          proof: proof,
          foundAt: DateTime(2026, 12, 6),
        ),
        ws,
      );
      expect(f.id, isNotNull);
      final back = (await store.findings(id)).single;
      expect(back.id, f.id);
      expect(back.howToReproduce, ['um', 'dois']);
      expect(
        (back.severity, back.confidence),
        (BugSeverity.critical, BugConfidence.medium),
      );
      expect(back.proof!.proves, isTrue);
      expect(back.proof!.output, 'ok');
      expect(
        (back.symbol, back.suggestedFix, back.verification),
        ('A.b', '--- a\n+++ b', 'resistiu'),
      );
      expect(back.foundAt, DateTime(2026, 12, 6));

      await store.updateFinding(
        back.copyWith(
          state: BugFindingState.withIssue,
          issue: 12,
          sessionId: 's1',
        ),
      );
      expect((await store.byFingerprint(ws, 'fp1'))!.issue, 12);
      expect((await store.withIssue(ws)).single.sessionId, 's1');
      expect(await store.byFingerprint(ws, 'outra'), isNull);

      await store.insertSuspicions(id, const [
        BugSuspicion(
          title: 'derrubada',
          focus: BugFocus.logic,
          file: 'lib/b.dart',
          line: 2,
          refutedBecause: 'o chamador trata',
        ),
        BugSuspicion(
          title: 'não conferida',
          focus: BugFocus.logic,
          file: 'lib/b.dart',
          line: 3,
        ),
      ]);
      expect((await store.refuted(id)).single.title, 'derrubada');
      expect(await store.suspicions(id), hasLength(2));

      await store.finishScan(
        id,
        state: BugScanState.done,
        tokens: 900,
        findings: 1,
        refuted: 1,
        provider: 'codex',
        model: 'gpt-5',
      );
      final done = (await store.scans(ws)).single;
      expect(
        (done.state, done.tokens, done.findings, done.refuted),
        (BugScanState.done, 900, 1, 1),
      );
      expect(done.finishedAt, isNotNull);
      expect(await store.watchScan(id).first, isNotNull);
      expect(await store.watchFindings(id).first, hasLength(1));
    });

    test('o provider do contrato devolve o store do drift', () async {
      final db = memoryDatabase();
      final (c, _, _) = await bugContainer('/r', db: db);
      addTearDown(c.dispose);
      expect(c.read(bugStoreProvider), same(c.read(driftBugStoreProvider)));
      expect(c.read(bugScanApiProvider), isA<BugScanService>());
    });
  });

  group('escopo (R2)', () {
    late Directory tmp;
    late String root;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('bugs_scope_');
      root = await bugRepo(tmp);
    });
    tearDown(() => tmp.delete(recursive: true));

    test('repositório: respeita o .gitignore e o bugs.ignorar', () async {
      final s = await resolveBugScope(root, const BugScope.repository());
      expect(s.paths, [
        '.gitignore',
        'a.txt',
        'lib/a.dart',
        'lib/b.dart',
        'tool/c.dart',
      ]);
      expect(s.lines, 1 + 30 + 40 + 3 + 1);
      final mine = await resolveBugScope(
        root,
        const BugScope.repository(),
        ignore: const ['tool/', '*.txt', '.gitignore'],
      );
      expect(mine.paths, ['lib/a.dart', 'lib/b.dart', 'lib/b.g.dart']);
    });

    test('pasta', () async {
      final s = await resolveBugScope(root, const BugScope.folder('lib/'));
      expect(s.paths, ['lib/a.dart', 'lib/b.dart']);
      expect(
        () => resolveBugScope(root, const BugScope.folder('../x')),
        throwsA(anything),
      );
    });

    test('desde uma tag', () async {
      await gitIn(root, ['tag', 'v1']);
      File('$root/lib/b.dart').writeAsStringSync('b1\nb2\nb3\nb4\n');
      File('$root/lib/novo.dart').writeAsStringSync('n\n');
      File('$root/lib/novo.g.dart').writeAsStringSync('g\n');
      await gitIn(root, ['add', '.']);
      await gitIn(root, ['commit', '-q', '-m', 'mudança']);
      final s = await resolveBugScope(root, const BugScope.since('v1'));
      expect(s.paths, ['lib/b.dart', 'lib/novo.dart']);
      expect(s.lines, 5);
    });

    test('intervalo a..b (após merge, R21): só aquele trecho', () async {
      await gitIn(root, ['tag', 'v1']);
      File('$root/lib/b.dart').writeAsStringSync('b1\nb2\n');
      await gitIn(root, ['commit', '-qam', 'um']);
      await gitIn(root, ['tag', 'v2']);
      File('$root/lib/a.dart').writeAsStringSync('a1\n');
      await gitIn(root, ['commit', '-qam', 'dois']);
      final s = await resolveBugScope(root, const BugScope.since('v1..v2'));
      expect(s.paths, ['lib/b.dart']);
      expect(
        const BugScope.since('a1b2c3d4e5..f6a7b8c9d0').label,
        'Mudanças de a1b2c3d a f6a7b8c',
      );
      expect(const BugScope.since('v0.26.0').label, 'Mudanças desde v0.26.0');
      // E2E da T6: the weekly run passes a full SHA.
      expect(
        const BugScope.since('1134c74884c5df51c176ea6caa5b81a9a5bb92e6').label,
        'Mudanças desde 1134c74',
      );
    });

    test('arquivos da spec: os commits que citam o id', () async {
      File('$root/lib/spec.dart').writeAsStringSync('s\n');
      await gitIn(root, ['add', '.']);
      await gitIn(root, ['commit', '-q', '-m', 'feat: SPEC-042 tela']);
      File('$root/lib/outra.dart').writeAsStringSync('o\n');
      await gitIn(root, ['add', '.']);
      await gitIn(root, ['commit', '-q', '-m', 'feat: SPEC-043 outra']);
      final s = await resolveBugScope(root, const BugScope.spec('SPEC-042'));
      expect(s.paths, ['lib/spec.dart']);
    });

    test('bugIgnored: pasta em qualquer nível, glob no nome e no caminho', () {
      const g = ['build/', '*.g.dart', 'test/fixtures/**', 'a/b/'];
      expect(bugIgnored('build/x.dart', g), isTrue);
      expect(bugIgnored('pkg/build/x.dart', g), isTrue);
      expect(bugIgnored('lib/builder.dart', g), isFalse);
      expect(bugIgnored('lib/m.g.dart', g), isTrue);
      expect(bugIgnored('test/fixtures/x/y.json', g), isTrue);
      expect(bugIgnored('a/b/c.dart', g), isTrue);
      expect(bugIgnored('x/a/b/c.dart', g), isFalse);
    });

    test(
      'trecho: até 15 linhas em volta, no começo e no fim do arquivo',
      () async {
        final top = await readBugSnippet(root, 'lib/a.dart', start: 1, end: 1);
        expect((top.start, top.text.split('\n').length), (1, 15));
        final end = await readBugSnippet(
          root,
          'lib/a.dart',
          start: 40,
          end: 40,
        );
        expect((end.start, end.text.split('\n').last), (26, 'a linha 40'));
        final small = await readBugSnippet(
          root,
          'lib/b.dart',
          start: 2,
          end: 2,
        );
        expect((small.start, small.text), (1, 'b1\nb2\nb3'));
        final gone = await readBugSnippet(root, 'nao.dart', start: 5, end: 6);
        expect(gone.text, isEmpty);
      },
    );
  });

  group('estimativa (R8)', () {
    test('rápida = um passe; padrão = um por foco e a conferência', () {
      expect(
        estimateBugTokens(
          lines: 1000,
          focuses: BugFocus.defaults,
          depth: BugScanDepth.quick,
        ),
        1000 * 10 + 6000 + 6 * 1500,
      );
      expect(
        estimateBugTokens(
          lines: 100000,
          focuses: const [BugFocus.logic],
          depth: BugScanDepth.standard,
        ),
        6000 * 10 + 6000 + 3 * 4000,
      );
      expect(
        estimateBugTokens(
          lines: 100000,
          focuses: const [BugFocus.logic],
          depth: BugScanDepth.deep,
        ),
        15000 * 10 + 6000 + 3 * 4000,
      );
    });

    test('uso de 5 h: só com leitura e régua', () {
      expect(
        estimateBugUsageAfter(
          tokens: 1000000,
          fiveHourNow: 0.2,
          usagePerUsd: 0.1,
        ),
        closeTo(0.35, 1e-9),
      );
      expect(
        estimateBugUsageAfter(
          tokens: 1000,
          fiveHourNow: null,
          usagePerUsd: 0.1,
        ),
        isNull,
      );
    });
  });
}
