/// The record of the permission decisions (SPEC-126 R11): who decided each
/// action (the rule, the conferente or the person), with the command
/// masked. Pure: the repository stores it, the screens read it.
library;

import 'package:flutter/foundation.dart';

import '../providers/agent_event.dart';
import '../secrets/secret_scanner.dart';
import 'action_category.dart';
import 'action_classifier.dart';
import 'command_checker.dart';
import 'permission_gate.dart';
import 'permission_level.dart';
import 'shell_parse.dart';

/// Who decided an action.
enum DecidedBy {
  /// The level alone: AUTO released, HUMAN ONLY refused.
  rule('regra', 'regra'),

  /// The conferente said safe (SPEC-126 R3).
  checker('conferente', 'conferente'),

  /// The person, on the card.
  person('pessoa', 'você');

  const DecidedBy(this.key, this.label);

  /// Stored in `permission_decisions.decided_by`.
  final String key;

  /// "regra", "conferente", "você".
  final String label;

  static DecidedBy fromKey(String? key) =>
      values.firstWhere((v) => v.key == key, orElse: () => rule);
}

/// What came of an action.
enum DecisionOutcome {
  /// Ran with no card (AUTO, or CHECKED the conferente said safe).
  released('liberou'),

  /// The person approved it.
  approved('aprovou'),

  /// The person denied it.
  denied('negou'),

  /// HUMAN ONLY: refused by the app.
  refused('recusou');

  const DecisionOutcome(this.key);

  /// Stored and shown ("liberou", "aprovou"…).
  final String key;

  /// The action ran.
  bool get ran => this == released || this == approved;

  static DecisionOutcome fromKey(String? key) =>
      values.firstWhere((v) => v.key == key, orElse: () => released);
}

/// Longest command kept in the record.
const permissionLogCommandLimit = 1000;

/// One decision of the record.
@immutable
class PermissionLogEntry {
  const PermissionLogEntry({
    this.id,
    this.sessionId,
    this.conversationId,
    this.sessionTitle = '',
    this.projectPath,
    this.toolUseId,
    required this.tool,
    required this.command,
    required this.categoryId,
    required this.level,
    required this.decidedBy,
    required this.outcome,
    this.rule,
    this.verdict,
    this.reason,
    this.risk,
    this.tokens = 0,
    required this.at,
  });

  final int? id;
  final String? sessionId;
  final int? conversationId;
  final String sessionTitle;
  final String? projectPath;
  final String? toolUseId;
  final String tool;

  /// Already masked ([maskedLogCommand]).
  final String command;
  final String categoryId;
  final PermissionLevel level;
  final DecidedBy decidedBy;
  final DecisionOutcome outcome;
  final String? rule;
  final CheckVerdict? verdict;
  final String? reason;
  final String? risk;
  final int tokens;
  final DateTime at;

  ActionCategory? get category => ActionCategory.fromId(categoryId);

  /// "Rede que executa ou envia" (the id when unknown).
  String get categoryLabel => category?.label ?? categoryId;

  /// The conferente released it: the "conferido" seal.
  bool get conferred =>
      decidedBy == DecidedBy.checker && outcome == DecisionOutcome.released;

  PermissionLogEntry copyWith({
    int? id,
    String? sessionId,
    int? conversationId,
    String? sessionTitle,
    String? projectPath,
  }) => PermissionLogEntry(
    id: id ?? this.id,
    sessionId: sessionId ?? this.sessionId,
    conversationId: conversationId ?? this.conversationId,
    sessionTitle: sessionTitle ?? this.sessionTitle,
    projectPath: projectPath ?? this.projectPath,
    toolUseId: toolUseId,
    tool: tool,
    command: command,
    categoryId: categoryId,
    level: level,
    decidedBy: decidedBy,
    outcome: outcome,
    rule: rule,
    verdict: verdict,
    reason: reason,
    risk: risk,
    tokens: tokens,
    at: at,
  );
}

/// [text] on one line, with every secret masked and cut to
/// [permissionLogCommandLimit] (R11: no secret in the record).
String maskedLogCommand(String text) {
  final line = maskSecretsInText(text.replaceAll('\n', ' ').trim());
  return line.length <= permissionLogCommandLimit
      ? line
      : '${line.substring(0, permissionLogCommandLimit)}…';
}

/// The action of [e] as the record keeps it: the shell command (without
/// the Codex's `zsh -lc '…'`), or the decisive part of [d] for another
/// tool.
String logActionOf(PermissionRequest e, PermissionDecision d) {
  final (tool, input) = levelsToolOf(
    e.toolName,
    e.input,
    permissionRequestOf(e),
  );
  final shell = permissionToolGroups['shell']!.contains(tool);
  final command = shell ? shownShellCommandOf(input) : '';
  return command.trim().isEmpty ? d.decisive.text : command;
}

/// The entry of a request [e] decided by [d] (R11).
PermissionLogEntry permissionLogEntry(
  PermissionRequest e,
  PermissionDecision d, {
  required DecidedBy by,
  required DecisionOutcome outcome,
  DateTime? at,
}) {
  final check = d.check;
  return PermissionLogEntry(
    toolUseId: e.toolUseId,
    tool: e.toolName,
    command: maskedLogCommand(logActionOf(e, d)),
    categoryId: d.decisive.category.id,
    level: d.level,
    decidedBy: by,
    outcome: outcome,
    rule: d.level == PermissionLevel.humanOnly ? d.decisive.rule : null,
    verdict: check?.verdict,
    reason: check?.reason == null ? null : maskSecretsInText(check!.reason!),
    risk: check?.risk == null ? null : maskSecretsInText(check!.risk!),
    tokens: check?.tokens ?? 0,
    at: at ?? DateTime.now(),
  );
}

/// The entry of [answer] by the levels alone (no card): AUTO and a CHECKED
/// the conferente released; null for the card. A HUMAN ONLY is recorded
/// from its refusal text ([refusalLogEntry]), the one path every provider
/// takes.
PermissionLogEntry? levelAnswerLogEntry(
  PermissionRequest e,
  PermissionDecision d,
  LevelAnswer answer,
) => switch (answer) {
  LevelAnswer.approved => permissionLogEntry(
    e,
    d,
    by: DecidedBy.rule,
    outcome: DecisionOutcome.released,
  ),
  LevelAnswer.conferred => permissionLogEntry(
    e,
    d,
    by: DecidedBy.checker,
    outcome: DecisionOutcome.released,
  ),
  LevelAnswer.refused || LevelAnswer.card => null,
};

/// The entry of an action the levels hook of the Claude Code released as
/// AUTO by itself (its `auto` log line: `ferramenta`, `comando`,
/// `categoria`, `tool_use_id`), with the command masked; null for a line
/// without a tool or for the agent's own tools (`TodoWrite`…), which would
/// only flood the record.
PermissionLogEntry? hookAutoLogEntry(Map<dynamic, dynamic> j, {DateTime? at}) {
  final tool = '${j['ferramenta'] ?? ''}'.trim();
  if (tool.isEmpty || permissionToolGroups['interna']!.contains(tool)) {
    return null;
  }
  final command = '${j['comando'] ?? ''}';
  final id = j['tool_use_id'];
  return PermissionLogEntry(
    toolUseId: id is String && id.isNotEmpty ? id : null,
    tool: tool,
    command: maskedLogCommand(command.trim().isEmpty ? tool : command),
    categoryId: '${j['categoria'] ?? ''}',
    level: PermissionLevel.auto,
    decidedBy: DecidedBy.rule,
    outcome: DecisionOutcome.released,
    at: at ?? DateTime.now(),
  );
}

/// The released AUTO actions of one run already in the record: the same
/// tool and command go in once per run (the hook answers every call, the
/// reads included).
class AutoLogDedup {
  final _seen = <String>{};

  /// True the first time the run sees [e]'s tool and command.
  bool firstTime(PermissionLogEntry e) =>
      _seen.add('${e.tool}\u0000${e.command}');
}

/// The parts of [humanOnlyRefusalText]: the masked action, the category
/// label and the rule.
typedef HumanOnlyRefusal = ({String command, String category, String rule});

final _refusal = RegExp(
  r'^Recusado pelo Promptorium · HUMAN ONLY · `(.*)` · Categoria (.*?) · '
  r'regra (.*)$',
  dotAll: true,
);

/// [text] when it is a HUMAN ONLY refusal of the levels (the note of the
/// timeline, the hook's reason); null otherwise.
HumanOnlyRefusal? parseHumanOnlyRefusal(String text) {
  final m = _refusal.firstMatch(text.trim());
  if (m == null) return null;
  return (command: m[1]!, category: m[2]!, rule: m[3]!);
}

/// The entry of a HUMAN ONLY refusal by its [text] ([humanOnlyRefusalText]);
/// null when the text is not one.
PermissionLogEntry? refusalLogEntry(
  String text, {
  String tool = 'Bash',
  DateTime? at,
}) {
  final r = parseHumanOnlyRefusal(text);
  if (r == null) return null;
  final category = ActionCategory.values
      .where((c) => c.label == r.category)
      .firstOrNull;
  return PermissionLogEntry(
    tool: tool,
    command: maskedLogCommand(r.command),
    categoryId: category?.id ?? r.category,
    level: PermissionLevel.humanOnly,
    decidedBy: DecidedBy.rule,
    outcome: DecisionOutcome.refused,
    rule: r.rule,
    at: at ?? DateTime.now(),
  );
}

/// "312 tokens", "~1,6 mil tokens", "~14 mil tokens" (D6, the card).
String formatCheckerTokens(int n) {
  if (n < 1000) return '$n tokens';
  final k = n / 1000;
  final v = k < 10
      ? k.toStringAsFixed(1).replaceAll('.', ',').replaceAll(',0', '')
      : k.round().toString();
  return '~$v mil tokens';
}

/// "9 conferidas · ~14 mil tokens" (D6).
String checkerTotalText(int count, int tokens) =>
    '${count == 1 ? '1 conferida' : '$count conferidas'} · '
    '${formatCheckerTokens(tokens)}';

/// Why the conferente could not answer, short, for the chip of the card
/// ("tempo esgotado · 20 s", "desligado em Provedores", "falhou").
String checkerUnavailableChip(String? reason) {
  var r = (reason ?? '').trim();
  const prefix = 'Conferente indisponível';
  if (r.startsWith(prefix)) r = r.substring(prefix.length);
  r = r.replaceFirst(RegExp(r'^[:\s·]+'), '').trim();
  final timeout = RegExp(r'não respondeu em (\d+) s').firstMatch(r);
  if (timeout != null) return 'tempo esgotado · ${timeout[1]} s';
  return r.isEmpty ? 'sem resposta' : r;
}
