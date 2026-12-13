/// The conferente's structured run (SPEC-126 R4–R7): the prompt, the
/// cache per session, the time limit and the session total (D6).
///
/// [StructuredCommandChecker] does not know levels (R7): it only reads the
/// action it is given. The callers (the session decision, T1) only call it
/// for actions already at CHECKED, so it can never loosen an ASK or a
/// HUMAN ONLY.
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../claude/run_prefs.dart';
import '../providers/claude_code_provider.dart';
import '../providers/provider_availability.dart';
import '../providers/structured_run.dart';
import '../secrets/secret_scanner.dart';
import 'command_checker.dart';
import 'command_checker_schema.dart';

/// Time limit of one check (R6).
const commandCheckerTimeout = Duration(seconds: 20);

/// What the card says when the conferente could not answer (R6, D2).
const checkerUnavailableText = 'Conferente indisponível';

/// Longest action, agent reason and step title sent to the run.
const checkerActionLimit = 4000;
const checkerNoteLimit = 500;

/// Most verdicts kept per session (oldest leave first).
const checkerCacheLimit = 500;

/// One check, already built: what the runner sends.
@immutable
class CheckerRun {
  const CheckerRun({
    required this.request,
    required this.prompt,
    required this.instructions,
    required this.schema,
    required this.timeout,
    this.cancelled,
  });

  final CheckRequest request;

  /// Only the action, the folder, the category, the agent's reason and
  /// the step title, secrets masked (R4, D3).
  final String prompt;
  final String instructions;
  final Map<String, Object?> schema;
  final Duration timeout;

  /// Completes when the check gave up (time limit): the run stops.
  final Future<void>? cancelled;
}

/// What the run answered: the validated JSON and the tokens it spent.
typedef CheckerRunOutput = ({Object? data, int tokens});

typedef CheckerRunner = Future<CheckerRunOutput> Function(CheckerRun run);

/// The real run: `runStructured` in [AppFlow.checker], with no tools and
/// the model and effort of "Conferente de comandos" (R5: Haiku · low).
/// Tests replace it with a fake.
final checkerRunnerProvider = Provider<CheckerRunner>(
  (ref) => (run) async {
    final r = await runStructured(
      ref,
      StructuredIntent(
        cwd: run.request.cwd,
        prompt: run.prompt,
        instructions: run.instructions,
        schema: run.schema,
        kind: RunKind.checker,
        flow: AppFlow.checker,
        timeout: run.timeout,
        cancelled: run.cancelled,
        usageStep: 'conferente',
        denyMessage: 'O conferente de comandos não usa ferramentas.',
        label: 'o conferente de comandos',
        claude: const ClaudeStructuredExtras(
          // R4: no tools. `--tools` needs one entry, so the harmless
          // TodoWrite is listed and then disallowed with everything else.
          tools: ['TodoWrite'],
          disallowedTools: [
            ...ClaudeCodeProvider.readOnlyTools,
            ...ClaudeCodeProvider.readOnlyDisallowedTools,
          ],
          maxTurns: 3,
          maxBudgetUsd: 0.05,
        ),
      ),
    );
    return (data: r.data, tokens: r.usage.total);
  },
);

/// Why the conferente cannot run now (R5), or null when it can: the row
/// "Conferente de comandos" turned off, its provider turned off or not
/// released for the flow, or already probed and not available (or, the
/// Codex, with no sandbox on this machine).
String? checkerUnavailableReason(Ref ref) {
  final settings = ref.read(appSettingsProvider);
  if (providerKindIsOff(settings, ProviderKind.checker)) {
    return '$checkerUnavailableText: desligado em Modelo e consumo';
  }
  final flows = ref.read(providerFlowsProvider);
  final provider = providerForKind(
    settings,
    ProviderKind.checker,
    workspaceId: ref.read(activeWorkspaceProvider)?.id,
    flows: flows,
  );
  if (flows.isOff(provider) || !flows.allows(provider, AppFlow.checker)) {
    return '$checkerUnavailableText: ${providerDisplayName(provider)} '
        'desligado';
  }
  // Read only when already probed: a check never starts the probe.
  final probe = providerAvailabilityProvider(provider);
  final probed = ref.exists(probe) ? ref.read(probe).value : null;
  if (probed?.available == false) {
    return '$checkerUnavailableText: ${providerDisplayName(provider)} '
        'indisponível';
  }
  // SPEC-126 E2E (M4): the Codex with no sandbox fails every check; say why
  // at once instead of waiting for the failure.
  if (probed?.sandboxWarning != null) {
    return '$checkerUnavailableText: ${providerDisplayName(provider)} sem '
        'sandbox nesta máquina';
  }
  return null;
}

String _cut(String s, int limit) {
  final t = s.trim();
  return t.length <= limit ? t : '${t.substring(0, limit)}…';
}

/// The action as data: secrets masked and the closing tag escaped, so the
/// text can never leave `<acao>` (R4).
String _asData(String s, int limit) =>
    _cut(maskSecretsInText(s), limit).replaceAll('</acao>', '<\\/acao>');

/// The input of one check (R4, D3): only the action, the session folder,
/// the category, the agent's reason and the step title, with every secret
/// masked (SPEC-085 R8). Never the messages of the session. Pure.
String commandCheckerPrompt(CheckRequest r) {
  final reason = r.agentReason?.trim() ?? '';
  final step = r.stepTitle?.trim() ?? '';
  return [
    'Confira a ação abaixo.',
    'Ferramenta: ${r.toolName}',
    'Categoria: ${r.category.label} (${r.category.id})',
    'Pasta da sessão: ${r.cwd}',
    'Motivo do agente: '
        '${reason.isEmpty ? 'não informado' : _asData(reason, checkerNoteLimit)}',
    if (step.isNotEmpty) 'Etapa: ${_asData(step, checkerNoteLimit)}',
    '<acao>',
    _asData(r.action, checkerActionLimit),
    '</acao>',
  ].join('\n');
}

/// Key of the cache (R6): a hash of the tool, the normalized action
/// (trimmed, runs of blanks collapsed) and the folder.
String commandCheckKey(CheckRequest r) {
  final action = r.action.trim().replaceAll(RegExp(r'\s+'), ' ');
  var cwd = r.cwd.trim();
  while (cwd.length > 1 && cwd.endsWith('/')) {
    cwd = cwd.substring(0, cwd.length - 1);
  }
  return sha256
      .convert(utf8.encode('${r.toolName}\u0000$action\u0000$cwd'))
      .toString();
}

/// The verdicts of each session (R6): the same action in the same folder
/// reuses the answer, even while the first check is still running.
/// Unavailable answers are not kept, so the next try runs again.
class CommandCheckCache {
  final _bySession = <String, Map<String, Future<CheckResult>>>{};

  Future<CheckResult>? get(String sessionId, String key) =>
      _bySession[sessionId]?[key];

  void put(String sessionId, String key, Future<CheckResult> result) {
    final m = _bySession.putIfAbsent(sessionId, () => {});
    m.remove(key);
    m[key] = result;
    while (m.length > checkerCacheLimit) {
      m.remove(m.keys.first);
    }
  }

  void remove(String sessionId, String key) =>
      _bySession[sessionId]?.remove(key);

  /// Drops what [sessionId] checked (the session closed or was deleted).
  void forget(String sessionId) => _bySession.remove(sessionId);
}

final commandCheckCacheProvider = Provider<CommandCheckCache>(
  (ref) => CommandCheckCache(),
);

/// What the conferente did in one session (D6): "N conferidas · ~X mil
/// tokens" in Detalhes.
@immutable
class CommandCheckTotal {
  const CommandCheckTotal({this.count = 0, this.tokens = 0});

  /// Actions that got a verdict (safe or dangerous), the reused ones
  /// included.
  final int count;

  /// Tokens the runs spent (a reused verdict spends none).
  final int tokens;

  @override
  bool operator ==(Object other) =>
      other is CommandCheckTotal &&
      other.count == count &&
      other.tokens == tokens;

  @override
  int get hashCode => Object.hash(count, tokens);

  @override
  String toString() => 'CommandCheckTotal($count, $tokens)';
}

/// The total of one session, by session id (D6). T3 shows it in Detalhes.
class CommandCheckTotals extends Notifier<CommandCheckTotal> {
  CommandCheckTotals(this.sessionId);

  final String sessionId;

  @override
  CommandCheckTotal build() => const CommandCheckTotal();

  /// Counts [result]: a verdict adds one; the tokens of any run add up.
  void add(CheckResult result) {
    if (!ref.mounted) return;
    final verdict = result.verdict != CheckVerdict.unavailable;
    if (!verdict && result.tokens == 0) return;
    state = CommandCheckTotal(
      count: state.count + (verdict ? 1 : 0),
      tokens: state.tokens + result.tokens,
    );
  }
}

final commandCheckTotalsProvider =
    NotifierProvider.family<CommandCheckTotals, CommandCheckTotal, String>(
      CommandCheckTotals.new,
    );

/// The conferente on a structured run (R4–R7). Never throws: a failure,
/// an answer outside the schema or the time limit is
/// [CheckResult.unavailable], and the caller turns the action into ASK.
///
/// Only call it for CHECKED actions (R7): it does not know levels.
class StructuredCommandChecker implements CommandChecker {
  StructuredCommandChecker({
    required this.runner,
    required this.cache,
    this.unavailableReason,
    this.onResult,
    this.timeout = commandCheckerTimeout,
  });

  final CheckerRunner runner;
  final CommandCheckCache cache;

  /// Why the conferente cannot run now (null = it can).
  final String? Function()? unavailableReason;

  /// Every answer of a session, for its total (D6).
  final void Function(String sessionId, CheckResult result)? onResult;
  final Duration timeout;

  @override
  Future<CheckResult> check(CheckRequest request) async {
    try {
      final off = unavailableReason?.call();
      if (off != null) return CheckResult.unavailable(off);
      final key = commandCheckKey(request);
      final pending = cache.get(request.sessionId, key);
      if (pending != null) {
        final r = await pending;
        if (r.verdict != CheckVerdict.unavailable) {
          final reused = CheckResult(
            verdict: r.verdict,
            reason: r.reason,
            risk: r.risk,
            cached: true,
          );
          onResult?.call(request.sessionId, reused);
          return reused;
        }
      }
      final running = _run(request);
      cache.put(request.sessionId, key, running);
      final r = await running;
      if (r.verdict == CheckVerdict.unavailable) {
        cache.remove(request.sessionId, key);
      }
      onResult?.call(request.sessionId, r);
      return r;
    } catch (e) {
      debugPrint('conferente: $e');
      return const CheckResult.unavailable(checkerUnavailableText);
    }
  }

  Future<CheckResult> _run(CheckRequest request) async {
    final stop = Completer<void>();
    try {
      final out = await runner(
        CheckerRun(
          request: request,
          prompt: commandCheckerPrompt(request),
          instructions: commandCheckerInstructions,
          schema: commandCheckerSchema,
          timeout: timeout,
          cancelled: stop.future,
        ),
      ).timeout(timeout);
      return parseCheckerAnswer(out.data, tokens: out.tokens);
    } on TimeoutException {
      if (!stop.isCompleted) stop.complete();
      return CheckResult.unavailable(
        '$checkerUnavailableText: não respondeu em ${timeout.inSeconds} s',
      );
    } catch (e) {
      debugPrint('conferente: $e');
      return CheckResult.unavailable('$checkerUnavailableText: falhou');
    }
  }
}

/// The run's answer as a [CheckResult] (R4); anything outside the schema
/// is unavailable, never safe.
CheckResult parseCheckerAnswer(Object? data, {int tokens = 0}) {
  const malformed = CheckResult.unavailable(
    '$checkerUnavailableText: resposta fora do formato',
  );
  if (data is! Map) return malformed;
  final verdict = switch (data['veredito']) {
    checkerSafe => CheckVerdict.safe,
    checkerDangerous => CheckVerdict.dangerous,
    _ => null,
  };
  final reason = data['motivo'];
  if (verdict == null || reason is! String || reason.trim().isEmpty) {
    return CheckResult(
      verdict: CheckVerdict.unavailable,
      reason: malformed.reason,
      tokens: tokens,
    );
  }
  final risk = data['risco'];
  return CheckResult(
    verdict: verdict,
    reason: reason.trim(),
    risk: verdict == CheckVerdict.dangerous && risk is String
        ? (risk.trim().isEmpty ? null : risk.trim())
        : null,
    tokens: tokens,
  );
}
