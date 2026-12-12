import 'package:flutter/foundation.dart';

import '../../core/providers/agent_event.dart';
import '../context/run_context.dart';
import '../context/run_context_collector.dart';

/// What only the caller of a session knows about the run (SPEC-121 R7, R8):
/// the Orchestrator's step kind, the quota diversion and the pieces the app
/// put in the prompt. The spec and its steps come from the session itself.
@immutable
class RunContextExtras {
  const RunContextExtras({
    this.stepKind,
    this.quotaDivert,
    this.additions = const [],
  });

  /// `StepKind.name` (SPEC-035).
  final String? stepKind;

  /// `DivertReason.stored` (SPEC-109).
  final String? quotaDivert;

  /// Labelled pieces of the prompt; only their hash and size are kept.
  final List<RunAddition> additions;
}

/// `200k` / `1m` / `auto` / `off` → tokens (null when not a number).
int? compactLimitOf(String? autocompact) {
  final m = RegExp(
    r'^\s*(\d+(?:\.\d+)?)\s*([km]?)\s*$',
    caseSensitive: false,
  ).firstMatch(autocompact ?? '');
  if (m == null) return null;
  final n = double.parse(m.group(1)!);
  return switch (m.group(2)!.toLowerCase()) {
    'k' => (n * 1000).round(),
    'm' => (n * 1000000).round(),
    _ => n.round(),
  };
}

/// How many of [tools] (`mcp__<server>__<tool>`) each of [servers] brought;
/// the Claude Code writes the server name with `_` for what is not a
/// letter, digit, `_` or `-`. A server without tools is left out.
Map<String, int> mcpToolCounts(Iterable<String> servers, List<String> tools) {
  final out = <String, int>{};
  for (final name in servers) {
    final prefix = 'mcp__${name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}__';
    final n = tools.where((t) => t.startsWith(prefix)).length;
    if (n > 0) out[name] = n;
  }
  return out;
}

/// The proof of the Claude Code's `system/init` (D2): servers, skills, the
/// effective model and the CLI version.
RunContext withSystemInit(RunContext ctx, SystemInit e) {
  var out = ctx.withClaudeInit(
    mcpServers: {for (final s in e.mcpServers) s.name: s.status},
    skills: e.skills,
    mcpTools: mcpToolCounts(e.mcpServers.map((s) => s.name), e.tools),
  );
  if (e.model.isNotEmpty) out = out.withEffectiveModel(e.model);
  final version = e.claudeCodeVersion;
  if (version != null &&
      version.isNotEmpty &&
      out.exec(RunExecKeys.cliVersion) == null) {
    out = out.merge([
      RunContextItem(
        group: RunContextGroup.execution,
        key: RunExecKeys.cliVersion,
        label: 'versão da CLI',
        summary: version,
        evidence: RunContextEvidence.loaded,
      ),
    ]);
  }
  return out;
}
