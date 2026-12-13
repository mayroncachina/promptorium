// SPEC-124 R1, R2, R3, R6, R11, D1, D2, D8 · O juiz no Comparar A/B do
// Quadro.
//
// Monta o material do duelo (diff de cada tentativa contra `baseSha`, o
// gate, os achados do vigia de segredos, o tempo e os tokens), decide a
// sugestão da faixa (R2), pede o parecer, guarda em `spec_duels.verdict` e,
// com "Pedir parecer sozinho" ligado, chama o juiz quando as duas
// tentativas terminam (D8). O juiz recomenda, nunca escolhe (D1).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/git/git_service.dart';
import '../../core/secrets/secret_scanner.dart';
import '../../data/providers.dart';
import '../judge/judge_material.dart';
import '../judge/judge_models.dart';
import '../judge/judge_provider.dart';
import '../judge/judge_service.dart';
import '../sessions/app_notifier.dart';
import '../specs/spec_service.dart';
import 'autopilot.dart';
import 'duel_attempt.dart';
import 'step_gate.dart';

/// Unified diff of one attempt against the duel's base (R6): the key is
/// (worktree, baseSha). Empty when git fails.
final duelAttemptDiffProvider = FutureProvider.autoDispose
    .family<String, (String, String)>((ref, key) async {
      final (worktree, base) = key;
      return ref.read(duelDiffReaderProvider)(worktree, base);
    });

/// Reads the diff of an attempt (the tests replace it).
final duelDiffReaderProvider =
    Provider<Future<String> Function(String worktree, String base)>(
      (ref) => (worktree, base) async {
        final git = ref.read(gitServiceFactoryProvider)(worktree);
        try {
          return await git.git([
            'diff',
            '--no-color',
            '--no-ext-diff',
            '-M',
            base,
          ]);
        } on GitException {
          return '';
        }
      },
    );

/// The duel [id], live (the dialog follows the verdict, R11).
final duelByIdProvider = StreamProvider.autoDispose.family<SpecDuel?, int>(
  (ref, id) => ref.watch(specDuelsRepoProvider).watchById(id),
);

/// The stored verdict of [duel] (R11); null before one is asked or when
/// the JSON is not a verdict.
JudgeVerdict? duelVerdictOf(SpecDuel duel) {
  final raw = duel.verdict;
  if (raw == null || raw.isEmpty) return null;
  try {
    return JudgeVerdict.fromJson(jsonDecode(raw));
  } catch (_) {
    return null;
  }
}

/// What the strip of the duel says before a verdict (R2).
enum DuelSuggestion {
  /// Both gates green and no diff over twice the other: "Tentativas
  /// parecidas: o juiz pode ajudar".
  similar,

  /// One gate red and the other green: the verdict probably does not
  /// change the choice; the button stays.
  gateSplit,

  /// Nothing to suggest; the button stays.
  none,
}

/// Lines changed (+ and −) of [diff].
int duelDiffLines(String diff) =>
    splitDiff(diff).fold(0, (s, f) => s + f.added + f.removed);

/// A side's gate passes: green, or no gate at all (nothing measured
/// against it).
bool _gatePasses(JudgeSide s) => s.gate == null || s.gate!.ok;

/// The rule of R2 in the Quadro.
DuelSuggestion duelSuggestionOf(JudgeInput input) {
  final okA = _gatePasses(input.a), okB = _gatePasses(input.b);
  if (okA != okB) return DuelSuggestion.gateSplit;
  if (!okA) return DuelSuggestion.none;
  final la = duelDiffLines(input.a.diff), lb = duelDiffLines(input.b.diff);
  final small = la < lb ? la : lb, big = la < lb ? lb : la;
  if (big == 0) return DuelSuggestion.similar;
  if (small == 0) return DuelSuggestion.none;
  return big <= 2 * small ? DuelSuggestion.similar : DuelSuggestion.none;
}

/// "o diff de B é 1,7× o de A" (R2), or "os diffs têm o mesmo tamanho".
String duelDiffRatio(JudgeInput input) {
  final la = duelDiffLines(input.a.diff), lb = duelDiffLines(input.b.diff);
  if (la == lb || la == 0 || lb == 0) return 'os diffs têm o mesmo tamanho';
  final (big, small, letter, other) = la > lb
      ? (la, lb, 'A', 'B')
      : (lb, la, 'B', 'A');
  final r = (big / small).toStringAsFixed(1).replaceAll('.', ',');
  return 'o diff de $letter é $r× o de $other';
}

/// "~38 mil tokens" (R12).
String judgeTokensLabel(int tokens) => '~${formatJudgeTokens(tokens)} tokens';

/// `950`, `38 mil`, `1,2 mi`.
String formatJudgeTokens(int n) {
  if (n < 1000) return '$n';
  if (n < 999500) return '${(n / 1000).round()} mil';
  return '${(n / 1e6).toStringAsFixed(1).replaceAll('.', ',')} mi';
}

/// "~1 min", "~40 s".
String judgeDurationLabel(Duration d) => d.inSeconds < 60
    ? '~${d.inSeconds} s'
    : '~${(d.inSeconds / 60).round()} min';

/// Builds the request of a duel (R6); null when the spec or its worktree
/// is gone. The tests replace it.
final duelJudgeRequestBuilderProvider =
    Provider<Future<JudgeRequest?> Function(SpecDuel duel)>(
      (ref) =>
          (duel) => buildDuelJudgeRequest(ref, duel),
    );

/// The request of the duel (id, state): rebuilt when the state changes.
final duelJudgeRequestProvider = FutureProvider.autoDispose
    .family<JudgeRequest?, (int, String)>((ref, key) async {
      final duel = await ref.read(specDuelsRepoProvider).getById(key.$1);
      if (duel == null) return null;
      return ref.read(duelJudgeRequestBuilderProvider)(duel);
    });

/// The material of the duel (R6): the spec's acceptance criteria, the text
/// of the steps, and per attempt the diff against `baseSha`, the gate, the
/// secrets, the time and the tokens. The names of the attempts (provider,
/// model, effort, branch, worktree) go in [JudgeHidden] (R4).
Future<JudgeRequest?> buildDuelJudgeRequest(Ref ref, SpecDuel duel) async {
  final spec = await ref.read(specsRepoProvider).getById(duel.specId);
  if (spec == null || spec.worktreePath == null) return null;
  final ws = await ref.read(workspacesRepoProvider).getById(spec.workspaceId);
  if (ws == null) return null;
  String? text;
  try {
    text = await ref.read(specServiceProvider).read(ws, spec);
  } catch (_) {
    text = null;
  }
  final steps = [
    for (final s in duel.steps.split(','))
      if (s.trim().isNotEmpty) s.trim(),
  ];
  final requirements = text == null
      ? const <({String id, String text})>[]
      : SpecDocument.parse(text).requirements;
  final stepText = [
    for (final id in steps)
      '- $id · ${requirements.where((r) => r.id == id).firstOrNull?.text ?? ''}'
          .trimRight(),
  ].join('\n');
  final read = ref.read(duelDiffReaderProvider);
  final providers = <String>{}, models = <String>{}, efforts = <String>{};
  Future<JudgeSide> side(String letter) async {
    final a = letter == 'A';
    final diff = await read(a ? duel.worktreeA : duel.worktreeB, duel.baseSha);
    final report = GateReport.decode(a ? duel.reportA : duel.reportB);
    final session = a ? duel.sessionA : duel.sessionB;
    final stats = session == null ? null : await loadDuelStats(ref, session);
    if (stats != null) {
      providers.add(stats.provider);
      if (stats.model.isNotEmpty) models.add(stats.model);
      if (stats.effort case final e? when e.isNotEmpty) efforts.add(e);
    }
    return JudgeSide(
      diff: diff,
      gate: report == null || report.checks.isEmpty
          ? null
          : JudgeGate.fromReport(report),
      secrets: scanDiff(diff, salt: 'juiz-${duel.id}'),
      durationMs: stats?.durationMs ?? 0,
      tokens: stats == null ? 0 : stats.tokensIn + stats.tokensOut,
    );
  }

  final sideA = await side('A');
  final sideB = await side('B');
  final options = JudgeOptions.of(
    ref.read(appSettingsProvider),
    spec.workspaceId,
  );
  return JudgeRequest(
    input: JudgeInput(
      context: JudgeContext.board,
      a: sideA,
      b: sideB,
      title: '${duel.steps} · ${spec.title}',
      criteria: [for (final c in parseCriteria(text ?? '')) c.text],
      steps: stepText,
      hidden: JudgeHidden(
        providers: providers.toList(),
        models: models.toList(),
        efforts: efforts.toList(),
        branches: [duel.branchA, duel.branchB],
        worktrees: [duel.worktreeA, duel.worktreeB],
      ),
    ),
    // Read only, in the spec's worktree: at the duel's base while it is
    // open (R6).
    cwd: spec.worktreePath!,
    workspaceId: spec.workspaceId,
    specId: spec.id,
    specCode: spec.code,
    ceilingTokens: options.ceilingTokens,
    doubleRead: options.doubleRead,
  );
}

/// A verdict being made for a duel (R14).
@immutable
class DuelJudgeRun {
  const DuelJudgeRun({
    required this.startedAt,
    required this.cancel,
    this.auto = false,
    this.estimate,
  });

  final DateTime startedAt;
  final Completer<void> cancel;

  /// Asked by "Pedir parecer sozinho" (R3, D8).
  final bool auto;
  final JudgeEstimate? estimate;
}

/// The state of the judge of each duel: the running ones and the last
/// error.
@immutable
class DuelJudgeState {
  const DuelJudgeState({this.running = const {}, this.errors = const {}});

  final Map<int, DuelJudgeRun> running;
  final Map<int, String> errors;
}

/// Asks, cancels and stores the verdicts of the duels (R1, R3, R11, D8).
class DuelJudgeController extends Notifier<DuelJudgeState> {
  @override
  DuelJudgeState build() => const DuelJudgeState();

  bool isRunning(int duelId) => state.running.containsKey(duelId);

  void _set(
    int duelId, {
    DuelJudgeRun? run,
    String? error,
    bool clearRun = false,
  }) {
    final running = {...state.running};
    final errors = {...state.errors}..remove(duelId);
    if (run != null) running[duelId] = run;
    if (clearRun) running.remove(duelId);
    if (error != null) errors[duelId] = error;
    state = DuelJudgeState(running: running, errors: errors);
  }

  /// "Pedir parecer" / "Pedir de novo" (R1, R11): a new drawn order, and
  /// the stored verdict is replaced only when the new one arrives. Returns
  /// null when cancelled or failed (the error stays in the state).
  Future<JudgeVerdict?> ask(int duelId, {bool auto = false}) async {
    if (isRunning(duelId)) return null;
    final repo = ref.read(specDuelsRepoProvider);
    final duel = await repo.getById(duelId);
    if (duel == null || duel.state != 'pronto') return null;
    final cancel = Completer<void>();
    _set(
      duelId,
      run: DuelJudgeRun(startedAt: DateTime.now(), cancel: cancel),
    );
    try {
      final built = await ref.read(duelJudgeRequestBuilderProvider)(duel);
      if (built == null) {
        throw const JudgeFailure('a spec ou o worktree não existe mais');
      }
      // R12, R13 (T4): the workspace's ceiling and Leitura dupla, and the
      // provider that is not on the sides when there is one.
      final sideA = await _providerOf(duel.sessionA);
      final sideB = await _providerOf(duel.sessionB);
      final (request, choice) = await prepareJudgeRequest(
        ref,
        built,
        sideA: sideA,
        sideB: sideB,
      );
      if (cancel.isCompleted) throw const JudgeCancelled();
      _set(
        duelId,
        run: DuelJudgeRun(
          startedAt: state.running[duelId]?.startedAt ?? DateTime.now(),
          cancel: cancel,
          auto: auto,
          estimate: JudgeService.estimate(request),
        ),
      );
      // B1 do E2E: a neutral provider that fails hands the reading to
      // another one.
      final verdict = await judgeWithFallback(
        ref,
        request,
        choice,
        sideA: sideA,
        sideB: sideB,
        cancelled: cancel.future,
      );
      // Chosen or discarded meanwhile: nothing to recommend any more.
      final now = await repo.getById(duelId);
      if (now == null || now.state != 'pronto') {
        _set(duelId, clearRun: true);
        return null;
      }
      await repo.setVerdict(duelId, jsonEncode(verdict.toJson()));
      _set(duelId, clearRun: true);
      return verdict;
    } on JudgeCancelled {
      _set(duelId, clearRun: true);
      return null;
    } catch (e) {
      _set(
        duelId,
        clearRun: true,
        error: 'O juiz não deu o parecer: ${e is JudgeFailure ? e.reason : e}',
      );
      return null;
    }
  }

  /// The provider of an attempt's session (`claude` when unknown).
  Future<String> _providerOf(String? sessionId) async {
    if (sessionId == null) return 'claude';
    final s = await ref.read(sessionsRepoProvider).getById(sessionId);
    return s?.provider ?? 'claude';
  }

  /// "Cancelar" (R14): no half verdict is kept.
  void cancel(int duelId) {
    final run = state.running[duelId];
    if (run != null && !run.cancel.isCompleted) run.cancel.complete();
  }

  /// Both attempts finished (R3, D8): with "Pedir parecer sozinho" on
  /// ("só no Comparar A/B do Quadro", or "sempre que sugerido" when the
  /// strip suggests the judge), the judge is called. The duel stays
  /// waiting for the person's choice, with the autopilot too: the
  /// notification says the verdict is ready.
  Future<void> onDuelReady(int duelId) async {
    final repo = ref.read(specDuelsRepoProvider);
    final duel = await repo.getById(duelId);
    if (duel == null || duel.state != 'pronto' || duel.verdict != null) {
      return;
    }
    final spec = await ref.read(specsRepoProvider).getById(duel.specId);
    if (spec == null) return;
    final options = JudgeOptions.of(
      ref.read(appSettingsProvider),
      spec.workspaceId,
    );
    if (options.auto == JudgeAuto.off) return;
    if (options.auto == JudgeAuto.suggested) {
      final request = await ref.read(duelJudgeRequestBuilderProvider)(duel);
      if (request == null ||
          duelSuggestionOf(request.input) != DuelSuggestion.similar) {
        return;
      }
    }
    final verdict = await ask(duelId, auto: true);
    if (verdict == null) return;
    final autopilot = ref
        .read(autopilotProvider.notifier)
        .isOn(spec.workspaceId);
    final title = autopilot ? 'Autopilot parado' : 'Comparar A/B';
    final body =
        '${spec.code} · ${duel.steps}: o parecer está pronto '
        '(${judgeBadgeText(verdict)}). Escolha uma tentativa para continuar.';
    unawaited(
      ref
          .read(notificationsRepoProvider)
          .add(title: title, body: body, section: 'tasks')
          .catchError((_) {}),
    );
    unawaited(
      ref.read(appNotifierProvider).show(title, body).catchError((_) => null),
    );
  }
}

final duelJudgeProvider = NotifierProvider<DuelJudgeController, DuelJudgeState>(
  DuelJudgeController.new,
);

/// "Juiz recomenda A · média" / "Juiz: empate · baixa" (R10, D9).
String judgeBadgeText(JudgeVerdict v) => v.call == JudgeCall.tie
    ? 'Juiz: empate · ${v.confidence.label}'
    : 'Juiz recomenda ${v.call.side} · ${v.confidence.label}';

/// "Juiz recomenda a tentativa A, confiança média" (R15).
String judgeBadgeSpoken(JudgeVerdict v) => v.call == JudgeCall.tie
    ? 'Juiz: empate, confiança ${v.confidence.label}'
    : 'Juiz recomenda a tentativa ${v.call.side}, confiança '
          '${v.confidence.label}';
