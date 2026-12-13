import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/codex/codex_provider.dart';
import 'package:promptorium/core/permissions/action_category.dart';
import 'package:promptorium/core/permissions/action_classifier.dart';
import 'package:promptorium/core/permissions/permission_gate.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/core/providers/agent_event.dart';
import 'package:promptorium/core/providers/agent_provider.dart';
import 'package:promptorium/core/providers/permission_policy.dart';
import 'package:promptorium/features/project/project_config.dart';

import 'codex_replay.dart';
import 'fake_codex.dart';

/// SPEC-118 R6, R8, D10: "Por níveis" in the Codex App Server, over the
/// recorded `untrusted` turn of T1 (`niveis-untrusted.jsonl`): five
/// commands (one of them refused) and an `apply_patch`.
void main() {
  ActionClassifier classifier({PermissionSettings? settings}) =>
      ActionClassifier(
        PermissionContext(
          sessionDir: '<sonda>/repo',
          home: '/home/pessoa',
          sessionBranch: 'spec/031-stripe',
          settings: settings ?? const PermissionSettings(),
          // The probe refused `echo RECUSAR > recusado.txt`.
          config: ProjectConfig.parse('''
permissoes:
  "echo RECUSAR*": HUMAN ONLY
'''),
        ),
      );

  Future<({FakeCodex fake, CodexRun run, List<AgentEvent> events})> replay(
    ActionClassifier c, {
    List<CodexLine> Function(List<CodexLine>)? edit,
  }) async {
    var t = readCodexTranscript('$codexFixtures/niveis-untrusted.jsonl');
    if (edit != null) t = edit(t);
    final fake = FakeCodex.replay(t, fallback: codexHandshake());
    final run =
        await CodexProvider(
              starter: (exe, args, {workingDirectory, environment}) async =>
                  fake,
            ).start(
              AgentStartOptions.forAccess(
                AgentAccess.levels,
                workingDirectory: '<sonda>/repo',
                model: 'gpt-5.6-luna',
              ),
            )
            as CodexRun;
    run.levelGate = (tool, input) async => c.classifyTool(tool, input);
    final events = <AgentEvent>[];
    run.events.listen((e) {
      events.add(e);
      if (e is PermissionRequest) {
        unawaited(run.approve(e.requestId).catchError((Object _) {}));
      }
    });
    addTearDown(() async {
      await run.stop(timeout: const Duration(milliseconds: 50));
      await fake.finish();
    });
    await run.send('turno');
    for (var i = 0; i < 400 && events.whereType<Result>().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return (fake: fake, run: run, events: events);
  }

  test('policy: danger-full-access + untrusted; the terminal falls back to '
      'Editar', () {
    expect(codexAccessPolicy(AgentAccess.levels), (
      sandbox: 'danger-full-access',
      approval: 'untrusted',
    ));
    expect(codexCliPolicy(AgentAccess.levels), (
      sandbox: 'workspace-write',
      approval: 'on-request',
    ));
  });

  test('AUTO accepted and HUMAN ONLY declined in the run, without a card; '
      'the reason goes by turn/steer', () async {
    final r = await replay(classifier());
    expect(r.events.whereType<PermissionRequest>(), isEmpty);
    expect(r.fake.appAnswers[0]!['result'], {'decision': 'accept'}); // ls
    expect(r.fake.appAnswers[1]!['result'], {'decision': 'accept'});
    expect(r.fake.appAnswers[2]!['result'], {'decision': 'accept'});
    expect(r.fake.appAnswers[3]!['result'], {'decision': 'accept'});
    expect(r.fake.appAnswers[4]!['result'], {'decision': 'decline'});
    // The edit inside the session folder is AUTO too.
    expect(r.fake.appAnswers[5]!['result'], {'decision': 'accept'});
    final turn = r.fake.writtenJson.firstWhere(
      (m) => m['method'] == 'turn/start',
    );
    expect(turn['params']['approvalPolicy'], 'untrusted');
    expect(turn['params']['sandboxPolicy'], {'type': 'dangerFullAccess'});
    final steer = r.fake.writtenJson.singleWhere(
      (m) => m['method'] == 'turn/steer',
    );
    expect(
      '${steer['params']['input']}',
      contains('é feito pela pessoa. Pare aqui e avise.'),
    );
    final refused = r.events
        .whereType<SystemOther>()
        .where((e) => e.subtype == codexLevelRefusedSubtype)
        .single;
    expect(refused.json['decision']['nivel'], 'human-only');
    expect(
      (refused.json['decision']['partes'] as List).first['regra'],
      contains('echo RECUSAR'),
    );
  });

  test('SPEC-126 R11: each AUTO the run accepted emits one event for the '
      'record (tool, command without the login shell, category, item id); '
      'the HUMAN ONLY does not', () async {
    final r = await replay(classifier());
    final autos = [
      for (final e in r.events.whereType<SystemOther>())
        if (e.subtype == codexLevelAutoSubtype) e,
    ];
    // ls, git status, touch, … (4 commands) and the patch edit.
    expect(autos, hasLength(5));
    expect(autos.first.json['ferramenta'], 'Bash');
    expect(autos.first.json['comando'], 'ls');
    expect(autos.first.json['tool_use_id'], startsWith('exec-'));
    expect(autos[1].json['comando'], 'git status');
    expect(autos.last.json['ferramenta'], 'Edit');
    expect(autos.last.json['categoria'], ActionCategory.editarNaPasta.id);
    for (final e in autos) {
      expect('${e.json['comando']}', isNot(contains('zsh -lc')));
      expect('${e.json['comando']}', isNot(contains('RECUSAR')));
      // Only for the record: not stored with the session's events.
      expect(isStoredEvent(e), isFalse);
    }
  });

  test('ASK reaches the app as a request marked as decided', () async {
    final r = await replay(
      classifier(
        settings: const PermissionSettings().withLevel(
          ActionCategory.editarNaPasta,
          PermissionLevel.ask,
        ),
      ),
    );
    final asks = r.events.whereType<PermissionRequest>().toList();
    // `touch novo.txt` and the patch edit the folder: both ASK now.
    expect(asks, hasLength(2));
    for (final a in asks) {
      expect((a.json['request'] as Map)[providerAskKey], isTrue);
    }
    expect(r.fake.appAnswers[0]!['result'], {'decision': 'accept'}); // ls
  });

  test('an edit whose files did not arrive yet is ASK', () async {
    final r = await replay(
      classifier(),
      // The `item/started` of the fileChange is lost.
      edit: (t) => [
        for (final l in t)
          if (!(l.msg['method'] == 'item/started' &&
              (l.msg['params']?['item']?['type']) == 'fileChange'))
            l,
      ],
    );
    final asks = r.events.whereType<PermissionRequest>().toList();
    expect(asks, hasLength(1));
    expect(asks.single.toolName, 'Edit');
    expect((asks.single.json['request'] as Map)[providerAskKey], isTrue);
  });

  test('Editar is unchanged: every request reaches the app, no gate', () async {
    final t = readCodexTranscript('$codexFixtures/niveis-untrusted.jsonl');
    final fake = FakeCodex.replay(t, fallback: codexHandshake());
    final run =
        await CodexProvider(
              starter: (exe, args, {workingDirectory, environment}) async =>
                  fake,
            ).start(
              AgentStartOptions.forAccess(
                AgentAccess.edit,
                workingDirectory: '<sonda>/repo',
              ),
            )
            as CodexRun;
    var gated = 0;
    run.levelGate = (tool, input) async {
      gated++;
      return classifier().classifyTool(tool, input);
    };
    final asks = <PermissionRequest>[];
    var done = false;
    run.events.listen((e) {
      if (e is Result) done = true;
      if (e is PermissionRequest) {
        asks.add(e);
        unawaited(run.approve(e.requestId).catchError((Object _) {}));
      }
    });
    addTearDown(() async {
      await run.stop(timeout: const Duration(milliseconds: 50));
      await fake.finish();
    });
    await run.send('turno');
    for (var i = 0; i < 400 && !done; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(gated, 0);
    expect(asks, hasLength(6));
  });
}
