import 'dart:async';
import 'dart:io';

import 'package:yaml/yaml.dart';

import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/repos/sessions_repo.dart';
import '../../data/repos/specs_repo.dart';
import '../project/project_service.dart' show TrashFolder, trashFolderProvider;
import '../project/project_config.dart';
import '../issues/issue_sync.dart' show issueSyncProvider;
import '../project/spec_auto_planner.dart';
import '../sessions/session_manager.dart' show slugify;
import 'spec_file.dart';

export 'spec_file.dart';

class SpecException implements Exception {
  const SpecException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Next `SPEC-NNN` of the workspace: 1 + the highest number found in the
/// `specs` table or in `<workspace>/specs/SPEC-*`. [kind] vibe gives the
/// next `VIBE-NNN`, from `docs/vibe/` (SPEC-069 R3): the series never meet.
Future<String> nextSpecCode(
  SpecsRepo repo,
  Workspace workspace, {
  SpecKind kind = SpecKind.spec,
}) async {
  var max = await repo.maxNumber(workspace.id, kind: kind);
  final config = ProjectConfig.loadSync(workspace.path);
  final dir = Directory(
    '${workspace.path}/${kind == SpecKind.vibe ? config.vibeDir : config.specsDir}',
  );
  if (await dir.exists()) {
    final re = RegExp('^${kind.prefix}-(\\d+)');
    await for (final f in dir.list()) {
      final name = f.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final m = re.firstMatch(name);
      if (m != null) max = math.max(max, int.parse(m.group(1)!));
    }
  }
  return '${kind.prefix}-${(max + 1).toString().padLeft(3, '0')}';
}

/// Spec files of a workspace (`specs/SPEC-*.md`) ↔ `specs` table.
class SpecService {
  SpecService(
    this._repo, {
    SessionsRepo? sessions,
    TrashFolder? trash,
    this.onIssues,
    this.onDone,
    this.onDeleted,
    this.onSaved,
  })
    // ignore: prefer_initializing_formals
    : _sessions = sessions,
       // ignore: prefer_initializing_formals
       _trash = trash;

  final void Function(int workspaceId, List<String> issues)? onIssues;

  /// A spec reached "concluída", whatever the path: "Marcar como finalizada",
  /// the end of the review, the verification or the file (SPEC-037 R13).
  final Future<void> Function(Workspace ws, Spec spec)? onDone;

  /// A spec was deleted ("Excluir"): SPEC-112 R15 frees what it was paying.
  final Future<void> Function(Spec spec)? onDeleted;

  /// The app wrote the file of a spec ([save]): SPEC-116 R11 follows it
  /// with the issue.
  final void Function(Workspace ws, Spec spec)? onSaved;
  Future<void> _syncTail = Future<void>.value();
  final Map<int, List<String>> issues = {};
  List<String>? _collecting;

  void _issue(String message) => _collecting?.add(message);

  final SpecsRepo _repo;
  final SessionsRepo? _sessions;
  bool _firstReading = false;
  final TrashFolder? _trash;

  /// Reads `specs/SPEC-*.md`, inserts the files missing from the table and
  /// updates title / status / path of the others (the file is the source).
  /// Rows whose file disappeared are kept (shown as "arquivo ausente").
  Future<void> sync(Workspace ws) {
    final previous = _syncTail;
    final next = previous.catchError((Object _) {}).then((_) => _sync(ws));
    _syncTail = next;
    return next;
  }

  Future<void> _sync(Workspace ws) async {
    final foundIssues = <String>[];
    _collecting = foundIssues;
    try {
      final config = ProjectConfig.loadSync(ws.path);
      // SPEC-069 R3: the VIBEs are read like the specs, from their folder.
      final folders = <(String, SpecKind)>[
        (config.specsDir, SpecKind.spec),
        if (config.vibeDir != config.specsDir) (config.vibeDir, SpecKind.vibe),
      ];
      final candidates =
          <String, List<({String rel, SpecDocument doc, SpecKind kind})>>{};
      for (final (folder, kind) in folders) {
        final dir = Directory('${ws.path}/$folder');
        if (!await dir.exists()) continue;
        await _collect(dir, folder, kind, candidates);
      }
      if (candidates.isEmpty &&
          !await Directory('${ws.path}/${config.specsDir}').exists()) {
        return;
      }
      final codes = candidates.keys.toList()..sort();
      // SPEC-068 R7: a new spec waits in the Bandeja, except on the first
      // reading of a project (its approved specs go to the Quadro, as
      // before the Bandeja).
      _firstReading = await _repo.isEmpty(ws.id);
      for (final code in codes) {
        final entry = MapEntry(code, candidates[code]!);
        if (entry.value.length != 1) {
          _issue(
            '${entry.key}: código duplicado em ${entry.value.map((x) => x.rel).join(', ')}.',
          );
          continue;
        }
        final file = entry.value.single;
        await _upsert(
          ws,
          code: entry.key,
          rel: file.rel,
          doc: file.doc,
          kind: file.kind,
        );
      }
      for (final spec in await _repo.watchByWorkspace(ws.id).first) {
        if (!_fileFor(ws, spec).existsSync()) {
          _issue('${spec.code}: arquivo ausente (${spec.path}).');
        }
      }
    } finally {
      _firstReading = false;
      issues[ws.id] = List.unmodifiable(foundIssues);
      _collecting = null;
      onIssues?.call(ws.id, issues[ws.id]!);
    }
  }

  Future<void> _collect(
    Directory dir,
    String folder,
    SpecKind kind,
    Map<String, List<({String rel, SpecDocument doc, SpecKind kind})>>
    candidates,
  ) async {
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File || !f.path.toLowerCase().endsWith('.md')) continue;
      final name = f.uri.pathSegments.last;
      // Editor and atomic-save leftovers (`.#x.md`, `~x.md`) are not specs.
      if (name.startsWith('.') || name.startsWith('~')) continue;
      final rel = '$folder/$name';
      try {
        final text = await f.readAsString();
        final doc = SpecDocument.parse(text);
        final nameCode = specCodeFromFileName(name, kind: kind);
        if (text.trimLeft().startsWith('---')) {
          final match = RegExp(
            r'^---\s*\r?\n([\s\S]*?)^---\s*$',
            multiLine: true,
          ).firstMatch(text);
          if (match == null || loadYaml(match.group(1)!) is! YamlMap) {
            if (nameCode != null) _issue('$rel: frontmatter inválido.');
            continue;
          }
        }
        final code = _codeOf(doc, name, kind);
        if (code == null) continue;
        if (doc.id != null &&
            (!RegExp('^${kind.prefix}-\\d+\$').hasMatch(doc.id!) ||
                (nameCode != null && doc.id != nameCode))) {
          _issue('$rel: ID divergente ou inválido.');
          continue;
        }
        if (doc.rawStatus != null && doc.status == null) {
          _issue('$rel: status desconhecido (${doc.rawStatus}).');
          continue;
        }
        candidates.putIfAbsent(code, () => []).add((
          rel: rel,
          doc: doc,
          kind: kind,
        ));
      } on YamlException {
        _issue('$rel: YAML inválido.');
      } on FileSystemException {
        _issue('$rel: não foi possível ler o arquivo.');
      } on FormatException {
        _issue('$rel: conteúdo inválido; use Markdown em UTF-8.');
      }
    }
  }

  Future<bool> hasOperation(Spec spec) async {
    if (spec.stage == SpecStage.running ||
        spec.stage == SpecStage.review ||
        spec.worktreePath != null) {
      return true;
    }
    final sessions = await _sessions?.bySpec(spec.id) ?? const <Session>[];
    return sessions.any((s) => !s.status.isTerminal);
  }

  static String? _codeOf(SpecDocument doc, String fileName, SpecKind kind) {
    final id = doc.id;
    if (id != null && RegExp('^${kind.prefix}-\\d+\$').hasMatch(id)) {
      return id;
    }
    return specCodeFromFileName(fileName, kind: kind);
  }

  Future<Spec> _upsert(
    Workspace ws, {
    required String code,
    required String rel,
    required SpecDocument doc,
    SpecKind? kind,
  }) async {
    final title = doc.title ?? code;
    // The folder decides the series; the frontmatter `kind` follows it.
    final k = kind ?? SpecKind.ofCode(code) ?? doc.kind;
    final reqs = doc.requirements;
    final existing = await _repo.getByCode(ws.id, code);
    if (existing == null) {
      return _repo.insert(
        workspaceId: ws.id,
        code: code,
        title: title,
        path: rel,
        status: doc.status ?? SpecStatus.draft,
        requirements: reqs,
        dependsOn: doc.dependsOn,
        phase: doc.phase,
        hasPlan: doc.design != null,
        inTray: !_firstReading,
        kind: k,
        agentSession: doc.agentSession,
        issueNumber: doc.issue,
      );
    }
    var status = doc.status ?? existing.status;
    var stage = existing.stage;
    final finishing =
        status == SpecStatus.done || status == SpecStatus.archived;
    if (finishing && stage != SpecStage.done) {
      if (await hasOperation(existing)) {
        _issue(
          '$code: conclusão declarada no arquivo conflita com execução, revisão ou worktree. Resolva a operação antes de concluir.',
        );
        status = existing.status;
      } else {
        stage = SpecStage.done;
      }
    } else if (!finishing && stage == SpecStage.done && doc.status != null) {
      _issue(
        '$code: documento não declara conclusão; use Reabrir para devolver ao backlog.',
      );
      status = existing.status;
    }
    // `depende-de` absent from the file keeps the stored list (written by
    // the schema v8 migration or the Projeto screen until the next save).
    final deps = doc.hasDependsOn ? doc.dependsOn : existing.dependsOn;
    // SPEC-068 R8: approving keeps the spec in the Bandeja (a spec that
    // was a draft before the Bandeja existed included) until it is taken.
    // "Reabrir" (from concluded) goes back to the Quadro, not here.
    final toTray =
        status == SpecStatus.approved &&
        const {
          SpecStatus.draft,
          SpecStatus.review,
          SpecStatus.idea,
        }.contains(existing.status) &&
        stage == SpecStage.backlog &&
        !existing.inTray &&
        k == SpecKind.spec;
    if (existing.title != title ||
        existing.path != rel ||
        existing.status != status ||
        existing.stage != stage ||
        existing.phase != doc.phase ||
        existing.hasPlan != (doc.design != null) ||
        !_sameReqs(existing.requirements, reqs) ||
        existing.dependsOn.join(',') != deps.join(',') ||
        existing.kind != k ||
        existing.agentSession != doc.agentSession ||
        existing.issueNumber != doc.issue ||
        toTray) {
      // SPEC-074 R1: another issue (or none) forgets what the app knew of
      // the old one.
      final otherIssue = existing.issueNumber != doc.issue;
      await _repo.update(
        existing.id,
        SpecsCompanion(
          inTray: toTray ? const Value(true) : const Value.absent(),
          title: Value(title),
          path: Value(rel),
          status: Value(status),
          stage: Value(stage),
          phase: Value(doc.phase),
          requirements: Value(reqs),
          dependsOn: Value(deps),
          hasPlan: Value(doc.design != null),
          kind: Value(k),
          agentSession: Value(doc.agentSession),
          issueNumber: Value(doc.issue),
          issueState: otherIssue ? const Value(null) : const Value.absent(),
          issueClosedAt: otherIssue ? const Value(null) : const Value.absent(),
          issueClosedBy: otherIssue ? const Value(null) : const Value.absent(),
          issueCommentPending: otherIssue
              ? const Value(false)
              : const Value.absent(),
        ),
      );
    }
    final saved = (await _repo.getById(existing.id))!;
    if (status == SpecStatus.done &&
        existing.status != SpecStatus.done &&
        stage == SpecStage.done) {
      await onDone?.call(ws, saved);
    }
    return saved;
  }

  static bool _sameReqs(List<SpecRequirement> a, List<SpecRequirement> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Relative paths a spec may have: a `.md` file in a plain folder of the
  /// workspace (no `..`, no absolute path, not inside `.git` /
  /// `.promptorium`) — guards against a row pointing outside the workspace
  /// (path traversal). The folder is configurable and may change over time,
  /// so older specs keep their path.
  static final _specPath = RegExp(
    r'^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*/[A-Za-z0-9._ -]+\.md$',
  );

  static bool isSafeSpecPath(String rel) {
    if (!_specPath.hasMatch(rel)) return false;
    final parts = rel.split('/');
    return !parts.any((p) => p == '.' || p == '..') &&
        parts.first != '.git' &&
        parts.first != '.promptorium';
  }

  File fileOf(Workspace ws, Spec spec) {
    if (!isSafeSpecPath(spec.path)) {
      throw SpecException('Caminho de spec inválido: ${spec.path}');
    }
    return _fileFor(ws, spec);
  }

  /// The file of [spec]: in the workspace, or, before the merge, in its
  /// worktree. A VIBE (and the spec it becomes, SPEC-069 R3, R8) is written
  /// in its own worktree and reaches the workspace only with the merge.
  static File _fileFor(Workspace ws, Spec spec) {
    final root = File('${ws.path}/${spec.path}');
    final wt = spec.worktreePath;
    if (root.existsSync() || wt == null) return root;
    final own = File('$wt/${spec.path}');
    return own.existsSync() ? own : root;
  }

  /// File text (null when the file does not exist).
  Future<String?> read(Workspace ws, Spec spec) async {
    final f = fileOf(ws, spec);
    if (!await f.exists()) return null;
    return f.readAsString();
  }

  /// [read], synchronous: a spec file is small, and the caller must not
  /// wait on other IO before it (text-base of a refine conversation,
  /// SPEC-026 R8).
  String? readSync(Workspace ws, Spec spec) {
    final f = fileOf(ws, spec);
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  /// Writes [text] (temporary file + rename) and refreshes the row. Stored
  /// dependencies missing from the file are written to its frontmatter.
  Future<Spec> save(
    Workspace ws,
    Spec spec,
    String text, {
    String? expectedText,
  }) async {
    if (expectedText != null && await read(ws, spec) != expectedText) {
      throw const SpecException(
        'O documento mudou antes da gravação. Verifique novamente.',
      );
    }
    // SPEC-063 R2: a variation of `depende-de` is written with the right
    // name.
    text = SpecDocument.parse(text).withCanonicalDependsOn();
    final current = SpecDocument.parse(text);
    if (!current.hasDependsOn && spec.dependsOn.isNotEmpty) {
      text = current.withMeta(dependsOn: spec.dependsOn);
    }
    final f = fileOf(ws, spec);
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.promptorium-tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
    final doc = SpecDocument.parse(text);
    final saved = await _upsert(ws, code: spec.code, rel: spec.path, doc: doc);
    onSaved?.call(ws, saved);
    return saved;
  }

  /// "Nova spec": `specs/SPEC-NNN-<slug>.md` with [body], or the text
  /// [render] builds for the new code (default template).
  ///
  /// [agentSession]: a spec the agent created through the Promptorium MCP
  /// (SPEC-052 R6): `origem: agente` and `sessao: <id>` in the frontmatter,
  /// written after the queued syncs (two calls never race on a number).
  ///
  /// [inTray]: a new spec waits in the Bandeja (SPEC-068); the roadmap of
  /// "Criar projeto" passes false so its specs land on the Quadro's
  /// Backlog (SPEC-071 R22).
  Future<Spec> create(
    Workspace ws, {
    required String title,
    String? body,
    String Function(String code)? render,
    String? agentSession,
    bool inTray = true,
    Future<void> Function(String code)? attach,
  }) {
    if (agentSession == null) {
      return _create(
        ws,
        title: title,
        body: body,
        render: render,
        inTray: inTray,
        attach: attach,
      );
    }
    return _serial(
      () => _create(
        ws,
        title: title,
        body: body,
        render: render,
        agentSession: agentSession,
        inTray: inTray,
        attach: attach,
      ),
    );
  }

  Future<Spec> _create(
    Workspace ws, {
    required String title,
    String? body,
    String Function(String code)? render,
    String? agentSession,
    bool inTray = true,
    Future<void> Function(String code)? attach,
  }) async {
    final t = title.trim();
    if (t.isEmpty) throw const SpecException('Informe o título da spec.');
    final code = await nextSpecCode(_repo, ws);
    final slug = slugify(t, maxLength: 40);
    final rel =
        '${ProjectConfig.loadSync(ws.path).specsDir}/$code${slug.isEmpty ? '' : '-$slug'}.md';
    final file = File('${ws.path}/$rel');
    await file.parent.create(recursive: true);
    // Exclusive create: a second click racing on the same number fails here
    // instead of overwriting the first draft.
    try {
      await file.create(exclusive: true);
    } on FileSystemException {
      throw SpecException('O arquivo $rel já existe.');
    }
    var text =
        body ?? render?.call(code) ?? newSpecMarkdown(code: code, title: t);
    if (agentSession != null) {
      text = SpecDocument.parse(text).withMeta(
        fields: {specOriginKey: specOriginAgent, specSessionKey: agentSession},
      );
    }
    try {
      // SPEC-083 R10: files that go with the spec (the prints), written
      // with the code just reserved; a failure creates nothing.
      if (attach != null) await attach(code);
      await file.writeAsString(text);
    } catch (_) {
      // SPEC-039 R6: an empty file would take the code of the next try.
      await file.delete().catchError((Object _) => file);
      rethrow;
    }
    final doc = SpecDocument.parse(text);
    final existing = await _repo.getByCode(ws.id, code);
    if (existing != null) {
      final spec = await _upsert(ws, code: code, rel: rel, doc: doc);
      if (spec.inTray == inTray) return spec;
      await _repo.setInTray([spec.id], inTray);
      return await _repo.getById(spec.id) ?? spec;
    }
    return _repo.insert(
      workspaceId: ws.id,
      code: code,
      title: doc.title ?? t,
      path: rel,
      status: doc.status ?? SpecStatus.draft,
      requirements: doc.requirements,
      dependsOn: doc.dependsOn,
      phase: doc.phase,
      hasPlan: doc.design != null,
      inTray: inTray,
      agentSession: doc.agentSession,
      issueNumber: doc.issue,
    );
  }

  /// Runs [action] after the queued syncs, so a sync never sees the file
  /// and the row halfway through a manual change.
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _syncTail.catchError((Object _) {}).then((_) => action());
    _syncTail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// "Marcar como finalizada" (SPEC-019 R8): `status: concluida` in the
  /// frontmatter, with the stage and status [reopen] restores, then
  /// `done` / `done` in the table. The file is the source: the next sync
  /// reads the same conclusion and changes nothing.
  Future<Spec> markDone(Workspace ws, Spec spec) => _serial(() async {
    final current = await _repo.getById(spec.id) ?? spec;
    if (current.stage == SpecStage.done) {
      throw SpecException('${spec.code} já está concluída.');
    }
    if (await hasOperation(current)) {
      throw const SpecException(
        'Resolva a operação em andamento antes de finalizar.',
      );
    }
    final text = await read(ws, current);
    if (text == null) throw const SpecException('Arquivo ausente.');
    final previousStatus =
        current.status == SpecStatus.done ||
            current.status == SpecStatus.archived
        ? SpecStatus.approved
        : current.status;
    final saved = await save(
      ws,
      current,
      SpecDocument.parse(text).withMeta(
        status: SpecStatus.done,
        fields: {
          SpecDocument.previousStageKey: current.stage.name,
          SpecDocument.previousStatusKey: specStatusValue(previousStatus),
        },
      ),
      expectedText: text,
    );
    if (saved.stage != SpecStage.done || saved.status != SpecStatus.done) {
      await _repo.update(
        spec.id,
        const SpecsCompanion(
          status: Value(SpecStatus.done),
          stage: Value(SpecStage.done),
        ),
      );
    }
    return (await _repo.getById(spec.id))!;
  });

  /// "Reabrir" (SPEC-019 R9): back to the stage and status saved by
  /// [markDone] (none saved: `backlog` / `aprovada`), written to the
  /// frontmatter first.
  Future<Spec> reopen(Workspace ws, Spec spec) => _serial(() async {
    final current = await _repo.getById(spec.id) ?? spec;
    if (await hasOperation(current)) {
      throw const SpecException(
        'Resolva a operação em andamento antes de reabrir.',
      );
    }
    final text = await read(ws, current);
    if (text == null) throw const SpecException('Arquivo ausente.');
    final doc = SpecDocument.parse(text);
    final stage = doc.previousStage ?? SpecStage.backlog;
    final status = doc.previousStatus ?? SpecStatus.approved;
    // Publish an explicit reopening only after the document has been saved.
    await save(
      ws,
      current,
      doc.withMeta(
        status: status,
        fields: const {
          SpecDocument.previousStageKey: null,
          SpecDocument.previousStatusKey: null,
        },
      ),
      expectedText: text,
    );
    await _repo.update(
      spec.id,
      SpecsCompanion(status: Value(status), stage: Value(stage)),
    );
    return (await _repo.getById(spec.id))!;
  });

  /// "Clonar para alterar": a new draft spec with the text of [spec] minus
  /// the requirements in [doneIds], depending on [spec].
  Future<Spec> cloneForChange(
    Workspace ws,
    Spec spec, {
    required Set<String> doneIds,
  }) async {
    final text = await read(ws, spec);
    if (text == null) throw SpecException('O arquivo ${spec.path} não existe.');
    final title = '${SpecDocument.parse(text).title ?? spec.title} (alteração)';
    return create(
      ws,
      title: title,
      render: (code) => cloneSpecText(
        text,
        newCode: code,
        originalCode: spec.code,
        doneIds: doneIds,
      ),
    );
  }

  /// "Arquivar": a finished spec leaves the lists (`status: arquivada`).
  /// [restore] puts it back as concluded.
  Future<Spec> archive(Workspace ws, Spec spec, {bool restore = false}) async {
    if (!restore && spec.stage != SpecStage.done) {
      throw SpecException('${spec.code} ainda não foi concluída.');
    }
    final text = await read(ws, spec);
    if (text == null) throw SpecException('O arquivo ${spec.path} não existe.');
    final status = restore ? SpecStatus.done : SpecStatus.archived;
    return save(ws, spec, SpecDocument.parse(text).withMeta(status: status));
  }

  /// Codes of the specs that list [spec] in `depende-de`.
  Future<List<String>> dependentsOf(Workspace ws, Spec spec) async => [
    for (final o in await _repo.watchByWorkspace(ws.id).first)
      if (o.id != spec.id && o.dependsOn.contains(spec.code)) o.code,
  ];

  /// "Excluir": only a spec never executed. The file goes to the trash
  /// (recoverable) and the row is removed.
  Future<void> delete(Workspace ws, Spec spec) async {
    final sessions = await _sessions?.bySpec(spec.id) ?? const [];
    if (spec.stage != SpecStage.backlog ||
        spec.worktreePath != null ||
        sessions.isNotEmpty) {
      throw SpecException(
        '${spec.code} já foi executada: arquive em vez de excluir.',
      );
    }
    final f = fileOf(ws, spec);
    if (await f.exists()) {
      final trash = _trash;
      if (trash == null) throw const SpecException('Lixeira indisponível.');
      await trash(f.path);
    }
    await _repo.delete(spec.id);
    await onDeleted?.call(spec);
  }

  /// "Aprovar spec": `status: aprovada` in the frontmatter of [text] (the
  /// editor content, unsaved changes included), saved to disk.
  Future<({Spec spec, String text})> approve(
    Workspace ws,
    Spec spec,
    String text,
  ) async {
    final updated = SpecDocument.parse(text)
        .withMeta(id: spec.code, status: SpecStatus.approved);
    final saved = await save(ws, spec, updated);
    return (spec: saved, text: updated);
  }
}

final specServiceProvider = Provider(
  (ref) => SpecService(
    ref.watch(specsRepoProvider),
    sessions: ref.watch(sessionsRepoProvider),
    trash: ref.watch(trashFolderProvider),
    onIssues: (id, issues) {
      if (ref.mounted) {
        ref.read(specSyncIssuesProvider.notifier).set(id, issues);
      }
    },
    onDone: (ws, spec) async {
      if (ref.mounted) {
        await ref.read(specAutoPlannerProvider.notifier).specFinished(ws, spec);
      }
    },
    // SPEC-112 R15, P7: the debts go back to open.
    onDeleted: (spec) => ref.read(debtLinksRepoProvider).releaseSpec(spec.id),
    // SPEC-116 R11: a linked spec saved by the app updates its issue.
    onSaved: (ws, spec) {
      if (ref.mounted && spec.issueNumber != null) {
        unawaited(ref.read(issueSyncProvider).specSaved(ws, spec));
      }
    },
  ),
);

/// "Arquivadas": show the archived specs in the Specs list and the Quadro.
class ShowArchived extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => state = !state;
}

final showArchivedProvider = NotifierProvider<ShowArchived, bool>(
  ShowArchived.new,
);

/// Spec selected in the Specs screen (null = first of the list).
class SelectedSpec extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;
}

final selectedSpecProvider = NotifierProvider<SelectedSpec, int?>(
  SelectedSpec.new,
);

/// Spec whose plan the Specs screen generates as soon as it opens it
/// ("Planejar" of the Quadro's warning, SPEC-017 R3).
final pendingDesignProvider = NotifierProvider<SelectedSpec, int?>(
  SelectedSpec.new,
);

/// Spec whose "Responder perguntas" the Specs screen opens as soon as it
/// opens it (the box "Para você", SPEC-123 R2: open questions).
final pendingQuestionsProvider = NotifierProvider<SelectedSpec, int?>(
  SelectedSpec.new,
);

class SpecSyncIssues extends Notifier<Map<int, List<String>>> {
  @override
  Map<int, List<String>> build() => {};
  void set(int id, List<String> issues) => state = {...state, id: issues};
}

final specSyncIssuesProvider =
    NotifierProvider<SpecSyncIssues, Map<int, List<String>>>(
      SpecSyncIssues.new,
    );
