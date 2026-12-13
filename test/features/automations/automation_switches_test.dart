import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_switches.dart';

import '../../helpers/test_db.dart';

void main() {
  late ProviderContainer container;
  late Directory dir;
  late Workspace ws;

  AutomationSwitches switches() => container.read(automationSwitchesProvider);
  AutomationRulesService service() =>
      container.read(automationRulesServiceProvider);
  File config() => File('${dir.path}/.promptorium/config.yml');

  // As a teammate would commit it.
  const teammate = '''
# regras do time
automacoes:
  - id: revisar-apos-comentario
    nome: Revisar quando o PR recebe comentário
    quando: pr-comentario
    se: { autor: nao-eu, pede-mudanca: true }
    faca: revisar
    modo: automatico
    teto-tokens: 50000
  - id: deploy-noturno
    quando: horario
    faca: deploy
''';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('automacoes');
    container = ProviderContainer(
      overrides: [databaseOverride(memoryDatabase())],
    );
    ws = await container
        .read(workspacesRepoProvider)
        .add(path: dir.path, name: 'vitrine');
  });

  tearDown(() async {
    container.dispose();
    await dir.delete(recursive: true);
  });

  test('regra nova de um colega chega desligada nesta máquina (R18)', () async {
    await config().create(recursive: true);
    await config().writeAsString(teammate);

    final list = await service().load(ws);
    final review = list.first;
    expect(review.entry.id, 'revisar-apos-comentario');
    expect(review.local, AutomationLocalState.unseen);
    expect(review.isNewFromProject, isTrue);
    expect(review.enabledHere, isFalse);
    expect(
      await switches().enabledRules(ws.id, AutomationsFile.load(dir.path)),
      isEmpty,
    );

    // "Ligar nesta máquina".
    await switches().setEnabled(ws.id, 'revisar-apos-comentario', true);
    final after = (await service().load(ws)).first;
    expect(after.enabledHere, isTrue);
    expect(after.isNewFromProject, isFalse);
    expect(
      (await switches().enabledRules(
        ws.id,
        AutomationsFile.load(dir.path),
      )).map((r) => r.id),
      ['revisar-apos-comentario'],
    );
  });

  test('"Deixar desligada" não volta a ser nova', () async {
    await config().create(recursive: true);
    await config().writeAsString(teammate);
    await switches().setEnabled(ws.id, 'revisar-apos-comentario', false);
    final s = (await service().load(ws)).first;
    expect(s.local, AutomationLocalState.off);
    expect(s.isNewFromProject, isFalse);
    expect(s.enabledHere, isFalse);
  });

  test('regra inválida nunca roda, mesmo ligada', () async {
    await config().create(recursive: true);
    await config().writeAsString(teammate);
    await switches().setEnabled(ws.id, 'deploy-noturno', true);
    final bad = (await service().load(ws)).last;
    expect(bad.entry.error, 'ação inválida: deploy');
    expect(bad.local, AutomationLocalState.on);
    expect(bad.enabledHere, isFalse);
    expect(bad.isNewFromProject, isFalse);
  });

  test('o estado é por workspace e por regra', () async {
    final other = await container
        .read(workspacesRepoProvider)
        .add(path: '${dir.path}/outro', name: 'outro');
    await switches().setEnabled(ws.id, 'a', true);
    expect(await switches().stateOf(ws.id, 'a'), AutomationLocalState.on);
    expect(await switches().stateOf(ws.id, 'b'), AutomationLocalState.unseen);
    expect(
      await switches().stateOf(other.id, 'a'),
      AutomationLocalState.unseen,
    );
    expect(
      await container
          .read(appSettingsRepoProvider)
          .get(automationEnabledKey(ws.id, 'a')),
      '1',
    );
  });

  test('salvar daqui grava no config.yml e liga nesta máquina', () async {
    await config().create(recursive: true);
    await config().writeAsString(teammate);
    final rule = AutomationRule.create(
      id: 'bugs-apos-merge',
      name: 'Bugs depois do merge',
      event: AutomationEvent.merge,
      action: AutomationAction.bugFinder,
    );
    await service().save(ws, rule);

    final text = await config().readAsString();
    expect(text, startsWith(teammate));
    final list = await service().load(ws);
    expect(list.map((s) => s.entry.id), [
      'revisar-apos-comentario',
      'deploy-noturno',
      'bugs-apos-merge',
    ]);
    expect(list.last.enabledHere, isTrue);
    expect(list.first.isNewFromProject, isTrue);

    // Saved off on purpose (e.g. a converted rule the person left off).
    await service().save(
      ws,
      rule.copyWith(tokenCap: 90000),
      enabledHere: false,
    );
    final saved = (await service().load(ws)).last;
    expect(saved.entry.rule!.tokenCap, 90000);
    expect(saved.local, AutomationLocalState.off);

    await service().remove(ws, 'bugs-apos-merge');
    expect(await config().readAsString(), teammate);
    expect(
      await switches().stateOf(ws.id, 'bugs-apos-merge'),
      AutomationLocalState.unseen,
    );
  });

  test('editar uma regra ligada guarda cursor e eventos esperando, '
      'salvo se o evento mudou (M3)', () async {
    final settings = container.read(appSettingsRepoProvider);
    final rule = AutomationRule.create(
      id: 'bugs-apos-merge',
      name: 'Bugs depois do merge',
      event: AutomationEvent.merge,
      action: AutomationAction.bugFinder,
    );
    await service().save(ws, rule);
    Future<void> seed() async {
      await settings.set(
        automationCursorKey(ws.id, rule.id),
        '{"quando":"merge-na-main","cursor":"abc"}',
      );
      await settings.set(
        automationWaitingKey(ws.id, rule.id),
        '{"n":2,"desde":"2026-12-13T02:00:00.000"}',
      );
      await settings.set(automationHoldKey(ws.id, rule.id), '{"motivo":"dia"}');
    }

    await seed();
    // Another daily cap: the cursor and the events stay; the hold is
    // looked at again.
    await service().save(ws, rule.copyWith(dailyCap: 500000));
    expect(await settings.get(automationCursorKey(ws.id, rule.id)), isNotNull);
    expect(await settings.get(automationWaitingKey(ws.id, rule.id)), isNotNull);
    expect(await settings.get(automationHoldKey(ws.id, rule.id)), isNull);

    // A rename keeps everything.
    await seed();
    await service().save(
      ws,
      rule.copyWith(name: 'Outro nome', dailyCap: 500000),
    );
    expect(await settings.get(automationHoldKey(ws.id, rule.id)), isNotNull);

    // Another event: what was waiting belongs to the old one.
    await service().save(
      ws,
      rule.copyWith(event: AutomationEvent.newTag, dailyCap: 500000),
    );
    expect(await settings.get(automationCursorKey(ws.id, rule.id)), isNull);
    expect(await settings.get(automationWaitingKey(ws.id, rule.id)), isNull);
  });

  test('o vigia do config.yml avisa quando o arquivo muda (M1)', () async {
    var changes = 0;
    final watch = AutomationsFileWatch(
      dir.path,
      () => changes++,
      every: const Duration(hours: 1),
    );
    addTearDown(watch.dispose);
    watch.check();
    expect(changes, 0);
    // Written by hand: a new file.
    await config().create(recursive: true);
    await config().writeAsString(teammate);
    watch.check();
    expect(changes, 1);
    watch.check();
    expect(changes, 1);
    // A rule added (another size).
    await config().writeAsString('$teammate\n# mais uma linha\n');
    watch.check();
    expect(changes, 2);
  });

  test('sem config.yml: o arquivo nasce com a regra', () async {
    expect(AutomationsFile.load(dir.path).isEmpty, isTrue);
    await AutomationsFile.writeRule(
      dir.path,
      AutomationRule.create(
        id: 'avisar-tag',
        name: 'Avisar nova tag',
        event: AutomationEvent.newTag,
        action: AutomationAction.notify,
      ),
    );
    expect(AutomationsFile.load(dir.path).byId('avisar-tag'), isNotNull);
  });

  group('regra alterada no projeto (R18b)', () {
    Future<void> writeTeammate(String text) async {
      await config().create(recursive: true);
      await config().writeAsString(text);
    }

    Future<AutomationRuleStatus> review() async =>
        (await service().load(ws))
            .firstWhere((s) => s.entry.id == 'revisar-apos-comentario');

    Future<void> turnOn() async {
      final rule = AutomationsFile.load(dir.path)
          .byId('revisar-apos-comentario')!;
      await switches().setEnabled(ws.id, rule.id, true, rule: rule);
    }

    test('alterada por um colega volta desligada, com o que mudou', () async {
      await writeTeammate(teammate);
      await turnOn();
      expect((await review()).enabledHere, isTrue);

      // A teammate changes the action's cap and the mode, and commits.
      await writeTeammate(
        teammate
            .replaceFirst('teto-tokens: 50000', 'teto-tokens: 90000')
            .replaceFirst('modo: automatico', 'modo: perguntar'),
      );
      final s = await review();
      expect(s.local, AutomationLocalState.changed);
      expect(s.isChangedInProject, isTrue);
      expect(s.enabledHere, isFalse);
      expect(s.changes, [
        AutomationRuleChange.mode,
        AutomationRuleChange.tokenCap,
      ]);
      expect(
        await switches().enabledRules(ws.id, AutomationsFile.load(dir.path)),
        isEmpty,
      );

      // "Revisar e ligar": the new version becomes the approved one.
      await turnOn();
      final again = await review();
      expect(again.local, AutomationLocalState.on);
      expect(again.changes, isEmpty);
      expect(again.enabledHere, isTrue);
    });

    test('mudar o evento, as condições ou a ação também desliga', () async {
      await writeTeammate(teammate);
      await turnOn();
      await writeTeammate(
        teammate.replaceFirst(
          'se: { autor: nao-eu, pede-mudanca: true }',
          'se: { autor: nao-eu }',
        ),
      );
      expect((await review()).changes, [AutomationRuleChange.conditions]);
      await writeTeammate(
        teammate.replaceFirst('faca: revisar', 'faca: avisar'),
      );
      expect((await review()).changes, [AutomationRuleChange.action]);
    });

    test('só renomear não desliga', () async {
      await writeTeammate(teammate);
      await turnOn();
      await writeTeammate(
        teammate.replaceFirst(
          'nome: Revisar quando o PR recebe comentário',
          'nome: Revisar a cada comentário',
        ),
      );
      final s = await review();
      expect(s.entry.name, 'Revisar a cada comentário');
      expect(s.local, AutomationLocalState.on);
      expect(s.enabledHere, isTrue);
    });

    test('salvar pelo editor desta máquina não desliga', () async {
      await writeTeammate(teammate);
      await turnOn();
      final rule = AutomationsFile.load(dir.path)
          .byId('revisar-apos-comentario')!;
      await service().save(
        ws,
        rule.copyWith(mode: AutomationMode.ask, tokenCap: 30000),
      );
      final s = await review();
      expect(s.entry.rule!.mode, AutomationMode.ask);
      expect(s.local, AutomationLocalState.on);
      expect(s.enabledHere, isTrue);
    });

    test('regra ligada antes da impressão adota a atual', () async {
      await writeTeammate(teammate);
      // Turned on without the rule (as T1 did): no fingerprint yet.
      await switches().setEnabled(ws.id, 'revisar-apos-comentario', true);
      expect((await review()).enabledHere, isTrue);
      expect(
        await container
            .read(appSettingsRepoProvider)
            .get(automationFingerprintKey(ws.id, 'revisar-apos-comentario')),
        isNotNull,
      );
      await writeTeammate(
        teammate.replaceFirst('teto-tokens: 50000', 'teto-tokens: 1000'),
      );
      expect((await review()).isChangedInProject, isTrue);
    });
  });
}
