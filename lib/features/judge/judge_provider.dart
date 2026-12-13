// SPEC-124 R3, R12, R13, D6, D7 · Quem julga e as opções do juiz.
//
// O padrão é "o provedor que não está nos lados": com os dois lados no
// mesmo provedor, o juiz roda no outro, se ele estiver disponível; em
// Claude × Codex não há neutro e vale a linha "Juiz da comparação" de
// Provedores (padrão: Claude Code · Sonnet · médio). Quando o juiz é do
// mesmo provedor de um lado, o painel mostra o aviso (R13). O juiz é cego
// sempre (D3), neutro ou não.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/run_prefs.dart';
import '../../core/providers/provider_availability.dart';
import '../../core/providers/provider_preferences.dart';
import '../../core/providers/structured_run.dart';
import '../../data/providers.dart';
import 'judge_material.dart' show judgeCeilingKey;
import 'judge_models.dart';
import 'judge_service.dart';

/// Providers that can judge (R13: `ProviderFlows.defaults` releases
/// [AppFlow.judge] to these two).
const judgeProviderIds = ['claude', 'codex'];

/// Why the judge runs on [JudgeProviderChoice.providerId].
enum JudgePick {
  /// The provider that is not on the sides (R13).
  neutral,

  /// The "Juiz da comparação" row: no neutral provider (Claude × Codex,
  /// D6) or the neutral one is not available.
  row,
}

/// Who judges one comparison (R13), and the warning of the panel.
@immutable
class JudgeProviderChoice {
  const JudgeProviderChoice({
    required this.providerId,
    required this.pick,
    required this.model,
    required this.effort,
    this.sameSides = const [],
  });

  /// `claude` or `codex`.
  final String providerId;
  final JudgePick pick;

  /// The model and effort the run will use for [providerId] (the row's,
  /// D7: Sonnet · medium on the Claude Code). Shown on screen; the run
  /// resolves the same values from the provider and [RunKind.judge].
  final String model;
  final String effort;

  /// The sides (`A`, `B`) on the judge's provider, in order.
  final List<String> sameSides;

  bool get neutral => pick == JudgePick.neutral;

  /// The panel's warning when the judge shares a provider with a side
  /// (R13); null when it does not.
  String? get warning => sameProviderWarning(sameSides);

  /// [request] with the provider of this choice (the fields T1 left for
  /// it). Model and effort stay with the run, which reads them for the
  /// provider from the row.
  JudgeRequest applyTo(JudgeRequest request) => JudgeRequest(
    input: request.input,
    cwd: request.cwd,
    workspaceId: request.workspaceId,
    specId: request.specId,
    specCode: request.specCode,
    ceilingTokens: request.ceilingTokens,
    doubleRead: request.doubleRead,
    providerId: providerId,
    modelOverride: request.modelOverride,
    effortOverride: request.effortOverride,
    slot: request.slot,
  );

  @override
  bool operator ==(Object other) =>
      other is JudgeProviderChoice &&
      other.providerId == providerId &&
      other.pick == pick &&
      other.model == model &&
      other.effort == effort &&
      listEquals(other.sameSides, sameSides);

  @override
  int get hashCode =>
      Object.hash(providerId, pick, model, effort, Object.hashAll(sameSides));

  @override
  String toString() =>
      'JudgeProviderChoice($providerId, $pick, $model · $effort, '
      'mesmo provedor: $sameSides)';
}

/// "O juiz é do mesmo provedor do lado A. …" (R13); null without sides.
String? sameProviderWarning(List<String> sides) {
  if (sides.isEmpty) return null;
  final who = sides.length == 1
      ? 'do lado ${sides.single}'
      : 'dos lados ${sides.join(' e ')}';
  return 'O juiz é do mesmo provedor $who. Ele não sabe qual é qual, mas '
      'pode preferir o estilo da própria família.';
}

/// Who judges [sideA] × [sideB] (R13, D6). Pure: [available] says whether
/// a provider can run now (the screens read [providerAvailabilityProvider];
/// [resolveJudgeProvider] does it for them).
///
/// - The same provider on both sides: the other one, if available and
///   released for the judge; else the row.
/// - Claude × Codex: no neutral provider, the row.
///
/// [exclude] lists providers that already failed for this comparison
/// (B1 do E2E): they are never neutral, and when the row is one of them the
/// judge goes to a provider of the sides that did not fail.
JudgeProviderChoice chooseJudgeProvider({
  required String sideA,
  required String sideB,
  required Map<String, String> settings,
  required bool Function(String providerId) available,
  int? workspaceId,
  ProviderFlows flows = ProviderFlows.defaults,
  Set<String> exclude = const {},
}) {
  var row = providerForKind(
    settings,
    ProviderKind.judge,
    workspaceId: workspaceId,
    flows: flows,
  );
  if (exclude.contains(row)) {
    row =
        [
          sideA,
          sideB,
          ...judgeProviderIds,
        ].where((id) => !exclude.contains(id)).firstOrNull ??
        row;
  }
  final neutral = [
    for (final id in judgeProviderIds)
      if (id != sideA &&
          id != sideB &&
          !exclude.contains(id) &&
          flows.allows(id, AppFlow.judge) &&
          !flows.isOff(id) &&
          available(id))
        id,
  ];
  // The row's provider first when it is itself neutral.
  final String provider;
  final JudgePick pick;
  if (neutral.isEmpty) {
    provider = row;
    pick = JudgePick.row;
  } else {
    provider = neutral.contains(row) ? row : neutral.first;
    pick = JudgePick.neutral;
  }
  final prefs = RunPrefs(settings);
  return JudgeProviderChoice(
    providerId: provider,
    pick: pick,
    model: providerModelFrom(prefs, settings, provider, RunKind.judge),
    effort: providerEffortFrom(prefs, settings, provider, RunKind.judge),
    sameSides: [if (sideA == provider) 'A', if (sideB == provider) 'B'],
  );
}

/// Whether [a] can run the read-only judge: connected and, on the Codex,
/// with the sandbox (B1 do E2E: without it the Codex only runs with full
/// access in a worktree, which the judge never has).
bool judgeCanRunOn(ProviderAvailability a) => a.available && a.sandboxAvailable;

/// [chooseJudgeProvider] with the app's settings, flows and availability.
/// The availability is probed only for the possible neutral providers.
Future<JudgeProviderChoice> resolveJudgeProvider(
  Ref ref, {
  required String sideA,
  required String sideB,
  int? workspaceId,
  Set<String> exclude = const {},
}) async {
  final ready = <String>{};
  for (final id in judgeProviderIds) {
    if (id == sideA || id == sideB || exclude.contains(id)) continue;
    try {
      final a = await ref.read(providerAvailabilityProvider(id).future);
      if (judgeCanRunOn(a)) ready.add(id);
    } catch (_) {
      // Not probed: not available for the neutral pick.
    }
  }
  return chooseJudgeProvider(
    sideA: sideA,
    sideB: sideB,
    settings: ref.read(appSettingsProvider),
    available: ready.contains,
    workspaceId: workspaceId,
    flows: ref.read(providerFlowsProvider),
    exclude: exclude,
  );
}

/// [request] with the workspace's options (R3, R12, D5) and the judge's
/// provider for [sideA] × [sideB] (R13): what the Prompt and the Quadro
/// call before [JudgeService] runs. The returned choice carries the
/// warning of the panel.
Future<(JudgeRequest, JudgeProviderChoice)> prepareJudgeRequest(
  Ref ref,
  JudgeRequest request, {
  required String sideA,
  required String sideB,
}) async {
  final options = JudgeOptions.of(
    ref.read(appSettingsProvider),
    request.workspaceId,
  );
  final choice = await resolveJudgeProvider(
    ref,
    sideA: sideA,
    sideB: sideB,
    workspaceId: request.workspaceId,
  );
  final withOptions = JudgeRequest(
    input: request.input,
    cwd: request.cwd,
    workspaceId: request.workspaceId,
    specId: request.specId,
    specCode: request.specCode,
    ceilingTokens: options.ceilingTokens,
    doubleRead: options.doubleRead,
    modelOverride: request.modelOverride,
    effortOverride: request.effortOverride,
    slot: request.slot,
  );
  return (choice.applyTo(withOptions), choice);
}

/// Runs the judge on [choice] and, when a neutral provider fails (B1 do
/// E2E: a Codex that cannot start, say), tries once more on another one:
/// the row, or the sides' provider, with the same-provider warning (R13).
/// [onFallback] tells the screen who judges now. Cancelling is never
/// retried.
Future<JudgeVerdict> judgeWithFallback(
  Ref ref,
  JudgeRequest request,
  JudgeProviderChoice choice, {
  required String sideA,
  required String sideB,
  Future<void>? cancelled,
  void Function(JudgeRequest request, JudgeProviderChoice choice)? onFallback,
}) async {
  final service = ref.read(judgeServiceProvider);
  try {
    return await service.judge(request, cancelled: cancelled);
  } on JudgeFailure catch (first) {
    if (!choice.neutral) rethrow;
    final other = await resolveJudgeProvider(
      ref,
      sideA: sideA,
      sideB: sideB,
      workspaceId: request.workspaceId,
      exclude: {choice.providerId},
    );
    if (other.providerId == choice.providerId) rethrow;
    final retry = other.applyTo(request);
    onFallback?.call(retry, other);
    try {
      return await service.judge(retry, cancelled: cancelled);
    } on JudgeFailure catch (second) {
      throw JudgeFailure(
        '${providerDisplayName(choice.providerId)}: ${first.reason} · '
        '${providerDisplayName(other.providerId)}: ${second.reason}',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Options of the row (R3, R12, D5, D10): saved per workspace, read with the
// global fallback by [JudgeOptions.of].

/// Saves "Pedir parecer sozinho" for [workspaceId] (null = global).
Future<void> saveJudgeAuto(
  AppSettingsController settings,
  int? workspaceId,
  JudgeAuto auto,
) => settings.set(judgeSettingKey(judgeAutoKey, workspaceId), auto.key);

/// Saves the ceiling (R12) for [workspaceId].
Future<void> saveJudgeCeiling(
  AppSettingsController settings,
  int? workspaceId,
  int tokens,
) => settings.set(judgeSettingKey(judgeCeilingKey, workspaceId), '$tokens');

/// Saves "Leitura dupla" (D5) for [workspaceId].
Future<void> saveJudgeDoubleRead(
  AppSettingsController settings,
  int? workspaceId,
  bool on,
) => settings.set(
  judgeSettingKey(judgeDoubleReadKey, workspaceId),
  on ? '1' : '0',
);

/// "Restaurar padrão" of the row: the provider choice, the model and effort
/// of the judge on each provider, and the options of [workspaceId] (they
/// fall back to the global ones, then to the defaults).
Future<void> resetJudgeRow(
  AppSettingsController settings,
  int? workspaceId,
) async {
  await settings.remove(ProviderKind.judge.settingKey);
  await settings.remove(AppSettingKeys.runModel(RunKind.judge.name));
  await settings.remove(AppSettingKeys.runEffort(RunKind.judge.name));
  await settings.remove('codex.model.${RunKind.judge.name}');
  await settings.remove('codex.effort.${RunKind.judge.name}');
  for (final base in [judgeAutoKey, judgeCeilingKey, judgeDoubleReadKey]) {
    await settings.remove(judgeSettingKey(base, workspaceId));
  }
}

/// "150 mil", "150000", "150k", "1,5 mi" → tokens; null when it is not a
/// positive number.
int? parseJudgeCeiling(String text) {
  final t = text.trim().toLowerCase().replaceAll('tokens', '').trim();
  final m = RegExp(r'^(\d+(?:[.,]\d+)?)\s*(mil|k|mi|milh(?:ão|ões|ao|oes)|m)?$')
      .firstMatch(t);
  if (m == null) {
    final plain = int.tryParse(t.replaceAll('.', '').replaceAll(' ', ''));
    return plain != null && plain > 0 ? plain : null;
  }
  final unit = m.group(2);
  final raw = m.group(1)!;
  final num? n = unit == null
      // "150.000" is a thousand separator, not a decimal.
      ? int.tryParse(raw.replaceAll('.', '').replaceAll(',', ''))
      : double.tryParse(raw.replaceAll(',', '.'));
  if (n == null) return null;
  final factor = switch (unit) {
    null => 1,
    'mil' || 'k' => 1000,
    _ => 1000000,
  };
  final v = (n * factor).round();
  return v > 0 ? v : null;
}
