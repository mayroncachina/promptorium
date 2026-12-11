/// What the session shows when the app refuses a HUMAN ONLY action
/// (SPEC-118 R12, D10), and the marks of a request the levels must not
/// approve alone (R8).
library;

import '../secrets/secret_scanner.dart';
import 'action_category.dart';
import 'action_classifier.dart';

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

/// Key of a request whose provider already decided ASK by the levels (the
/// Codex, SPEC-118 R6): the app shows the card without classifying again.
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
