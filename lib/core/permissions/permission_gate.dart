/// What the session shows when the app refuses a HUMAN ONLY action
/// (SPEC-118 R12, D10), and the marks of a request the levels must not
/// approve alone (R8).
library;

import '../providers/agent_event.dart';
import '../providers/agent_provider.dart';
import '../secrets/secret_scanner.dart';
import 'action_category.dart';
import 'action_classifier.dart';
import 'command_checker.dart';
import 'permission_level.dart';
import 'shell_parse.dart';

/// The text of an action in the refusal, with any secret masked (as the
/// Vigia masks a command, SPEC-085) and cut to 300 characters.
String refusalActionText(String text) {
  final line = text.replaceAll('\n', ' ').trim();
  final scan = scanSecrets(
    'diff --git a/cmd b/cmd\n+++ b/cmd\n@@ -0,0 +1,1 @@\n+$line\n',
    salt: 'refusal',
  );
  for (final f in scan.findings) {
    if (f.maskedLine case final m? when m.isNotEmpty) return m;
  }
  return line.length <= 300 ? line : '${line.substring(0, 300)}…';
}

/// "Recusado pelo Promptorium · HUMAN ONLY · `git push origin main` ·
/// Categoria Só a pessoa · regra push para main" (screen 4).
String humanOnlyRefusalText({
  required String text,
  required String categoryId,
  required String rule,
}) {
  final category = ActionCategory.fromId(categoryId)?.label ?? categoryId;
  return 'Recusado pelo Promptorium · HUMAN ONLY · '
      '`${refusalActionText(text)}` · Categoria $category · regra $rule';
}

/// [humanOnlyRefusalText] of a decision (its decisive part).
String refusalTextOf(PermissionDecision d) => humanOnlyRefusalText(
  text: d.decisive.text,
  categoryId: d.decisive.category.id,
  rule: d.decisive.rule,
);

/// Whether a `can_use_tool` came from a rule of the person (`ask` in a
/// settings, `decision_reason_type: "rule"`) or of the organization
/// (`server_policy_ask_only`): the levels never approve it alone, even when
/// AUTO (T1, D7: the stricter wins).
bool personAskRule(Map<String, dynamic> request) =>
    request['decision_reason_type'] == 'rule' ||
    request['server_policy_ask_only'] == true;

/// Key of a request whose provider already decided it is not AUTO nor
/// HUMAN ONLY by the levels (the Codex, SPEC-118 R6): never approved as
/// AUTO by the app; a CHECKED still goes to the conferente (SPEC-126 R3).
const providerAskKey = 'niveis_ask';

/// The tool and input the classifier reads for a request (R8). The ACP
/// agents name a call by its title; their `kind` says what it does
/// (`execute`, `edit`, `delete`, `read`…) and `locations` where.
(String, Map<String, dynamic>) levelsToolOf(
  String toolName,
  Map<String, dynamic> input,
  Map<String, dynamic> request,
) {
  final kind = request['acp_kind'];
  if (kind is! String) return (toolName, input);
  final paths = [
    if (request['acp_locations'] case final List l)
      for (final x in l)
        if (x is Map && x['path'] is String) x['path'] as String,
  ];
  String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
  final path =
      paths.firstOrNull ??
      str(input['path']) ??
      str(input['file_path']) ??
      str(input['abs_path']);
  return switch (kind) {
    'execute' => (
      'Bash',
      {'command': str(input['command']) ?? str(input['cmd']) ?? toolName},
    ),
    'edit' || 'move' => (
      'Edit',
      paths.length > 1 ? {'files': paths} : {'file_path': ?path},
    ),
    'delete' => (
      'Bash',
      {
        'command': [
          'rm',
          for (final p in paths.isEmpty ? [?path] : paths) shellQuote(p),
        ].join(' '),
      },
    ),
    'read' || 'search' => ('Read', {'file_path': ?path}),
    'fetch' => ('WebFetch', input),
    'think' => ('TodoWrite', input),
    _ => (toolName, input),
  };
}

/// `'…'` for one shell word.
String shellQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";

/// The `request` of a `can_use_tool` (empty when absent).
Map<String, dynamic> permissionRequestOf(PermissionRequest e) =>
    e.json['request'] is Map<String, dynamic>
    ? e.json['request'] as Map<String, dynamic>
    : const <String, dynamic>{};

/// The level of [e] by [classifier] (R8), with an ACP call translated to
/// the tool it stands for ([levelsToolOf]).
PermissionDecision classifyPermissionRequest(
  ActionClassifier classifier,
  PermissionRequest e,
) {
  final (tool, input) = levelsToolOf(
    e.toolName,
    e.input,
    permissionRequestOf(e),
  );
  return classifier.classifyTool(tool, input);
}

/// What [answerByLevel] did with a request.
enum LevelAnswer {
  /// AUTO: approved, no card.
  approved,

  /// CHECKED the conferente said safe: approved, no card, with the
  /// "conferido" seal (SPEC-126 R3).
  conferred,

  /// HUMAN ONLY: refused with the reason, no card (show [refusalTextOf]).
  refused,

  /// ASK, CHECKED the conferente said dangerous or could not answer (or
  /// AUTO marked by a rule of the person): the card, as in Editar.
  card,
}

/// SPEC-126 R3, R7: a CHECKED request goes to [checker]; its answer
/// travels in the returned decision ([PermissionDecision.check]) to
/// [answerByLevel] and to the card. Any other level, or a request marked by
/// a rule `ask` of the person, is returned as is: the conferente never sees
/// it. Only the action, the folder, the category, the agent's reason and
/// the step title go (D3).
Future<PermissionDecision> checkByLevel(
  CommandChecker checker,
  PermissionRequest e,
  PermissionDecision d, {
  required String sessionId,
  required String cwd,
  String? stepTitle,
}) async {
  if (d.level != PermissionLevel.checked) return d;
  if (personAskRule(permissionRequestOf(e))) return d;
  final checkedParts = [
    for (final p in d.parts)
      if (p.level == PermissionLevel.checked) p,
  ];
  final (tool, input) = levelsToolOf(
    e.toolName,
    e.input,
    permissionRequestOf(e),
  );
  final shell = permissionToolGroups['shell']!.contains(tool);
  // SPEC-126 E2E (M5): the conferente reads the command, not the Codex's
  // `zsh -lc '…'` around it.
  final action = shell
      ? shownShellCommandOf(input)
      : checkedParts.map((p) => p.text).join('\n');
  CheckResult result;
  try {
    result = await checker.check(
      CheckRequest(
        sessionId: sessionId,
        toolName: e.toolName,
        action: action.trim().isEmpty ? d.decisive.text : action,
        cwd: cwd,
        category: d.decisive.category,
        agentReason: e.description ?? e.decisionReason,
        stepTitle: stepTitle,
      ),
    );
  } catch (err) {
    // The contract says it never throws; a broken one still becomes ASK.
    result = CheckResult.unavailable('$err');
  }
  return d.withCheck(result);
}

/// SPEC-118 R8, shared by the sessions and the VIBEs: AUTO approved,
/// HUMAN ONLY refused with the reason (D10), ASK left for the card. A
/// request marked by a rule `ask` of the person (or decided ASK by its
/// provider) is never approved alone (T1, D7). Where the refusal itself
/// carries no text ([RefusalReasonRun]: Codex, ACP) the reason also goes by
/// the provider's own way.
///
/// SPEC-126 R3: a CHECKED [d] already went through [checkByLevel]; it is
/// approved only when the conferente said safe, otherwise the card (also
/// when it was never asked).
Future<LevelAnswer> answerByLevel(
  AgentRun run,
  PermissionRequest e,
  PermissionDecision d,
) async {
  final request = permissionRequestOf(e);
  switch (d.level) {
    case PermissionLevel.humanOnly:
      await run.deny(e.requestId, d.message!);
      if (run case final RefusalReasonRun r) {
        await r.deliverRefusalReason(d.message!);
      }
      return LevelAnswer.refused;
    case PermissionLevel.auto:
      if (personAskRule(request) || request[providerAskKey] == true) {
        return LevelAnswer.card;
      }
      await run.approve(e.requestId);
      return LevelAnswer.approved;
    case PermissionLevel.checked:
      // The Codex marks every request it did not answer ([providerAskKey]),
      // CHECKED included: here only a rule of the person keeps the card.
      if (!d.conferred || personAskRule(request)) return LevelAnswer.card;
      await run.approve(e.requestId);
      return LevelAnswer.conferred;
    case PermissionLevel.ask:
      return LevelAnswer.card;
  }
}

/// [humanOnlyRefusalText] of a HUMAN ONLY the Codex run declined by the
/// levels (`codex_level_refused`, SPEC-118 R12): its decisive part.
String codexLevelRefusalText(Map<String, dynamic> json) {
  final d = json['decision'];
  final parts = d is Map ? d['partes'] : null;
  final decisive = parts is List
      ? parts.whereType<Map>().firstWhere(
          (x) => x['nivel'] == PermissionLevel.humanOnly.key,
          orElse: () => const {},
        )
      : const {};
  return humanOnlyRefusalText(
    text: '${decisive['texto'] ?? json['command'] ?? ''}',
    categoryId: '${decisive['categoria'] ?? ''}',
    rule: '${decisive['regra'] ?? ''}',
  );
}
