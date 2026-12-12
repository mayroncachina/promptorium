import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/board/board_screen.dart' show GateStopBox;
import 'package:promptorium/features/board/gate_policy.dart';
import 'package:promptorium/features/board/step_gate.dart';
import 'package:promptorium/features/board/widgets/step_attempts_list.dart';
import 'package:promptorium/ui/theme/app_theme.dart';

var _id = 0;
final _t0 = DateTime(2026, 12, 9, 22, 41);

StepRun _row(
  StepRunResult result, {
  String step = 'R3',
  String? reaction,
  String? check,
  String? fingerprint,
  int? tokens,
  String model = 'opus',
  int minute = 0,
  bool ended = true,
}) => StepRun(
  id: ++_id,
  specId: 1,
  step: step,
  model: model,
  result: result,
  provider: 'claude',
  reaction: reaction,
  gateCheck: check,
  fingerprint: fingerprint,
  attemptTokens: tokens,
  createdAt: _t0.add(Duration(minutes: minute)),
  endedAt: ended && reaction != null
      ? _t0.add(Duration(minutes: minute + 5))
      : null,
);

void main() {
  // The canvas: rerodar (same failure), corrigir (same), refazer, passou.
  final canvas = [
    _row(
      StepRunResult.rerun,
      reaction: 'rerodar',
      check: 'testes',
      fingerprint: 'f1',
      tokens: 0,
    ),
    _row(
      StepRunResult.retried,
      reaction: 'corrigir',
      check: 'testes',
      fingerprint: 'f1',
      tokens: 38000,
      minute: 6,
    ),
    _row(
      StepRunResult.redone,
      reaction: 'refazer',
      check: 'testes',
      fingerprint: 'f1',
      tokens: 114000,
      minute: 7,
    ),
    _row(StepRunResult.redone, minute: 7),
    _row(StepRunResult.passed, minute: 21),
  ];

  test('lastStepExecution: the attempts of the last execution, closed or '
      'open, of the step only', () {
    final older = [
      _row(StepRunResult.retried, reaction: 'corrigir', check: 'lint'),
      _row(StepRunResult.passed),
    ];
    final other = _row(StepRunResult.failed, step: 'R4');
    expect(lastStepExecution([...older, ...canvas, other], 'R3'), canvas);
    final open = _row(
      StepRunResult.retried,
      reaction: 'corrigir',
      check: 'testes',
      ended: false,
    );
    expect(lastStepExecution([...canvas, open], 'R3'), [open]);
    expect(lastStepExecution([_row(StepRunResult.passed)], 'R3'), [
      isA<StepRun>(),
    ]);
  });

  test('attemptOutcome: igual / outra falha / passou / seguiu / parou', () {
    final attempts = canvas.where((r) => r.reaction != null).toList();
    expect(
      [for (var i = 0; i < 3; i++) attemptOutcome(attempts, i, canvas.last)],
      ['igual', 'igual', 'passou'],
    );
    final waived = _row(StepRunResult.waived);
    expect(attemptOutcome(attempts, 2, waived), 'seguiu');
    expect(attemptOutcome(attempts, 2, _row(StepRunResult.failed)), 'parou');
    final changed = [
      attempts[0],
      _row(StepRunResult.retried, reaction: 'corrigir', fingerprint: 'f2'),
    ];
    expect(attemptOutcome(changed, 0, null), 'outra falha');
  });

  test('gateAttemptsOf feeds the summary of the stopped step (R13)', () {
    final report = GateReport(
      at: _t0,
      checks: const [GateCheck(name: 'testes', ok: false, output: 'x')],
    );
    final attempts = gateAttemptsOf(canvas);
    expect(attempts.map((a) => a.reaction), [
      GateReaction.rerun,
      GateReaction.fix,
      GateReaction.redo,
    ]);
    expect(
      gateTrailSummary(attempts, report, sameFailure: true),
      'rerodou 1×, corrigiu 1×, refez 1×; a falha de `testes` não mudou',
    );
  });

  testWidgets('StepAttemptsList: execução, cada tentativa, total', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(700, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: StepAttemptsList(
            rows: canvas,
            trailing: (a, n) => n == 0 ? null : Text('x${a.id}'),
          ),
        ),
      ),
    );
    expect(find.text('TENTATIVAS · 3'), findsOneWidget);
    expect(find.text('total 152 mil tokens · 12m 00s'), findsOneWidget);
    final zero = find.byKey(const ValueKey('step-attempt-0'));
    expect(
      find.descendant(of: zero, matching: find.text('execução')),
      findsOneWidget,
    );
    final first = find.byKey(const ValueKey('step-attempt-1'));
    expect(
      find.descendant(of: first, matching: find.text('sem agente')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: first, matching: find.text('igual')),
      findsOneWidget,
    );
    final third = find.byKey(const ValueKey('step-attempt-3'));
    expect(
      find.descendant(of: third, matching: find.text('114 mil')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: third, matching: find.text('passou')),
      findsOneWidget,
    );
    // SPEC-121 adds its cell here.
    expect(find.text('x${canvas[1].id}'), findsOneWidget);
  });

  testWidgets('StepAttemptsList: escalar keeps the model that failed and '
      'shows where it went', (tester) async {
    await tester.binding.setSurfaceSize(const Size(700, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: StepAttemptsList(
            rows: [
              _row(
                StepRunResult.escalated,
                reaction: 'escalar',
                check: 'testes',
                fingerprint: 'f1',
                tokens: 90000,
                model: 'sonnet',
              ),
              _row(StepRunResult.passed, model: 'opus', minute: 9),
            ],
          ),
        ),
      ),
    );
    final zero = find.byKey(const ValueKey('step-attempt-0'));
    expect(
      find.descendant(of: zero, matching: find.text('sonnet')),
      findsOneWidget,
    );
    final first = find.byKey(const ValueKey('step-attempt-1'));
    expect(
      find.descendant(of: first, matching: find.text('sonnet → opus')),
      findsOneWidget,
    );
  });

  testWidgets('SPEC-118 E2E: the tokens are never cut ("148 m…") in a '
      'narrow wide table', (tester) async {
    await tester.binding.setSurfaceSize(const Size(480, 500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: StepAttemptsList(
            rows: [
              _row(
                StepRunResult.retried,
                reaction: 'corrigir',
                check: 'testes',
                fingerprint: 'f1',
                tokens: 148000,
                model: 'claude-haiku-4-5',
              ),
              _row(StepRunResult.passed, minute: 9),
            ],
            trailing: (a, n) => const Text('Contexto'),
          ),
        ),
      ),
    );
    final tokens = tester.renderObject<RenderParagraph>(find.text('148 mil'));
    expect(tokens.didExceedMaxLines, isFalse);
  });

  testWidgets('StepAttemptsList: nada sem tentativas', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StepAttemptsList(rows: [_row(StepRunResult.passed)]),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('step-attempts')), findsNothing);
  });

  group('stopped step: the real reason (R13)', () {
    final failed = GateReport(
      at: _t0,
      checks: const [GateCheck(name: 'testes', ok: false, output: 'x')],
    );
    final fix = [
      _row(
        StepRunResult.retried,
        reaction: 'corrigir',
        check: 'testes',
        fingerprint: 'f1',
        tokens: 101000,
      ),
      _row(StepRunResult.failed, minute: 6),
    ];

    Future<String> summaryOf(WidgetTester tester, GateReport report) async {
      await tester.binding.setSurfaceSize(const Size(700, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stepAttemptRunsProvider.overrideWith(
              (ref, key) => Stream.value(fix),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: StoppedStepSummary(specId: 1, step: 'R3', report: report),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester
          .widget<Text>(find.byKey(const ValueKey('stopped-step-summary-R3')))
          .textSpan!
          .toPlainText();
    }

    test('GateStop survives the report\'s JSON', () {
      final stops = [
        const GateStop(GateStopKind.ladder),
        const GateStop(GateStopKind.cap, spent: 101000, cap: 1000),
        GateStop(
          GateStopKind.quota,
          percent: 91,
          limit: 90,
          resetsAt: DateTime.utc(2026, 12, 10, 4, 12),
        ),
        const GateStop(GateStopKind.top, detail: 'Opus é o topo da escada'),
        const GateStop(GateStopKind.manual),
      ];
      for (final stop in stops) {
        final back = GateReport.decode(failed.withStop(stop).encode())!;
        expect(back.stop, stop);
        expect(back.summary, 'testes');
      }
      expect(GateReport.decode(failed.encode())!.stop, isNull);
    });

    testWidgets('the cap: not "a escada chegou em parar"', (tester) async {
      final text = await summaryOf(
        tester,
        failed.withStop(
          const GateStop(GateStopKind.cap, spent: 101000, cap: 1000),
        ),
      );
      expect(text, startsWith('R3 · Teto da etapa: 101 mil de 1 mil tokens'));
      expect(text, contains('Nenhuma tentativa nova começou.'));
      expect(text, contains('Corrigiu 1×'));
      expect(text, isNot(contains('chegou em "parar"')));
    });

    testWidgets('the quota', (tester) async {
      final text = await summaryOf(
        tester,
        failed.withStop(
          const GateStop(GateStopKind.quota, percent: 91, limit: 90),
        ),
      );
      expect(
        text,
        startsWith(
          'R3 · Cota: janela de 5 h em 91% (limite 90%). O app não tentou '
          'de novo.',
        ),
      );
    });

    testWidgets('the ladder, and a report kept before the reason', (
      tester,
    ) async {
      expect(
        await summaryOf(
          tester,
          failed.withStop(const GateStop(GateStopKind.ladder)),
        ),
        startsWith('R3 · A escada chegou em "parar". Corrigiu 1×'),
      );
      expect(
        await summaryOf(tester, failed),
        startsWith('R3 · Aguarda você. Corrigiu 1×'),
      );
    });

    testWidgets('the card says the reason too (mockup 6)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: GateStopBox(
              step: 'R4',
              report: failed.withStop(
                const GateStop(GateStopKind.cap, spent: 412000, cap: 400000),
              ),
            ),
          ),
        ),
      );
      final text = tester
          .widget<Text>(find.byType(Text))
          .textSpan!
          .toPlainText();
      expect(
        text,
        'R4 · Teto da etapa: 412 mil de 400 mil tokens nas tentativas. '
        'Nenhuma tentativa nova começou.',
      );
    });
  });
}
