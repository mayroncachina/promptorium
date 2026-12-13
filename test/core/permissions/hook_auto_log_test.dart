import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/managed_hooks.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_log.dart';

import '../secrets/fake_secrets.dart';

/// SPEC-126 R11 (decisão final): o AUTO que o hook de níveis do Claude Code
/// libera sozinho entra no registro, mascarado e sem repetir.
void main() {
  String line(Map<String, Object?> j) => jsonEncode({'evento': 'auto', ...j});

  test('a linha "auto" do hook vira uma decisão AUTO pela regra, '
      'liberada, com o comando mascarado', () {
    final a = HookActivity.fromLogLine(
      line({
        'ferramenta': 'Bash',
        'comando': 'GITHUB_TOKEN=$fakeGithub git status',
        'categoria': 'leitura',
        'tool_use_id': 'toolu_1',
        'em': '2026-12-13T10:00:00',
      }),
    )!;
    final e = a.released!;
    expect(e.tool, 'Bash');
    expect(e.toolUseId, 'toolu_1');
    expect(e.level, PermissionLevel.auto);
    expect(e.decidedBy, DecidedBy.rule);
    expect(e.outcome, DecisionOutcome.released);
    expect(e.categoryId, 'leitura');
    expect(e.at, DateTime(2026, 12, 13, 10));
    expect(e.command, isNot(contains(fakeGithub)));
    expect(e.command, contains('git status'));
    expect(e.command, maskedLogCommand('GITHUB_TOKEN=$fakeGithub git status'));
  });

  test('ferramentas do próprio agente e linhas sem ferramenta não entram', () {
    expect(
      HookActivity.fromLogLine(
        line({'ferramenta': 'TodoWrite', 'comando': 'TodoWrite'}),
      ),
      isNull,
    );
    expect(HookActivity.fromLogLine(line({'comando': 'ls'})), isNull);
    // Sem comando, a ferramenta fica no lugar dele.
    expect(
      hookAutoLogEntry({
        'ferramenta': 'mcp__linear__list_issues',
        'categoria': 'mcp-terceiros',
      })!.command,
      'mcp__linear__list_issues',
    );
  });

  test('a mesma ferramenta e o mesmo comando entram uma vez por execução', () {
    PermissionLogEntry entry(String tool, String command, String id) =>
        hookAutoLogEntry({
          'ferramenta': tool,
          'comando': command,
          'categoria': 'leitura',
          'tool_use_id': id,
        })!;
    final seen = AutoLogDedup();
    expect(seen.firstTime(entry('Read', 'Read /r/a.dart', 't1')), isTrue);
    expect(seen.firstTime(entry('Read', 'Read /r/a.dart', 't2')), isFalse);
    expect(seen.firstTime(entry('Read', 'Read /r/b.dart', 't3')), isTrue);
    expect(seen.firstTime(entry('Grep', 'Read /r/a.dart', 't4')), isTrue);
    // Outra execução começa do zero.
    expect(
      AutoLogDedup().firstTime(entry('Read', 'Read /r/a.dart', 't5')),
      isTrue,
    );
  });
}
