import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/permissions/levels_mode.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';

import 'permission_corpus.dart';

void main() {
  test('commandPattern: the first plain words and *, never the bare '
      'program', () {
    expect(commandPattern('flutter build apk --release'), 'flutter build apk*');
    expect(commandPattern('npm install bullmq'), 'npm install bullmq*');
    expect(commandPattern('docker compose up -d'), 'docker compose up*');
    expect(commandPattern('make'), 'make*');
    expect(commandPattern('rm -rf build'), 'rm -rf build');
    expect(
      commandPattern('curl -sL https://get.example.dev'),
      'curl -sL https://get.example.dev',
    );
  });

  test('alwaysAllowPattern: only for ASK, one rule for all the ASK parts; a '
      'rule with it makes the same command AUTO (R11, D5)', () {
    final c = classifier();
    final d = c.classifyCommand('flutter build apk --release');
    expect(d.level, PermissionLevel.ask);
    final pattern = alwaysAllowPattern(d)!;
    expect(pattern, 'flutter build apk*');

    expect(alwaysAllowPattern(c.classifyCommand('ls')), isNull);
    expect(alwaysAllowPattern(c.classifyCommand('git push origin main')), null);
    expect(
      alwaysAllowPattern(c.classifyCommand('make a && npm install x')),
      isNull,
    );
    expect(
      alwaysAllowPattern(
        c.classifyTool('mcp__linear__create_issue', const {}),
        shell: false,
      ),
      'mcp__linear__create_issue',
    );

    final withRule = classifier(
      appRules: [
        AppPermissionRule(
          projectPath: root,
          pattern: pattern,
          createdAt: DateTime(2026),
        ),
      ],
    );
    expect(
      withRule.classifyCommand('flutter build apk --debug').level,
      PermissionLevel.auto,
    );
  });
}
