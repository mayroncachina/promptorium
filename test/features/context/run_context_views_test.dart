import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/run_contexts_repo.dart';
import 'package:promptorium/features/context/run_context.dart';
import 'package:promptorium/features/context/context_tracker.dart';
import 'package:promptorium/features/context/run_context_diff.dart';
import 'package:promptorium/features/context/widgets/context_panel.dart';
import 'package:promptorium/features/context/widgets/run_context_views.dart';
import 'package:promptorium/features/context/widgets/step_context_attempts.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

import '../board/canvas_fixture.dart' show loadAppFonts;

final _now = DateTime(2026, 12, 10, 9, 30);
final _yesterday = DateTime(2026, 12, 9, 16, 20);
final _today = DateTime(2026, 12, 10, 9, 14);

RunContextItem _agents(String sha, int lines, {String? blob}) => RunContextItem(
  group: RunContextGroup.instructions,
  key: 'AGENTS.md',
  label: 'AGENTS.md',
  path: 'AGENTS.md',
  lines: lines,
  size: lines * 40,
  sha256: sha,
  blob: blob,
);

RunContextItem _exec(String key, String value, {bool loaded = false}) =>
    RunContextItem(
      group: RunContextGroup.execution,
      key: key,
      label: key,
      summary: value,
      evidence: loaded ? RunContextEvidence.loaded : RunContextEvidence.planned,
    );

const _spec = RunContextItem(
  group: RunContextGroup.spec,
  key: 'docs/specs/SPEC-140-exportar.md',
  label: 'SPEC-140-exportar.md',
  path: 'docs/specs/SPEC-140-exportar.md',
  sha256: '9b1e4f2aa',
);

const _skill = RunContextItem(
  group: RunContextGroup.skills,
  key: 'flutter-dev',
  label: 'flutter-dev',
  sha256: '8c03e1dff',
  evidence: RunContextEvidence.loaded,
  attrs: {RunContextAttrs.origin: 'projeto'},
);

RunContext _before() => RunContext(
  at: _yesterday,
  items: [
    _agents('a3f9c21aaaa', 212, blob: 'b1'),
    _spec,
    _skill,
    _exec(RunExecKeys.model, 'opus', loaded: true),
  ],
);

RunContext _after() => RunContext(
  at: _today,
  items: [
    _agents('71c2e0abbbb', 180, blob: 'b2'),
    _spec,
    _exec(RunExecKeys.model, 'sonnet'),
  ],
);

SavedRunContext _saved(int id, RunContext c, {String? session}) =>
    SavedRunContext(id: id, context: c, hash: c.hash, sessionId: session);

StepRun _run(
  int id,
  StepRunResult result, {
  String? reaction,
  required DateTime at,
  String model = 'sonnet',
}) => StepRun(
  id: id,
  specId: 1,
  step: 'R3',
  model: model,
  result: result,
  provider: 'claude',
  reaction: reaction,
  gateCheck: reaction == null ? null : 'lint',
  fingerprint: reaction == null ? null : 'f1',
  attemptTokens: reaction == null ? null : 41000,
  createdAt: at,
  endedAt: reaction == null ? null : at.add(const Duration(minutes: 7)),
);

Widget _app(Widget child, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(body: child),
      ),
    );

/// Writes a print of [finder] to docs/mockups/spec-121/impl/ when
/// PROMPTORIUM_SHOTS is set (the PR's images); a no-op otherwise.
Future<void> _shot(WidgetTester tester, Finder finder, String name) async {
  if (Platform.environment['PROMPTORIUM_SHOTS'] == null) return;
  final box = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')).hitTestable().first,
  );
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('docs/mockups/spec-121/impl/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

/// What [_shot] prints: [child] on the app's panel color.
Widget _shotBox({required Widget child}) => RepaintBoundary(
  key: const ValueKey('shot'),
  child: ColoredBox(color: AppColors.panelSolid, child: child),
);

void main() {
  setUpAll(loadAppFonts);

  group('RunContextCard (R10)', () {
    testWidgets('sem registro: o aviso', (tester) async {
      await tester.pumpWidget(_app(const RunContextCard(records: [])));
      expect(find.byKey(const ValueKey('run-context-empty')), findsOneWidget);
    });

    testWidgets('um registro: grupos, hash curto e carregado / previsto, '
        'sem seletor', (tester) async {
      await tester.pumpWidget(
        _app(
          SingleChildScrollView(
            child: RunContextCard(records: [_saved(1, _before())]),
          ),
        ),
      );
      expect(find.text('INSTRUÇÕES'), findsOneWidget);
      expect(find.text('SKILLS'), findsOneWidget);
      expect(find.text('a3f9c21'), findsOneWidget);
      expect(find.text('carregado'), findsNWidgets(2));
      expect(find.text('previsto'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('run-context-selector')), findsNothing);
    });

    testWidgets('vários registros: o seletor troca a execução', (tester) async {
      await tester.binding.setSurfaceSize(const Size(560, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _shotBox(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: RunContextCard(
                records: [_saved(1, _before()), _saved(2, _after())],
              ),
            ),
          ),
        ),
      );
      // The latest is shown first.
      expect(find.text('71c2e0a'), findsOneWidget);
      expect(find.text('flutter-dev'), findsNothing);
      await _shot(
        tester,
        find.byType(RunContextCard),
        '1-contexto-da-execucao',
      );
      await tester.tap(find.textContaining('1 · '));
      await tester.pumpAndSettle();
      expect(find.text('a3f9c21'), findsOneWidget);
      expect(find.text('flutter-dev'), findsOneWidget);
    });
  });

  testWidgets('painel Contexto: a aba Execução só com o registro (R10)', (
    tester,
  ) async {
    final t = ContextTracker();
    await tester.binding.setSurfaceSize(const Size(520, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        ContextPanel(snapshot: t.snapshot, sources: t.sources, onClose: () {}),
      ),
    );
    expect(find.byKey(const ValueKey('context-tab-run')), findsNothing);
    await tester.pumpWidget(
      _app(
        ContextPanel(
          snapshot: t.snapshot,
          sources: t.sources,
          onClose: () {},
          runContext: RunContextCard(records: [_saved(1, _before())]),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('context-tab-run')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('run-context-card')), findsOneWidget);
  });

  group('Comparar (R12) e Ver diff (R13)', () {
    Future<void> open(WidgetTester tester, {bool git = true}) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _shotBox(
            child: RunContextCompareDialog(
              title: 'Comparar contexto · R3',
              git: null,
              before: RunContextSide(
                context: _before(),
                title: 'Ontem 16:20 · tentativa 0',
                hash: _before().hash,
              ),
              after: RunContextSide(
                context: _after(),
                title: 'Hoje 09:14 · tentativa 0',
                hash: _after().hash,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('só as diferenças, por grupo, e o que não mudou', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('3 diferenças'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('run-context-change-instrucoes-AGENTS.md')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('run-context-change-skills-flutter-dev')),
        findsOneWidget,
      );
      expect(find.text('saiu'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('run-context-compare-unchanged')),
        findsOneWidget,
      );
      // Without a git there is no "Ver diff".
      expect(find.text('Ver diff'), findsNothing);
      await _shot(
        tester,
        find.byKey(const ValueKey('run-context-compare')),
        '3-comparar',
      );
      await tester.tap(find.byKey(const ValueKey('run-context-compare-all')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('run-context-compare-all-list')),
        findsOneWidget,
      );
    });

    testWidgets('Trocar os lados', (tester) async {
      await open(tester);
      expect(find.text('a3f9c21 · 212 linhas'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('run-context-compare-swap')));
      await tester.pump();
      // AGENTS.md now goes from the new to the old: the old is "after".
      final row = find.byKey(
        const ValueKey('run-context-change-instrucoes-AGENTS.md'),
      );
      expect(
        find.descendant(of: row, matching: find.text('71c2e0a · 180 linhas')),
        findsOneWidget,
      );
      expect(find.text('flutter-dev'), findsOneWidget);
    });

    testWidgets('igual dos dois lados: nada mudou', (tester) async {
      await tester.pumpWidget(
        _app(
          RunContextCompareDialog(
            before: RunContextSide(context: _before(), title: 'a'),
            after: RunContextSide(context: _before(), title: 'b'),
          ),
        ),
      );
      expect(find.text('nada mudou'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('run-context-compare-same')),
        findsOneWidget,
      );
    });

    testWidgets('Ver diff: o texto do git, com as linhas coloridas', (
      tester,
    ) async {
      final change = diffRunContexts(_before(), _after()).changes.first;
      var opened = false;
      await tester.binding.setSurfaceSize(const Size(1000, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _shotBox(
            child: RunContextFileDiffDialog(
              change: change,
              when: 'ontem 16:20 → hoje 09:14',
              commit: Future.value(
                const RunContextBlobCommit('4e1d0b2', 'enxuga instruções'),
              ),
              onOpenEditor: () => opened = true,
              load: Future.value(
                const RunContextFileDiffText(
                  'diff --git a/b1 b/b2\n'
                  '@@ -38,9 +38,7 @@ ## Antes de commitar\n'
                  ' ## Antes de commitar\n'
                  '-- Rode `flutter analyze` antes de commitar.\n'
                  '-- Nada de `print`: use `debugPrint` ou o logger.\n'
                  ' - Rode `flutter test` só na pasta da mudança.\n',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('run-context-file-diff-text')),
        findsOneWidget,
      );
      expect(find.text('diff --git a/b1 b/b2'), findsNothing);
      expect(
        find.text('-- Rode `flutter analyze` antes de commitar.'),
        findsOneWidget,
      );
      // Mockup 4 (E2E B5): the commit, the counts, the command and the
      // ways out.
      await tester.pump();
      expect(
        find.byKey(const ValueKey('run-context-file-diff-commit')),
        findsOneWidget,
      );
      expect(find.text('commit 4e1d0b2'), findsOneWidget);
      expect(find.text('"enxuga instruções"'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('run-context-file-diff-counts')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('run-context-file-diff-footer')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('run-context-file-diff-editor')),
      );
      await tester.pump();
      expect(opened, isTrue);
      expect(
        find.byKey(const ValueKey('run-context-file-diff-copy')),
        findsOneWidget,
      );
      await _shot(
        tester,
        find.byKey(const ValueKey('run-context-file-diff')),
        '4-ver-diff',
      );
    });

    testWidgets('Ver diff sem blob: só o hash ficou registrado', (
      tester,
    ) async {
      final change = diffRunContexts(_before(), _after()).changes.first;
      await tester.pumpWidget(
        _app(
          RunContextFileDiffDialog(
            change: change,
            load: Future.value(
              const RunContextFileDiffHashOnly(RunContextDiffReasons.noBlob),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('run-context-file-diff-hash-only')),
        findsOneWidget,
      );
      expect(find.text(RunContextDiffReasons.noBlob), findsOneWidget);
    });
  });

  group('Tentativas com o contexto (R11)', () {
    // Yesterday passed of first with opus; today run 0 failed (lint) and
    // one corrigir with the same context.
    final runs = [
      _run(1, StepRunResult.passed, at: _yesterday, model: 'opus'),
      _run(2, StepRunResult.retried, reaction: 'corrigir', at: _today),
      _run(3, StepRunResult.failed, at: _today.add(const Duration(minutes: 9))),
    ];
    final records = {1: _saved(10, _before()), 2: _saved(11, _after())};

    test('stepContextEntries: anterior, mudou e igual', () {
      final entries = stepContextEntries(
        [
          [runs[0]],
          [runs[1], runs[2]],
        ],
        records,
        origins: {2: _saved(10, _before())},
      );
      expect(entries.map((e) => e.id), ['1-0', '2-0', '2-1']);
      expect(entries[0].previous, isNull);
      // Run 0 of today ran with yesterday's context: equal.
      expect(entries[1].record?.id, 10);
      expect(entries[1].changed, isFalse);
      // Attempt 1 answered with another context: changed.
      expect(entries[2].changed, isTrue);
      expect(entries[2].previous?.id, 10);
    });

    test('achado 3: a execução 0 guarda o próprio registro, não o da '
        'tentativa 1', () {
      // The first run fails; AGENTS.md changes; attempt 1 runs in a new
      // process. Its row is linked to that process, but run 0 keeps the
      // record it answered.
      final entries = stepContextEntries(
        [
          [runs[1], runs[2]],
        ],
        {2: _saved(11, _after())},
        origins: {2: _saved(10, _before())},
      );
      expect(entries.map((e) => e.record?.id), [10, 11]);
      expect(entries[1].changed, isTrue);
    });

    test('achado 2: só o HEAD e a prova mudaram: sem selo', () {
      RunContext withHead(String head, {required bool loaded}) => RunContext(
        at: _today,
        items: [
          RunContextItem(
            group: RunContextGroup.spec,
            key: _spec.key,
            label: _spec.label,
            path: _spec.path,
            sha256: _spec.sha256,
            attrs: {RunContextAttrs.head: head},
          ),
          _exec(RunExecKeys.model, 'opus', loaded: loaded),
        ],
      );
      final a = withHead('4e1d0b2', loaded: false);
      final b = withHead('9a8c7d6', loaded: true);
      expect(a.hash, b.hash);
      final entries = stepContextEntries(
        [
          [runs[1], runs[2]],
        ],
        {2: _saved(11, b)},
        origins: {2: _saved(10, a)},
      );
      expect(entries[1].changed, isFalse);
    });

    Future<void> pump(
      WidgetTester tester,
      List<StepRun> rows,
      Map<int, SavedRunContext> recs, {
      Map<int, SavedRunContext> origins = const {},
    }) async {
      await tester.binding.setSurfaceSize(const Size(720, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _shotBox(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: StepContextAttempts(specId: 1, step: 'R3', now: _now),
            ),
          ),
          overrides: [
            specStepRunsProvider(1).overrideWith((ref) => Stream.value(rows)),
            stepRunContextsProvider((1, 'R3')).overrideWith((ref) => recs),
            stepOriginContextsProvider((1, 'R3'))
                .overrideWith((ref) => origins),
          ],
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('execuções anteriores, selo, Comparar e as 2 marcadas', (
      tester,
    ) async {
      // Run 0 of today already had the new context; attempt 1 the same.
      await pump(tester, runs, records, origins: {2: _saved(11, _after())});
      expect(find.text('Hoje 09:14 · execução atual'), findsOneWidget);
      expect(find.text('Ontem 16:20 · execução anterior'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('step-context-changed-2-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('step-context-same-2-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('step-context-first-1-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('step-context-what-changed')),
        findsOneWidget,
      );
      await _shot(
        tester,
        find.byType(StepContextAttempts),
        '2-tentativas-contexto',
      );

      // "Comparar as 2 marcadas" waits for two.
      final both = find.byKey(const ValueKey('step-context-compare-marked'));
      expect(tester.widget<OutlinedButton>(both).onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('step-context-mark-2-0')));
      await tester.tap(find.byKey(const ValueKey('step-context-mark-1-0')));
      await tester.pump();
      expect(tester.widget<OutlinedButton>(both).onPressed, isNotNull);
      await tester.tap(both);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('run-context-compare')), findsOneWidget);
      expect(find.text('Ontem 16:20 · tentativa 0'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('run-context-compare-close')));
      await tester.pumpAndSettle();

      // The row's "Comparar" compares with the attempt before, named, with
      // the model and the outcome of each side (mockup 3, E2E B5).
      await tester.tap(find.byKey(const ValueKey('step-context-compare-2-0')));
      await tester.pumpAndSettle();
      expect(find.text('Ontem 16:20 · tentativa 0'), findsOneWidget);
      expect(find.text('Hoje 09:14 · tentativa 0'), findsOneWidget);
      Text textOf(String key) => tester.widget<Text>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Text),
        ),
      );
      expect(textOf('run-context-side-model-ANTES').data, 'opus');
      expect(textOf('run-context-side-model-DEPOIS').data, 'sonnet');
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('run-context-side-outcome-ANTES')),
            )
            .data,
        'passou',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('run-context-side-outcome-DEPOIS')),
            )
            .data,
        'reprovou',
      );
    });

    testWidgets('sem mudança: sem selo nem quadro', (tester) async {
      await pump(
        tester,
        runs,
        {1: _saved(10, _before()), 2: _saved(11, _before())},
        origins: {2: _saved(11, _before())},
      );
      expect(find.byType(RunContextChangedBadge), findsNothing);
      expect(
        find.byKey(const ValueKey('step-context-what-changed')),
        findsNothing,
      );
    });

    testWidgets('sem registro nem tentativa: nada', (tester) async {
      await pump(tester, [runs[0]], const {});
      expect(find.byKey(const ValueKey('step-context-attempts')), findsNothing);
    });

    testWidgets('sem registro, com tentativas: a lista, com "—"', (
      tester,
    ) async {
      await pump(tester, runs, const {});
      expect(
        find.byKey(const ValueKey('step-context-attempts')),
        findsOneWidget,
      );
      expect(find.byType(RunContextChangedBadge), findsNothing);
      expect(find.text('—'), findsWidgets);
    });
  });

  group('Antes de rodar (R14)', () {
    test('projectRunContext leva o que só a execução sabe', () {
      final last = RunContext(
        at: _yesterday,
        items: [
          _agents('a', 10),
          _exec(RunExecKeys.model, 'sonnet'),
          _exec(RunExecKeys.effectiveModel, 'sonnet', loaded: true),
          _exec(RunExecKeys.stepKind, 'ui'),
          const RunContextItem(
            group: RunContextGroup.additions,
            key: 'prompt da etapa',
            label: 'prompt da etapa',
            sha256: 'x',
          ),
          const RunContextItem(
            group: RunContextGroup.mcp,
            key: 'promptorium',
            label: 'promptorium',
            evidence: RunContextEvidence.loaded,
          ),
        ],
      );
      final now = RunContext(
        at: _today,
        items: [_agents('a', 10), _exec(RunExecKeys.model, 'sonnet')],
      );
      final projected = projectRunContext(now, last);
      expect(diffRunContexts(last, projected).isEmpty, isTrue);

      final changed = RunContext(
        at: _today,
        items: [_agents('b', 12), _exec(RunExecKeys.model, 'opus')],
      );
      final line = diffRunContexts(
        last,
        projectRunContext(changed, last),
      ).summaryLine();
      expect(line, contains('AGENTS.md'));
      expect(line, contains('sonnet → opus'));
    });

    test('achado 4: skill de plugin e servidor do init não "saem" quando '
        'o grupo agora tem outros itens', () {
      const folderSkill = RunContextItem(
        group: RunContextGroup.skills,
        key: 'flutter-dev',
        label: 'flutter-dev',
        sha256: '8c03',
        attrs: {RunContextAttrs.origin: 'projeto'},
      );
      const rules = RunContextItem(
        group: RunContextGroup.mcp,
        key: 'regras',
        label: 'regras por ferramenta',
        sha256: 'r1',
      );
      final last = RunContext(
        at: _yesterday,
        items: [
          folderSkill.copyWith(evidence: RunContextEvidence.loaded),
          const RunContextItem(
            group: RunContextGroup.skills,
            key: 'foo:bar',
            label: 'foo:bar',
            evidence: RunContextEvidence.loaded,
            attrs: {RunContextAttrs.origin: 'plugin'},
          ),
          rules,
          const RunContextItem(
            group: RunContextGroup.mcp,
            key: 'github',
            label: 'github',
            evidence: RunContextEvidence.loaded,
            attrs: {RunContextAttrs.state: 'connected'},
          ),
        ],
      );
      final now = RunContext(at: _today, items: const [folderSkill, rules]);
      expect(
        diffRunContexts(last, projectRunContext(now, last)).isEmpty,
        isTrue,
      );

      // A folder skill that really went away still shows.
      final gone = RunContext(at: _today, items: const [rules]);
      final line = diffRunContexts(
        last,
        projectRunContext(gone, last),
      ).summaryLine();
      expect(line, contains('flutter-dev'));
      expect(line, isNot(contains('foo:bar')));
      expect(line, isNot(contains('github')));
    });

    Future<void> pumpLine(WidgetTester tester, RunContextSinceLast? s) async {
      await tester.binding.setSurfaceSize(const Size(640, 200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _app(
          _shotBox(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: RunContextSinceLastLine(specId: 1, step: 'R3'),
            ),
          ),
          overrides: [
            runContextSinceLastProvider((1, 'R3')).overrideWith((ref) => s),
          ],
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a linha quando mudou, com Comparar', (tester) async {
      final last = _saved(11, _after());
      final now = RunContext(
        at: _now,
        items: [
          _agents('a3f9c21aaaa', 212, blob: 'b1'),
          _spec,
          _exec(RunExecKeys.model, 'opus'),
        ],
      );
      await pumpLine(
        tester,
        RunContextSinceLast(
          last: last,
          now: now,
          diff: diffRunContexts(last.context, now),
        ),
      );
      expect(
        find.byKey(const ValueKey('run-context-since-last')),
        findsOneWidget,
      );
      expect(find.textContaining('sonnet → opus'), findsOneWidget);
      await _shot(
        tester,
        find.byType(RunContextSinceLastLine),
        '5-refazer-o-que-mudou',
      );
      await tester.tap(
        find.byKey(const ValueKey('run-context-since-last-compare')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Agora'), findsOneWidget);
    });

    testWidgets('nada mudou ou sem registro: sem linha', (tester) async {
      final last = _saved(11, _after());
      await pumpLine(
        tester,
        RunContextSinceLast(
          last: last,
          now: _after(),
          diff: diffRunContexts(last.context, _after()),
        ),
      );
      expect(
        find.byKey(const ValueKey('run-context-since-last')),
        findsNothing,
      );
      await pumpLine(tester, null);
      expect(
        find.byKey(const ValueKey('run-context-since-last')),
        findsNothing,
      );
    });
  });
}
