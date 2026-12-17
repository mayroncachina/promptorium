import 'package:path/path.dart' as p;
import 'package:promptorium/features/critique/knowledge_base.dart';

/// Disco em memória para o leitor da base do projeto.
class FakeKnowledgeFiles implements KnowledgeFiles {
  FakeKnowledgeFiles([Map<String, String>? files, Set<String>? dirs])
    : files = {...?files},
      dirs = {...?dirs};

  final Map<String, String> files;
  final Set<String> dirs;

  @override
  Future<List<String>?> listMarkdown(String dir) async {
    final inside = [
      for (final f in files.keys)
        if (p.equals(p.dirname(f), dir) && f.endsWith('.md')) f,
    ]..sort();
    if (inside.isEmpty && !dirs.any((d) => p.equals(d, dir))) return null;
    return inside;
  }

  @override
  Future<String?> read(String path) async => files[_key(path)];

  /// The key written for [path]: the tests write `/ws/a.md` and the app
  /// asks `\\ws\\a.md` on Windows (p.join).
  String _key(String path) =>
      files.keys.firstWhere((k) => p.equals(k, path), orElse: () => path);

  @override
  Future<void> write(String path, String content) async {
    files[_key(path)] = content;
    dirs.add(p.dirname(path));
  }
}
