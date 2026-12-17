// SPEC-115 · Base de conhecimento da crítica de abordagem (R7–R10).
//
// Lê os quatro temas do app (`assets/knowledge/*.md`), aplica os temas
// desligados no projeto e o limite de 40 KB, monta o índice da base do
// projeto (`docs/arquitetura/*.md` e `AGENTS.md`) e entrega o
// [KnowledgeContext] do contrato. Sem embeddings (R9): a base do app vai
// inteira; do projeto vai só o índice.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../data/providers.dart';
import 'critique_contract.dart';

/// Limite da base do app no prompt, somando os temas ligados (R9).
const knowledgeAppBaseLimitBytes = 40 * 1024;

/// Pasta da base do projeto, relativa ao workspace (R8, P9).
const projectKnowledgeDir = 'docs/arquitetura';

/// Instruções do projeto que também entram no índice (R8, SPEC-113).
const projectAgentsFile = 'AGENTS.md';

/// Um tema da base do app (R7).
@immutable
class KnowledgeTheme {
  const KnowledgeTheme({
    required this.id,
    required this.title,
    required this.prefix,
  });

  /// Nome do arquivo sem `.md`; entra em [KnowledgeContext.themeIds] e na
  /// chave da preferência por projeto.
  final String id;
  final String title;

  /// Prefixo dos IDs (`CA-`, `SOLID-`…).
  final String prefix;

  String get asset => 'assets/knowledge/$id.md';
}

/// Os temas de fábrica, na ordem em que entram no prompt (P6).
const knowledgeThemes = <KnowledgeTheme>[
  KnowledgeTheme(
    id: 'clean-architecture',
    title: 'Clean Architecture',
    prefix: 'CA-',
  ),
  KnowledgeTheme(
    id: 'solid',
    title: 'SOLID e design de código',
    prefix: 'SOLID-',
  ),
  KnowledgeTheme(id: 'ddd', title: 'DDD', prefix: 'DDD-'),
  KnowledgeTheme(
    id: 'testabilidade-simplicidade',
    title: 'Testabilidade e simplicidade',
    prefix: 'TS-',
  ),
];

/// Campos obrigatórios de cada princípio (R7), na ordem do arquivo.
const knowledgePrincipleFields = <String>[
  'O que diz',
  'Sinais de violação',
  'Quando não se aplica',
  'Pergunta de checagem',
];

/// Um princípio lido de um tema: `## ID · Nome` e os campos em negrito.
@immutable
class KnowledgePrinciple {
  const KnowledgePrinciple({
    required this.id,
    required this.name,
    required this.fields,
    required this.markdown,
  });

  final String id;
  final String name;

  /// Campo (`O que diz`…) → texto.
  final Map<String, String> fields;

  /// O trecho do princípio, do título até antes do próximo.
  final String markdown;

  /// Campos de [knowledgePrincipleFields] que faltam ou estão vazios.
  List<String> get missingFields => [
    for (final f in knowledgePrincipleFields)
      if ((fields[f] ?? '').trim().isEmpty) f,
  ];
}

final _principleHeading = RegExp(
  r'^##\s+([A-Z]+-[A-Za-z0-9]+)\s+·\s+(.+?)\s*$',
);
final _field = RegExp(r'^\*\*(.+?):\*\*\s*(.*)$');

/// Lê os princípios de um tema. O que vem antes do primeiro `## ID · Nome`
/// (título e introdução) não é princípio.
List<KnowledgePrinciple> parseKnowledgePrinciples(String markdown) {
  final out = <KnowledgePrinciple>[];
  final lines = const LineSplitter().convert(markdown);
  String? id;
  String? name;
  var fields = <String, String>{};
  String? field;
  final body = StringBuffer();

  void close() {
    if (id == null) return;
    out.add(
      KnowledgePrinciple(
        id: id,
        name: name!,
        fields: {for (final e in fields.entries) e.key: e.value.trim()},
        markdown: body.toString().trimRight(),
      ),
    );
  }

  for (final line in lines) {
    final h = _principleHeading.firstMatch(line);
    if (h != null) {
      close();
      id = h.group(1);
      name = h.group(2);
      fields = {};
      field = null;
      body
        ..clear()
        ..writeln(line);
      continue;
    }
    if (id == null) continue;
    body.writeln(line);
    final f = _field.firstMatch(line);
    if (f != null) {
      field = f.group(1)!.trim();
      fields[field] = f.group(2)!;
    } else if (field != null && line.trim().isNotEmpty) {
      fields[field] = '${fields[field]} ${line.trim()}';
    }
  }
  close();
  return out;
}

/// Um tema lido do bundle.
@immutable
class LoadedKnowledgeTheme {
  const LoadedKnowledgeTheme({
    required this.theme,
    required this.markdown,
    required this.principles,
  });

  factory LoadedKnowledgeTheme.parse(KnowledgeTheme theme, String markdown) =>
      LoadedKnowledgeTheme(
        theme: theme,
        markdown: markdown.trim(),
        principles: parseKnowledgePrinciples(markdown),
      );

  final KnowledgeTheme theme;
  final String markdown;
  final List<KnowledgePrinciple> principles;

  List<String> get ids => [for (final pr in principles) pr.id];
  int get bytes => utf8.encode(markdown).length;
}

/// Lê um asset de texto (injetável nos testes).
typedef KnowledgeAssetReader = Future<String> Function(String key);

/// Lê os temas de [themes] com [read]. Um tema que não abre fica de fora.
Future<List<LoadedKnowledgeTheme>> loadKnowledgeThemes(
  KnowledgeAssetReader read, {
  List<KnowledgeTheme> themes = knowledgeThemes,
}) async {
  final out = <LoadedKnowledgeTheme>[];
  for (final t in themes) {
    try {
      out.add(LoadedKnowledgeTheme.parse(t, await read(t.asset)));
    } catch (e) {
      debugPrint('knowledge: não li ${t.asset} — $e');
    }
  }
  return out;
}

/// A base do app que entra no prompt: os temas ligados, em ordem, até
/// [limitBytes]. Um tema que não cabe inteiro entra com os princípios que
/// couberem; os seguintes ficam de fora (R9).
({String text, List<String> themeIds, int bytes}) composeAppBase(
  List<LoadedKnowledgeTheme> themes, {
  Set<String> disabled = const {},
  int limitBytes = knowledgeAppBaseLimitBytes,
}) {
  const sep = '\n\n';
  final parts = <String>[];
  final ids = <String>[];
  var used = 0;
  int size(String s) => utf8.encode(s).length;
  int cost(String s) => size(s) + (parts.isEmpty ? 0 : size(sep));

  for (final t in themes) {
    if (disabled.contains(t.theme.id)) continue;
    if (used + cost(t.markdown) <= limitBytes) {
      used += cost(t.markdown);
      parts.add(t.markdown);
      ids.add(t.theme.id);
      continue;
    }
    // Não cabe inteiro: o título do tema e os princípios que couberem.
    final buf = StringBuffer('# ${t.theme.title}');
    var added = 0;
    for (final pr in t.principles) {
      final next = '$buf$sep${pr.markdown}';
      if (used + cost(next) > limitBytes) break;
      buf
        ..write(sep)
        ..write(pr.markdown);
      added++;
    }
    if (added > 0) {
      final text = buf.toString();
      used += cost(text);
      parts.add(text);
      ids.add(t.theme.id);
    }
    break;
  }
  return (text: parts.join(sep), themeIds: ids, bytes: used);
}

// --- base do projeto (R8) ----------------------------------------------------

/// Acesso ao disco do workspace (injetável nos testes).
abstract interface class KnowledgeFiles {
  /// Os `.md` de [dir], ordenados por nome; null quando a pasta não existe.
  Future<List<String>?> listMarkdown(String dir);

  /// O texto de [path]; null quando não existe ou não abre.
  Future<String?> read(String path);

  /// Cria [path] (e as pastas) com [content].
  Future<void> write(String path, String content);
}

class IoKnowledgeFiles implements KnowledgeFiles {
  const IoKnowledgeFiles();

  @override
  Future<List<String>?> listMarkdown(String dir) async {
    final d = Directory(dir);
    if (!await d.exists()) return null;
    final files = <String>[
      await for (final e in d.list(followLinks: false))
        if (e is File && e.path.toLowerCase().endsWith('.md')) e.path,
    ]..sort();
    return files;
  }

  @override
  Future<String?> read(String path) async {
    final f = File(path);
    try {
      return await f.exists() ? await f.readAsString() : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String path, String content) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    await f.writeAsString(content);
  }
}

/// Um arquivo da base do projeto, como entra no índice.
@immutable
class ProjectKnowledgeFile {
  const ProjectKnowledgeFile({
    required this.path,
    required this.headings,
    required this.ids,
  });

  /// Relativo ao workspace (`docs/arquitetura/camadas.md`, `AGENTS.md`).
  final String path;
  final List<String> headings;

  /// IDs do projeto (`PRJ-01`…) na ordem em que aparecem.
  final List<String> ids;

  bool get isAgents => path == projectAgentsFile;

  /// "PRJ-01…04" para a etiqueta da tela; null sem IDs.
  String? get idRange => switch (ids) {
    [] => null,
    [final one] => one,
    [final first, ..., final last] =>
      '$first…${last.startsWith('PRJ-') ? last.substring(4) : last}',
  };
}

/// O que a base do projeto tem (R8, R10).
@immutable
class ProjectKnowledge {
  const ProjectKnowledge({required this.dirExists, required this.files});

  static const none = ProjectKnowledge(dirExists: false, files: []);

  /// `docs/arquitetura/` existe (senão a tela oferece criá-la).
  final bool dirExists;

  /// Os `.md` da pasta e o `AGENTS.md`, quando existem.
  final List<ProjectKnowledgeFile> files;

  /// Há base do projeto: algum `.md` em `docs/arquitetura/` ou princípios
  /// `PRJ-` no `AGENTS.md` (R16 "Só a base do app" quando falso).
  bool get hasProjectBase => files.any((f) => !f.isAgents || f.ids.isNotEmpty);

  /// O índice que vai no prompt: arquivo, títulos e IDs (R9).
  String get index {
    if (!hasProjectBase) return '';
    final b = StringBuffer();
    for (final f in files) {
      b.writeln('- ${f.path}');
      if (f.headings.isNotEmpty) {
        b.writeln('  - títulos: ${f.headings.join('; ')}');
      }
      if (f.ids.isNotEmpty) b.writeln('  - IDs: ${f.ids.join(', ')}');
    }
    return b.toString().trimRight();
  }
}

final _heading = RegExp(r'^(#{1,3})\s+(.+?)\s*#*\s*$');
final _projectId = RegExp(r'\bPRJ-[A-Za-z0-9]+\b');

/// Títulos (níveis 1 a 3, até [maxHeadings]) e IDs `PRJ-` de um Markdown;
/// o que está dentro de blocos de código não conta.
({List<String> headings, List<String> ids}) indexMarkdown(
  String markdown, {
  int maxHeadings = 30,
}) {
  final headings = <String>[];
  final ids = <String>[];
  var fenced = false;
  for (final line in const LineSplitter().convert(markdown)) {
    final t = line.trimLeft();
    if (t.startsWith('```') || t.startsWith('~~~')) {
      fenced = !fenced;
      continue;
    }
    if (fenced) continue;
    final h = _heading.firstMatch(line);
    if (h != null) {
      if (headings.length < maxHeadings) headings.add(h.group(2)!);
      // Só títulos definem IDs: citar PRJ-02 num parágrafo não cria um.
      for (final m in _projectId.allMatches(h.group(2)!)) {
        if (!ids.contains(m.group(0))) ids.add(m.group(0)!);
      }
    }
  }
  return (headings: headings, ids: ids);
}

/// Lê a base do projeto de [root] (R8).
Future<ProjectKnowledge> loadProjectKnowledge(
  String root, {
  KnowledgeFiles files = const IoKnowledgeFiles(),
}) async {
  final out = <ProjectKnowledgeFile>[];
  final dir = p.join(root, projectKnowledgeDir);
  final listed = await files.listMarkdown(dir);
  for (final path in listed ?? const <String>[]) {
    final text = await files.read(path);
    if (text == null) continue;
    final i = indexMarkdown(text);
    out.add(
      ProjectKnowledgeFile(
        path: p.posix.joinAll(p.split(p.relative(path, from: root))),
        headings: i.headings,
        ids: i.ids,
      ),
    );
  }
  final agents = await files.read(p.join(root, projectAgentsFile));
  if (agents != null) {
    final i = indexMarkdown(agents);
    out.add(
      ProjectKnowledgeFile(
        path: projectAgentsFile,
        headings: i.headings,
        ids: i.ids,
      ),
    );
  }
  return ProjectKnowledge(dirExists: listed != null, files: out);
}

/// O `README.md` de exemplo de "Criar `docs/arquitetura/`" (R10).
const projectKnowledgeReadme = '''# Base de arquitetura do projeto

Esta pasta guarda os princípios de arquitetura deste projeto. A crítica de
abordagem do Promptorium lê o índice destes arquivos (nome, títulos e IDs) e
abre o que precisar quando analisa uma decisão. Quando um princípio daqui
contradiz a base do app (Clean Architecture, SOLID, DDD, testabilidade), **o
projeto manda**, e a crítica cita o ID daqui.

## Formato

- Um arquivo `.md` por assunto (por exemplo, `camadas.md`, `regras.md`).
- Cada princípio é um título de nível 2 com um ID `PRJ-` e um nome:
  `## PRJ-NN · Nome curto`.
- Abaixo do título, os campos em negrito:
  `**O que diz:**`, `**Sinais de violação:**`, `**Quando não se aplica:**` e
  `**Pergunta de checagem:**`.
- Os IDs não se repetem entre os arquivos.

## PRJ-01 · Telas não acessam o banco

**O que diz:** widgets e telas leem e gravam dados só por providers ou
repositórios; nenhuma tela abre o banco ou chama a API direto.

**Sinais de violação:** um `import` do banco dentro de `widgets/`; uma consulta
escrita no `build` de uma tela.

**Quando não se aplica:** telas de depuração internas, que não vão para a
pessoa usuária.

**Pergunta de checagem:** se o banco mudar, alguma tela precisa mudar?
''';

/// Cria `docs/arquitetura/README.md` em [root]; devolve o caminho criado.
/// Não sobrescreve um arquivo que já existe.
Future<String> createProjectKnowledgeDir(
  String root, {
  KnowledgeFiles files = const IoKnowledgeFiles(),
}) async {
  final path = p.normalize(p.join(root, projectKnowledgeDir, 'README.md'));
  if (await files.read(path) == null) {
    await files.write(path, projectKnowledgeReadme);
  }
  return path;
}

/// Junta a base do app e a do projeto no contrato da T1 (R7–R9).
KnowledgeContext composeKnowledgeContext({
  required List<LoadedKnowledgeTheme> themes,
  required ProjectKnowledge project,
  Set<String> disabled = const {},
  int limitBytes = knowledgeAppBaseLimitBytes,
}) {
  final app = composeAppBase(
    themes,
    disabled: disabled,
    limitBytes: limitBytes,
  );
  return KnowledgeContext(
    appBase: app.text,
    projectIndex: project.index,
    hasProjectBase: project.hasProjectBase,
    themeIds: app.themeIds,
  );
}

// --- preferências por projeto (R10) -----------------------------------------

/// Chave em `app_settings` de um tema desligado num workspace: `0` quando
/// desligado; sem a chave, ligado. Não colide com `critique.gate.*` (T1/T5).
String knowledgeThemeSettingKey(int workspaceId, String themeId) =>
    'critique.theme.$workspaceId.$themeId';

/// IDs dos temas desligados no workspace.
final disabledKnowledgeThemesProvider = Provider.family<Set<String>, int>((
  ref,
  workspaceId,
) {
  final settings = ref.watch(appSettingsProvider);
  return {
    for (final t in knowledgeThemes)
      if (settings[knowledgeThemeSettingKey(workspaceId, t.id)] == '0') t.id,
  };
});

/// Liga ou desliga [themeId] no workspace.
Future<void> setKnowledgeThemeEnabled(
  AppSettingsController settings,
  int workspaceId,
  String themeId, {
  required bool enabled,
}) {
  final key = knowledgeThemeSettingKey(workspaceId, themeId);
  return enabled ? settings.remove(key) : settings.set(key, '0');
}

// --- providers --------------------------------------------------------------

/// Leitor dos assets (o `rootBundle`; os testes trocam).
final knowledgeAssetReaderProvider = Provider<KnowledgeAssetReader>(
  (ref) => rootBundle.loadString,
);

/// Disco do workspace (os testes trocam).
final knowledgeFilesProvider = Provider<KnowledgeFiles>(
  (ref) => const IoKnowledgeFiles(),
);

/// Os quatro temas do app, lidos uma vez.
final knowledgeThemesProvider = FutureProvider<List<LoadedKnowledgeTheme>>(
  (ref) => loadKnowledgeThemes(ref.watch(knowledgeAssetReaderProvider)),
);

/// A base do projeto de um workspace (pela pasta). Invalidar depois de
/// criar `docs/arquitetura/`; a tela também relê ao abrir.
final projectKnowledgeProvider = FutureProvider.autoDispose
    .family<ProjectKnowledge, String>(
      (ref, root) =>
          loadProjectKnowledge(root, files: ref.watch(knowledgeFilesProvider)),
    );

/// O [KnowledgeContext] de um workspace: o que a T1 passa à execução de
/// crítica (`critiqueKnowledgeProvider` liga-se a este).
final knowledgeContextProvider = FutureProvider.autoDispose
    .family<KnowledgeContext, Workspace>((ref, ws) async {
      final disabled = ref.watch(disabledKnowledgeThemesProvider(ws.id));
      final themes = await ref.watch(knowledgeThemesProvider.future);
      final project = await ref.watch(projectKnowledgeProvider(ws.path).future);
      return composeKnowledgeContext(
        themes: themes,
        project: project,
        disabled: disabled,
      );
    });
