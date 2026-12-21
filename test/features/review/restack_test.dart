import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/review/merge_options.dart';
import 'package:promptorium/features/review/pr_babysitter.dart'
    show PrMergeMethod;
import 'package:promptorium/features/review/restack.dart';
import 'package:promptorium/features/review/review_service.dart';

import '../../core/git/git_test_utils.dart';
import '../../helpers/test_db.dart';
import '../sessions/session_test_utils.dart';
import '../../helpers/temp_dir.dart';

/// SPEC-032 R6, R7, R15: the base of a stacked spec is redone after its
/// mother entered `main`, in a real repository.
class Stack {
  Stack(this.c, this.ws, this.repo, this.mother, this.child, this.session);

  final ProviderContainer c;
  final Workspace ws;
  final String repo, mother, child;
  final Session session;

  ReviewService get review => c.read(reviewServiceProvider);
  String? mark() => c.read(appSettingsProvider)[restackMarkKey(session.id)];
  Future<List<String>> ownCommits(String base) async => (await gitIn(child, [
    'log',
    '--format=%s',
    '$base..HEAD',
  ])).trim().split('\n').where((l) => l.isNotEmpty).toList();
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('promptorium-stack-'));
  tearDown(() => deleteTempDir(tmp));

  /// main ← pr/mae (SPEC-029, `m.txt`) ← pr/filha (SPEC-031, `c.txt`), each
  /// in its own worktree; the child's session is in Review.
  Future<Stack> setUpStack({CommandRunner? runner}) async {
    final repo = await createRepo(tmp);
    Directory('$repo/docs/specs').createSync(recursive: true);
    for (final (code, title) in [('SPEC-029', 'Mãe'), ('SPEC-031', 'Filha')]) {
      File('$repo/docs/specs/$code.md').writeAsStringSync(
        '---\nid: $code\nstatus: aprovada\n---\n\n# $title\n',
      );
    }
    await gitIn(repo, ['add', '.']);
    await gitIn(repo, ['commit', '-q', '-m', 'specs']);
    final mother = '${tmp.path}/wt/mae', child = '${tmp.path}/wt/filha';
    await gitIn(repo, ['worktree', 'add', '-q', '-b', 'pr/mae', mother]);
    File('$mother/m.txt').writeAsStringSync('mãe\n');
    await gitIn(mother, ['add', '.']);
    await gitIn(mother, ['commit', '-q', '-m', 'SPEC-029 R1: mãe']);
    await gitIn(repo, [
      'worktree',
      'add',
      '-q',
      '-b',
      'pr/filha',
      child,
      'pr/mae',
    ]);
    File('$child/c.txt').writeAsStringSync('filha\n');
    await gitIn(child, ['add', '.']);
    await gitIn(child, ['commit', '-q', '-m', 'SPEC-031 R1: filha']);

    final db = memoryDatabase();
    final c = sessionContainer([
      ...sessionOverrides(
        db: db,
        cli: FakeCli(),
        notifier: FakeNotifier(),
      ).where((o) => o.origin != gitServiceFactoryProvider),
      gitServiceFactoryProvider.overrideWithValue(
        (root) => GitService(root, worktreesBase: '${tmp.path}/wt'),
      ),
      commandRunnerProvider.overrideWithValue(
        runner ??
            (exe, args, {workingDirectory}) async =>
                ProcessResult(1, 1, '', ''),
      ),
    ]);
    addTearDown(c.dispose);
    await c.read(appSettingsProvider.notifier).load();
    final ws = await c.read(workspacesRepoProvider).add(path: repo, name: 'r');
    final specs = c.read(specsRepoProvider);
    final m = await specs.insert(
      workspaceId: ws.id,
      code: 'SPEC-029',
      title: 'Mãe',
      path: 'docs/specs/SPEC-029.md',
    );
    await specs.update(
      m.id,
      const SpecsCompanion(
        branch: Value('pr/mae'),
        baseBranch: Value('main'),
        stage: Value(SpecStage.review),
      ),
    );
    final f = await specs.insert(
      workspaceId: ws.id,
      code: 'SPEC-031',
      title: 'Filha',
      path: 'docs/specs/SPEC-031.md',
    );
    await specs.update(
      f.id,
      const SpecsCompanion(
        branch: Value('pr/filha'),
        baseBranch: Value('pr/mae'),
        stage: Value(SpecStage.review),
      ),
    );
    final sessions = c.read(sessionsRepoProvider);
    await sessions.insert(
      id: 'mae',
      workspaceId: ws.id,
      worktreePath: mother,
      branch: 'pr/mae',
      model: 'sonnet',
      specId: m.id,
      baseBranch: 'main',
      status: SessionStatus.completed,
    );
    final s = await sessions.insert(
      id: 'filha',
      workspaceId: ws.id,
      worktreePath: child,
      branch: 'pr/filha',
      model: 'sonnet',
      specId: f.id,
      baseBranch: 'pr/mae',
      status: SessionStatus.completed,
    );
    return Stack(c, ws, repo, mother, child, s);
  }

  /// The mother enters `main` by squash (a new commit for git).
  Future<void> squashMother(Stack s) async {
    await gitIn(s.repo, ['merge', '-q', '--squash', 'pr/mae']);
    await gitIn(s.repo, ['commit', '-q', '-m', 'SPEC-029: Mãe']);
  }

  Future<void> saveOldBase(Stack s) async => gitIn(s.repo, [
    'update-ref',
    oldBaseRef('SPEC-031'),
    (await gitIn(s.repo, ['rev-parse', 'pr/mae'])).trim(),
  ]);

  test('R6 · after the squash of the mother the child sits on main with '
      'only its own commits; its base becomes main', () async {
    final s = await setUpStack();
    await saveOldBase(s);
    await squashMother(s);
    final r = await s.review.restackChildren(
      s.ws,
      [s.session],
      newBase: 'main',
      target: 'main',
    );
    expect(r.single.outcome, RestackOutcome.ok);
    expect(await s.ownCommits('main'), ['SPEC-031 R1: filha']);
    expect(s.mark(), isNull);
    expect(
      (await s.c.read(sessionsRepoProvider).getById('filha'))!.baseBranch,
      'main',
    );
    expect(await GitService(s.repo).resolveRef(oldBaseRef('SPEC-031')), isNull);
    expect(restackNotice(r), 'base da SPEC-031 refeita');
  });

  test('R7 · a real conflict aborts the rebase: the branch stays as it was '
      'and the child is marked', () async {
    final s = await setUpStack();
    await saveOldBase(s);
    final a = File('${s.child}/a.txt');
    a.writeAsStringSync(a.readAsStringSync().replaceFirst('linha 5\n', 'X\n'));
    await gitIn(s.child, ['commit', '-q', '-am', 'SPEC-031 R2: a.txt']);
    final before = (await gitIn(s.child, ['rev-parse', 'HEAD'])).trim();
    await squashMother(s);
    final b = File('${s.repo}/a.txt');
    b.writeAsStringSync(b.readAsStringSync().replaceFirst('linha 5\n', 'Y\n'));
    await gitIn(s.repo, ['commit', '-q', '-am', 'outra spec: a.txt']);

    final r = await s.review.restackChildren(
      s.ws,
      [s.session],
      newBase: 'main',
      target: 'main',
    );
    expect(r.single.outcome, RestackOutcome.conflict);
    expect(r.single.files, ['a.txt']);
    expect((await gitIn(s.child, ['rev-parse', 'HEAD'])).trim(), before);
    expect(await gitIn(s.child, ['status', '--porcelain']), isEmpty);
    expect(s.mark(), 'conflito\na.txt');
    expect(
      restackMessage(branch: 'pr/filha', base: 'main', oldBase: 'abc'),
      contains('git rebase --onto main abc'),
    );
  });

  test('R6 · a dirty worktree is not touched: "Base desatualizada"', () async {
    final s = await setUpStack();
    await saveOldBase(s);
    await squashMother(s);
    File('${s.child}/c.txt').writeAsStringSync('mexido\n');
    final r = await s.review.restackChildren(
      s.ws,
      [s.session],
      newBase: 'main',
      target: 'main',
    );
    expect(r.single.outcome, RestackOutcome.skipped);
    expect(s.mark(), startsWith('desatualizada'));
    expect(File('${s.child}/c.txt').readAsStringSync(), 'mexido\n');
  });

  group('R15 · mother merged outside the app', () {
    Future<void> mergeOnHost(Stack s, String remote) async {
      // The host squashes the mother and deletes its branch; locally it is
      // gone too (worktree and branch removed).
      await squashMother(s);
      await gitIn(s.repo, ['push', '-q', 'origin', 'main']);
      await gitIn(s.repo, ['worktree', 'remove', '--force', s.mother]);
      await gitIn(s.repo, ['branch', '-q', '-D', 'pr/mae']);
      // The local main stays behind: the rebase must use origin/main.
      await gitIn(s.repo, ['reset', '-q', '--hard', 'HEAD~1']);
    }

    Future<String> withRemote(Stack s) async {
      final remote = '${tmp.path}/origin.git';
      await Process.run('git', ['init', '-q', '--bare', remote]);
      await gitIn(s.repo, ['remote', 'add', 'origin', remote]);
      await gitIn(s.repo, ['push', '-q', 'origin', 'main']);
      return remote;
    }

    test('the queue saves the old base while the mother exists, then '
        'redoes the base on origin/main', () async {
      final s = await setUpStack();
      final remote = await withRemote(s);
      expect(await s.review.restackOrphans(s.ws), isEmpty);
      expect(
        await GitService(s.repo).resolveRef(oldBaseRef('SPEC-031')),
        isNotNull,
      );
      await mergeOnHost(s, remote);
      final r = await s.review.restackOrphans(s.ws);
      expect(r.single.outcome, RestackOutcome.ok);
      expect(await s.ownCommits('origin/main'), ['SPEC-031 R1: filha']);
      expect(
        (await s.c.read(sessionsRepoProvider).getById('filha'))!.baseBranch,
        'main',
      );
      // Nothing left to redo.
      expect(await s.review.restackOrphans(s.ws), isEmpty);
    });

    test('without the saved ref: "Base desatualizada", and "Refazer agora" '
        'uses git merge-base', () async {
      final s = await setUpStack();
      final remote = await withRemote(s);
      await mergeOnHost(s, remote);
      final r = await s.review.restackOrphans(s.ws);
      expect(r.single.outcome, RestackOutcome.skipped);
      expect(s.mark(), startsWith('desatualizada'));
      await gitIn(s.repo, ['merge', '-q', '--ff-only', 'origin/main']);
      final again = await s.review.restackNow('filha');
      expect(again.outcome, RestackOutcome.ok);
      // The mother's commit is already in main (same patch): dropped.
      expect(await s.ownCommits('main'), ['SPEC-031 R1: filha']);
      expect(s.mark(), isNull);
    });
  });

  group('R13 · Mergear a pilha', () {
    test('merges the stack from the base to the top, redoing the base of '
        'the next one in between', () async {
      final s = await setUpStack();
      final r = await s.review.mergeStack([
        'mae',
        'filha',
      ], options: const MergeOptions(method: MergeMethod.squash));
      expect(r.stoppedAt, isNull, reason: r.reason);
      expect(r.merged, ['mae', 'filha']);
      expect(r.restacked.single.outcome, RestackOutcome.ok);
      expect(File('${s.repo}/m.txt').existsSync(), isTrue);
      expect(File('${s.repo}/c.txt').existsSync(), isTrue);
      expect(
        (await s.c.read(sessionsRepoProvider).getById('filha'))!.status,
        SessionStatus.merged,
      );
    });

    test('stops at the first item whose base could not be redone, and says '
        'where', () async {
      final s = await setUpStack();
      final a = File('${s.child}/a.txt');
      a.writeAsStringSync(
        a.readAsStringSync().replaceFirst('linha 5\n', 'X\n'),
      );
      await gitIn(s.child, ['commit', '-q', '-am', 'SPEC-031 R2: a.txt']);
      final b = File('${s.repo}/a.txt');
      b.writeAsStringSync(
        b.readAsStringSync().replaceFirst('linha 5\n', 'Y\n'),
      );
      await gitIn(s.repo, ['commit', '-q', '-am', 'outra spec: a.txt']);
      final r = await s.review.mergeStack([
        'mae',
        'filha',
      ], options: const MergeOptions(method: MergeMethod.squash));
      expect(r.merged, ['mae']);
      expect(r.stoppedAt, 'filha');
      expect(r.reason, contains('conflito ao refazer a base da SPEC-031'));
      expect(s.mark(), 'conflito\na.txt');
      expect(
        (await s.c.read(sessionsRepoProvider).getById('filha'))!.status,
        isNot(SessionStatus.merged),
      );
    });
  });

  group('R17 · resolver eu mesmo, no editor', () {
    test('parseConflictHunks reads both sides and skips the diff3 '
        'ancestor; countMarkers counts what is left', () {
      const text =
          'a\n<<<<<<< HEAD\nmain 1\nmain 2\n||||||| base\nvelho\n'
          '=======\nspec 1\n>>>>>>> abc (SPEC-031)\nb\n';
      final h = parseConflictHunks('x.dart', text).single;
      expect(h.line, 2);
      expect(h.base, ['main 1', 'main 2']);
      expect(h.spec, ['spec 1']);
      expect(countMarkers(text), 3);
      expect(countMarkers('a\nb\n'), 0);
    });

    /// The child conflicts with main on a.txt line 5 and its base is main.
    Future<Stack> conflicting() async {
      final s = await setUpStack();
      await saveOldBase(s);
      final a = File('${s.child}/a.txt');
      a.writeAsStringSync(
        a.readAsStringSync().replaceFirst('linha 5\n', 'X\n'),
      );
      await gitIn(s.child, ['commit', '-q', '-am', 'SPEC-031 R2: a.txt']);
      await squashMother(s);
      final b = File('${s.repo}/a.txt');
      b.writeAsStringSync(
        b.readAsStringSync().replaceFirst('linha 5\n', 'Y\n'),
      );
      await gitIn(s.repo, ['commit', '-q', '-am', 'outra spec: a.txt']);
      await s.c
          .read(sessionsRepoProvider)
          .setSpecBaseBranch(s.session.specId!, 'main');
      return s;
    }

    test('before the rebase, the stretches come from git merge-tree', () async {
      final s = await conflicting();
      final hunks = await s.review.conflictHunks('filha');
      expect(hunks.single.path, 'a.txt');
      expect(hunks.single.base, ['Y']);
      expect(hunks.single.spec, contains('X'));
    });

    test('the rebase stops on the conflicts; continuing is refused while '
        'markers remain; resolving and continuing finishes it', () async {
      final s = await conflicting();
      var status = await s.review.startRebase('filha');
      expect(status.inProgress, isTrue);
      expect(status.files, {'a.txt': 3});
      expect(status.canContinue, isFalse);
      expect(
        () => s.review.continueRebase('filha'),
        throwsA(isA<ReviewException>()),
      );
      final hunks = await s.review.conflictHunks('filha');
      expect(hunks.single.base, ['Y']);
      expect(hunks.single.spec, ['X']);
      // The user keeps both lines in the editor.
      final f = File('${s.child}/a.txt');
      f.writeAsStringSync(
        f.readAsStringSync().replaceAll(
          RegExp(r'<<<<<<< [^\n]*\nY\n=======\nX\n>>>>>>> [^\n]*\n'),
          'Y\nX\n',
        ),
      );
      status = await s.review.rebaseStatus('filha');
      expect(status.files, {'a.txt': 0});
      expect(status.canContinue, isTrue);
      status = await s.review.continueRebase('filha');
      expect(status.inProgress, isFalse);
      expect(await s.ownCommits('main'), [
        'SPEC-031 R2: a.txt',
        'SPEC-031 R1: filha',
      ]);
      // The root never changed branch.
      expect(
        (await gitIn(s.repo, ['branch', '--show-current'])).trim(),
        'main',
      );
    });

    test('"Desistir" puts the branch back where it was', () async {
      final s = await conflicting();
      final before = (await gitIn(s.child, ['rev-parse', 'HEAD'])).trim();
      await s.review.startRebase('filha');
      await s.review.abortRebase('filha');
      expect((await gitIn(s.child, ['rev-parse', 'HEAD'])).trim(), before);
      expect((await s.review.rebaseStatus('filha')).inProgress, isFalse);
    });
  });

  group('SPEC-071 R3 · a base das filhas só muda depois do merge da mãe', () {
    /// `gh` simulated: `pr merge` exits [mergeExit]; `pr view` says OPEN.
    Future<(Stack, List<List<String>>)> stackWithPrs({
      required int mergeExit,
    }) async {
      final calls = <List<String>>[];
      final s = await setUpStack(
        runner: (exe, args, {workingDirectory}) async {
          if (exe != 'gh') return ProcessResult(1, 0, '', '');
          calls.add(args);
          if (args.take(2).join(' ') == 'pr merge') {
            return ProcessResult(1, mergeExit, '', mergeExit == 0 ? '' : 'x');
          }
          if (args.take(2).join(' ') == 'pr view') {
            return ProcessResult(1, 0, '{"state":"OPEN"}', '');
          }
          return ProcessResult(1, 0, '', '');
        },
      );
      // Both branches published (nothing unsent: SPEC-071 R1).
      final remote = '${tmp.path}/remote.git';
      await Process.run('git', ['init', '-q', '--bare', remote]);
      await gitIn(s.repo, ['remote', 'add', 'origin', remote]);
      await gitIn(s.repo, ['push', '-q', 'origin', 'main']);
      await gitIn(s.mother, ['push', '-q', '-u', 'origin', 'pr/mae']);
      await gitIn(s.child, ['push', '-q', '-u', 'origin', 'pr/filha']);
      final sessions = s.c.read(sessionsRepoProvider);
      await sessions.setPrUrl('mae', 'https://github.com/o/r/pull/1');
      await sessions.setPrUrl('filha', 'https://github.com/o/r/pull/2');
      return (s, calls);
    }

    String verb(List<String> a) => a.take(2).join(' ');

    test('a failed "Mergear PR" changes no base', () async {
      final (s, calls) = await stackWithPrs(mergeExit: 1);
      await expectLater(
        s.review.mergePr('mae', PrMergeMethod.squash),
        throwsA(isA<ReviewException>()),
      );
      expect(calls.where((a) => verb(a) == 'pr edit'), isEmpty);
      expect(calls.where((a) => a.contains('DELETE')), isEmpty);
    });

    test('"Mergear PR": merge without deleting the branch, then the child '
        'moves to main, then the branch goes', () async {
      final (s, calls) = await stackWithPrs(mergeExit: 0);
      await s.review.mergePr('mae', PrMergeMethod.squash);
      final merge = calls.indexWhere((a) => verb(a) == 'pr merge');
      final edit = calls.indexWhere(
        (a) =>
            verb(a) == 'pr edit' &&
            a.contains('https://github.com/o/r/pull/2') &&
            a.contains('main'),
      );
      final delete = calls.indexWhere(
        (a) =>
            a.first == 'api' &&
            a.contains('DELETE') &&
            a.last == 'repos/o/r/git/refs/heads/pr/mae',
      );
      expect(calls[merge], isNot(contains('--delete-branch')));
      expect(merge, lessThan(edit));
      expect(edit, lessThan(delete));
      expect(
        (await gitIn(s.repo, ['branch', '--list', 'pr/mae'])).trim(),
        isEmpty,
      );
    });

    test('a local merge that conflicts changes no base', () async {
      final (s, calls) = await stackWithPrs(mergeExit: 0);
      final m = File('${s.mother}/a.txt');
      m.writeAsStringSync(
        m.readAsStringSync().replaceFirst('linha 5\n', 'X\n'),
      );
      await gitIn(s.mother, ['commit', '-q', '-am', 'SPEC-029 R2: a.txt']);
      final r = File('${s.repo}/a.txt');
      r.writeAsStringSync(
        r.readAsStringSync().replaceFirst('linha 5\n', 'Y\n'),
      );
      await gitIn(s.repo, ['commit', '-q', '-am', 'outra spec: a.txt']);
      await expectLater(
        s.review.merge(
          'mae',
          options: const MergeOptions(method: MergeMethod.squash),
        ),
        throwsA(isA<ReviewException>()),
      );
      expect(calls.where((a) => verb(a) == 'pr edit'), isEmpty);
    });
  });
}
