// SPEC-117 · Contrato compartilhado pelas tarefas do bug finder.
//
// T1 (núcleo) implementa [BugScanApi] e [BugStore]; T2 implementa
// [BugProver]; T4 implementa [BugDismissals] e [BugActions]; T3 (telas) e
// T5 (agendamento) só consomem. Cada tarefa troca APENAS a linha do seu
// provider no fim deste arquivo. Mudar o resto exige combinar com as outras.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/app_database.dart' show Workspace;
import 'bug_actions.dart' show BugActionService; // T4
import 'bug_dismissals.dart' show BugDismissalsFile; // T4
import 'bug_prover.dart'; // T2
import 'bug_scan_service.dart' show BugScanService, driftBugStoreProvider; // T1

// --- enums ------------------------------------------------------------------

/// The seven focuses (R3). [key] is persisted (banco e config.yml).
enum BugFocus {
  concurrency('concorrencia', 'Concorrência e async'),
  nulls('nulos', 'Nulos e limites'),
  swallowedErrors('erros', 'Erros engolidos'),
  resources('recursos', 'Recursos não liberados'),
  security('seguranca', 'Segurança'),
  logic('logica', 'Lógica e casos de borda'),
  performance('desempenho', 'Desempenho');

  const BugFocus(this.key, this.label);
  final String key;
  final String label;

  /// Marked by default: all but performance (R3).
  static List<BugFocus> get defaults =>
      values.where((f) => f != BugFocus.performance).toList();

  static BugFocus? fromKey(String? key) {
    for (final f in values) {
      if (f.key == key) return f;
    }
    return null;
  }
}

/// The harm if it happens (R10). Lower [rank] = worse.
enum BugSeverity {
  critical('critico', 'crítico', 0),
  high('alto', 'alto', 1),
  medium('medio', 'médio', 2),
  low('baixo', 'baixo', 3);

  const BugSeverity(this.key, this.label, this.rank);
  final String key;
  final String label;
  final int rank;

  /// High or critical: proved by a test (R7), notified when scheduled (R21).
  bool get serious => rank <= 1;

  static BugSeverity? fromKey(String? key) {
    for (final s in values) {
      if (s.key == key) return s;
    }
    return null;
  }
}

/// The chance it is a real bug (R10).
enum BugConfidence {
  high('alta', 'alta', 3),
  medium('media', 'média', 2),
  low('baixa', 'baixa', 1);

  const BugConfidence(this.key, this.label, this.level);
  final String key;
  final String label;

  /// 3 = high; the bars of the badge.
  final int level;

  static BugConfidence? fromKey(String? key) {
    for (final c in values) {
      if (c.key == key) return c;
    }
    return null;
  }
}

/// R4.
enum BugScanDepth {
  quick('rapida', 'Rápida'),
  standard('padrao', 'Padrão'),
  deep('profunda', 'Profunda');

  const BugScanDepth(this.key, this.label);
  final String key;
  final String label;

  /// The refuting pass runs (R6).
  bool get verifies => this != BugScanDepth.quick;

  static BugScanDepth? fromKey(String? key) {
    for (final d in values) {
      if (d.key == key) return d;
    }
    return null;
  }
}

/// R2. [key] + [value] are persisted.
@immutable
class BugScope {
  const BugScope.repository() : kind = BugScopeKind.repository, value = null;
  const BugScope.folder(String path) : kind = BugScopeKind.folder, value = path;
  const BugScope.since(String ref) : kind = BugScopeKind.since, value = ref;
  const BugScope.spec(String specId) : kind = BugScopeKind.spec, value = specId;

  final BugScopeKind kind;

  /// Folder path, tag/commit or `SPEC-NNN`.
  final String? value;

  /// "Repositório inteiro", "lib/features/issues/", "Mudanças desde v0.26.0",
  /// "Arquivos da SPEC-116".
  String get label => switch (kind) {
    BugScopeKind.repository => 'Repositório inteiro',
    BugScopeKind.folder => value!,
    BugScopeKind.since => _rangeLabel(value!),
    BugScopeKind.spec => 'Arquivos da $value',
  };

  /// `v0.26.0` → "Mudanças desde v0.26.0"; `a1b2c3d..e4f5a6b` (R21, after a
  /// merge) → "Mudanças de a1b2c3d a e4f5a6b".
  static String _rangeLabel(String v) {
    // A full SHA (the weekly run, R21) is cut to 7; a tag stays whole.
    String short(String s) =>
        RegExp(r'^[0-9a-f]{40}$').hasMatch(s) ||
            (s.length > 7 && v.contains('..'))
        ? s.substring(0, 7)
        : s;
    final i = v.indexOf('..');
    if (i < 0) return 'Mudanças desde ${short(v)}';
    return 'Mudanças de ${short(v.substring(0, i))} a '
        '${short(v.substring(i + 2).replaceFirst('.', ''))}';
  }

  static BugScope? fromKey(String? kind, String? value) =>
      switch (BugScopeKind.fromKey(kind)) {
        BugScopeKind.repository => const BugScope.repository(),
        BugScopeKind.folder when value != null => BugScope.folder(value),
        BugScopeKind.since when value != null => BugScope.since(value),
        BugScopeKind.spec when value != null => BugScope.spec(value),
        _ => null,
      };

  @override
  bool operator ==(Object other) =>
      other is BugScope && other.kind == kind && other.value == value;

  @override
  int get hashCode => Object.hash(kind, value);
}

enum BugScopeKind {
  repository('repositorio'),
  folder('pasta'),
  since('desde'),
  spec('spec');

  const BugScopeKind(this.key);
  final String key;

  static BugScopeKind? fromKey(String? key) {
    for (final k in values) {
      if (k.key == key) return k;
    }
    return null;
  }
}

/// Where a scan is (R9). Persisted by [key].
enum BugScanState {
  running('rodando'),
  done('concluida'),

  /// "Parar" (R9).
  stopped('parada'),

  /// The app closed in the middle (R9).
  interrupted('interrompida'),

  /// The token cap was hit (R8).
  capped('teto'),
  failed('falhou');

  const BugScanState(this.key);
  final String key;

  bool get finished => this != BugScanState.running;

  static BugScanState? fromKey(String? key) {
    for (final s in values) {
      if (s.key == key) return s;
    }
    return null;
  }
}

/// The stages of the progress (R9).
enum BugScanStage {
  map('Mapear'),
  hunt('Caçar'),
  verify('Conferir'),
  prove('Provar com teste');

  const BugScanStage(this.label);
  final String label;
}

/// Where a finding is (R13, R16, R17, R20). Persisted by [key].
enum BugFindingState {
  open('aberto'),
  withIssue('com-issue'),

  /// "Corrigir agora" running (R17).
  fixing('corrigindo'),
  resolved('resolvido'),
  dismissed('descartado'),

  /// Open before, absent from the new scan of the same scope (R13).
  notFoundAgain('nao-encontrado');

  const BugFindingState(this.key);
  final String key;

  static BugFindingState? fromKey(String? key) {
    for (final s in values) {
      if (s.key == key) return s;
    }
    return null;
  }
}

/// R20 (and R16: a cancelled issue).
enum BugDismissReason {
  falsePositive('falso-positivo', 'Falso positivo'),
  notWorth('nao-vale', 'Não vale a pena'),
  alreadyKnown('ja-sabia', 'Já sabia'),
  issueCancelled('issue-cancelada', 'Issue cancelada');

  const BugDismissReason(this.key, this.label);
  final String key;
  final String label;

  static BugDismissReason? fromKey(String? key) {
    for (final r in values) {
      if (r.key == key) return r;
    }
    return null;
  }
}

/// R21. [key] is the value of `bugs.agendar` in config.yml.
enum BugSchedule {
  off('desligado', 'Desligado'),
  weekly('semanal', 'Toda semana'),
  afterMerge('apos-merge', 'Após merge na main');

  const BugSchedule(this.key, this.label);
  final String key;
  final String label;

  static BugSchedule fromKey(String? key) {
    for (final s in values) {
      if (s.key == key) return s;
    }
    return BugSchedule.off;
  }
}

// --- impressão digital --------------------------------------------------------

/// R10 · stable across small edits: no line numbers. 16 hex of sha1 over the
/// normalized file path, enclosing symbol, focus and title.
String bugFingerprint({
  required String file,
  required String? symbol,
  required BugFocus focus,
  required String title,
}) {
  String norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9à-ú_./]+'), ' ').trim();
  final input = [
    file.replaceAll('\\', '/'),
    norm(symbol ?? ''),
    focus.key,
    norm(title),
  ].join('|');
  return sha1.convert(utf8.encode(input)).toString().substring(0, 16);
}

/// `<!-- promptorium:bug fp=<fingerprint> -->` (R14, R15).
String bugIssueMarker(String fingerprint) =>
    '<!-- promptorium:bug fp=$fingerprint -->';

/// What `IssueHostClient.findByMarker` searches for.
String bugIssueSearchKey(String fingerprint) =>
    'promptorium:bug fp=$fingerprint';

// --- modelos ------------------------------------------------------------------

/// The test that proves a finding (R7).
@immutable
class BugProof {
  const BugProof({
    required this.testPath,
    required this.testSource,
    required this.failsBefore,
    required this.passesAfter,
    this.output,
  });

  /// Repository-relative path the test would have.
  final String testPath;
  final String testSource;
  final bool failsBefore;
  final bool passesAfter;

  /// Short tail of the test runner's output.
  final String? output;

  /// Fails today and passes with the fix: the badge "teste falha hoje".
  bool get proves => failsBefore && passesAfter;

  Map<String, Object?> toJson() => {
    'testPath': testPath,
    'testSource': testSource,
    'failsBefore': failsBefore,
    'passesAfter': passesAfter,
    'output': output,
  };

  static BugProof fromJson(Map<String, Object?> j) => BugProof(
    testPath: j['testPath']! as String,
    testSource: j['testSource']! as String,
    failsBefore: j['failsBefore']! as bool,
    passesAfter: j['passesAfter']! as bool,
    output: j['output'] as String?,
  );
}

/// One finding (R10). [id] is null before it is stored.
@immutable
class BugFinding {
  const BugFinding({
    this.id,
    required this.scanId,
    required this.fingerprint,
    required this.title,
    required this.focus,
    required this.file,
    this.symbol,
    required this.startLine,
    required this.endLine,
    required this.snippet,
    required this.snippetStart,
    required this.whatHappens,
    required this.howToReproduce,
    required this.severity,
    required this.confidence,
    this.suggestedFix,
    this.verification,
    this.proof,
    this.state = BugFindingState.open,
    this.issue,
    this.sessionId,
    this.dismissReason,
    required this.foundAt,
  });

  final int? id;
  final int scanId;
  final String fingerprint;
  final String title;
  final BugFocus focus;

  /// Repository-relative path.
  final String file;

  /// Enclosing function/method/class, when known.
  final String? symbol;

  /// The lines of the bug (1-based, inclusive): the highlighted ones.
  final int startLine;
  final int endLine;

  /// Up to 15 lines around the bug, starting at [snippetStart].
  final String snippet;
  final int snippetStart;
  final String whatHappens;
  final List<String> howToReproduce;
  final BugSeverity severity;
  final BugConfidence confidence;

  /// Unified diff of the suggested fix.
  final String? suggestedFix;

  /// What the refuting pass tried and why the finding stayed (R6).
  final String? verification;
  final BugProof? proof;
  final BugFindingState state;
  final int? issue;
  final String? sessionId;
  final BugDismissReason? dismissReason;
  final DateTime foundAt;

  BugFinding copyWith({
    int? id,
    BugFindingState? state,
    int? issue,
    String? sessionId,
    BugDismissReason? dismissReason,
    BugProof? proof,
  }) => BugFinding(
    id: id ?? this.id,
    scanId: scanId,
    fingerprint: fingerprint,
    title: title,
    focus: focus,
    file: file,
    symbol: symbol,
    startLine: startLine,
    endLine: endLine,
    snippet: snippet,
    snippetStart: snippetStart,
    whatHappens: whatHappens,
    howToReproduce: howToReproduce,
    severity: severity,
    confidence: confidence,
    suggestedFix: suggestedFix,
    verification: verification,
    proof: proof ?? this.proof,
    state: state ?? this.state,
    issue: issue ?? this.issue,
    sessionId: sessionId ?? this.sessionId,
    dismissReason: dismissReason ?? this.dismissReason,
    foundAt: foundAt,
  );
}

/// A suspicion before the refuting pass (R6, R9).
@immutable
class BugSuspicion {
  const BugSuspicion({
    required this.title,
    required this.focus,
    required this.file,
    required this.line,
    this.refutedBecause,
    this.verified = false,
  });

  final String title;
  final BugFocus focus;
  final String file;
  final int line;

  /// Set when the refuting pass knocked it down ("Ver por quê").
  final String? refutedBecause;

  /// Survived the refuting pass (it became a finding).
  final bool verified;

  bool get refuted => refutedBecause != null;
}

/// What to scan (R2–R4, R7, R8).
@immutable
class BugScanRequest {
  const BugScanRequest({
    required this.scope,
    required this.focuses,
    this.depth = BugScanDepth.standard,
    this.prove = true,
    this.tokenCap = defaultBugTokenCap,
    this.scheduled = false,
  });

  final BugScope scope;
  final List<BugFocus> focuses;
  final BugScanDepth depth;
  final bool prove;
  final int tokenCap;

  /// Started by the schedule (R21): quick, never proves.
  final bool scheduled;
}

/// P3 · 300 thousand tokens.
const defaultBugTokenCap = 300000;

/// One scan (R9, history of R1).
@immutable
class BugScan {
  const BugScan({
    this.id,
    required this.workspaceId,
    required this.request,
    required this.state,
    this.provider,
    this.model,
    this.tokens = 0,
    this.headSha,
    required this.startedAt,
    this.finishedAt,
    this.findings = 0,
    this.refuted = 0,
    this.error,
  });

  final int? id;
  final int workspaceId;
  final BugScanRequest request;
  final BugScanState state;
  final String? provider;
  final String? model;
  final int tokens;

  /// The commit the scan read: links in issues are pinned to it (R14).
  final String? headSha;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int findings;
  final int refuted;
  final String? error;
}

/// The estimate before a scan (R8).
@immutable
class BugEstimate {
  const BugEstimate({
    required this.files,
    required this.lines,
    required this.tokens,
    required this.duration,
    this.usageAfter,
  });

  final int files;
  final int lines;
  final int tokens;
  final Duration duration;

  /// Estimated 5-hour usage after the scan (0–1), when known.
  final double? usageAfter;
}

/// The live progress of a running scan (R9).
@immutable
class BugScanProgress {
  const BugScanProgress({
    required this.scanId,
    required this.stage,
    this.fraction = 0,
    this.focus,
    this.focusIndex = 0,
    this.focusCount = 0,
    this.suspicions = const [],
    this.activity = const [],
    this.tokens = 0,
    this.remaining,
    this.state = BugScanState.running,
  });

  final int scanId;
  final BugScanStage stage;

  /// 0–1.
  final double fraction;
  final BugFocus? focus;
  final int focusIndex;
  final int focusCount;
  final List<BugSuspicion> suspicions;

  /// The last lines of what the agent is doing ("Read lib/…", "Pensa …").
  final List<String> activity;
  final int tokens;
  final Duration? remaining;
  final BugScanState state;
}

// --- interfaces -----------------------------------------------------------------

/// T1 · runs scans (R2–R9).
abstract class BugScanApi {
  Future<BugEstimate> estimate(Workspace ws, BugScanRequest request);

  /// Starts a scan in the background; returns its id at once.
  Future<int> start(Workspace ws, BugScanRequest request);

  /// "Parar" (R9): keeps what was verified.
  Future<void> stop(int scanId);

  /// Progress of a running scan; completes when it finishes.
  Stream<BugScanProgress> progress(int scanId);

  /// The running scan of [ws], if any.
  int? runningScan(Workspace ws);
}

/// T1 · stores scans and findings (P1, migration v41).
abstract class BugStore {
  Future<List<BugScan>> scans(int workspaceId, {int limit = 20});

  /// [scans], live: a scan started elsewhere (a rule, the schedule) shows
  /// up in the Bugs tab without leaving it (SPEC-120, N2 of the re-E2E).
  Stream<List<BugScan>> watchScans(int workspaceId, {int limit = 20});
  Future<BugScan?> scan(int scanId);
  Stream<BugScan?> watchScan(int scanId);
  Future<List<BugFinding>> findings(int scanId);
  Stream<List<BugFinding>> watchFindings(int scanId);

  /// The latest finding with [fingerprint] in [workspaceId] (R13).
  Future<BugFinding?> byFingerprint(int workspaceId, String fingerprint);

  /// Findings of [workspaceId] linked to an issue (R16).
  Future<List<BugFinding>> withIssue(int workspaceId);
  Future<void> updateFinding(BugFinding finding);

  /// The suspicions the refuting pass knocked down ("Ver por quê").
  Future<List<BugSuspicion>> refuted(int scanId);

  /// The suspicions a stop or the cap left without the refuting pass (R8:
  /// "não conferidas").
  Future<List<BugSuspicion>> unverified(int scanId);
}

/// T2 · proves a finding with a test in a disposable worktree (R7).
abstract class BugProver {
  /// Whether the project has a test command (else the option is disabled).
  Future<bool> available(Workspace ws);

  /// Null when it could not write a test that fails today.
  Future<BugProof?> prove(Workspace ws, BugFinding finding, {String? headSha});
}

/// T4 · `.promptorium/bugs-descartados.yml` (R20, P1).
abstract class BugDismissals {
  Future<Set<String>> fingerprints(String repoRoot);
  Future<void> add(
    String repoRoot,
    String fingerprint, {
    required BugDismissReason reason,
    required String title,
    String? by,
  });
  Future<void> remove(String repoRoot, String fingerprint);
}

/// One issue to create (R14).
@immutable
class BugIssueRequest {
  const BugIssueRequest({
    required this.findings,
    this.grouped = false,
    this.includeFix = true,
    this.includeProof = true,
    this.assignToMe = false,
    this.commentOn,
  });

  final List<BugFinding> findings;

  /// One issue with all instead of one per finding.
  final bool grouped;
  final bool includeFix;
  final bool includeProof;
  final bool assignToMe;

  /// R15 · comment on this issue instead of creating.
  final int? commentOn;
}

/// T4 · what to do with findings (R14–R20).
abstract class BugActions {
  /// Issues with the same title-ish already open (R15), per finding id.
  Future<Map<int, ({int number, String title})>> similarIssues(
    Workspace ws,
    List<BugFinding> findings,
  );

  /// Creates (or links, or comments) and returns the issue per finding id.
  Future<Map<int, int>> createIssues(Workspace ws, BugIssueRequest request);
  Future<String> fixNow(Workspace ws, BugFinding finding);
  Future<void> toDebt(Workspace ws, BugFinding finding);
  Future<String> toSpec(Workspace ws, List<BugFinding> findings);
  Future<void> dismiss(Workspace ws, BugFinding finding, BugDismissReason why);
  Future<void> undismiss(Workspace ws, BugFinding finding);
}

// --- providers (cada tarefa troca só a sua linha) -------------------------------

// T1
final bugScanApiProvider = Provider<BugScanApi>(BugScanService.new);

// T1
final bugStoreProvider = Provider<BugStore>(
  (ref) => ref.watch(driftBugStoreProvider),
);

// T2
final bugProverProvider = Provider<BugProver>(
  (ref) => ref.read(worktreeBugProverProvider),
);

// T4
final bugDismissalsProvider = Provider<BugDismissals>(
  (ref) => BugDismissalsFile(),
);

// T4
final bugActionsProvider = Provider<BugActions>(BugActionService.new);
