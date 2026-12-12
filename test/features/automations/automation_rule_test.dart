import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/project/project_config.dart';

const _sample = '''
# Configuração do projeto
specs: docs/specs
testes: flutter test   # o gate roda isto

automacoes:
  # Bugs logo depois de cada merge
  - id: bugs-apos-merge
    nome: Bugs depois do merge
    quando: merge-na-main
    se: { caminhos: ["lib/**"] }
    faca: bug-finder
    com: { profundidade: rapida }
    modo: automatico
    teto-tokens: 60000
    teto-dia: 200000

  # Deploy à noite (não existe)
  - id: deploy-noturno
    nome: Deploy noturno
    quando: horario
    faca: deploy

  - id: ci-falhou-corrigir
    nome: CI falhou → corrigir
    quando: ci-falhou
    faca: corrigir-ci

# Bugs do projeto
bugs:
  teto-tokens: 120000 # mais folga
''';

void main() {
  group('parse', () {
    test('lê as regras na ordem do arquivo, com os padrões', () {
      final c = AutomationsConfig.parse(_sample);
      expect(c.entries.map((e) => e.id), [
        'bugs-apos-merge',
        'deploy-noturno',
        'ci-falhou-corrigir',
      ]);
      final bugs = c.byId('bugs-apos-merge')!;
      expect(bugs.name, 'Bugs depois do merge');
      expect(bugs.event, AutomationEvent.merge);
      expect(bugs.conditions.paths, ['lib/**']);
      expect(bugs.action, AutomationAction.bugFinder);
      expect(bugs.params.depth, BugScanDepth.quick);
      expect(bugs.mode, AutomationMode.automatic);
      expect(bugs.tokenCap, 60000);
      expect(bugs.dailyCap, 200000);

      // Without modo: what touches the PR starts in ask (R5); without
      // teto: the defaults (D3).
      final ci = c.byId('ci-falhou-corrigir')!;
      expect(ci.mode, AutomationMode.ask);
      expect(ci.tokenCap, AutomationRule.defaultTokenCap);
      expect(ci.dailyCap, AutomationRule.defaultDailyCap);
    });

    test('as condições de cada evento', () {
      final c = AutomationsConfig.parse('''
automacoes:
  - id: tag
    quando: nova-tag
    se: { tag: "v*", caminhos: lib/** }
    faca: avisar
  - id: issue
    quando: issue-fechada
    se: { labels: [bug, ui], motivo: cancelada }
    faca: avisar
  - id: ci
    quando: ci-falhou
    se: { jobs: [test] }
    faca: rodar-ci
  - id: comentario
    quando: pr-comentario
    se: { autor: qualquer, pede-mudanca: true }
    faca: revisar
  - id: spec
    quando: spec-criada
    se: { tipo: [Recurso] }
    faca: critica
  - id: semana
    quando: horario
    se: { frequencia: semanal, dia: sexta, hora: "18:30" }
    faca: bug-finder
    com: { profundidade: padrao, focos: [nulos, seguranca] }
''');
      expect(c.invalid, isEmpty, reason: '${c.invalid.map((e) => e.error)}');
      final tag = c.byId('tag')!.conditions;
      expect(tag.tagPattern, 'v*');
      expect(tag.paths, ['lib/**']);
      final issue = c.byId('issue')!.conditions;
      expect(issue.labels, ['bug', 'ui']);
      expect(issue.closeReason, AutomationCloseReason.cancelled);
      expect(c.byId('ci')!.conditions.jobs, ['test']);
      final com = c.byId('comentario')!.conditions;
      expect(com.author, AutomationConditions.authorAnyone);
      expect(com.changesRequested, isTrue);
      expect(c.byId('spec')!.conditions.specTypes, ['recurso']);
      final week = c.byId('semana')!;
      expect(week.conditions.effectiveCadence, AutomationCadence.weekly);
      expect(week.conditions.weekday, DateTime.friday);
      expect(week.conditions.hour, 18);
      expect(week.conditions.minute, 30);
      expect(week.params.depth, BugScanDepth.standard);
      expect(week.params.focuses, [BugFocus.nulls, BugFocus.security]);
    });

    test('sem condições: autor "não eu" e horário toda segunda às 9h', () {
      final c = AutomationsConfig.parse('''
automacoes:
  - id: a
    quando: pr-comentario
    faca: avisar
  - id: b
    quando: horario
    faca: avisar
''');
      expect(c.byId('a')!.conditions.author, AutomationConditions.authorNotMe);
      final b = c.byId('b')!.conditions;
      expect(b.effectiveWeekday, DateTime.monday);
      expect(b.effectiveHour, 9);
      expect(b.isEmpty, isTrue);
    });

    test('sem automacoes: ou arquivo que não é YAML: nenhuma regra', () {
      expect(AutomationsConfig.parse('specs: docs\n').isEmpty, isTrue);
      expect(AutomationsConfig.parse('automacoes:\n').isEmpty, isTrue);
      expect(AutomationsConfig.parse('a: [\n').isEmpty, isTrue);
      expect(AutomationsConfig.parse('').isEmpty, isTrue);
    });

    test('lista em estilo de fluxo também vale', () {
      final c = AutomationsConfig.parse(
        'automacoes: [{id: x, quando: nova-tag, faca: avisar}]\n',
      );
      expect(c.byId('x')!.event, AutomationEvent.newTag);
    });
  });

  group('regra inválida isolada', () {
    test('desliga só a regra com erro, com a linha; as outras carregam', () {
      final c = AutomationsConfig.parse(_sample);
      expect(c.rules.map((r) => r.id), [
        'bugs-apos-merge',
        'ci-falhou-corrigir',
      ]);
      final bad = c.invalid.single;
      expect(bad.id, 'deploy-noturno');
      expect(bad.name, 'Deploy noturno');
      expect(bad.error, 'ação inválida: deploy');
      expect(bad.line, 18);
      expect(bad.errorWithLine, 'Linha 18: ação inválida: deploy');
    });

    test('cada erro tem a sua mensagem', () {
      String? errorOf(String item) =>
          AutomationsConfig.parse('automacoes:\n$item').entries.single.error;

      expect(errorOf('  - quando: horario\n    faca: avisar\n'), 'falta o id');
      expect(
        errorOf('  - id: a b\n    quando: horario\n    faca: avisar\n'),
        'id inválido: a b',
      );
      expect(
        errorOf('  - id: a\n    quando: deploy\n    faca: avisar\n'),
        'evento inválido: deploy',
      );
      expect(
        errorOf('  - id: a\n    quando: horario\n'),
        'falta a ação (faca:)',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    faca: corrigir-ci\n',
        ),
        'a ação corrigir-ci não vale para o evento merge-na-main',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    se: { tag: v* }\n'
          '    faca: avisar\n',
        ),
        'a condição tag não vale para o evento merge-na-main',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    faca: avisar\n'
          '    com: { profundidade: rapida }\n',
        ),
        'o parâmetro profundidade não vale para a ação avisar',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    faca: bug-finder\n'
          '    com: { profundidade: profunda }\n',
        ),
        'profundidade inválida: profunda (rapida ou padrao)',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    faca: avisar\n'
          '    modo: sempre\n',
        ),
        'modo inválido: sempre',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: merge-na-main\n    faca: avisar\n'
          '    teto-tokens: 0\n',
        ),
        'teto-tokens inválido: 0 (mínimo 1000)',
      );
      expect(
        errorOf(
          '  - id: a\n    quando: horario\n    se: { hora: "25:00" }\n'
          '    faca: avisar\n',
        ),
        'hora inválida: 25:00',
      );
      expect(
        errorOf('  - id: a\n    quando: horario\n    faca: avisar\n    x: 1\n'),
        'chave desconhecida: x',
      );
      expect(errorOf('  - avisar\n'), 'a regra precisa ser um mapa de chaves');
    });

    test('id repetido: a segunda fica com erro', () {
      final c = AutomationsConfig.parse('''
automacoes:
  - id: a
    quando: nova-tag
    faca: avisar
  - id: a
    quando: horario
    faca: avisar
''');
      expect(c.rules.single.event, AutomationEvent.newTag);
      expect(c.invalid.single.error, 'id repetido: a');
    });

    test('automacoes: que não é lista vira um erro só', () {
      final c = AutomationsConfig.parse('automacoes:\n  id: a\n');
      expect(c.rules, isEmpty);
      expect(c.invalid.single.error, contains('lista'));
    });
  });

  group('ações por evento (R4)', () {
    test('cada ação só nos eventos em que faz sentido', () {
      Set<AutomationAction> actionsFor(AutomationEvent e) => {
        for (final a in AutomationAction.values)
          if (a.allows(e)) a,
      };

      expect(actionsFor(AutomationEvent.merge), {
        AutomationAction.bugFinder,
        AutomationAction.notify,
      });
      expect(actionsFor(AutomationEvent.ciFailed), {
        AutomationAction.review,
        AutomationAction.fixCi,
        AutomationAction.rerunCi,
        AutomationAction.notify,
      });
      expect(actionsFor(AutomationEvent.specCreated), {
        AutomationAction.bugFinder,
        AutomationAction.critique,
        AutomationAction.notify,
      });
      expect(actionsFor(AutomationEvent.prComment), {
        AutomationAction.review,
        AutomationAction.notify,
      });
      // Critique only on "spec criada" (D12); review needs a spec.
      expect(AutomationAction.critique.events, {AutomationEvent.specCreated});
      for (final e in AutomationAction.review.events) {
        expect(e.hasSpec, isTrue);
      }
      expect(AutomationAction.notify.events, AutomationEvent.values.toSet());
      expect(AutomationAction.notify.usesTokens, isFalse);
    });

    test('o que mexe no PR começa em perguntar; o resto, automático', () {
      for (final a in AutomationAction.values) {
        expect(
          a.defaultMode,
          a == AutomationAction.fixCi || a == AutomationAction.rerunCi
              ? AutomationMode.ask
              : AutomationMode.automatic,
          reason: a.key,
        );
      }
      final r = AutomationRule.create(
        id: 'ci',
        name: 'CI',
        event: AutomationEvent.ciFailed,
        action: AutomationAction.fixCi,
      );
      expect(r.mode, AutomationMode.ask);
      expect(
        () => AutomationRule.create(
          id: 'x',
          name: 'x',
          event: AutomationEvent.merge,
          action: AutomationAction.critique,
        ),
        throwsArgumentError,
      );
    });

    test('a regra convertida "CI falhou → corrigir" continua automática', () {
      // The conversion (T4) writes the mode explicitly (D14).
      final c = AutomationsConfig.parse(
        AutomationsYaml.upsert(
          '',
          AutomationRule.create(
            id: 'ci-falhou-corrigir',
            name: 'CI falhou → corrigir',
            event: AutomationEvent.ciFailed,
            action: AutomationAction.fixCi,
            mode: AutomationMode.automatic,
          ),
        ),
      );
      expect(c.byId('ci-falhou-corrigir')!.mode, AutomationMode.automatic);
    });
  });

  group('escrita', () {
    const rule = AutomationRule(
      id: 'avisar-tag',
      name: 'Avisar nova tag',
      event: AutomationEvent.newTag,
      action: AutomationAction.notify,
      conditions: AutomationConditions(tagPattern: 'v*'),
      mode: AutomationMode.automatic,
    );

    test('o formato do canvas', () {
      final r = AutomationRule.create(
        id: 'bugs-apos-merge',
        name: 'Bugs depois do merge',
        event: AutomationEvent.merge,
        action: AutomationAction.bugFinder,
        conditions: const AutomationConditions(paths: ['lib/**']),
        params: const AutomationParams(depth: BugScanDepth.quick),
      );
      expect(r.toYamlLines().join('\n'), '''
  - id: bugs-apos-merge
    nome: Bugs depois do merge
    quando: merge-na-main
    se: { caminhos: ["lib/**"] }
    faca: bug-finder
    com: { profundidade: rapida }
    modo: automatico
    teto-tokens: 60000
    teto-dia: 200000''');
    });

    test('nova regra entra no fim da lista, sem mexer no resto', () {
      final out = AutomationsYaml.upsert(_sample, rule);
      // Every line of before is still there, in order.
      final before = _sample.split('\n');
      final after = out.split('\n');
      var j = 0;
      for (final l in after) {
        if (j < before.length && l == before[j]) j++;
      }
      expect(j, before.length);
      // Right after the last rule, before the comment of bugs:.
      expect(
        out,
        contains(
          '    faca: corrigir-ci\n'
          '  - id: avisar-tag\n',
        ),
      );
      expect(out, contains('teto-dia: 200000\n\n# Bugs do projeto\nbugs:'));
      final c = AutomationsConfig.parse(out);
      expect(c.byId('avisar-tag'), rule);
      expect(c.entries, hasLength(4));
    });

    test('editar troca só as linhas da regra e guarda os comentários', () {
      final edited = AutomationsConfig.parse(_sample)
          .byId('bugs-apos-merge')!
          .copyWith(tokenCap: 80000);
      final out = AutomationsYaml.upsert(_sample, edited);
      expect(out, contains('# Configuração do projeto\n'));
      expect(out, contains('testes: flutter test   # o gate roda isto\n'));
      expect(out, contains('  # Bugs logo depois de cada merge\n  - id: bugs'));
      expect(out, contains('  # Deploy à noite (não existe)\n  - id: deploy'));
      expect(out, contains('teto-tokens: 120000 # mais folga'));
      expect(out, contains('teto-tokens: 80000'));
      expect(out, isNot(contains('teto-tokens: 60000')));
      expect(out.split('\n').length, _sample.split('\n').length);
      expect(AutomationsConfig.parse(out).byId('bugs-apos-merge'), edited);
    });

    test('corrigir a regra inválida a substitui', () {
      final fixed = AutomationRule.create(
        id: 'deploy-noturno',
        name: 'Deploy noturno',
        event: AutomationEvent.schedule,
        action: AutomationAction.notify,
      );
      final c = AutomationsConfig.parse(AutomationsYaml.upsert(_sample, fixed));
      expect(c.invalid, isEmpty);
      expect(c.rules.map((r) => r.id), [
        'bugs-apos-merge',
        'deploy-noturno',
        'ci-falhou-corrigir',
      ]);
    });

    test('remover tira só a regra', () {
      final out = AutomationsYaml.remove(_sample, 'deploy-noturno');
      expect(out, isNot(contains('deploy')));
      expect(out, isNot(contains('Deploy à noite')));
      expect(out, contains('# Bugs logo depois de cada merge'));
      expect(AutomationsConfig.parse(out).rules, hasLength(2));
      expect(AutomationsYaml.remove(_sample, 'nao-existe'), _sample);
    });

    test('sem automacoes: a seção entra no fim do arquivo', () {
      const text = '# topo\nspecs: docs/specs # pasta\n';
      final out = AutomationsYaml.upsert(text, rule);
      expect(out, startsWith('# topo\nspecs: docs/specs # pasta\nautomacoes:'));
      expect(out, endsWith('teto-dia: 200000\n'));
      expect(AutomationsConfig.parse(out).byId('avisar-tag'), rule);
    });

    test('arquivo vazio ganha o cabeçalho', () {
      final out = AutomationsYaml.upsert('', rule);
      expect(out, startsWith('${AutomationsYaml.header}\nautomacoes:\n'));
      expect(AutomationsConfig.parse(out).byId('avisar-tag'), rule);
    });

    test('lista em fluxo e lista vazia são reescritas como bloco', () {
      final flow = AutomationsYaml.upsert(
        'a: 1\nautomacoes: [{id: x, quando: nova-tag, faca: deploy}]\nb: 2\n',
        rule,
      );
      final c = AutomationsConfig.parse(flow);
      expect(c.invalid.single.id, 'x', reason: 'a inválida não se perde');
      expect(c.byId('avisar-tag'), rule);
      expect(flow, startsWith('a: 1\nautomacoes:\n'));
      expect(flow, endsWith('b: 2\n'));

      final empty = AutomationsYaml.upsert('automacoes: []\nb: 2\n', rule);
      expect(AutomationsConfig.parse(empty).rules, [rule]);
      expect(empty, endsWith('b: 2\n'));
    });

    test('lista sem recuo (traço na coluna 0) mantém o recuo', () {
      const text =
          'automacoes:\n- id: x\n  quando: nova-tag\n  faca: avisar\nb: 2\n';
      final out = AutomationsYaml.upsert(text, rule);
      expect(out, contains('  faca: avisar\n- id: avisar-tag\n  nome:'));
      expect(AutomationsConfig.parse(out).rules, hasLength(2));
    });

    test('arquivo que não é YAML não é reescrito', () {
      expect(
        () => AutomationsYaml.upsert('a: [\n', rule),
        throwsFormatException,
      );
    });

    test('nomes e valores com caracteres do YAML vão entre aspas', () {
      final r = rule.copyWith(
        name: 'Tag: nova # importante',
        conditions: const AutomationConditions(
          tagPattern: 'v*',
          paths: ['lib/**', "a'b"],
        ),
        event: AutomationEvent.newTag,
      );
      final c = AutomationsConfig.parse(AutomationsYaml.upsert('', r));
      expect(c.byId('avisar-tag'), r);
      final s = AutomationRule.create(
        id: 'semana',
        name: 'true',
        event: AutomationEvent.schedule,
        action: AutomationAction.notify,
        conditions: const AutomationConditions(
          cadence: AutomationCadence.weekly,
          weekday: DateTime.friday,
          hour: 9,
        ),
      );
      final back = AutomationsConfig.parse(AutomationsYaml.upsert('', s));
      expect(back.byId('semana'), s);
      expect(back.byId('semana')!.name, 'true');
    });

    test('ProjectConfig.save regrava as regras, inclusive a inválida', () {
      final config = ProjectConfig.parse(_sample);
      expect(config.automations.rules, hasLength(2));
      final again = ProjectConfig.parse(config.toYaml());
      expect(again.automations.rules, config.automations.rules);
      expect(again.automations.invalid.single.error, 'ação inválida: deploy');
      expect(again.bugs.tokenCap, 120000);
    });
  });

  test('idFor tira acentos e evita ids repetidos', () {
    expect(
      AutomationRule.idFor('Bugs depois do merge', []),
      'bugs-depois-do-merge',
    );
    expect(
      AutomationRule.idFor('Crítica ao criar spec', []),
      'critica-ao-criar-spec',
    );
    expect(
      AutomationRule.idFor('CI falhou → corrigir', ['ci-falhou-corrigir']),
      'ci-falhou-corrigir-2',
    );
    expect(AutomationRule.idFor('!!!', []), 'regra');
  });
}
