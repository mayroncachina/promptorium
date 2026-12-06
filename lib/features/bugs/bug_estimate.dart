// SPEC-117 R8 · Estimativa de uma varredura, antes de começar.
//
// Heurística simples e documentada (não há como saber de antemão o que o
// agente vai ler):
//
// - cada passe de caça lê até [bugReadBudgetLines] linhas do escopo (mais na
//   profunda) a ~[bugTokensPerLine] tokens por linha, somando as releituras
//   de contexto (cache) de uma rodada com várias chamadas de ferramenta;
// - cada passe custa ainda [bugPassOverheadTokens] de instruções e resposta;
// - a rápida faz um passe só, com todos os focos (cada foco a mais pesa
//   [bugQuickFocusTokens] na resposta);
// - a padrão e a profunda fazem um passe por foco e conferem cerca de
//   [bugSuspicionsPerFocus] suspeitas por foco, a [bugRefuteTokensPerSuspicion]
//   cada;
// - a duração vem de [bugTokensPerSecond];
// - o uso de 5 h soma à leitura atual da janela o custo estimado
//   ([bugUsdPerMillionTokens], média ponderada do Opus com cache) vezes a
//   régua de uso por dólar (SPEC-097). Sem leitura ou sem régua, fica nulo.
import 'bug_contract.dart';

const bugTokensPerLine = 10;
const bugPassOverheadTokens = 6000;
const bugQuickFocusTokens = 1500;
const bugSuspicionsPerFocus = 3;
const bugRefuteTokensPerSuspicion = 4000;
const bugTokensPerSecond = 500;
const bugUsdPerMillionTokens = 1.5;

/// Lines one pass reads at most, by depth (R4: the deep one reads more).
int bugReadBudgetLines(BugScanDepth depth) => switch (depth) {
  BugScanDepth.quick => 6000,
  BugScanDepth.standard => 6000,
  BugScanDepth.deep => 15000,
};

/// Turns of the Claude Code per pass, by depth.
int bugMaxTurns(BugScanDepth depth) => switch (depth) {
  BugScanDepth.quick => 40,
  BugScanDepth.standard => 30,
  BugScanDepth.deep => 60,
};

/// Tokens estimated for a scan of [lines] lines (R8).
int estimateBugTokens({
  required int lines,
  required List<BugFocus> focuses,
  required BugScanDepth depth,
}) {
  final n = focuses.isEmpty ? 1 : focuses.length;
  final read = lines < bugReadBudgetLines(depth)
      ? lines
      : bugReadBudgetLines(depth);
  final perPass = read * bugTokensPerLine + bugPassOverheadTokens;
  if (!depth.verifies) return perPass + bugQuickFocusTokens * n;
  final refute = n * bugSuspicionsPerFocus * bugRefuteTokensPerSuspicion;
  return perPass * n + refute;
}

/// Duration estimated for [tokens].
Duration estimateBugDuration(int tokens) =>
    Duration(seconds: (tokens / bugTokensPerSecond).ceil());

/// Estimated 5-hour usage (0–1) after spending [tokens], from the current
/// reading [fiveHourNow] (0–1) and the ruler [usagePerUsd]; null without
/// either.
double? estimateBugUsageAfter({
  required int tokens,
  required double? fiveHourNow,
  required double? usagePerUsd,
}) {
  if (fiveHourNow == null || usagePerUsd == null) return null;
  final usd = tokens / 1e6 * bugUsdPerMillionTokens;
  final after = fiveHourNow + usd * usagePerUsd;
  return after < 0 ? 0 : after;
}
