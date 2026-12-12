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
}
