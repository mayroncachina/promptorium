import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:promptorium/core/system/worktree_launcher.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/critique/knowledge_base.dart';
import 'package:promptorium/features/critique/widgets/knowledge_section.dart';

import 'fake_knowledge_files.dart';

class _Settings extends AppSettingsController {
  _Settings(this.initial);
  final Map<String, String> initial;

  @override
  Map<String, String> build() => initial;

  @override
  Future<void> set(String key, String value) async =>
      state = {...state, key: value};

  @override
  Future<void> remove(String key) async => state = {...state}..remove(key);
}

const _root = '/ws-knowledge-test';
final _ws = Workspace(
  id: 7,
  path: _root,
  name: 'vitrine',
  createdAt: DateTime(2026),
);

final _opened = <List<String>>[];

/// Os temas de verdade, lidos antes (sem E/S real dentro do teste).
final _assets = {
  for (final t in knowledgeThemes) t.asset: File(t.asset).readAsStringSync(),
};

Widget _app({
  required FakeKnowledgeFiles files,
  Map<String, String> settings = const {},
  Widget? gateModes,
  ProviderContainer? container,
}) => UncontrolledProviderScope(
  container:
      container ??
      ProviderContainer(
        overrides: [
          appSettingsProvider.overrideWith(() => _Settings(settings)),
          knowledgeAssetReaderProvider.overrideWithValue(
            (key) async => _assets[key]!,
          ),
          knowledgeFilesProvider.overrideWithValue(files),
          worktreeLauncherProvider.overrideWithValue(
            WorktreeLauncher(
              which: (_) async => true,
              start: (exe, args, cwd) async => _opened.add([exe, ...args]),
            ),
          ),
        ],
      ),
  child: MaterialApp(
    theme: ThemeData.dark(),
    home: Scaffold(
      body: SingleChildScrollView(
        child: SizedBox(
          width: 640,
          child: KnowledgeSection(workspace: _ws, gateModes: gateModes),
        ),
      ),
    ),
  ),
);

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
}

String _label(WidgetTester tester, String id) => tester
    .widget<Text>(find.byKey(ValueKey('knowledge-theme-label-$id')))
    .textSpan!
    .toPlainText();

void main() {
  setUp(_opened.clear);

  testWidgets('temas do app com contagem, interruptor e resumo', (
    tester,
  ) async {
    await _pump(
      tester,
      _app(
        files: FakeKnowledgeFiles(),
        settings: {knowledgeThemeSettingKey(7, 'ddd'): '0'},
      ),
    );
    expect(find.text('Crítica de abordagem'), findsOneWidget);
    for (final t in knowledgeThemes) {
      expect(_label(tester, t.id), contains(t.title));
      expect(_label(tester, t.id), contains('princípios · ${t.prefix}'));
    }
    expect(_label(tester, 'clean-architecture'), contains('8 princípios'));
    Switch sw(String id) =>
        tester.widget<Switch>(find.byKey(ValueKey('knowledge-theme-$id')));
    expect(sw('ddd').value, isFalse);
    expect(sw('solid').value, isTrue);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('knowledge-summary'))).data,
      matches(RegExp(r'^3 de 4 temas ligados · \d+ KB de 40 KB$')),
    );

    // Desligar grava a preferência do projeto; ligar a remove.
    await tester.tap(find.byKey(const ValueKey('knowledge-theme-solid')));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(KnowledgeSection)),
    );
    expect(
      container.read(appSettingsProvider)[knowledgeThemeSettingKey(7, 'solid')],
      '0',
    );
    expect(container.read(disabledKnowledgeThemesProvider(7)), {
      'solid',
      'ddd',
    });
    expect(sw('solid').value, isFalse);
    await tester.tap(find.byKey(const ValueKey('knowledge-theme-ddd')));
    await tester.pumpAndSettle();
    expect(container.read(disabledKnowledgeThemesProvider(7)), {'solid'});
  });

  testWidgets('"Ver" abre o Markdown do tema num diálogo', (tester) async {
    await _pump(tester, _app(files: FakeKnowledgeFiles()));
    await tester.tap(find.byKey(const ValueKey('knowledge-view-ddd')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('knowledge-view-dialog')), findsOneWidget);
    expect(find.textContaining('Linguagem ubíqua'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('knowledge-view-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('knowledge-view-dialog')), findsNothing);
  });

  testWidgets('arquivos do projeto com IDs e "Abrir no editor"', (
    tester,
  ) async {
    final files = FakeKnowledgeFiles({
      '$_root/docs/arquitetura/camadas.md':
          '## PRJ-01 · A\n\n## PRJ-02 · B\n\n## PRJ-04 · C\n',
      '$_root/AGENTS.md': '# Instruções\n',
    });
    await _pump(tester, _app(files: files));
    expect(
      find.byKey(const ValueKey('knowledge-file-docs/arquitetura/camadas.md')),
      findsOneWidget,
    );
    expect(find.text('PRJ-01…04'), findsOneWidget);
    expect(find.text('regras gerais'), findsOneWidget);
    expect(find.byKey(const ValueKey('knowledge-create-dir')), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('knowledge-open-docs/arquitetura/camadas.md')),
    );
    await tester.pumpAndSettle();
    expect(
      p.normalize(_opened.single.last),
      p.normalize('$_root/docs/arquitetura/camadas.md'),
    );
  });

  testWidgets('sem a pasta: "Criar docs/arquitetura/" grava o README', (
    tester,
  ) async {
    final files = FakeKnowledgeFiles();
    await _pump(tester, _app(files: files));
    expect(
      find.byKey(const ValueKey('knowledge-project-empty')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('knowledge-create-dir')));
    await tester.pumpAndSettle();
    expect(
      await files.read('$_root/docs/arquitetura/README.md'),
      projectKnowledgeReadme,
    );
    expect(find.byKey(const ValueKey('knowledge-create-dir')), findsNothing);
    expect(
      find.byKey(const ValueKey('knowledge-file-docs/arquitetura/README.md')),
      findsOneWidget,
    );
    expect(find.text('PRJ-01'), findsOneWidget);
  });

  testWidgets('slot da T5 aparece acima da base', (tester) async {
    await _pump(
      tester,
      _app(
        files: FakeKnowledgeFiles(),
        gateModes: const Text('QUANDO CRITICAR', key: ValueKey('t5-slot')),
      ),
    );
    final slot = tester.getTopLeft(find.byKey(const ValueKey('t5-slot')));
    final base = tester.getTopLeft(find.textContaining('BASE DO APP'));
    expect(slot.dy, lessThan(base.dy));
  });

  testWidgets('foco de teclado visível nos controles', (tester) async {
    await _pump(tester, _app(files: FakeKnowledgeFiles()));
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    final ringed = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.foregroundDecoration is BoxDecoration &&
          ((w.foregroundDecoration! as BoxDecoration).border as Border?)
                  ?.top
                  .color ==
              const Color(0xFFFFD08A),
    );
    expect(ringed, findsOneWidget);
  });
}
