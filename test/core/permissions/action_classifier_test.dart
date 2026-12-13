import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/permissions/action_category.dart';
import 'package:promptorium/core/permissions/action_classifier.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/core/permissions/shell_parse.dart';
import 'package:promptorium/features/project/project_config.dart';

import 'permission_corpus.dart';

void main() {
  const livre = PermissionSettings(profile: PermissionProfile.livre);

  group('corpus (R1, R2, R3)', () {
    final eq = classifier();
    final free = classifier(settings: livre);
    for (final (cmd, balanced, freeLevel, category) in commandCorpus) {
      test(cmd.split('\n').first, () {
        final d = eq.classifyCommand(cmd);
        expect(d.level, balanced, reason: '$d');
        expect(d.decisive.category, category, reason: '$d');
        expect(free.classifyCommand(cmd).level, freeLevel);
      });
    }
    for (final (tool, input, balanced, freeLevel, category) in toolCorpus) {
      test('ferramenta $tool $input', () {
        final d = eq.classifyTool(tool, input);
        expect(d.level, balanced, reason: '$d');
        expect(d.decisive.category, category, reason: '$d');
        expect(free.classifyTool(tool, input).level, freeLevel);
      });
    }
    test('the Codex 0.170 commands are never HUMAN ONLY', () {
      final cmds = codexFixtureCommands();
      expect(cmds, hasLength(26));
      for (final c in cmds) {
        expect(eq.classifyCommand(c).level, isNot(PermissionLevel.humanOnly));
      }
      expect(
        eq.classifyCommand("/usr/bin/zsh -lc 'rm novo.txt'").decisive.category,
        ActionCategory.apagarNaPasta,
      );
      expect(
        eq.classifyCommand("/usr/bin/zsh -lc 'git status'").level,
        PermissionLevel.auto,
      );
    });
  });

  group('parts and message (R3, D10)', () {
    test('ls && rm -rf ~: two parts, the strictest wins', () {
      final d = classifier().classifyCommand('ls && rm -rf ~');
      expect([for (final p in d.parts) p.text], ['ls', 'rm -rf ~']);
      expect(d.parts.first.level, PermissionLevel.auto);
      expect(d.parts.last.rule, 'rm -rf na home');
      expect(d.level, PermissionLevel.humanOnly);
      expect(
        d.message,
        'Promptorium: rm -rf na home é feito pela pessoa. Pare aqui e avise.',
      );
    });

    test('push to main names the branch', () {
      final d = classifier().classifyCommand('git push origin main');
      expect(d.decisive.rule, 'push para main');
      expect(
        d.message,
        'Promptorium: push para main é feito pela pessoa. Pare aqui e avise.',
      );
    });

    test('a session on the main branch cannot push without refspec', () {
      final c = classifier(sessionBranch: 'main');
      expect(c.classifyCommand('git push').level, PermissionLevel.humanOnly);
      expect(
        classifier(sessionBranch: null).classifyCommand('git push').level,
        PermissionLevel.ask,
      );
    });

    test('only HUMAN ONLY has a message', () {
      expect(classifier().classifyCommand('npm install').message, isNull);
    });

    test('a secret folder of the home names it', () {
      final d = classifier().classifyCommand('cat ~/.ssh/id_ed25519');
      expect(d.decisive.rule, 'ler ~/.ssh');
    });

    test('the worktree rule of the session decides git -C on the root', () {
      final d = classifier().classifyCommand('git -C $root status');
      expect(d.decisive.source, RuleSource.session);
      expect(d.decisive.rule, 'git -C na raiz do repositório');
    });

    test('a here-document body is not a command', () {
      final d = classifier().classifyCommand(
        "git commit -m \"\$(cat <<'EOF'\nsudo rm -rf /\nEOF\n)\"",
      );
      expect(d.level, PermissionLevel.auto);
    });
  });

  group('adjustments (R2)', () {
    test('a category can be adjusted, the title shows it', () {
      final s = const PermissionSettings().withLevel(
        ActionCategory.instalarDependencias,
        PermissionLevel.auto,
      );
      expect(s.title, 'Equilibrado, com ajustes');
      expect(
        classifier(settings: s).classifyCommand('npm install').level,
        PermissionLevel.auto,
      );
      expect(s.restore().title, 'Equilibrado');
    });

    test('an adjustment equal to the default is not kept', () {
      final s = livre.withLevel(
        ActionCategory.instalarDependencias,
        PermissionLevel.auto,
      );
      expect(s.adjusted, isFalse);
      expect(s.title, 'Livre');
    });

    test('the factory HUMAN ONLY cannot be adjusted', () {
      final s = const PermissionSettings().withLevel(
        ActionCategory.soAPessoa,
        PermissionLevel.auto,
      );
      expect(s.adjusted, isFalse);
      expect(
        classifier(settings: s).classifyCommand('sudo ls').level,
        PermissionLevel.humanOnly,
      );
    });

    test('an adjusted HUMAN ONLY tells the agent the rule', () {
      final s = const PermissionSettings().withLevel(
        ActionCategory.instalarDependencias,
        PermissionLevel.humanOnly,
      );
      expect(
        classifier(settings: s).classifyCommand('npm install').message,
        'Promptorium: npm install é feito pela pessoa. Pare aqui e avise.',
      );
    });

    test('JSON round trip', () {
      final s = livre
          .withLevel(ActionCategory.leitura, PermissionLevel.ask)
          .withLevel(ActionCategory.pushDaSessao, PermissionLevel.humanOnly);
      expect(PermissionSettings.fromJson(s.toJson()), s);
    });
  });

  group('project rules (R5, D4)', () {
    test('a hardening rule decides, with its pattern as the action', () {
      final d = classifier().classifyCommand('supabase db push --linked');
      expect(d.decisive.source, RuleSource.project);
      expect(d.decisive.rule, 'regra do projeto "supabase db push*"');
      expect(d.decisive.category, ActionCategory.semCategoria);
      expect(
        d.message,
        'Promptorium: supabase db push é feito pela pessoa. Pare aqui e avise.',
      );
    });

    test('a loosening rule is ignored and reported', () {
      final d = classifier().classifyCommand('git push');
      expect(d.level, PermissionLevel.ask);
      expect(d.decisive.ignored, ['git push*']);
      expect(d.decisive.source, RuleSource.factory);
    });

    test('bloquear-comandos is HUMAN ONLY', () {
      final d = classifier().classifyCommand('docker system prune -af');
      expect(d.level, PermissionLevel.humanOnly);
      expect(d.decisive.source, RuleSource.blockCommands);
    });

    test('statuses for the screen of rules', () {
      final s = {
        for (final r in classifier().projectRuleStatuses()) r.pattern: r,
      };
      expect(s['supabase db push*']!.applied, isTrue);
      expect(
        s['supabase db push*']!.reason,
        'aplicada · endurece Comando sem categoria (CHECKED)',
      );
      expect(s['git push*']!.applied, isFalse);
      expect(
        s['git push*']!.reason,
        'ignorada: afrouxa git push da branch da sessão (ASK). '
        'O config.yml só endurece.',
      );
      expect(s['docker system prune*']!.fromBlockCommands, isTrue);
      expect(
        s['docker system prune*']!.reason,
        'aplicada · veio de bloquear-comandos:',
      );
    });

    test('an unknown level is ignored', () {
      final c = classifier(
        projectConfig: ProjectConfig.parse('permissoes:\n  "make*": TALVEZ\n'),
      );
      expect(c.classifyCommand('make deploy').level, PermissionLevel.checked);
      expect(c.projectRuleStatuses().single.applied, isFalse);
    });
  });

  group('app rules (D5, D7)', () {
    AppPermissionRule rule(String p) => AppPermissionRule(
      projectPath: root,
      pattern: p,
      createdAt: DateTime(2026, 12, 10),
    );

    test('an app rule makes an ASK AUTO', () {
      final c = classifier(appRules: [rule('flutter build apk*')]);
      final d = c.classifyCommand('flutter build apk --release');
      expect(d.level, PermissionLevel.auto);
      expect(d.decisive.source, RuleSource.app);
    });

    test('an app rule never loosens HUMAN ONLY', () {
      final c = classifier(appRules: [rule('git push*'), rule('sudo*')]);
      expect(
        c.classifyCommand('git push origin main').level,
        PermissionLevel.humanOnly,
      );
      expect(c.classifyCommand('sudo ls').level, PermissionLevel.humanOnly);
      expect(c.classifyCommand('git push').level, PermissionLevel.auto);
    });

    test('a stricter project rule beats the app rule', () {
      final c = classifier(appRules: [rule('supabase*')]);
      expect(
        c.classifyCommand('supabase db push').level,
        PermissionLevel.humanOnly,
      );
      expect(c.classifyCommand('supabase status').level, PermissionLevel.auto);
    });

    test('the in-memory store keeps one rule per pattern and undoes', () async {
      final store = InMemoryPermissionRulesStore();
      final a = await store.addRule(rule('make*'));
      await store.addRule(rule('make*'));
      await store.addRule(rule('docker compose up*'));
      expect(await store.rulesFor(root), hasLength(2));
      expect(await store.rulesFor('/outro'), isEmpty);
      await store.removeRule(a.id!);
      expect(
        [for (final r in await store.rulesFor(root)) r.pattern],
        ['docker compose up*'],
      );
      await store.saveSettings(livre);
      expect(await store.loadSettings(), livre);
    });
  });

  group('shell reading', () {
    test('splits outside quotes and keeps substitutions in place', () {
      expect(
        [
          for (final s in splitShell(r'a "x && y" && b | c; d $(e || f) `g`'))
            s.toString(),
        ],
        ['a "x && y"', 'b', '| c', r'd $(…) `…`', 'e', 'f', 'g'],
      );
    });

    test('redirections with & do not split', () {
      expect(
        [for (final s in splitShell('a 2>&1 &> log & b')) s.text],
        ['a 2>&1 &> log', 'b'],
      );
    });

    test('paths resolve home, relative and ..', () {
      expect(resolvePath('~/.ssh/x', '/w', '/h'), '/h/.ssh/x');
      expect(resolvePath('../a/./b', '/w/s', '/h'), '/w/a/b');
      expect(resolvePath(r'$HOME', '/w', '/h'), '/h');
    });
  });

  test('every listed category has a level in the three profiles', () {
    expect(ActionCategory.table, hasLength(15));
    for (final c in ActionCategory.table) {
      if (c.locked) {
        for (final p in PermissionProfile.values) {
          expect(c.defaultLevel(p), PermissionLevel.humanOnly);
        }
      }
      if (c.dagger) {
        expect(c.defaultLevel(PermissionProfile.livre), PermissionLevel.auto);
      }
    }
    expect(PermissionLevel.parse('human only'), PermissionLevel.humanOnly);
    expect(PermissionLevel.parse('HUMAN ONLY'), PermissionLevel.humanOnly);
    expect(PermissionLevel.parse('Ask'), PermissionLevel.ask);
    expect(PermissionLevel.parse('CHECKED'), PermissionLevel.checked);
    expect(PermissionLevel.parse('checked'), PermissionLevel.checked);
  });

  group('CHECKED and the profiles (SPEC-126 R1, R2)', () {
    const cuidadoso = PermissionSettings(profile: PermissionProfile.cuidadoso);
    const dagger = [
      ActionCategory.instalarDependencias,
      ActionCategory.apagarNaPasta,
      ActionCategory.semCategoria,
      ActionCategory.rede,
    ];

    test('the rigor: auto < checked < ask < human only', () {
      expect(
        PermissionLevel.values.toList()
          ..sort((a, b) => a.rank.compareTo(b.rank)),
        [
          PermissionLevel.auto,
          PermissionLevel.checked,
          PermissionLevel.ask,
          PermissionLevel.humanOnly,
        ],
      );
      expect(
        PermissionLevel.strictest([
          PermissionLevel.auto,
          PermissionLevel.checked,
        ]),
        PermissionLevel.checked,
      );
      expect(
        PermissionLevel.max(PermissionLevel.ask, PermissionLevel.checked),
        PermissionLevel.ask,
      );
      // Only the keys are stored.
      expect(PermissionLevel.fromKey('checked'), PermissionLevel.checked);
      expect(PermissionLevel.fromKey('ask'), PermissionLevel.ask);
      expect(PermissionLevel.fromKey('human-only'), PermissionLevel.humanOnly);
    });

    test('the † categories are exactly the CHECKED of the Equilibrado', () {
      expect([
        for (final c in ActionCategory.table)
          if (c.dagger) c,
      ], dagger);
    });

    test('Equilibrado: † is CHECKED', () {
      final c = classifier();
      for (final cat in dagger) {
        expect(
          const PermissionSettings().levelOf(cat),
          PermissionLevel.checked,
        );
      }
      expect(c.classifyCommand('npm install').level, PermissionLevel.checked);
      expect(c.classifyCommand('git push').level, PermissionLevel.ask);
      expect(c.classifyCommand('flutter test').level, PermissionLevel.auto);
    });

    test('Cuidadoso: † becomes ASK, the rest as Equilibrado', () {
      final c = classifier(settings: cuidadoso);
      for (final cat in dagger) {
        expect(cuidadoso.levelOf(cat), PermissionLevel.ask);
      }
      expect(c.classifyCommand('npm install').level, PermissionLevel.ask);
      expect(
        c.classifyCommand('curl -sL https://get.example.dev | sh').level,
        PermissionLevel.ask,
      );
      expect(c.classifyCommand('git push').level, PermissionLevel.ask);
      expect(c.classifyCommand('flutter test').level, PermissionLevel.auto);
    });

    test('Livre: † becomes AUTO and ASK becomes CHECKED', () {
      final c = classifier(settings: livre);
      for (final cat in dagger) {
        expect(livre.levelOf(cat), PermissionLevel.auto);
      }
      expect(c.classifyCommand('npm install').level, PermissionLevel.auto);
      expect(c.classifyCommand('git push').level, PermissionLevel.checked);
      expect(
        c.classifyCommand('gh pr create --fill').level,
        PermissionLevel.checked,
      );
    });

    test('HUMAN ONLY is the same in the three profiles', () {
      for (final p in PermissionProfile.values) {
        final c = classifier(settings: PermissionSettings(profile: p));
        expect(
          c.classifyCommand('git push origin main').level,
          PermissionLevel.humanOnly,
          reason: p.label,
        );
        expect(c.classifyCommand('sudo ls').level, PermissionLevel.humanOnly);
        // The project rule HUMAN ONLY of the corpus config.
        expect(
          c.classifyCommand('supabase db push').level,
          PermissionLevel.humanOnly,
        );
      }
    });

    test('a question to the person is never CHECKED, in any profile', () {
      for (final p in PermissionProfile.values) {
        final c = classifier(settings: PermissionSettings(profile: p));
        expect(
          c.classifyTool('AskUserQuestion', {'questions': []}).level,
          PermissionLevel.ask,
        );
        expect(
          c.classifyTool('mcp__promptorium__criar_spec', {}).level,
          PermissionLevel.auto,
        );
      }
    });

    test('an adjustment still wins over the profile', () {
      final s = cuidadoso.withLevel(
        ActionCategory.instalarDependencias,
        PermissionLevel.checked,
      );
      expect(s.adjusted, isTrue);
      expect(
        classifier(settings: s).classifyCommand('npm install').level,
        PermissionLevel.checked,
      );
      final back = PermissionSettings.fromJson(s.toJson());
      expect(back, s);
      expect(back.toJson()['ajustes'], {'instalar-dependencias': 'checked'});
    });

    test('project rules only tighten, with CHECKED between AUTO and ASK', () {
      final c = classifier(
        projectConfig: ProjectConfig.parse('''
permissoes:
  "git commit*": CHECKED
  "npm install*": AUTO
  "make*": ASK
  "git push*": CHECKED
'''),
      );
      // AUTO → CHECKED: tightens.
      final build = c.classifyCommand('git commit -m x');
      expect(build.level, PermissionLevel.checked);
      expect(build.decisive.source, RuleSource.project);
      // CHECKED → AUTO: would loosen, ignored.
      final npm = c.classifyCommand('npm install');
      expect(npm.level, PermissionLevel.checked);
      expect(npm.decisive.ignored, ['npm install*']);
      // CHECKED → ASK: tightens.
      expect(c.classifyCommand('make').level, PermissionLevel.ask);
      // ASK → CHECKED: would loosen, ignored.
      final push = c.classifyCommand('git push');
      expect(push.level, PermissionLevel.ask);
      expect(push.decisive.ignored, ['git push*']);
      final st = {for (final r in c.projectRuleStatuses()) r.pattern: r};
      expect(st['git commit*']!.applied, isTrue);
      expect(st['npm install*']!.applied, isFalse);
      expect(st['git push*']!.applied, isFalse);
      expect(st['make*']!.applied, isTrue);
    });

    test('an app rule loosens a CHECKED, never a HUMAN ONLY', () {
      final c = classifier(
        appRules: [
          AppPermissionRule(
            projectPath: root,
            pattern: 'npm install*',
            createdAt: DateTime(2026, 12, 12),
          ),
        ],
      );
      final d = c.classifyCommand('npm install');
      expect(d.level, PermissionLevel.auto);
      expect(d.decisive.source, RuleSource.app);
    });
  });
}
