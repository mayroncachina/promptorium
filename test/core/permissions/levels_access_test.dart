import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';
import 'package:promptorium/core/permissions/permission_gate.dart';
import 'package:promptorium/core/providers/agent_provider.dart';
import 'package:promptorium/core/providers/capabilities.dart';
import 'package:promptorium/core/providers/claude_code_provider.dart';

import '../secrets/fake_secrets.dart';

/// SPEC-118 R6, R9: the mode "Por níveis" as an access intent.
void main() {
  test('stored as niveis, run by the CLI as default', () {
    const m = ClaudePermissionMode.levels;
    expect(m.cliValue, 'niveis');
    expect(m.cliFlag, 'default');
    expect(ClaudePermissionMode.fromCli('niveis'), m);
    expect(
      const ClaudeOptions(permissionMode: m).toArgs(),
      containsAllInOrder(['--permission-mode', 'default']),
    );
    expect(AgentAccess.fromClaudeMode(m), AgentAccess.levels);
    expect(AgentAccess.levels.legacyMode, m);
    expect(AgentAccess.levels.worktreeOnly, isTrue);
    expect(AgentAccess.edit.worktreeOnly, isFalse);
    expect(
      ClaudeCodeProvider.permissionModeFor(AgentAccess.levels),
      ClaudePermissionMode.levels,
    );
  });

  test('AgentStartOptions carries the access', () {
    final o = AgentStartOptions.forAccess(
      AgentAccess.levels,
      workingDirectory: '/w',
    );
    expect(o.levels, isTrue);
    expect(o.yolo, isFalse);
    expect(o.mode, PromptMode.edit);
    expect(o.access, AgentAccess.levels);
  });

  test('capability declared by every provider, with its reason', () {
    for (final caps in [
      ProviderCapabilities.claude,
      ProviderCapabilities.codex,
      ProviderCapabilities.acp('gemini', 'Gemini'),
    ]) {
      expect(caps.supports(ProviderCapability.permissionLevels), isTrue);
      expect(caps[ProviderCapability.permissionLevels].reason, isNotNull);
    }
  });

  test('a rule ask of the person marks the request', () {
    expect(personAskRule({'decision_reason_type': 'rule'}), isTrue);
    expect(personAskRule({'server_policy_ask_only': true}), isTrue);
    expect(personAskRule({'server_policy_ask_only': false}), isFalse);
    expect(personAskRule(const {}), isFalse);
  });

  test('ACP calls are read by their kind and locations', () {
    final run = levelsToolOf(
      'Run ls',
      {'command': 'ls'},
      {'acp_kind': 'execute'},
    );
    expect(run.$1, 'Bash');
    expect(run.$2, {'command': 'ls'});
    final edit = levelsToolOf('Edit a', const {}, {
      'acp_kind': 'edit',
      'acp_locations': [
        {'path': '/w/a.dart'},
      ],
    });
    expect(edit.$1, 'Edit');
    expect(edit.$2, {'file_path': '/w/a.dart'});
    expect(
      levelsToolOf('Delete', const {}, {
        'acp_kind': 'delete',
        'acp_locations': [
          {'path': '/w/b'},
        ],
      }).$2['command'],
      "rm '/w/b'",
    );
    // Claude and Codex requests pass as they are.
    expect(levelsToolOf('Bash', {'command': 'x'}, const {}).$1, 'Bash');
  });

  test('a refusal never shows a secret', () {
    final key = fakeStripe;
    final text = refusalActionText('curl -H "Authorization: Bearer $key" x');
    expect(text, isNot(contains(key)));
  });
}
