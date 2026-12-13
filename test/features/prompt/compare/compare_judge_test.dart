import 'dart:convert';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/usage_poller.dart';
import 'package:promptorium/core/providers/agent_registry.dart';
import 'package:promptorium/core/providers/provider_availability.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/conversations_repo.dart';
import 'package:promptorium/features/judge/judge_models.dart';
import 'package:promptorium/features/judge/judge_service.dart';
import 'package:promptorium/features/judge/judge_suggest.dart';
import 'package:promptorium/features/prompt/compare/compare_controller.dart';
import 'package:promptorium/features/prompt/compare/compare_judge.dart';
import 'package:promptorium/features/prompt/compare/compare_run.dart';
import 'package:promptorium/features/prompt/conversation_manager.dart';
import 'package:promptorium/features/sessions/timeline.dart' show AppEventTypes;
import 'package:promptorium/features/sessions/session_manager.dart'
    show sessionIdGeneratorProvider;

import '../../../helpers/test_db.dart' show memoryDatabase;
import '../../judge/judge_test_helpers.dart';
import '../../sessions/session_test_utils.dart' show idSequence, settle;
import '../prompt_test_utils.dart';
import 'compare_controller_test.dart' show resultOf, toolLine;

/// SPEC-124 T2 · The judge in the Prompt's Comparar: "Pedir parecer",
/// Cancelar, the failure, the verdict in the `compare` event and
/// `followed`.
void main() {
  late AppDatabase db;
  late FakeAgentProvider provider;
  late FakeJudge judge;
  late List<bool> draws;
  late ProviderContainer c;
  late Workspace ws;

  ProviderContainer container() {
    final k = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionIdGeneratorProvider.overrideWithValue(idSequence()),
        agentProvidersProvider.overrideWithValue([provider]),
        usageRunnerProvider.overrideWithValue(() async => null),
        // Claude × Claude: the Codex would be the neutral judge (R13); here
        // it is not installed, so the "Juiz" row judges.
        providerAvailabilityProvider.overrideWith(
          (ref, id) async =>
              const ProviderAvailability(ProviderStatus.missing, 'ausente'),
        ),
        judgeRunnerProvider.overrideWithValue((run) => judge.call(run)),
        judgeRandomProvider.overrideWithValue(FixedRandom(draws)),
      ],
    );
    k.listen(compareControllerProvider, (_, _) {});
    k.listen(conversationManagerProvider, (_, _) {});
    return k;
  }

  CompareController ctl() => c.read(compareControllerProvider.notifier);
  ConversationsRepo repo() => c.read(conversationsRepoProvider);
  CompareView view(int id) => c.read(compareProvider(id))!;

  setUp(() async {
    db = memoryDatabase();
    provider = FakeAgentProvider();
    draws = [true];
    judge = FakeJudge(
      (run) => answerFor(
        run,
        letter: 'B',
        confidence: 'alta',
        marks: {'correcao': ('nao_atende', 'atende')},
        reason: 'O lado 2 cita só arquivos que existem.',
      ),
    );
    c = container();
    ws = await addWorkspace(db, '/work/repo');
    await c.read(appSettingsProvider.notifier).load();
  });

  tearDown(() async {
    await ctl().shutdown();
    c.dispose();
    await db.close();
  });

  /// A comparison whose two sides answered (or [stopB]: B interrupted).
  Future<int> compared({bool stopB = false, bool long = false}) async {
    final pad = long ? ' ${List.filled(420, 'detalhe').join(' ')}' : '';
    final conv = await repo().insert(
      workspaceId: ws.id,
      title: 'Frete por região',
      model: 'sonnet',
      claudeSessionId: 'orig',
    );
    await ctl().start(
      workspace: ws,
      conversationId: conv.id,
      prompt: 'Planeje a troca do frete pela Logix.',
      a: const CompareChoice(model: 'sonnet', mode: PromptMode.ask),
      b: const CompareChoice(model: 'opus', mode: PromptMode.ask),
    );
    final n = provider.runs.length;
    final a = provider.runs[n - 2], b = provider.runs[n - 1];
    a.emit(initLine(a.options.sessionId!));
    a.emit(toolLine('t1', 'Read'));
    a.emit(textLine('Crie o FreteGateway com Sonnet.$pad'));
    a.emit(resultOf(ms: 134000));
    b.emit(initLine(b.options.sessionId!));
    b.emit(textLine('Novo LogixClient com timeout.$pad', id: 'mb'));
    if (!stopB) b.emit(resultOf(ms: 94000));
    await settle();
    if (stopB) {
      await ctl().stop(conv.id, 'B');
      await settle();
    }
    await settle();
    return conv.id;
  }

  Future<Map<String, dynamic>> storedEvent(int id) async {
    final rows = await repo().events(id);
    final row = rows.lastWhere((r) => r.type == AppEventTypes.compare);
    return jsonDecode(row.json) as Map<String, dynamic>;
  }

  test('"Pedir parecer" reads both sides blind and keeps the verdict in the '
      'compare event, without choosing (R1, R4, R11, D1, D4)', () async {
    final id = await compared();
    expect(compareJudgeReadiness(view(id).run).gate, CompareJudgeGate.ready);
    final estimate = ctl().estimateVerdict(id)!;
    expect(estimate.tokens, greaterThan(0));

    final v = await ctl().requestVerdict(id);
    expect(v!.call, JudgeCall.b);
    expect(v.confidence, JudgeConfidence.high);
    expect(v.reason, 'O lado B cita só arquivos que existem.');
    // R13 (T4): the request went through prepareJudgeRequest.
    expect(judge.runs.single.request.providerId, 'claude');
    expect(judge.runs.single.request.ceilingTokens, 150000);
    // R4: the judge never saw the names of the sides.
    final material = judge.runs.single.prompt;
    expect(material, contains('Crie o FreteGateway'));
    expect(material, isNot(contains('Sonnet')));
    expect(material, contains('lib/a.dart'));
    // D1: nothing chosen; the comparison waits for the person.
    final run = view(id).run;
    expect(run.status, CompareStatus.open);
    expect(run.chosen, isNull);
    expect(run.verdict!.call, JudgeCall.b);
    expect(view(id).judging, isNull);
    // D4: in the event's JSON, no migration.
    final j = await storedEvent(id);
    expect((j['verdict'] as Map)['call'], 'B');
    expect((j['verdict'] as Map)['order'], 'AB');
  });

  test('only with both sides ready: an interrupted side blocks with the '
      'reason (R1)', () async {
    final id = await compared(stopB: true);
    final r = compareJudgeReadiness(view(id).run);
    expect(r.gate, CompareJudgeGate.blocked);
    expect(r.reason, 'O lado B foi interrompido.');
    await expectLater(
      ctl().requestVerdict(id),
      throwsA(
        isA<ConversationException>().having(
          (e) => e.message,
          'message',
          'O lado B foi interrompido.',
        ),
      ),
    );
    expect(judge.runs, isEmpty);
  });

  test('Cancelar at any time leaves no verdict (R14)', () async {
    final id = await compared();
    judge.gate = Completer<void>();
    final pending = ctl().requestVerdict(id);
    await settle();
    expect(view(id).judging, isNotNull);
    expect(view(id).judging!.tokens, greaterThan(0));
    ctl().cancelVerdict(id);
    expect(await pending, isNull);
    judge.gate!.complete();
    await settle();
    expect(view(id).judging, isNull);
    expect(view(id).run.verdict, isNull);
    expect(view(id).judgeError, isNull);
    expect((await storedEvent(id)).containsKey('verdict'), isFalse);
  });

  test('a failed reading says why and keeps nothing', () async {
    final id = await compared();
    judge = FakeJudge((run) => {'call': '1'});
    final v = await ctl().requestVerdict(id);
    expect(v, isNull);
    expect(view(id).judgeError, 'a resposta veio sem os critérios');
    expect(view(id).run.verdict, isNull);
    expect((await storedEvent(id)).containsKey('verdict'), isFalse);
    // "Tentar de novo" clears the error.
    judge = FakeJudge((run) => answerFor(run, letter: 'A'));
    expect(await ctl().requestVerdict(id), isNotNull);
    expect(view(id).judgeError, isNull);
  });

  test('"Pedir de novo" replaces the verdict and draws the order again '
      '(R11)', () async {
    draws = [true, false];
    c.dispose();
    c = container();
    await c.read(appSettingsProvider.notifier).load();
    final id = await compared();
    final first = await ctl().requestVerdict(id);
    expect(first!.order, JudgeOrder.ab);
    judge = FakeJudge(
      (run) => answerFor(run, letter: 'A', reason: 'Agora o lado 1.'),
    );
    final second = await ctl().requestVerdict(id);
    expect(second!.order, JudgeOrder.ba);
    expect(second.call, JudgeCall.a);
    final j = await storedEvent(id);
    expect((j['verdict'] as Map)['call'], 'A');
    expect((j['verdict'] as Map)['order'], 'BA');
  });

  test('choosing records whether it followed the verdict; the verdict '
      'comes back after reopening (R11)', () async {
    final id = await compared();
    await ctl().requestVerdict(id);
    await ctl().choose(id, 'A');
    final j = await storedEvent(id);
    expect(j['status'], 'chosen');
    final stored = JudgeVerdict.fromJson(j['verdict'])!;
    expect(stored.call, JudgeCall.b);
    expect(stored.followed, isFalse);
    expect(stored.criteria.map((r) => r.key), contains('correcao'));

    // Reopened: the event still carries the same verdict.
    c.dispose();
    c = container();
    final again = CompareRun.fromJson(
      await storedEvent(id),
      conversationId: id,
    )!;
    expect(again.verdict!.toJson(), stored.toJson());
  });

  test('following the verdict is recorded as followed', () async {
    final id = await compared();
    await ctl().requestVerdict(id);
    await ctl().choose(id, 'B');
    final stored = JudgeVerdict.fromJson((await storedEvent(id))['verdict']);
    expect(stored!.followed, isTrue);
  });

  test('an open comparison reopened keeps its verdict (R11)', () async {
    final id = await compared();
    final v = await ctl().requestVerdict(id);
    await ctl().shutdown();
    c.dispose();
    c = container();
    await ctl().restore(id);
    expect(view(id).run.verdict!.toJson(), v!.toJson());
  });

  test('an old event without verdict opens as before', () async {
    final id = await compared();
    final j = await storedEvent(id);
    expect(j.containsKey('verdict'), isFalse);
    final run = CompareRun.fromJson(j, conversationId: id)!;
    expect(run.verdict, isNull);
    expect(run.encode(), isNot(contains('verdict')));
    // A choice without a verdict stores no `followed`.
    await ctl().choose(id, 'A');
    expect((await storedEvent(id)).containsKey('verdict'), isFalse);
  });

  test('"sempre que sugerido" asks by itself only when the answers are '
      'long (R2, R3)', () async {
    await c
        .read(appSettingsProvider.notifier)
        .set(judgeAutoKey, JudgeAuto.suggested.key);
    // Short answers: no suggestion, nothing asked.
    final id = await compared();
    await settle();
    expect(judge.runs, isEmpty);
    expect(view(id).run.verdict, isNull);
    // Long answers: the judge is asked once, still without choosing (D1).
    final id2 = await compared(long: true);
    await settle();
    expect(judge.runs, hasLength(1));
    expect(view(id2).run.verdict!.call, JudgeCall.b);
    expect(view(id2).run.chosen, isNull);
    expect(
      promptJudgeHint(bothReady: true, wordsA: 401, wordsB: 401),
      JudgeHint.suggested,
    );
    expect(
      promptJudgeHint(bothReady: true, wordsA: 401, wordsB: 400),
      JudgeHint.none,
    );
  });
}
