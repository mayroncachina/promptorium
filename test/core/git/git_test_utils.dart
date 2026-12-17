import 'dart:io';
import 'dart:convert';

/// Git options of every test call (SPEC-130 R1): no line-ending conversion
/// (Git for Windows comes with `core.autocrlf=true`, and the tests compare
/// text with `\n`).
const testGitOptions = [
  '-c',
  'core.autocrlf=false',
  '-c',
  'core.safecrlf=false',
];

/// Runs git in [dir] and fails loudly.
Future<String> gitIn(String dir, List<String> args) async {
  final r = await Process.run(
    'git',
    [...testGitOptions, '-C', dir, ...args],
    // Git writes UTF-8; the default would be the console code page on
    // Windows (SPEC-130 R3a).
    stdoutEncoding: const Utf8Codec(allowMalformed: true),
    stderrEncoding: const Utf8Codec(allowMalformed: true),
  );
  if (r.exitCode != 0) {
    throw StateError('git ${args.join(' ')} falhou: ${r.stderr}');
  }
  return '${r.stdout}';
}

/// Fresh repository on branch `main` with one commit (`a.txt`).
Future<String> createRepo(Directory parent, {String name = 'repo'}) async {
  final dir = Directory('${parent.path}/$name')..createSync(recursive: true);
  await gitIn(dir.path, ['init', '-q', '-b', 'main']);
  await gitIn(dir.path, ['config', 'user.name', 'Teste']);
  await gitIn(dir.path, ['config', 'user.email', 'teste@example.com']);
  await gitIn(dir.path, ['config', 'commit.gpgsign', 'false']);
  // The app's own git calls in this repo (and its worktrees) too.
  await gitIn(dir.path, ['config', 'core.autocrlf', 'false']);
  await gitIn(dir.path, ['config', 'core.safecrlf', 'false']);
  File('${dir.path}/a.txt').writeAsStringSync(
    '${[for (var i = 1; i <= 30; i++) 'linha $i'].join('\n')}\n',
  );
  await gitIn(dir.path, ['add', '.']);
  await gitIn(dir.path, ['commit', '-q', '-m', 'inicial']);
  return dir.path;
}
