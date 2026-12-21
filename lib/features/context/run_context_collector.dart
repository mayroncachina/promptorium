import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';

import '../../core/providers/instructions_files.dart'
    show codexInstructionsLimit;
import '../../core/providers/workspace_assets.dart';
import '../../core/secrets/secret_scanner.dart';
import '../mcp/mcp_rules.dart' show McpRuleArgs;
import '../project/project_memory.dart';
import '../skills/skill_repository.dart';
import 'run_context.dart';
import '../../core/fs/user_home.dart';

/// A configured MCP server as the run sees it (R6). Never the URL, the
/// environment or the headers.
@immutable
class RunMcpServer {
  const RunMcpServer({
    required this.name,
    this.transport,
    this.state,
    this.tools,
    this.disabled = false,
  });

  final String name;

  /// `stdio`, `http`, `sse`.
  final String? transport;

  /// `connected`, `failed`… when known before the start.
  final String? state;
  final int? tools;

  /// Turned off for this run (`deniedMcpServers`, `mcp_servers={}`).
  final bool disabled;
}

/// A piece the app put in the prompt or in `--append-system-prompt` (R8):
/// only its [label] and the hash and size of [text] are kept.
@immutable
class RunAddition {
  const RunAddition(this.label, this.text);

  /// "modelo do prompt da etapa", "instruções de subagente: 2".
  final String label;
  final String text;
}

/// The ai-memory of the run (SPEC-098, R4): ids only, never the text.
@immutable
class RunAiMemory {
  const RunAiMemory({required this.hooksActive, this.passageIds = const []});

  final bool hooksActive;
  final List<String> passageIds;
}

/// What the app knows before starting an agent process (R1).
@immutable
class RunContextInput {
  const RunContextInput({
    required this.root,
    required this.provider,
    required this.model,
    String? cwd,
    this.home,
    this.cliVersion,
    this.effort,
    this.permissionMode,
    this.compactLimit,
    this.agent,
    this.stepKind,
    this.quotaDivert,
    this.specPath,
    this.stepBodies = const [],
    this.aiMemory,
    this.includeSkills = true,
    this.mcpServers = const [],
    this.mcpRules,
    this.additions = const [],
    this.at,
    String? memoryRoot,
  }) : cwd = cwd ?? root,
       memoryRoot = memoryRoot ?? cwd ?? root;

  /// Root of the checkout the agent works in: the workspace, or its
  /// worktree. Git, the project skills and the record's paths are relative
  /// to it.
  final String root;

  /// Where the process runs (worktree or a subfolder): nested instruction
  /// files between [root] and [cwd] apply (R2).
  final String cwd;
  final String? home;

  /// `claude` / `codex`.
  final String provider;
  final String model;
  final String? cliVersion;
  final String? effort;
  final String? permissionMode;

  /// Auto-compaction limit (`autoCompactWindow`, SPEC-087).
  final int? compactLimit;
  final String? agent;

  /// `StepKind.name` of the Orchestrator.
  final String? stepKind;

  /// SPEC-109 diversion (`quota`, `threshold`, `second_opinion`).
  final String? quotaDivert;

  /// Spec file, absolute or relative to [cwd].
  final String? specPath;

  /// Texts of the steps sent (`spec_steps.body`), in order (R3).
  final List<String> stepBodies;
  final RunAiMemory? aiMemory;

  /// Scan the Claude skill folders of the project and of [home] (R5).
  final bool includeSkills;
  final List<RunMcpServer> mcpServers;

  /// MCP tool rules in force (only their hash is kept).
  final McpRuleArgs? mcpRules;
  final List<RunAddition> additions;

  /// Start time (default: now).
  final DateTime? at;

  /// Folder whose `.promptorium/memoria.md` goes into the prompt (R4): the
  /// workspace root, where the step prompt reads it — not the worktree's
  /// copy, which may be behind (default: [cwd]).
  final String memoryRoot;
}

/// Runs `git` in a folder; returns stdout or null on failure.
typedef RunContextGit = Future<String?> Function(String dir, List<String> args);

/// Same folder, whatever the trailing slash.
bool _same(String a, String b) {
  String n(String p) =>
      p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  return n(a) == n(b);
}

/// The blob of [rel] in the checkout [dir] when it is committed and clean
/// there (null = not tracked, changed, or no git).
Future<String?> _blobOf(RunContextGit git, String dir, String rel) async {
  final out = await Future.wait([
    git(dir, ['ls-files', '-s', '-z', '--', rel]),
    git(dir, ['status', '--porcelain=v1', '-z', '--', rel]),
  ]);
  if ((out[1] ?? '').trim().isNotEmpty) return null;
  final rec = (out[0] ?? '').split('\x00').first;
  final tab = rec.indexOf('\t');
  if (tab < 0) return null;
  final parts = rec.substring(0, tab).split(' ');
  return parts.length >= 2 ? parts[1] : null;
}

Future<String?> _git(String dir, List<String> args) async {
  try {
    // `--no-optional-locks`: the record's `git status` never takes the
    // index lock a commit of the same worktree may need at that moment.
    final r = await Process.run('git', [
      '--no-optional-locks',
      '-C',
      dir,
      ...args,
    ], stdoutEncoding: utf8);
    return r.exitCode == 0 ? r.stdout as String : null;
  } on ProcessException {
    return null;
  }
}

String sha256Hex(List<int> bytes) => crypto.sha256.convert(bytes).toString();

int _lines(List<int> bytes) {
  if (bytes.isEmpty) return 0;
  var n = 0;
  for (final b in bytes) {
    if (b == 10) n++;
  }
  return bytes.last == 10 ? n : n + 1;
}

String _kib(int bytes) => bytes < 1024
    ? '$bytes B'
    : '${(bytes / 1024).toStringAsFixed(1).replaceAll('.', ',')} KiB';

/// Folders from [root] down to [cwd] (both included): where nested
/// instruction files apply. [cwd] outside [root] gives only [root].
List<String> _chain(String root, String cwd) {
  final rel = relativeToRoot(cwd, root);
  if (rel == '.' || isOutsideRoot(rel)) return [root];
  final out = [root];
  var cur = root;
  for (final part in rel.split('/')) {
    if (part.isEmpty) continue;
    cur = '$cur/$part';
    out.add(cur);
  }
  return out;
}

class _File {
  _File(this.abs, this.rel, this.bytes);
  final String abs;
  final String rel;
  final List<int> bytes;
}

Future<_File?> _read(String abs, String rel) async {
  final f = File(abs);
  try {
    if (!await f.exists()) return null;
    return _File(abs, rel, await f.readAsBytes());
  } on FileSystemException {
    return null;
  }
}

/// R14 (E2E B4): what a run with [input] would collect once its checkout
/// is back at [commit]. "Refazer etapa" resets the worktree to the start
/// of the step (`reset --hard` + `clean -fd`, then the uncommitted changes
/// of that moment), so the files the record reads (instructions, spec,
/// project skills) count as [commit] has them; the ignored ones stay as
/// they are (the reset keeps them) and so does the rest of [input] (model,
/// memory of the workspace root, MCP). Read from a scratch folder with a
/// scratch index: neither the worktree, its index nor the list of
/// worktrees is touched. When git cannot export, the checkout as it is.
Future<RunContext> collectRunContextAt(
  RunContextInput input,
  String commit,
) async {
  final root = input.root;
  final top = (await _git(root, ['rev-parse', '--show-toplevel']))?.trim();
  final gitDir = (await _git(root, [
    'rev-parse',
    '--absolute-git-dir',
  ]))?.trim();
  final prefix =
      (await _git(root, ['rev-parse', '--show-prefix']))?.trim() ?? '';
  if (top == null || top.isEmpty || gitDir == null || gitDir.isEmpty) {
    debugPrint('contexto da tentativa: sem repositório em $root');
    return collectRunContext(input);
  }
  final tmp = await Directory.systemTemp.createTemp('promptorium-redo-ctx-');
  try {
    final export = '${tmp.path}/tree';
    final index = '${tmp.path}/index';
    await Directory(export).create();
    Future<String?> scratch(String dir, List<String> args) async {
      try {
        final r = await Process.run(
          'git',
          [
            '--no-optional-locks',
            // Byte for byte as committed: the autocrlf=true of Git for
            // Windows would export CRLF and every file would look changed.
            '-c',
            'core.autocrlf=false',
            '--git-dir=$gitDir',
            '--work-tree=$export',
            ...args,
          ],
          workingDirectory: dir,
          environment: {'GIT_INDEX_FILE': index},
          stdoutEncoding: utf8,
        );
        if (r.exitCode != 0) {
          debugPrint(
            'contexto da tentativa: git ${args.first} falhou — '
            '${(r.stderr as String).trim()}',
          );
          return null;
        }
        final out = r.stdout as String;
        if (args.first != 'status') return out;
        // The scratch index is [commit]'s, HEAD is the branch's: what
        // differs between them is staged here, and says nothing of the
        // files, which are [commit]'s. Only the changes on disk count.
        return [
          for (final rec in out.split('\x00'))
            if (rec.length > 3 && rec[1] != ' ') rec,
        ].join('\x00');
      } on ProcessException catch (e) {
        debugPrint('contexto da tentativa: git não rodou — $e');
        return null;
      }
    }

    // [path] relative to [top] with `/`, null outside. git prints the long
    // name; the input may carry the 8.3 one of %TEMP% (Windows): compare
    // both expanded.
    String? relTop(String path) =>
        relativeWithin(top, path) ??
        (Platform.isWindows
            ? relativeWithin(longPath(top), longPath(path))
            : null);

    String? specRel;
    if (input.specPath case final p? when !isAbsolutePath(p)) {
      specRel = relTop('${input.cwd}/$p');
    }
    bool wanted(String path) {
      final name = path.split('/').last;
      return name == agentsMdName ||
          name == claudeMdName ||
          path == specRel ||
          path.startsWith('$prefix.claude/') ||
          path.startsWith('$prefix.agents/');
    }

    if (await scratch(export, ['read-tree', commit]) == null) {
      return await collectRunContext(input);
    }
    final listed = await _git(top, [
      'ls-tree',
      '-r',
      '-z',
      '--name-only',
      '--full-tree',
      commit,
    ]);
    if (listed == null) {
      debugPrint('contexto da tentativa: ls-tree de $commit falhou');
      return await collectRunContext(input);
    }
    final paths = [
      for (final p in listed.split('\x00'))
        if (p.isNotEmpty && wanted(p)) p,
    ];
    if (paths.isNotEmpty &&
        await scratch(export, [
              'checkout-index',
              '-f',
              '--prefix=$export/',
              '--',
              ...paths,
            ]) ==
            null) {
      return await collectRunContext(input);
    }
    // What the reset keeps: the ignored files the record reads.
    final ignored = await _git(top, [
      'ls-files',
      '-z',
      '-o',
      '-i',
      '--exclude-standard',
      '--',
      ':(glob)**/$agentsMdName',
      ':(glob)**/$claudeMdName',
      '$prefix.claude',
      '$prefix.agents',
    ]);
    for (final p in (ignored ?? '').split('\x00')) {
      if (p.isEmpty) continue;
      final from = File('$top/$p');
      if (!from.existsSync()) continue;
      final to = File('$export/$p');
      await to.parent.create(recursive: true);
      await from.copy(to.path);
    }

    String map(String path) {
      if (_same(path, top) || samePath(path, top)) return export;
      final rel = relTop(path);
      if (rel != null) return '$export/$rel';
      return path;
    }

    // The memory of another checkout (the workspace root) is not reset.
    final memoryHere =
        _same(input.memoryRoot, input.cwd) || _same(input.memoryRoot, root);
    final at = RunContextInput(
      root: map(root),
      cwd: map(input.cwd),
      memoryRoot: memoryHere ? map(input.memoryRoot) : input.memoryRoot,
      home: input.home,
      provider: input.provider,
      model: input.model,
      cliVersion: input.cliVersion,
      effort: input.effort,
      permissionMode: input.permissionMode,
      compactLimit: input.compactLimit,
      agent: input.agent,
      stepKind: input.stepKind,
      quotaDivert: input.quotaDivert,
      specPath: isAbsolutePath(input.specPath ?? '')
          ? map(input.specPath!)
          : input.specPath,
      stepBodies: input.stepBodies,
      aiMemory: input.aiMemory,
      includeSkills: input.includeSkills,
      mcpServers: input.mcpServers,
      mcpRules: input.mcpRules,
      additions: input.additions,
      at: input.at,
    );
    return await collectRunContext(
      at,
      git: (dir, args) => samePath(dir, export) || pathWithin(export, dir)
          ? scratch(dir, args)
          : _git(dir, args),
    );
  } finally {
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // A temp folder left behind is harmless.
    }
  }
}

/// Collects the record of a run (SPEC-121 R1–R9). Files are read in
/// parallel and git is asked once for every path (`ls-files -s` and
/// `status`), so a medium project stays well under 200 ms (R1). Never
/// throws: what cannot be read is left out. The result is already redacted
/// ([redactRunContext], R9).
Future<RunContext> collectRunContext(
  RunContextInput input, {
  RunContextGit git = _git,
}) async {
  final root = input.root;
  final at = input.at ?? DateTime.now();

  // ---- files ----
  final chain = _chain(root, input.cwd);
  final instrFutures = <Future<_File?>>[];
  for (final dir in chain) {
    final relDir = relativeToRoot(dir, root);
    String rel(String name) => relDir == '.' ? name : '$relDir/$name';
    instrFutures
      ..add(_read('$dir/$agentsMdName', rel(agentsMdName)))
      ..add(_read('$dir/$claudeMdName', rel(claudeMdName)));
  }
  String? specAbs;
  if (input.specPath case final p?) {
    specAbs = isAbsolutePath(p) ? p : '${input.cwd}/$p';
  }
  final specRel = specAbs == null
      ? null
      : relativeToRoot(specAbs, root, home: input.home);
  final results = await Future.wait([
    Future.wait(instrFutures),
    if (specAbs != null) _read(specAbs, specRel!) else Future.value(null),
    _read(
      '${input.memoryRoot}/${ProjectMemory.filePath}',
      ProjectMemory.filePath,
    ),
    if (input.includeSkills)
      SkillRepository(
        home: input.home,
        workspacePath: root,
      ).list().catchError((_) => <SkillEntry>[])
    else
      Future.value(<SkillEntry>[]),
  ]);
  final instr = [for (final f in results[0] as List<_File?>) ?f];
  final spec = results[1] as _File?;
  final memory = results[2] as _File?;
  final skills = results[3] as List<SkillEntry>;
  // The memory read from another checkout (the workspace root of a
  // worktree run) is looked up in git there.
  final memoryHere =
      _same(input.memoryRoot, input.cwd) || _same(input.memoryRoot, root);

  // ---- git, in one batch for every file ----
  final tracked = [
    for (final f in instr) f.rel,
    if (spec != null && !isOutsideRoot(spec.rel))
      spec.rel,
    if (memory != null && memoryHere) memory.rel,
  ];
  final gitDir = root;
  final gitOut = await Future.wait([
    tracked.isEmpty
        ? Future.value(null)
        : git(gitDir, ['ls-files', '-s', '-z', '--', ...tracked]),
    tracked.isEmpty
        ? Future.value(null)
        : git(gitDir, [
            'status',
            '--porcelain=v1',
            '-z',
            '--untracked-files=all',
            '--',
            ...tracked,
          ]),
    git(gitDir, ['rev-parse', 'HEAD']),
    // `status` prints paths from the top of the repository; `ls-files`
    // from [gitDir]. The prefix joins them when [root] is a subfolder.
    tracked.isEmpty
        ? Future.value(null)
        : git(gitDir, ['rev-parse', '--show-prefix']),
    memory == null || memoryHere
        ? Future.value(null)
        : _blobOf(git, input.memoryRoot, memory.rel),
  ]);
  final blobs = <String, String>{};
  for (final rec in (gitOut[0] ?? '').split('\x00')) {
    // `<mode> <blob> <stage>\t<path>`
    final tab = rec.indexOf('\t');
    if (tab < 0) continue;
    final parts = rec.substring(0, tab).split(' ');
    if (parts.length >= 2) blobs[rec.substring(tab + 1)] = parts[1];
  }
  final prefix = (gitOut[3] ?? '').trim();
  final dirty = <String>{};
  for (final rec in (gitOut[1] ?? '').split('\x00')) {
    if (rec.length <= 3) continue;
    final path = rec.substring(3);
    dirty.add(
      prefix.isNotEmpty && path.startsWith(prefix)
          ? path.substring(prefix.length)
          : path,
    );
  }
  final memoryBlob = gitOut[4];
  final head = gitOut[2]?.trim();
  String? cleanBlob(String rel) {
    if (dirty.contains(rel)) return null;
    return blobs[rel];
  }

  final items = <RunContextItem>[];

  // ---- R2 instructions ----
  final codex = input.provider == 'codex';
  var codexBytes = 0;
  for (final dir in chain) {
    final relDir = relativeToRoot(dir, root);
    String rel(String name) => relDir == '.' ? name : '$relDir/$name';
    final agents = instr.where((f) => f.rel == rel(agentsMdName)).firstOrNull;
    final claude = instr.where((f) => f.rel == rel(claudeMdName)).firstOrNull;
    for (final f in [?agents, ?claude]) {
      final attrs = <String, String>{};
      if (f == agents) {
        attrs[RunContextAttrs.agentsState] = agentsMdState(
          claude: claude == null
              ? null
              : utf8.decode(claude.bytes, allowMalformed: true),
          agents: utf8.decode(f.bytes, allowMalformed: true),
        ).name;
      }
      // The Codex reads the AGENTS.md chain up to 32 KiB (SPEC-113 R11).
      if (codex && f == agents) {
        final before = codexBytes;
        codexBytes += f.bytes.length;
        if (codexBytes > codexInstructionsLimit) {
          attrs[RunContextAttrs.cut] =
              '${codexInstructionsLimit - before < 0 ? 0 : codexInstructionsLimit - before}';
        }
      }
      items.add(
        RunContextItem(
          group: RunContextGroup.instructions,
          key: f.rel,
          label: f.rel,
          path: f.rel,
          size: f.bytes.length,
          lines: _lines(f.bytes),
          sha256: sha256Hex(f.bytes),
          blob: cleanBlob(f.rel),
          summary: '${_lines(f.bytes)} linhas · ${_kib(f.bytes.length)}',
          attrs: attrs,
        ),
      );
    }
  }

  // ---- R3 spec ----
  if (spec != null) {
    final inside = !isOutsideRoot(spec.rel);
    final isDirty = inside && dirty.contains(spec.rel);
    items.add(
      RunContextItem(
        group: RunContextGroup.spec,
        key: 'arquivo',
        label: spec.rel.split('/').last,
        path: spec.rel,
        size: spec.bytes.length,
        lines: _lines(spec.bytes),
        sha256: sha256Hex(spec.bytes),
        blob: inside ? cleanBlob(spec.rel) : null,
        summary: isDirty ? 'mudanças fora de commit' : null,
        attrs: {
          RunContextAttrs.head: ?head,
          if (isDirty) RunContextAttrs.dirty: 'sim',
        },
      ),
    );
  }
  if (input.stepBodies.isNotEmpty) {
    final text = input.stepBodies.join('\n\u0000\n');
    items.add(
      RunContextItem(
        group: RunContextGroup.spec,
        key: RunContextAttrs.stepsHash,
        label: 'etapas enviadas',
        size: utf8.encode(text).length,
        sha256: sha256Hex(utf8.encode(text)),
        summary: input.stepBodies.length == 1
            ? '1 etapa'
            : '${input.stepBodies.length} etapas',
      ),
    );
  }

  // ---- R4 memory ----
  if (memory != null) {
    items.add(
      RunContextItem(
        group: RunContextGroup.memory,
        key: memory.rel,
        label: 'memoria.md',
        path: memory.rel,
        size: memory.bytes.length,
        lines: _lines(memory.bytes),
        sha256: sha256Hex(memory.bytes),
        blob: memoryHere ? cleanBlob(memory.rel) : memoryBlob,
        summary: '${_lines(memory.bytes)} linhas',
      ),
    );
  }
  if (input.aiMemory case final m?) {
    final ids = [...m.passageIds]..sort();
    items.add(
      RunContextItem(
        group: RunContextGroup.memory,
        key: 'ai-memory',
        label: 'ai-memory',
        sha256: ids.isEmpty ? null : sha256Hex(utf8.encode(ids.join(','))),
        summary:
            '${m.hooksActive ? 'hooks ativos' : 'hooks desligados'} · '
            '${ids.length} ${ids.length == 1 ? 'passagem' : 'passagens'}',
        attrs: {if (ids.isNotEmpty) 'passagens': ids.join(',')},
      ),
    );
  }

  // ---- R5 skills ----
  for (final s in skills) {
    items.add(
      RunContextItem(
        group: RunContextGroup.skills,
        key: s.name,
        label: s.name,
        path: relativeToRoot(s.dir, root, home: input.home),
        sha256: s.hash,
        attrs: {RunContextAttrs.origin: s.isProject ? 'projeto' : 'usuario'},
      ),
    );
  }

  // ---- R6 MCP ----
  for (final s in input.mcpServers) {
    items.add(
      RunContextItem(
        group: RunContextGroup.mcp,
        key: s.name,
        label: s.name,
        summary: s.disabled ? 'desligado nesta execução' : null,
        attrs: {
          RunContextAttrs.transport: ?s.transport,
          RunContextAttrs.state: s.disabled ? 'desligado' : (s.state ?? ''),
          if (s.tools != null) RunContextAttrs.tools: '${s.tools}',
        }..removeWhere((_, v) => v.isEmpty),
      ),
    );
  }
  if (input.mcpRules case final r?
      when r.allowed.isNotEmpty || r.disallowed.isNotEmpty) {
    final text = [
      for (final a in [...r.allowed]..sort()) '+$a',
      for (final d in [...r.disallowed]..sort()) '-$d',
    ].join('\n');
    items.add(
      RunContextItem(
        group: RunContextGroup.mcp,
        key: 'regras',
        label: 'regras por ferramenta',
        sha256: sha256Hex(utf8.encode(text)),
        summary:
            '${r.allowed.length} permitidas · ${r.disallowed.length} bloqueadas',
      ),
    );
  }

  // ---- R7 execution ----
  void exec(String key, String label, Object? value) {
    if (value == null || '$value'.isEmpty) return;
    items.add(
      RunContextItem(
        group: RunContextGroup.execution,
        key: key,
        label: label,
        summary: '$value',
      ),
    );
  }

  exec(RunExecKeys.provider, 'provedor', input.provider);
  exec(RunExecKeys.cliVersion, 'versão da CLI', input.cliVersion);
  exec(RunExecKeys.model, 'modelo', input.model);
  exec(RunExecKeys.effort, 'esforço', input.effort);
  exec(RunExecKeys.permissionMode, 'modo de permissão', input.permissionMode);
  exec(RunExecKeys.compactLimit, 'compactação', input.compactLimit);
  exec(RunExecKeys.agent, 'agente', input.agent);
  exec(RunExecKeys.stepKind, 'tipo da etapa', input.stepKind);
  exec(RunExecKeys.quotaDivert, 'desvio de cota', input.quotaDivert);

  // ---- R8 additions ----
  final seen = <String, int>{};
  for (final a in input.additions) {
    if (a.text.isEmpty) continue;
    final n = (seen[a.label] = (seen[a.label] ?? 0) + 1);
    final bytes = utf8.encode(a.text);
    items.add(
      RunContextItem(
        group: RunContextGroup.additions,
        key: n == 1 ? a.label : '${a.label} ($n)',
        label: a.label,
        size: bytes.length,
        sha256: sha256Hex(bytes),
        summary: _kib(bytes.length),
      ),
    );
  }

  return redactRunContext(
    RunContext(items: items, at: at),
    root: root,
    home: input.home,
  );
}

/// The mask of a field that looks like a secret (R9).
const runContextMask = '•••';

/// R9: every text of the record goes through the rules of the Vigia de
/// segredos (SPEC-085); a field with a finding becomes [runContextMask].
/// Absolute paths become relative to [root], `~/…` under [home], or only
/// their last part elsewhere.
RunContext redactRunContext(
  RunContext context, {
  required String root,
  String? home,
}) {
  String path(String p) {
    if (!p.startsWith('/') && !RegExp(r'^[A-Za-z]:[\\/]').hasMatch(p)) {
      return p;
    }
    final rel = relativeToRoot(p, root, home: home);
    if (!rel.startsWith('/') && !RegExp(r'^[A-Za-z]:').hasMatch(rel)) {
      return rel;
    }
    return '…/${rel.replaceAll('\\', '/').split('/').last}';
  }

  // One synthetic diff, one added line per field, scanned once.
  final fields = <String>[];
  int add(String? s) {
    if (s == null || s.isEmpty) return -1;
    fields.add(s.replaceAll('\n', ' '));
    return fields.length;
  }

  final refs = <(int, int, int, int, Map<String, int>)>[];
  final pathed = [
    for (final i in context.items)
      i.path == null ? i : i.copyWith(path: path(i.path!)),
  ];
  for (final i in pathed) {
    refs.add((
      add(i.key),
      add(i.label),
      add(i.summary),
      add(i.path),
      {for (final e in i.attrs.entries) e.key: add(e.value)},
    ));
  }
  final flagged = <int>{};
  if (fields.isNotEmpty) {
    // One file per field: the scanner reports a value once per file.
    final diff = StringBuffer();
    for (var n = 1; n <= fields.length; n++) {
      diff
        ..writeln('diff --git a/campo$n.txt b/campo$n.txt')
        ..writeln('+++ b/campo$n.txt')
        ..writeln('@@ -0,0 +1,1 @@')
        ..writeln('+${fields[n - 1]}');
    }
    final scan = scanSecrets(diff.toString(), salt: 'run-context');
    for (final f in scan.findings) {
      final m = RegExp(r'^campo(\d+)\.txt$').firstMatch(f.path);
      if (m != null) flagged.add(int.parse(m[1]!));
    }
  }
  if (flagged.isEmpty) {
    return RunContext(at: context.at, items: pathed);
  }
  String? mask(String? s, int n) => flagged.contains(n) ? runContextMask : s;
  final out = <RunContextItem>[];
  for (var k = 0; k < pathed.length; k++) {
    final i = pathed[k];
    final (key, label, summary, p, attrs) = refs[k];
    out.add(
      RunContextItem(
        group: i.group,
        // Stable across runs (not the position): a short hash of the key.
        key: flagged.contains(key)
            ? '$runContextMask${sha256Hex(utf8.encode(i.key)).substring(0, 8)}'
            : i.key,
        label: mask(i.label, label)!,
        path: mask(i.path, p),
        size: i.size,
        lines: i.lines,
        sha256: i.sha256,
        blob: i.blob,
        summary: mask(i.summary, summary),
        evidence: i.evidence,
        attrs: {
          for (final e in i.attrs.entries) e.key: mask(e.value, attrs[e.key]!)!,
        },
      ),
    );
  }
  return RunContext(at: context.at, items: out);
}
