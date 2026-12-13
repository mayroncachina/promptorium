import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_switches.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_schedule.dart';
import 'package:promptorium/features/project/project_config.dart';

import '../../helpers/test_db.dart';

const legacy = '''
# Configuração do projeto
testes: flutter test
bugs:
  # o bug finder
  focos: [nulos]
  agendar: apos-merge
review:
  corrigir-ci: automatico
merge:
  metodo: squash
''';

void main() {
  group('modelos', () {
    test('os três modelos da aba são regras válidas', () {
      final all = AutomationTemplates.all;
      expect(
        [for (final r in all) r.id],
        ['bugs-apos-merge', 'bugs-toda-semana', 'ci-falhou-corrigir'],
      );
      expect(all[0].event, AutomationEvent.merge);
      expect(all[0].params.effectiveDepth, BugScanDepth.quick);
      expect(all[1].conditions.effectiveWeekday, DateTime.monday);
      // R5: what touches the PR asks first.
      expect(all[2].mode, AutomationMode.ask);
      expect(all[2].name, 'CI falhou → corrigir (perguntar)');
      final yaml = AutomationsYaml.upsert('', all[1]);
      expect(AutomationsConfig.parse(yaml).rules.single, all[1]);
    });
  });

  group('o que converter', () {
    test('bugs.agendar e review.corrigir-ci viram regras', () {
      final found = LegacyAutomations.detect(ProjectConfig.parse(legacy));
      expect(
        [for (final l in found) l.kind],
        [LegacyAutomationKind.bugSchedule, LegacyAutomationKind.ciFix],
      );
      expect(found[0].rule.id, 'bugs-apos-merge');
      expect(found[0].rule.event, AutomationEvent.merge);
      expect(found[0].label, 'bugs.agendar → Bugs depois do merge');
      // D14: the automatic fix stays automatic.
      expect(found[1].rule.mode, AutomationMode.automatic);
      expect(found[1].rule.name, 'CI falhou → corrigir');
      expect(found.every((l) => !l.existing), isTrue);
    });

    test('semanal guarda o dia e a hora da última varredura', () {
      final found = LegacyAutomations.detect(
        ProjectConfig.parse('bugs:\n  agendar: semanal\n'),
        lastWeeklyRun: DateTime(2026, 12, 3, 14, 20), // a Thursday
      );
      final rule = found.single.rule;
      expect(rule.event, AutomationEvent.schedule);
      expect(rule.conditions.effectiveWeekday, DateTime.thursday);
      expect(rule.conditions.effectiveHour, 14);
    });

    test('regra equivalente já no arquivo: só tira a chave antiga', () {
      final text = AutomationsYaml.upsert(
        'bugs:\n  agendar: apos-merge\n',
        AutomationTemplates.bugsAfterMerge(id: 'minha'),
      );
      final found = LegacyAutomations.detect(ProjectConfig.parse(text));
      expect(found.single.existing, isTrue);
      expect(found.single.rule.id, 'minha');
    });

    test('id ocupado por outra regra: escolhe outro', () {
      final text = AutomationsYaml.upsert(
        'review:\n  corrigir-ci: automatico\n',
        AutomationRule.create(
          id: 'ci-falhou-corrigir',
          name: 'Outra',
          event: AutomationEvent.ciFailed,
          action: AutomationAction.notify,
        ),
      );
      final found = LegacyAutomations.detect(ProjectConfig.parse(text));
      expect(found.single.rule.id, 'ci-falhou-corrigir-2');
    });

    test('sem nada antigo, nada a oferecer', () {
      expect(
        LegacyAutomations.detect(ProjectConfig.parse('testes: x\n')),
        isEmpty,
      );
    });
  });

  group('tirar as chaves antigas', () {
    test('só as linhas delas; comentários e o resto ficam', () {
      final out = LegacyAutomations.remove(legacy, LegacyAutomationKind.values);
      expect(out, '''
# Configuração do projeto
testes: flutter test
bugs:
  # o bug finder
  focos: [nulos]
merge:
  metodo: squash
''');
      final c = ProjectConfig.parse(out);
      expect(c.bugs.schedule, BugSchedule.off);
      expect(c.bugs.focuses, [BugFocus.nulls]);
      expect(c.autoFixCi, isFalse);
      expect(c.mergeMethod, 'squash');
    });

    test('comentário acima da seção seguinte fica (M5)', () {
      const text = '''
testes: flutter test
bugs:
  agendar: apos-merge

# revisor antigo
review:
  corrigir-ci: automatico
  # nota do revisor
# integração
merge:
  metodo: squash
''';
      final out = LegacyAutomations.remove(text, LegacyAutomationKind.values);
      expect(out, contains('# revisor antigo'));
      expect(out, contains('# nota do revisor'));
      expect(out, contains('# integração'));
      expect(out, isNot(contains('agendar')));
      expect(out, isNot(contains('corrigir-ci')));
      final c = ProjectConfig.parse(out);
      expect(c.bugs.schedule, BugSchedule.off);
      expect(c.autoFixCi, isFalse);
      expect(c.mergeMethod, 'squash');
    });

    test('mapa em linha: o arquivo é escrito de novo', () {
      final out = LegacyAutomations.remove('bugs: {agendar: semanal}\n', [
        LegacyAutomationKind.bugSchedule,
      ]);
      expect(ProjectConfig.parse(out).bugs.schedule, BugSchedule.off);
    });
  });

  group('converter', () {
    late ProviderContainer container;
    late Directory dir;
    late Workspace ws;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('conversao');
      container = ProviderContainer(
        overrides: [databaseOverride(memoryDatabase())],
      );
      ws = await container
          .read(workspacesRepoProvider)
          .add(path: dir.path, name: 'loja');
      File('${dir.path}/${ProjectConfig.filePath}')
        ..createSync(recursive: true)
        ..writeAsStringSync(legacy);
    });

    tearDown(() async {
      container.dispose();
      await dir.delete(recursive: true);
    });

    test('grava as regras, tira as chaves e liga nesta máquina', () async {
      final settings = container.read(appSettingsRepoProvider);
      await settings.set(bugScheduleMergeKey(ws.id), 'm7');
      final migration = container.read(automationMigrationProvider);
      expect(await migration.pending(ws), hasLength(2));

      final rules = await migration.convert(ws);
      expect(
        [for (final r in rules) r.id],
        ['bugs-apos-merge', 'ci-falhou-corrigir'],
      );
      final text = File('${dir.path}/${ProjectConfig.filePath}')
          .readAsStringSync();
      expect(text, contains('# o bug finder'));
      expect(text, isNot(contains('agendar:')));
      expect(text, isNot(contains('corrigir-ci:')));
      final config = ProjectConfig.parse(text);
      expect(config.automations.rules, rules);
      expect(config.autoFixCi, isFalse);

      final switches = container.read(automationSwitchesProvider);
      expect(
        await switches.enabledRules(ws.id, config.automations),
        hasLength(2),
      );
      // The merge rule goes on from the head the schedule had scanned.
      final cursor = await settings.get(
        automationCursorKey(ws.id, 'bugs-apos-merge'),
      );
      expect(jsonDecode(cursor!), {'quando': 'merge-na-main', 'cursor': 'm7'});
      // The old schedule does not run any more, and there is nothing left.
      expect(readBugScheduleConfig(dir.path).schedule, BugSchedule.off);
      expect(await migration.pending(ws), isEmpty);
      expect(await migration.convert(ws), isEmpty);
    });

    test('sem config.yml, nada a converter', () async {
      File('${dir.path}/${ProjectConfig.filePath}').deleteSync();
      expect(
        await container.read(automationMigrationProvider).pending(ws),
        isEmpty,
      );
    });
  });

  test('a agenda antiga deixa para a regra que já existe (D7)', () {
    final dir = Directory.systemTemp.createTempSync('agenda');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/${ProjectConfig.filePath}')
      ..createSync(recursive: true)
      ..writeAsStringSync('bugs:\n  agendar: semanal\n');
    expect(readBugScheduleConfig(dir.path).schedule, BugSchedule.weekly);
    f.writeAsStringSync(
      AutomationsYaml.upsert(
        f.readAsStringSync(),
        AutomationTemplates.bugsWeekly(),
      ),
    );
    expect(readBugScheduleConfig(dir.path).schedule, BugSchedule.off);
    // A rule on another event does not replace the weekly schedule.
    f.writeAsStringSync(
      'bugs:\n  agendar: semanal\n'
      '${AutomationsYaml.upsert('', AutomationTemplates.bugsAfterMerge()).replaceFirst(AutomationsYaml.header, '')}',
    );
    expect(readBugScheduleConfig(dir.path).schedule, BugSchedule.weekly);
  });
}
