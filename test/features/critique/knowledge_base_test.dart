import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/critique/knowledge_base.dart';

import 'fake_knowledge_files.dart';
import 'package:path/path.dart' as p;

String _principle(String id, String name, {String body = 'texto'}) =>
    '''
## $id · $name

**O que diz:** $body

**Sinais de violação:** sinal

**Quando não se aplica:** caso

**Pergunta de checagem:** pergunta?
''';

String _theme(String title, List<String> principles) =>
    '# $title\n\nIntrodução do tema.\n\n${principles.join('\n')}';

Map<String, String> _assets({String? big}) => {
  'assets/knowledge/clean-architecture.md': _theme('Clean Architecture', [
    _principle('CA-01', 'Regra de dependência'),
    _principle('CA-02', 'Casos de uso'),
  ]),
  'assets/knowledge/solid.md': _theme('SOLID', [
    _principle('SOLID-S', 'Responsabilidade única'),
  ]),
  'assets/knowledge/ddd.md':
      big ??
      _theme('DDD', [
        _principle('DDD-01', 'Linguagem ubíqua'),
        _principle('DDD-02', 'Contextos'),
        _principle('DDD-03', 'Agregados'),
      ]),
  'assets/knowledge/testabilidade-simplicidade.md': _theme('TS', [
    _principle('TS-01', 'YAGNI'),
  ]),
};

Future<List<LoadedKnowledgeTheme>> _load(Map<String, String> assets) =>
    loadKnowledgeThemes((key) async {
      final v = assets[key];
      if (v == null) throw StateError('sem $key');
      return v;
    });

void main() {
  group('parseKnowledgePrinciples', () {
    test('lê IDs, nomes e campos e ignora a introdução', () {
      final list = parseKnowledgePrinciples(
        _theme('CA', [
          _principle('CA-01', 'Regra de dependência', body: 'linha um'),
          _principle('CA-02', 'Casos de uso'),
        ]),
      );
      expect(list.map((e) => e.id), ['CA-01', 'CA-02']);
      expect(list.first.name, 'Regra de dependência');
      expect(list.first.fields['O que diz'], 'linha um');
      expect(list.first.missingFields, isEmpty);
      expect(list.first.markdown, startsWith('## CA-01 · Regra'));
      expect(list.first.markdown, isNot(contains('CA-02')));
    });

    test('aponta os campos que faltam', () {
      final list = parseKnowledgePrinciples(
        '## TS-09 · Incompleto\n\n**O que diz:** algo\n',
      );
      expect(list.single.missingFields, [
        'Sinais de violação',
        'Quando não se aplica',
        'Pergunta de checagem',
      ]);
    });
  });

  group('temas do app', () {
    test('contagem e IDs por tema; tema que não abre fica de fora', () async {
      final assets = _assets()..remove('assets/knowledge/solid.md');
      final themes = await _load(assets);
      expect(themes.map((t) => t.theme.id), [
        'clean-architecture',
        'ddd',
        'testabilidade-simplicidade',
      ]);
      expect(themes[0].ids, ['CA-01', 'CA-02']);
      expect(themes[1].principles, hasLength(3));
    });

    test('temas desligados não entram', () async {
      final themes = await _load(_assets());
      final base = composeAppBase(themes, disabled: {'ddd', 'solid'});
      expect(base.themeIds, [
        'clean-architecture',
        'testabilidade-simplicidade',
      ]);
      expect(base.text, contains('CA-01'));
      expect(base.text, isNot(contains('DDD-01')));
      expect(base.text, isNot(contains('SOLID-S')));
      expect(base.bytes, utf8.encode(base.text).length);
    });

    test(
      'limite de 40 KB: o tema que não cabe entra só com o que cabe',
      () async {
        final filler = 'x' * 6000;
        final big = _theme('DDD', [
          for (var i = 1; i <= 10; i++)
            _principle(
              'DDD-${i.toString().padLeft(2, '0')}',
              'P$i',
              body: filler,
            ),
        ]);
        final themes = await _load(_assets(big: big));
        final base = composeAppBase(themes);
        expect(base.bytes, lessThanOrEqualTo(knowledgeAppBaseLimitBytes));
        expect(utf8.encode(base.text).length, base.bytes);
        expect(base.themeIds, ['clean-architecture', 'solid', 'ddd']);
        expect(base.text, contains('DDD-01'));
        expect(base.text, isNot(contains('DDD-10')));
        // Depois do tema cortado, nada mais entra.
        expect(base.text, isNot(contains('TS-01')));
        // Desligar o tema grande devolve o espaço ao seguinte.
        final without = composeAppBase(themes, disabled: {'ddd'});
        expect(without.text, contains('TS-01'));
      },
    );

    test('limite menor que um princípio: o tema não entra', () async {
      final themes = await _load(_assets());
      final base = composeAppBase(themes, limitBytes: 10);
      expect(base.text, isEmpty);
      expect(base.themeIds, isEmpty);
    });
  });

  group('base do projeto', () {
    const root = '/ws';

    test('índice com arquivo, títulos e IDs PRJ-', () async {
      final files = FakeKnowledgeFiles({
        '/ws/docs/arquitetura/regras.md':
            '# Regras\n\n## PRJ-05 · Sem SQL na tela\n\nVer PRJ-99.\n\n'
            '## PRJ-07 · Erros visíveis\n',
        '/ws/docs/arquitetura/camadas.md':
            '# Camadas\n\n## PRJ-01 · Domínio puro\n\n```\n## PRJ-50 · não\n```\n'
            '## PRJ-04 · Repositórios\n',
        '/ws/docs/arquitetura/notas.txt': 'ignorado',
        '/ws/AGENTS.md': '# Instruções\n\n## Testes\n',
      });
      final project = await loadProjectKnowledge(root, files: files);
      expect(project.dirExists, isTrue);
      expect(project.hasProjectBase, isTrue);
      expect(project.files.map((f) => f.path), [
        'docs/arquitetura/camadas.md',
        'docs/arquitetura/regras.md',
        'AGENTS.md',
      ]);
      final camadas = project.files.first;
      expect(camadas.ids, ['PRJ-01', 'PRJ-04']);
      expect(camadas.idRange, 'PRJ-01…04');
      expect(project.files[1].ids, ['PRJ-05', 'PRJ-07']);
      expect(project.files.last.isAgents, isTrue);
      expect(project.files.last.idRange, isNull);
      expect(project.index, contains('- docs/arquitetura/camadas.md'));
      expect(project.index, contains('IDs: PRJ-01, PRJ-04'));
      expect(project.index, contains('títulos: Instruções; Testes'));
      expect(project.index, isNot(contains('PRJ-50')));
      expect(project.index, isNot(contains('notas.txt')));
    });

    test('sem base do projeto: AGENTS.md sem PRJ- não conta', () async {
      final files = FakeKnowledgeFiles({'/ws/AGENTS.md': '# Instruções\n'});
      final project = await loadProjectKnowledge(root, files: files);
      expect(project.dirExists, isFalse);
      expect(project.files, hasLength(1));
      expect(project.hasProjectBase, isFalse);
      expect(project.index, isEmpty);
    });

    test('AGENTS.md com princípios PRJ- conta como base', () async {
      final files = FakeKnowledgeFiles({
        '/ws/AGENTS.md': '# Instruções\n\n## PRJ-01 · Sem banco na tela\n',
      });
      final project = await loadProjectKnowledge(root, files: files);
      expect(project.hasProjectBase, isTrue);
      expect(project.index, contains('IDs: PRJ-01'));
    });

    test('nada no projeto', () async {
      final project = await loadProjectKnowledge(
        root,
        files: FakeKnowledgeFiles(),
      );
      expect(project.dirExists, isFalse);
      expect(project.files, isEmpty);
      expect(project.hasProjectBase, isFalse);
    });

    test('criar docs/arquitetura grava o README de exemplo uma vez', () async {
      final files = FakeKnowledgeFiles();
      final path = await createProjectKnowledgeDir(root, files: files);
      expect(path, p.normalize('/ws/docs/arquitetura/README.md'));
      expect(files.files[path], projectKnowledgeReadme);
      final project = await loadProjectKnowledge(root, files: files);
      expect(project.dirExists, isTrue);
      expect(project.files.single.ids, ['PRJ-01']);
      expect(project.hasProjectBase, isTrue);

      files.files[path] = 'editado';
      await createProjectKnowledgeDir(root, files: files);
      expect(files.files[path], 'editado');
    });
  });

  test('composeKnowledgeContext junta app e projeto no contrato', () async {
    final themes = await _load(_assets());
    final files = FakeKnowledgeFiles({
      '/ws/docs/arquitetura/regras.md': '## PRJ-01 · Regra\n',
    });
    final project = await loadProjectKnowledge('/ws', files: files);
    final ctx = composeKnowledgeContext(
      themes: themes,
      project: project,
      disabled: {'solid'},
    );
    expect(ctx.themeIds, [
      'clean-architecture',
      'ddd',
      'testabilidade-simplicidade',
    ]);
    expect(ctx.hasProjectBase, isTrue);
    expect(ctx.projectIndex, contains('PRJ-01'));
    expect(ctx.appBase, isNot(contains('SOLID-S')));

    final noProject = composeKnowledgeContext(
      themes: themes,
      project: ProjectKnowledge.none,
    );
    expect(noProject.hasProjectBase, isFalse);
    expect(noProject.projectIndex, isEmpty);
    expect(noProject.fingerprint, isNot(ctx.fingerprint));
  });

  test('chave da preferência não colide com a dos gates', () {
    expect(knowledgeThemeSettingKey(3, 'ddd'), 'critique.theme.3.ddd');
  });
}
