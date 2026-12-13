// E2E B2 · SPEC-123 R4: "Executar" with open questions warns and puts the
// spec in the box; the Autopilot, "Executar tudo" and the palette (which
// start without a dialog) put it there too.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/board_screen.dart';
import 'package:promptorium/features/board/spec_runner.dart';
import 'package:promptorium/features/board/widgets/run_spec_dialog.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/specs/spec_service.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

import '../../helpers/test_db.dart';

const _withQuestions = '''---
id: SPEC-001
---

# Divisão

## Objetivo

Algo.

## Requisitos

- R1 · a

## Perguntas em aberto

- P1 · Arredondar para cima?
- P2 · Mostrar o erro em vermelho?
''';

const _answered = '''---
id: SPEC-001
---

# Divisão

## Objetivo

Algo.

## Requisitos

- R1 · a

## Perguntas em aberto

Nenhuma.
''';

void main() {
  test('check: avisa com perguntas, limpa sem elas', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final w = c.read(needRunWarningsProvider.notifier);
    expect(openQuestionsCount(_withQuestions), 2);
    expect(openQuestionsCount(null), 0);
    expect(w.check(3, _withQuestions), 2);
    expect(c.read(needRunWarningsProvider), {3});
    expect(w.check(3, _answered), 0);
    expect(c.read(needRunWarningsProvider), isEmpty);
  });

  late Directory tmp;
  late ProviderContainer c;

  Future<Spec> setUpSpec(String text) async {
    tmp = Directory.systemTemp.createTempSync('promptorium-r4-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    Directory('${tmp.path}/specs').createSync();
    File('${tmp.path}/specs/SPEC-001.md').writeAsStringSync(text);
    c = ProviderContainer(overrides: [databaseOverride(memoryDatabase())]);
    addTearDown(c.dispose);
    final ws = await c
        .read(workspacesRepoProvider)
        .add(path: tmp.path, name: 'w');
    return (await c
        .read(specsRepoProvider)
        .insert(
          workspaceId: ws.id,
          code: 'SPEC-001',
          title: 'Divisão',
          path: 'specs/SPEC-001.md',
          requirements: const [(id: 'R1', text: 'a')],
        ))!;
  }

  test('o Autopilot / Executar tudo (runAuto) põe a spec na caixa', () async {
    final spec = await setUpSpec(_withQuestions);
    expect(await c.read(specRunnerProvider).noteOpenQuestions(spec.id), 2);
    expect(c.read(needRunWarningsProvider), {spec.id});
  });

  testWidgets('"Executar" avisa: Cancelar e Responder deixam a spec na caixa', (
    tester,
  ) async {
    final spec = (await tester.runAsync(() => setUpSpec(_withQuestions)))!;
    final data = SpecCardData(
      spec: spec,
      steps: const [],
      sessions: const [],
      blockers: const [],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                key: const ValueKey('run'),
                onPressed: () => runSpec(context, ref, data),
                child: const Text('Executar'),
              ),
            ),
          ),
        ),
      ),
    );
    final dialog = find.byKey(const ValueKey('run-open-questions-dialog'));
    Future<void> open() async {
      await tester.tap(find.byKey(const ValueKey('run')));
      for (var i = 0; i < 250 && dialog.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    await open();
    expect(dialog, findsOneWidget);
    expect(find.text('SPEC-001 tem 2 perguntas em aberto'), findsOneWidget);
    expect(c.read(needRunWarningsProvider), {spec.id});
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(c.read(needRunWarningsProvider), {spec.id});

    await open();
    await tester.tap(find.byKey(const ValueKey('run-open-questions-answer')));
    await tester.pumpAndSettle();
    expect(c.read(navigationProvider), AppSection.specs);
    expect(c.read(selectedSpecProvider), spec.id);
    expect(c.read(pendingQuestionsProvider), spec.id);
    expect(c.read(needRunWarningsProvider), {spec.id});
    expect(tester.takeException(), isNull);
  });
}
