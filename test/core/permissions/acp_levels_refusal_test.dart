import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/core/permissions/permission_gate.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/providers/acp_provider.dart';
import 'package:promptorium/core/providers/agent_provider.dart';

import '../claude/claude_process_test.dart' show FakeProcess;
import 'permission_corpus.dart';

Future<void> pump() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// SPEC-118 D10: an ACP agent learns why a HUMAN ONLY was refused.
void main() {
  late FakeProcess fake;
  late AcpRun run;
  late List<ClaudeEvent> events;

  void reply(int id, Object result) =>
      fake.emit(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));

  setUp(() async {
    fake = FakeProcess();
    final provider = AcpProvider(
      id: 'acp-x',
      displayName: 'X',
      command: ['x', '--acp'],
      starter: (exe, args, {workingDirectory, environment}) async => fake,
    );
    final starting = provider.start(
      const AgentStartOptions(
        workingDirectory: wt,
        mode: PromptMode.edit,
        levels: true,
      ),
    );
    await pump();
    reply(1, {'protocolVersion': 1, 'agentCapabilities': {}});
    await pump();
    reply(2, {'sessionId': 'sess-1'});
    run = (await starting) as AcpRun;
    events = [];
    run.events.listen(events.add);
  });

  void ask(int rpcId, Map<String, Object?> call) => fake.emit(
    jsonEncode({
      'jsonrpc': '2.0',
      'id': rpcId,
      'method': 'session/request_permission',
      'params': {
        'sessionId': 'sess-1',
        'toolCall': call,
        'options': [
          {'optionId': 'ok', 'name': 'Permitir', 'kind': 'allow_once'},
          {'optionId': 'nao', 'name': 'Negar', 'kind': 'reject_once'},
        ],
      },
    }),
  );

  test('a HUMAN ONLY is rejected with the reason in _meta and again first '
      'in the next prompt; AUTO is approved', () async {
    final sending = run.send('Publique');
    await pump();
    final firstPrompt = fake.writtenJson.last;
    ask(40, {
      'toolCallId': 't1',
      'title': 'git push origin main',
      'kind': 'execute',
      'rawInput': {'command': 'git push origin main'},
    });
    ask(41, {
      'toolCallId': 't2',
      'title': 'git status',
      'kind': 'execute',
      'rawInput': {'command': 'git status'},
    });
    await pump();
    final requests = events.whereType<PermissionRequest>().toList();
    expect(requests, hasLength(2));

    final c = classifier();
    final push = classifyPermissionRequest(c, requests[0]);
    expect(push.level, PermissionLevel.humanOnly);
    expect(await answerByLevel(run, requests[0], push), LevelAnswer.refused);
    final refusal = fake.writtenJson.firstWhere((j) => j['id'] == 40);
    expect(refusal['result'], {
      'outcome': {'outcome': 'selected', 'optionId': 'nao'},
      '_meta': {acpRefusalMetaKey: push.message},
    });

    final status = classifyPermissionRequest(c, requests[1]);
    expect(status.level, PermissionLevel.auto);
    expect(await answerByLevel(run, requests[1], status), LevelAnswer.approved);
    expect(fake.writtenJson.firstWhere((j) => j['id'] == 41)['result'], {
      'outcome': {'outcome': 'selected', 'optionId': 'ok'},
    });

    reply(firstPrompt['id'] as int, {'stopReason': 'end_turn'});
    await sending;

    // The turn is over: the reason goes first in the next prompt, once.
    final next = run.send('E agora?');
    await pump();
    final prompt = fake.writtenJson.last;
    expect(prompt['method'], 'session/prompt');
    expect(prompt['params']['prompt'], [
      {
        'type': 'text',
        'text': refusalReasonsPrompt([push.message!]),
      },
      {'type': 'text', 'text': 'E agora?'},
    ]);
    expect(
      refusalReasonsPrompt([push.message!]),
      contains('Promptorium: push para main é feito pela pessoa.'),
    );
    reply(prompt['id'] as int, {'stopReason': 'end_turn'});
    await next;

    final third = run.send('Mais um');
    await pump();
    expect(fake.writtenJson.last['params']['prompt'], [
      {'type': 'text', 'text': 'Mais um'},
    ]);
    reply(fake.writtenJson.last['id'] as int, {'stopReason': 'end_turn'});
    await third;
  });
}
