import 'dart:io';
import 'dart:ui' as ui;

import 'package:promptorium/core/process/platform_process.dart' show whichCommand;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/git_service.dart';
import 'package:promptorium/core/process/process_runner.dart';
import 'package:promptorium/features/issues/issue_body.dart';
import 'package:promptorium/features/issues/issue_screens.dart';
import 'package:promptorium/features/project/project_config.dart';
import 'package:promptorium/features/specs/prototype/prototype_thumbnails.dart';

import 'fake_body_host.dart';
import '../../helpers/temp_dir.dart';

/// 1×1 PNG.
const png1x1 = [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

/// Fake `which` + headless browser (as in the SPEC-022 tests).
class FakeBrowser {
  FakeBrowser({this.installed = true});

  final bool installed;
  final shots = <List<String>>[];

  Future<ProcessResult> run(String exe, List<String> args) async {
    if (exe == whichCommand) {
      return installed && args.single == 'google-chrome'
          ? ProcessResult(1, 0, '/usr/bin/google-chrome\n', '')
          : ProcessResult(1, 1, '', '');
    }
    shots.add([exe, ...args]);
    final shot = args.firstWhere((a) => a.startsWith('--screenshot='));
    File(shot.substring('--screenshot='.length)).writeAsBytesSync(png1x1);
    return ProcessResult(1, 0, '', '');
  }
}

/// [IssueScreensGit] in memory: what is "on the remote" and the commits.
class FakeScreensGit implements IssueScreensGit {
  FakeScreensGit({this.remote = const {}, this.remoteHead, this.fail = false});

  final Set<String> remote;
  final String? remoteHead;
  final bool fail;
  final commits = <(List<String>, String)>[];

  @override
  Future<String> commitAndPush(List<String> paths, String message) async {
    if (fail) throw const GitException('push recusado');
    commits.add((paths, message));
    return 'a1b2c3d4e5';
  }

  @override
  Future<String?> remoteSha() async => remoteHead;

  @override
  Future<bool> existsAt(String sha, String path) async =>
      sha == remoteHead && remote.contains(path);
}

void main() {
  late Directory tmp;
  late String repo;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('issue-screens-');
    repo = '${tmp.path}/repo';
    Directory(repo).createSync();
  });
  tearDown(() => deleteTempDir(tmp));

  void touch(String rel, [String content = 'x']) => File('$repo/$rel')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);

  String specWith(String telas, {String id = 'SPEC-117'}) =>
      '---\nid: $id\n---\n# Raiz\n\n## Objetivo\n\nA tecla √.\n\n'
      '$telas';

  group('R10 · which screens', () {
    test('the ## Telas section, in its order, with the bold titles; page '
        'links (the canvas) and folders in code spans do not count', () {
      final spec = File('test/fixtures/issues/SPEC-116-issue-ao-criar-spec.md')
          .readAsStringSync();
      const names = [
        '1-nova-spec',
        '2-cabecalho-da-spec',
        '3-configuracao-issues',
        '4-issue-no-github',
        '5-issue-no-gitlab',
        '6-spec-e-telas-atualizadas',
        '7-lista-estado-da-issue',
      ];
      // Reverse creation order: the section order wins.
      for (final n in names.reversed) {
        touch('docs/mockups/spec-116/$n.png');
      }
      touch('docs/mockups/spec-116/canvas/project/Main.dc.html');
      final sel = selectIssueScreens(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-116-issue-ao-criar-spec.md',
        specText: spec,
      );
      expect(sel.fromSection, isTrue);
      expect(sel.missing, isEmpty);
      expect(
        [for (final s in sel.screens) s.path],
        [for (final n in names) 'docs/mockups/spec-116/$n.png'],
      );
      expect(
        sel.screens.first.title,
        '1 · Nova spec · caixa da issue (perguntar e automático)',
      );
      expect(sel.screens[3].title, '4 · A issue no GitHub');
    });

    test('alt text without a bold line; a cited subfolder adds its first '
        'level; a cited file that does not exist is missing', () {
      touch('docs/mockups/spec-117/teclado.png');
      touch('docs/mockups/spec-117/app/b.png');
      touch('docs/mockups/spec-117/app/a.html');
      touch('docs/mockups/spec-117/app/deep/c.png');
      touch('docs/mockups/spec-117/fora.png');
      final sel = selectIssueScreens(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: specWith(
          '## Telas\n\n'
          '![Teclado com a √](../mockups/spec-117/teclado.png)\n\n'
          'As do app: [pasta](../mockups/spec-117/app/).\n\n'
          '![Sumiu](../mockups/spec-117/sumiu.png)\n',
        ),
      );
      expect(
        [for (final s in sel.screens) '${s.title} | ${s.path}'],
        [
          'Teclado com a √ | docs/mockups/spec-117/teclado.png',
          'A | docs/mockups/spec-117/app/a.html',
          'B | docs/mockups/spec-117/app/b.png',
        ],
      );
      expect(sel.missing, ['docs/mockups/spec-117/sumiu.png']);
    });

    test('without the section: the first level of docs/mockups/spec-NNN/ by '
        'name; Protótipo screens use its label; subfolders stay out', () {
      touch('docs/mockups/spec-117/2-erro-no-visor.html');
      touch('docs/mockups/spec-117/1-teclado.png');
      touch('docs/mockups/spec-117/R1-lista-de-prompts.b.html');
      touch('docs/mockups/spec-117/extra.webp');
      touch('docs/mockups/spec-117/index.json');
      touch('docs/mockups/spec-117/notas.md');
      touch('docs/mockups/spec-117/canvas/x.png');
      touch('docs/mockups/spec-117/e2e/y.png');
      final sel = selectIssueScreens(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: specWith('## Requisitos\n\n- R1 · x\n'),
      );
      expect(sel.fromSection, isFalse);
      expect(
        [for (final s in sel.screens) '${s.title} | ${s.path}'],
        [
          '1 · Teclado | docs/mockups/spec-117/1-teclado.png',
          '2 · Erro no visor | docs/mockups/spec-117/2-erro-no-visor.html',
          'R1 · Lista de prompts · B | '
              'docs/mockups/spec-117/R1-lista-de-prompts.b.html',
          'Extra | docs/mockups/spec-117/extra.webp',
        ],
      );
    });

    test('an empty ## Telas section falls back to the folder', () {
      touch('docs/mockups/spec-117/1-teclado.png');
      final sel = selectIssueScreens(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: specWith('## Telas\n\n<!-- depois -->\n'),
      );
      expect(sel.screens.single.path, 'docs/mockups/spec-117/1-teclado.png');
    });
  });

  group('R10 · the section', () {
    late String spec;
    setUp(() {
      touch('docs/mockups/spec-117/1-teclado.png');
      touch('docs/mockups/spec-117/2-erro-no-visor.html');
      spec = specWith('## Requisitos\n\n- R1 · x\n');
    });

    IssueScreens screens(FakeBrowser b, IssueScreensGit git) => IssueScreens(
      thumbnails: PrototypeThumbnails(run: b.run, cacheDir: '${tmp.path}/c'),
      git: git,
    );

    test('GitHub: HTML rendered at 1440×900 to telas/, PNGs committed and '
        'pushed, URLs pinned to the pushed SHA, "ver o HTML"', () async {
      final b = FakeBrowser();
      final git = FakeScreensGit();
      final r = await screens(b, git).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.github(),
      );
      expect(b.shots.single, contains('--window-size=1440,900'));
      expect(
        b.shots.single.last,
        Uri.file('$repo/docs/mockups/spec-117/2-erro-no-visor.html').toString(),
      );
      expect(
        File('$repo/docs/mockups/spec-117/telas/2-erro-no-visor.png')
            .existsSync(),
        isTrue,
      );
      expect(r.rendered, ['docs/mockups/spec-117/telas/2-erro-no-visor.png']);
      expect(git.commits.single.$2, 'docs(spec): SPEC-117 telas para a issue');
      expect(
        git.commits.single.$1,
        containsAll([
          'docs/mockups/spec-117/1-teclado.png',
          'docs/mockups/spec-117/telas/2-erro-no-visor.png',
        ]),
      );
      const base = 'https://github.com/dono/calculadora/blob/a1b2c3d4e5';
      expect(
        r.section,
        '## Telas\n\n'
        '**1 · Teclado**\n\n'
        '![1 · Teclado]($base/docs/mockups/spec-117/1-teclado.png?raw=true)'
        '\n\n'
        '**2 · Erro no visor** · '
        '[ver o HTML]($base/docs/mockups/spec-117/2-erro-no-visor.html)\n\n'
        '![2 · Erro no visor]'
        '($base/docs/mockups/spec-117/telas/2-erro-no-visor.png?raw=true)',
      );
      expect(r.sha, 'a1b2c3d4e5');
      expect(r.shown, 2);
      expect(r.warnings, isEmpty);
    });

    test('the CSS and images the HTML loads are committed with it', () async {
      touch(
        'docs/mockups/spec-117/2-erro-no-visor.html',
        '<link rel="stylesheet" href="estilo.css">'
            '<img src="img/logo.svg"><a href="https://exemplo.com/x.css">x</a>'
            '<div style="background:url(\'fundo.webp\')"></div>'
            '<script src="falta.js"></script>',
      );
      touch('docs/mockups/spec-117/estilo.css', 'body{}');
      touch('docs/mockups/spec-117/img/logo.svg', '<svg/>');
      touch('docs/mockups/spec-117/fundo.webp');
      expect(
        htmlScreenAssets(repo, 'docs/mockups/spec-117/2-erro-no-visor.html'),
        [
          'docs/mockups/spec-117/estilo.css',
          'docs/mockups/spec-117/img/logo.svg',
          'docs/mockups/spec-117/fundo.webp',
        ],
      );
      final git = FakeScreensGit();
      await screens(FakeBrowser(), git).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.github(),
      );
      expect(
        git.commits.single.$1,
        containsAll([
          'docs/mockups/spec-117/2-erro-no-visor.html',
          'docs/mockups/spec-117/estilo.css',
          'docs/mockups/spec-117/img/logo.svg',
        ]),
      );
      expect(git.commits.single.$1, isNot(contains(endsWith('falta.js'))));
    });

    test('GitLab: the raw and blob URLs of GitLab', () async {
      final r = await screens(FakeBrowser(), FakeScreensGit()).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.gitlab(),
      );
      const base = 'https://gitlab.example.com/grupo/calculadora/-';
      expect(
        r.section,
        contains('($base/raw/a1b2c3d4e5/docs/mockups/spec-117/1-teclado.png)'),
      );
      expect(
        r.section,
        contains(
          '[ver o HTML]($base/blob/a1b2c3d4e5/docs/mockups/spec-117/'
          '2-erro-no-visor.html)',
        ),
      );
      expect(
        r.section,
        contains(
          '($base/raw/a1b2c3d4e5/docs/mockups/spec-117/telas/'
          '2-erro-no-visor.png)',
        ),
      );
    });

    test('commitar-telas off: nothing rendered nor committed; only what is '
        'on the remote, and the notice counts the rest', () async {
      final b = FakeBrowser();
      final git = FakeScreensGit(
        remoteHead: 'f00d',
        remote: {'docs/mockups/spec-117/1-teclado.png'},
      );
      final r = await screens(b, git).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.github(),
        config: const IssuesConfig(commitScreens: false),
      );
      expect(b.shots, isEmpty);
      expect(git.commits, isEmpty);
      expect(r.shown, 1);
      expect(r.leftOut, 1);
      expect(r.section, contains('/blob/f00d/docs/mockups/spec-117/1-teclado'));
      expect(r.section, isNot(contains('Erro no visor')));
      expect(
        r.warnings.single,
        '1 tela ficou de fora da issue: ainda não está no remote.',
      );
    });

    test('commitar-telas off: an HTML whose PNG is already on the remote '
        'comes in as image', () async {
      final git = FakeScreensGit(
        remoteHead: 'f00d',
        remote: {
          'docs/mockups/spec-117/2-erro-no-visor.html',
          'docs/mockups/spec-117/telas/2-erro-no-visor.png',
        },
      );
      final r = await screens(FakeBrowser(), git).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.github(),
        config: const IssuesConfig(commitScreens: false),
      );
      expect(r.section, contains('telas/2-erro-no-visor.png?raw=true'));
      expect(r.section, contains('[ver o HTML]'));
      expect(r.leftOut, 1); // the teclado PNG is not pushed
    });

    test('no browser: HTML comes in as a link with the notice', () async {
      final r = await screens(FakeBrowser(installed: false), FakeScreensGit())
          .build(
            repoRoot: repo,
            specPath: 'docs/specs/SPEC-117-raiz.md',
            specText: spec,
            client: FakeIssueHost.github(),
          );
      expect(r.browserMissing, isTrue);
      expect(
        r.section,
        endsWith(
          '**2 · Erro no visor** · [ver o HTML](https://github.com/dono/'
          'calculadora/blob/a1b2c3d4e5/docs/mockups/spec-117/'
          '2-erro-no-visor.html)',
        ),
      );
      expect(r.warnings, [issueScreensBrowserHint]);
    });

    test('a failed push falls back to what the remote has', () async {
      final r =
          await screens(
            FakeBrowser(),
            FakeScreensGit(fail: true, remoteHead: null),
          ).build(
            repoRoot: repo,
            specPath: 'docs/specs/SPEC-117-raiz.md',
            specText: spec,
            client: FakeIssueHost.github(),
          );
      expect(r.section, isNull);
      expect(r.leftOut, 2);
      expect(r.warnings.first, contains('push recusado'));
    });

    test('telas off: nothing', () async {
      final b = FakeBrowser();
      final r = await screens(b, FakeScreensGit()).build(
        repoRoot: repo,
        specPath: 'docs/specs/SPEC-117-raiz.md',
        specText: spec,
        client: FakeIssueHost.github(),
        config: const IssuesConfig(screens: false),
      );
      expect(r.section, isNull);
      expect(b.shots, isEmpty);
    });
  });

  testWidgets('R10 · real headless Chrome: the HTML loads the relative CSS '
      '(skipped without a browser)', (tester) async {
    final thumbs = PrototypeThumbnails(
      run: defaultProcessRunner,
      cacheDir: '${tmp.path}/cache',
    );
    final browser = await tester.runAsync(thumbs.findBrowser);
    if (browser == null) {
      markTestSkipped('sem Chrome/Chromium');
      return;
    }
    touch(
      'docs/mockups/spec-117/tela.css',
      'html,body{margin:0;background:#ff0000}',
    );
    touch(
      'docs/mockups/spec-117/2-erro.html',
      '<!doctype html><link rel="stylesheet" href="tela.css"><body></body>',
    );
    final png = '$repo/docs/mockups/spec-117/telas/2-erro.png';
    final ok = await tester.runAsync(
      () => thumbs.renderTo('$repo/docs/mockups/spec-117/2-erro.html', png),
    );
    expect(ok, isTrue);
    final pixel = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(File(png).readAsBytesSync());
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final data = (await img.toByteData())!;
      final i = ((img.height ~/ 2) * img.width + img.width ~/ 2) * 4;
      return (
        img.width,
        img.height,
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
      );
    });
    expect(pixel!.$1, 1440);
    expect(pixel.$3, greaterThan(200)); // red from tela.css
    expect(pixel.$4, lessThan(60));
    expect(pixel.$5, lessThan(60));
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('GitIssueScreensGit (real git, bare remote)', () {
    Future<String> g(List<String> a, {String? dir}) async {
      final r = await Process.run('git', ['-C', dir ?? repo, ...a]);
      if (r.exitCode != 0) fail('git ${a.join(' ')}: ${r.stderr}');
      return '${r.stdout}'.trim();
    }

    setUp(() async {
      final bare = '${tmp.path}/remote.git';
      await Process.run('git', ['init', '-q', '--bare', bare]);
      await g(['init', '-q', '-b', 'main']);
      await g(['config', 'core.autocrlf', 'false']);
      await g(['config', 'user.email', 't@t']);
      await g(['config', 'user.name', 't']);
      await g(['config', 'commit.gpgsign', 'false']);
      await g(['remote', 'add', 'origin', bare]);
      touch('README.md');
      await g(['add', '-A']);
      await g(['commit', '-q', '-m', 'init']);
      await g(['checkout', '-q', '-b', 'spec/117-raiz']);
    });

    test('commits only the screen paths, pushes the branch and returns the '
        'SHA; existsAt and remoteSha read the remote', () async {
      touch('docs/mockups/spec-117/telas/2-erro.png');
      touch('outro.txt'); // not a screen: stays out of the commit
      final sg = GitIssueScreensGit(GitService(repo), branch: 'spec/117-raiz');
      expect(await sg.remoteSha(), isNull);
      final sha = await sg.commitAndPush([
        'docs/mockups/spec-117/telas/2-erro.png',
      ], 'docs(spec): SPEC-117 telas para a issue');
      expect(sha, await g(['rev-parse', 'HEAD']));
      expect(
        await g(['log', '-1', '--format=%s']),
        'docs(spec): SPEC-117 telas para a issue',
      );
      expect(await g(['status', '--porcelain']), '?? outro.txt');
      expect(await sg.remoteSha(), sha);
      expect(
        await sg.existsAt(sha, 'docs/mockups/spec-117/telas/2-erro.png'),
        isTrue,
      );
      expect(await sg.existsAt(sha, 'outro.txt'), isFalse);
      // Nothing new: no empty commit, same SHA.
      expect(
        await sg.commitAndPush(['docs/mockups/spec-117/telas/2-erro.png'], 'x'),
        sha,
      );
    });

    test('another branch checked out: refuses', () async {
      final sg = GitIssueScreensGit(GitService(repo), branch: 'spec/999');
      expect(
        () => sg.commitAndPush(['README.md'], 'x'),
        throwsA(isA<GitException>()),
      );
    });
  });

  group('R10/R12 · replaceTelasSection', () {
    const marker = '<!-- promptorium:spec SPEC-117 sha=abc -->';
    const head = 'Resumo.\n\n## Tarefas\n\n- T1 · x';
    const s1 = '## Telas\n\n**1 · A**\n\n![1 · A](u1)';
    const s2 =
        '## Telas\n\n**1 · A**\n\n![1 · A](u1)\n\n**2 · B**\n\n![2 · B](u2)';

    test('inserts before the marker, replaces, never duplicates', () {
      final once = replaceTelasSection('$head\n\n$marker', s1);
      expect(once, '$head\n\n$s1\n\n$marker');
      final twice = replaceTelasSection(once, s2);
      expect(twice, '$head\n\n$s2\n\n$marker');
      expect(replaceTelasSection(twice, s2), twice);
      expect('## Telas'.allMatches(twice), hasLength(1));
    });

    test('a section in the middle keeps what follows; null removes it', () {
      const body = 'Resumo.\n\n## Telas\n\nvelha\n\n## Notas\n\nn\n\n$marker';
      expect(
        replaceTelasSection(body, s1),
        'Resumo.\n\n$s1\n\n## Notas\n\nn\n\n$marker',
      );
      expect(
        replaceTelasSection(body, null),
        'Resumo.\n\n## Notas\n\nn\n\n$marker',
      );
    });

    test('a hand-written body without marker (issue #473) with Telas at the '
        'end', () {
      const body =
          'Resumo.\n\n🤖 Generated\n\n## Telas\n\nDo canvas.\n\n'
          '**1 · X**\n\n![1 · X](old)\n';
      expect(replaceTelasSection(body, s1), 'Resumo.\n\n🤖 Generated\n\n$s1');
    });

    test('the marker hash of an app body survives through withIssueMarker', () {
      final body = withIssueMarker('$head\n\n$s1', 'SPEC-117');
      final next = withIssueMarker(replaceTelasSection(body, s2), 'SPEC-117');
      expect(issueBodyIsAppOwned(next), isTrue);
      expect(next, contains(s2));
    });
  });

  group('R13 · retargetIssueLinks', () {
    const path = 'docs/specs/SPEC-117-raiz.md';

    for (final host in [FakeIssueHost.github(), FakeIssueHost.gitlab()]) {
      test(host.kind.label, () {
        final body = [
          'Arquivo: [`$path`](${host.blobUrl('spec/117-raiz', path)})',
          'Outro: [x](${host.blobUrl('spec/117-raiz', 'lib/x.dart')})',
          '**1 · A** · [ver o HTML]'
              '(${host.blobUrl('a1b2', 'docs/mockups/spec-117/a.html')})',
          '![1 · A](${host.rawUrl('a1b2', 'docs/mockups/spec-117/telas/a.png')})',
          '![0 · Z](${host.rawUrl('a1b2', 'docs/mockups/spec-999/z.png')})',
        ].join('\n\n');
        final out = retargetIssueLinks(
          body,
          client: host,
          specId: 'SPEC-117',
          specPath: path,
          defaultBranch: 'main',
          mergeSha: 'beef99',
        );
        expect(out, contains('(${host.blobUrl('main', path)})'));
        expect(
          out,
          contains(
            '(${host.blobUrl('beef99', 'docs/mockups/spec-117/a.html')})',
          ),
        );
        expect(
          out,
          contains(
            '(${host.rawUrl('beef99', 'docs/mockups/spec-117/telas/a.png')})',
          ),
        );
        // Other files and other specs untouched.
        expect(
          out,
          contains('(${host.blobUrl('spec/117-raiz', 'lib/x.dart')})'),
        );
        expect(
          out,
          contains('(${host.rawUrl('a1b2', 'docs/mockups/spec-999/z.png')})'),
        );
        expect(
          retargetIssueLinks(
            out,
            client: host,
            specId: 'SPEC-117',
            specPath: path,
            defaultBranch: 'main',
            mergeSha: 'beef99',
          ),
          out,
        );
      });
    }
  });
}
