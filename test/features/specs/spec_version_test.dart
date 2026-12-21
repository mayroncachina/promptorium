import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/specs/spec_file.dart';
import 'package:promptorium/features/specs/spec_version.dart';
import '../../helpers/temp_dir.dart';

/// SPEC-116 (T6) · the "Versão" of the Nova spec.
void main() {
  test('next minor: 0.30.0 → 0.31.0, with build, v and two parts', () {
    expect(nextMinorVersion('0.30.0'), '0.31.0');
    expect(nextMinorVersion('0.29.0+24'), '0.30.0');
    expect(nextMinorVersion('v1.9'), '1.10.0');
    expect(nextMinorVersion(''), isNull);
    expect(nextMinorVersion('beta'), isNull);
    expect(nextMinorVersion(null), isNull);
  });

  group('the version of the project', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('spec-version-'));
    tearDown(() => deleteTempDir(root));

    void spec(String name, String versao) =>
        File('${root.path}/docs/specs/$name')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            '---\nid: ${name.substring(0, 8)}\nversao: $versao\n---\n# T\n',
          );

    test('the pubspec version: comes first', () {
      File('${root.path}/pubspec.yaml')
          .writeAsStringSync('name: app\nversion: 0.29.0+24\n');
      spec('SPEC-001.md', '0.40.0');
      expect(currentProjectVersion(root.path, 'docs/specs'), '0.29.0+24');
      expect(suggestedSpecVersion(root.path, 'docs/specs'), '0.30.0');
    });

    test('without pubspec: the highest versao: of the specs', () {
      spec('SPEC-001.md', '0.9.0');
      spec('SPEC-002.md', '0.10.0');
      spec('SPEC-003.md', 'depois');
      expect(currentProjectVersion(root.path, 'docs/specs'), '0.10.0');
      expect(suggestedSpecVersion(root.path, 'docs/specs'), '0.11.0');
    });

    test('nothing found: empty', () {
      expect(suggestedSpecVersion(root.path, 'docs/specs'), isNull);
    });
  });

  test('withSpecVersion writes versao:; empty writes nothing', () {
    final text = newSpecMarkdown(code: 'SPEC-003', title: 'Raiz');
    final withV = withSpecVersion(text, ' 0.4.0 ');
    expect(SpecDocument.parse(withV).frontmatter['versao'], '0.4.0');
    expect(SpecDocument.parse(withV).id, 'SPEC-003');
    expect(withSpecVersion(text, ''), text);
    expect(withSpecVersion(text, null), text);
  });
}
