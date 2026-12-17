import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/process/shell_runner.dart';
import 'package:promptorium/data/db/app_database.dart' show Workspace;
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_prover.dart';

/// The fix the finding suggests: the marker `BUG` leaves `lib/code.txt`.
const _fix = '''
diff --git a/lib/code.txt b/lib/code.txt
--- a/lib/code.txt
+++ b/lib/code.txt
@@ -1,2 +1,2 @@
 linha 1
-BUG
+OK
''';

/// Fails while the marker is in the code.
const _failingTest = '! grep -q BUG lib/code.txt\n';

BugFinding _finding({String? fix = _fix}) => BugFinding(
  scanId: 1,
  fingerprint: 'abc',
  title: 'Marcador de bug no código',
  focus: BugFocus.logic,
  file: 'lib/code.txt',
  startLine: 2,
  endLine: 2,
  snippet: 'linha 1\nBUG',
  snippetStart: 1,
  whatHappens: 'O marcador continua lá.',
  howToReproduce: const ['Ler o arquivo'],
  severity: BugSeverity.high,
  confidence: BugConfidence.high,
  suggestedFix: fix,
  foundAt: DateTime(2026, 12, 6),
);

Future<String> _git(String cwd, List<String> args) async {
  final r = await Process.run('git', ['-C', cwd, ...args]);
  if (r.exitCode != 0) throw StateError('git $args: ${r.stderr}');
  return '${r.stdout}'.trim();
}

void main() {
  late Directory base;
  late String repo;
  late Workspace ws;
  late List<String> temps;
  late List<BugTestWriteRequest> requests;

  Future<void> writeConfig(String? testCommand) async {
    final f = File('$repo/.promptorium/config.yml');
    if (testCommand == null) {
      if (f.existsSync()) f.deleteSync();
      return;
    }
    await f.parent.create(recursive: true);
    await f.writeAsString('testes: "$testCommand"\n');
  }

  WorktreeBugProver prover(BugTestWriter writer) => WorktreeBugProver(
    shell: runShell,
    writer: writer,
    testTimeout: const Duration(seconds: 30),
    tempDir: () async {
      final d = await base.createTemp('wt-');
      temps.add(d.path);
      return d;
    },
  );

  BugTestWriter writes(String source, {String path = 'test/bug_test.sh'}) =>
      (r) async {
        requests.add(r);
        return (testPath: path, testSource: source);
      };

  setUp(() async {
    base = await Directory.systemTemp.createTemp('bug-prover-test-');
    repo = '${base.path}/repo';
    await Directory('$repo/lib').create(recursive: true);
    await File('$repo/lib/code.txt').writeAsString('linha 1\nBUG\n');
    await _git(repo, ['init', '-q', '-b', 'main']);
    await _git(repo, ['config', 'core.autocrlf', 'false']);
    await _git(repo, ['config', 'user.email', 't@t']);
    await _git(repo, ['config', 'user.name', 't']);
    await _git(repo, ['config', 'commit.gpgsign', 'false']);
    await writeConfig('sh {arquivo}');
    await _git(repo, ['add', '.']);
    await _git(repo, ['commit', '-q', '-m', 'inicial']);
    ws = Workspace(id: 1, path: repo, name: 'repo', createdAt: DateTime(2026));
    temps = [];
    requests = [];
  });

  tearDown(() async {
    if (base.existsSync()) await base.delete(recursive: true);
  });

  /// Only the main worktree is left, no temp folder, no new branch, and the
  /// user's checkout is as it was.
  Future<void> expectClean() async {
    final list = await _git(repo, ['worktree', 'list', '--porcelain']);
    expect(
      RegExp(r'^worktree ', multiLine: true).allMatches(list),
      hasLength(1),
    );
    for (final t in temps) {
      expect(Directory(t).existsSync(), isFalse, reason: t);
    }
    expect(await _git(repo, ['branch', '--format=%(refname:short)']), 'main');
    expect(await _git(repo, ['status', '--porcelain']), isEmpty);
    expect(File('$repo/lib/code.txt').readAsStringSync(), 'linha 1\nBUG\n');
    expect(File('$repo/test/bug_test.sh').existsSync(), isFalse);
  }

  test('prova: falha antes, passa com a correção', () async {
    final proof = await prover(writes(_failingTest)).prove(ws, _finding());
    expect(proof, isNotNull);
    expect(proof!.testPath, 'test/bug_test.sh');
    expect(proof.testSource, _failingTest);
    expect(proof.failsBefore, isTrue);
    expect(proof.passesAfter, isTrue);
    expect(proof.proves, isTrue);
    expect(proof.output, contains('Antes da correção (falhou)'));
    expect(proof.output, contains('Depois da correção (passou)'));
    // The agent ran in the disposable worktree, not in the checkout.
    expect(requests.single.worktree, isNot(repo));
    expect(requests.single.worktree, startsWith(temps.single));
    expect(requests.single.prompt, contains('lib/code.txt'));
    expect(requests.single.prompt, contains('-BUG'));
    await expectClean();
  });

  test('não reproduziu (o teste passa hoje) → null', () async {
    final proof = await prover(writes('true\n')).prove(ws, _finding());
    expect(proof, isNull);
    await expectClean();
  });

  test('correção que não se aplica → passesAfter falso', () async {
    const bad = '''
--- a/lib/outro.txt
+++ b/lib/outro.txt
@@ -1 +1 @@
-nada
+coisa
''';
    final proof = await prover(writes(_failingTest))
        .prove(ws, _finding(fix: bad));
    expect(proof, isNotNull);
    expect(proof!.failsBefore, isTrue);
    expect(proof.passesAfter, isFalse);
    expect(proof.output, contains('não se aplica'));
    await expectClean();
  });

  test('sem correção sugerida → passesAfter falso', () async {
    final proof = await prover(writes(_failingTest))
        .prove(ws, _finding(fix: null));
    expect(proof!.failsBefore, isTrue);
    expect(proof.passesAfter, isFalse);
    await expectClean();
  });

  test('a worktree some mesmo quando o agente falha', () async {
    final proof = await prover((r) async {
      requests.add(r);
      expect(Directory(r.worktree).existsSync(), isTrue);
      throw StateError('agente caiu');
    }).prove(ws, _finding());
    expect(proof, isNull);
    expect(requests, hasLength(1));
    await expectClean();
  });

  test('caminho de teste fora da worktree → null', () async {
    final proof = await prover(writes(_failingTest, path: '../fora.sh'))
        .prove(ws, _finding());
    expect(proof, isNull);
    expect(File('${base.path}/fora.sh').existsSync(), isFalse);
    await expectClean();
  });

  test('estouro de tempo do teste → null e limpa', () async {
    final p = WorktreeBugProver(
      shell: runShell,
      writer: writes('sleep 30\n'),
      testTimeout: const Duration(seconds: 1),
      tempDir: () async {
        final d = await base.createTemp('wt-');
        temps.add(d.path);
        return d;
      },
    );
    expect(await p.prove(ws, _finding()), isNull);
    await expectClean();
  });

  test('usa o headSha da varredura', () async {
    final first = await _git(repo, ['rev-parse', 'HEAD']);
    await File('$repo/lib/code.txt').writeAsString('linha 1\nOK\n');
    await _git(repo, ['commit', '-q', '-am', 'corrige']);
    // From HEAD the bug is gone: nothing to reproduce.
    expect(await prover(writes(_failingTest)).prove(ws, _finding()), isNull);
    final proof = await prover(writes(_failingTest))
        .prove(ws, _finding(), headSha: first);
    expect(proof?.proves, isTrue);
    expect(File('$repo/lib/code.txt').readAsStringSync(), 'linha 1\nOK\n');
  });

  test('available só com comando de teste', () async {
    final p = prover(writes(_failingTest));
    expect(await p.available(ws), isTrue);
    await writeConfig(null);
    expect(await p.available(ws), isFalse);
    expect(await p.prove(ws, _finding()), isNull);
    expect(requests, isEmpty);
  });

  group('bugTestCommandFor', () {
    test('placeholder', () {
      expect(bugTestCommandFor('sh {arquivo}', 'a b.sh'), "sh 'a b.sh'");
      expect(bugTestCommandFor('run {file} -v', 't/x.py'), 'run t/x.py -v');
    });

    test('executores conhecidos', () {
      const f = 'test/x_test.dart';
      expect(bugTestCommandFor('flutter test', f), 'flutter test $f');
      expect(
        bugTestCommandFor(
          'flutter pub get && flutter test --reporter compact',
          f,
        ),
        'flutter pub get && flutter test --reporter compact $f',
      );
      expect(bugTestCommandFor('dart test', f), 'dart test $f');
      expect(bugTestCommandFor('pytest -q', 't.py'), 'pytest -q t.py');
      expect(
        bugTestCommandFor('python -m pytest', 't.py'),
        'python -m pytest t.py',
      );
      expect(
        bugTestCommandFor('npx vitest run', 'a.ts'),
        'npx vitest run a.ts',
      );
      expect(bugTestCommandFor('pnpm test', 'a.ts'), 'pnpm test a.ts');
    });

    test('npm test usa --', () {
      expect(bugTestCommandFor('npm test', 'a.ts'), 'npm test -- a.ts');
      expect(bugTestCommandFor('npm run test', 'a.ts'), 'npm run test -- a.ts');
      expect(
        bugTestCommandFor('npm test -- --silent', 'a.ts'),
        'npm test -- --silent a.ts',
      );
    });

    test('desconhecido ou com pipe → null', () {
      expect(bugTestCommandFor('make test', 'a'), isNull);
      expect(bugTestCommandFor('./scripts/test.sh', 'a'), isNull);
      expect(bugTestCommandFor('flutter test | tee out.txt', 'a'), isNull);
      expect(bugTestCommandFor('go test ./...', 'a'), isNull);
    });
  });

  test('safeRelativeTestPath', () {
    expect(safeRelativeTestPath('test/a_test.dart'), isTrue);
    expect(safeRelativeTestPath('/etc/passwd'), isFalse);
    expect(safeRelativeTestPath('../x'), isFalse);
    expect(safeRelativeTestPath('a/../../x'), isFalse);
    expect(safeRelativeTestPath('.git/hooks/pre-commit'), isFalse);
    expect(safeRelativeTestPath(''), isFalse);
  });
}
