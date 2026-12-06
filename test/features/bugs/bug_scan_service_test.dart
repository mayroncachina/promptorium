import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_event.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_scan_schema.dart';
import 'package:promptorium/features/bugs/bug_scan_service.dart';
import 'package:promptorium/features/bugs/bug_store.dart';

import '../../helpers/test_db.dart';
import 'bug_test_helpers.dart';

void main() {
  late Directory tmp;
  late String root;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('bugs_');
    root = await bugRepo(tmp);
  });
  tearDown(() => tmp.delete(recursive: true));

  const two = [BugFocus.concurrency, BugFocus.nulls];

  test('padrão: um passe por foco e a conferência derruba uma suspeita '
      '(R4, R6)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(scope: BugScope.repository(), focuses: two),
    );
    final kinds = [for (final p in fake.passes) p.kind];
    expect(kinds, [BugPassKind.hunt, BugPassKind.hunt, BugPassKind.refute]);
    expect(fake.passes[0].focuses, [BugFocus.concurrency]);
    expect(fake.passes[1].focuses, [BugFocus.nulls]);
    expect(fake.passes[0].schema, same(bugHuntSchema));
    expect(fake.passes[2].schema, same(bugRefuteSchema));
    expect(fake.passes[0].instructions, contains('somente leitura'));
    expect(fake.passes[0].prompt, contains('lib/a.dart (40)'));
    expect(fake.passes[0].prompt, isNot(contains('b.g.dart')));
    expect(fake.passes[0].prompt, isNot(contains('secret/')));
    expect(scan.state, BugScanState.done);
    expect((scan.findings, scan.refuted), (1, 1));
    expect(scan.tokens, 3000);
    expect((scan.provider, scan.model), ('claude', 'opus'));
    expect(scan.headSha, isNotNull);
    final store = c.read(bugStoreProvider);
    final f = (await store.findings(scan.id!)).single;
    expect(f.focus, BugFocus.concurrency);
    expect(f.verification, 'Procurei chamadores; nenhum trata.');
    expect(f.state, BugFindingState.open);
    expect(f.snippet.split('\n'), hasLength(15));
    expect(f.snippetStart, 3);
    expect(f.snippet, contains('a linha 10'));
    expect(f.howToReproduce, ['Abra', 'Clique duas vezes']);
    expect(
      f.fingerprint,
      bugFingerprint(
        file: 'lib/a.dart',
        symbol: 'Repo.save',
        focus: BugFocus.concurrency,
        title: 'Bug de concorrencia',
      ),
    );
    final refuted = (await store.refuted(scan.id!)).single;
    expect(refuted.title, 'Bug de nulos');
    expect(refuted.refutedBecause, contains('chamador já trata'));
  });

  test('o mesmo bug visto por outro foco vira uma suspeita só, e o passe '
      'seguinte recebe as já apontadas (E2E da T6)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (p) => p.kind == BugPassKind.hunt
        ? hunt([
            if (p.focuses.single == BugFocus.concurrency)
              suspicion(
                BugFocus.concurrency,
                title: 'total_do_pedido ignora o último item do pedido',
                line: 14,
              )
            else ...[
              // The same bug, other words and focus: dropped.
              suspicion(
                BugFocus.nulls,
                title:
                    'total_do_pedido ignora o último item; pedido com '
                    '1 item custa 0',
                line: 15,
              ),
              // Same lines, another bug: kept.
              suspicion(
                BugFocus.nulls,
                title: 'Divisão por zero com lista vazia',
                line: 14,
              ),
            ],
          ])
        : refuteWhere(p, (_) => false);
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: two,
        prove: false,
      ),
    );
    expect(fake.passes[0].prompt, isNot(contains('Já apontadas')));
    expect(fake.passes[1].prompt, contains('## Já apontadas nos passes'));
    expect(
      fake.passes[1].prompt,
      contains('- lib/a.dart:14 · total_do_pedido ignora o último item do'),
    );
    expect(scan.findings, 2);
    final titles = [
      for (final f in await c.read(bugStoreProvider).findings(scan.id!))
        f.title,
    ];
    expect(
      titles,
      unorderedEquals([
        'total_do_pedido ignora o último item do pedido',
        'Divisão por zero com lista vazia',
      ]),
    );
  });

  test('rápida: um passe só com todos os focos, sem conferência', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: two,
        depth: BugScanDepth.quick,
      ),
    );
    expect(fake.passes, hasLength(1));
    expect(fake.passes.single.focuses, two);
    expect(fake.passes.single.prompt, contains('um passe só, com todos'));
    expect(scan.findings, 2);
    final found = await c.read(bugStoreProvider).findings(scan.id!);
    expect(found.every((f) => f.verification == null), isTrue);
  });

  test('teto: para entre as conferências, guarda o conferido e deixa o '
      'resto como não conferido (R8)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (p) => p.kind == BugPassKind.hunt
        ? hunt([
            for (var i = 0; i < 7; i++)
              suspicion(BugFocus.logic, title: 'Bug $i', line: i + 1),
          ])
        : refuteWhere(p, (_) => false);
    fake.tokens = (p) => p.kind == BugPassKind.hunt ? 1000 : 1500;
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: [BugFocus.logic],
        tokenCap: 2400,
        prove: false,
      ),
    );
    expect(fake.passes, hasLength(2));
    expect(scan.state, BugScanState.capped);
    expect(scan.findings, 6);
    final store = c.read(driftBugStoreProvider);
    final rest = await store.suspicions(scan.id!);
    expect(rest.single.title, 'Bug 6');
    expect(rest.single.verified, isFalse);
    expect(rest.single.refuted, isFalse);
    expect((await store.unverified(scan.id!)).single.title, 'Bug 6');
  });

  test('teto no meio do passe: os tokens ao vivo cancelam o passe', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.gates[0] = Completer<void>();
    final api = c.read(bugScanApiProvider);
    final id = await api.start(
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: two,
        tokenCap: 5000,
      ),
    );
    await fake.started.putIfAbsent(0, Completer.new).future;
    fake.passes.single.onTokens!(6000);
    await api.progress(id).drain<void>();
    final scan = (await c.read(bugStoreProvider).scan(id))!;
    expect(scan.state, BugScanState.capped);
    expect(scan.tokens, 6000);
    expect(fake.passes, hasLength(1));
  });

  test('Parar: guarda o que já foi conferido (R9)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (p) => p.kind == BugPassKind.hunt
        ? hunt([
            for (var i = 0; i < 7; i++)
              suspicion(BugFocus.logic, title: 'Bug $i', line: i + 1),
          ])
        : refuteWhere(p, (_) => false);
    fake.gates[2] = Completer<void>();
    final api = c.read(bugScanApiProvider);
    final id = await api.start(
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: [BugFocus.logic],
      ),
    );
    expect(api.runningScan(ws), id);
    final seen = <BugScanProgress>[];
    final sub = api.progress(id).listen(seen.add);
    await fake.started.putIfAbsent(2, Completer.new).future;
    await api.stop(id);
    await api.progress(id).drain<void>();
    await sub.cancel();
    final scan = (await c.read(bugStoreProvider).scan(id))!;
    expect(scan.state, BugScanState.stopped);
    expect(scan.findings, 6);
    expect(api.runningScan(ws), isNull);
    expect(seen.map((p) => p.stage), contains(BugScanStage.verify));
    expect(seen.last.state, BugScanState.stopped);
    expect(seen.any((p) => p.activity.isNotEmpty), isTrue);
    expect(seen.last.suspicions.where((s) => s.verified), hasLength(6));
  });

  test(
    'app fechado no meio: a varredura rodando fica interrompida (R9)',
    () async {
      final db = memoryDatabase();
      addTearDown(db.close);
      final wsId = await db
          .into(db.workspaces)
          .insert(WorkspacesCompanion.insert(path: root, name: 'repo'));
      final first = DriftBugStore(db);
      await first.ready;
      final id = await first.createScan(
        wsId,
        const BugScanRequest(scope: BugScope.repository(), focuses: two),
      );
      expect((await first.scan(id))!.state, BugScanState.running);
      // Next start of the app.
      final second = DriftBugStore(db);
      await second.ready;
      final scan = (await second.scan(id))!;
      expect(scan.state, BugScanState.interrupted);
      expect(scan.finishedAt, isNotNull);
    },
  );

  test('descartes: o que está no yml não volta (R20)', () async {
    final fp = bugFingerprint(
      file: 'lib/a.dart',
      symbol: 'Repo.save',
      focus: BugFocus.concurrency,
      title: 'Bug de concorrencia',
    );
    final (c, _, ws) = await bugContainer(
      root,
      dismissals: FakeDismissals({fp}),
    );
    addTearDown(c.dispose);
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: two,
        depth: BugScanDepth.quick,
      ),
    );
    final found = await c.read(bugStoreProvider).findings(scan.id!);
    expect(found.map((f) => f.focus), [BugFocus.nulls]);
  });

  test(
    'sem T4 (UnimplementedError), os descartes contam como vazios',
    () async {
      final (c, _, ws) = await bugContainer(root);
      addTearDown(c.dispose);
      final scan = await runScan(
        c,
        ws,
        const BugScanRequest(
          scope: BugScope.repository(),
          focuses: two,
          depth: BugScanDepth.quick,
        ),
      );
      expect(scan.findings, 2);
    },
  );

  test('mesmo bug na varredura seguinte (R13)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    const req = BugScanRequest(
      scope: BugScope.folder('lib'),
      focuses: [BugFocus.logic],
      depth: BugScanDepth.quick,
    );
    fake.answer = (_) => hunt([
      suspicion(BugFocus.logic, title: 'Com issue'),
      suspicion(BugFocus.logic, title: 'Some depois', line: 20),
      suspicion(BugFocus.logic, title: 'Descartado', line: 30),
    ]);
    final first = await runScan(c, ws, req);
    final store = c.read(bugStoreProvider);
    final old = await store.findings(first.id!);
    await store.updateFinding(
      old[0].copyWith(issue: 455, state: BugFindingState.withIssue),
    );
    await store.updateFinding(
      old[2].copyWith(
        state: BugFindingState.dismissed,
        dismissReason: BugDismissReason.notWorth,
      ),
    );
    fake.answer = (_) => hunt([
      suspicion(BugFocus.logic, title: 'Com issue', line: 12),
      suspicion(BugFocus.logic, title: 'Descartado', line: 30),
      suspicion(BugFocus.logic, title: 'Novo', line: 5),
    ]);
    final second = await runScan(c, ws, req);
    final now = {for (final f in await store.findings(second.id!)) f.title: f};
    expect(now.keys.toSet(), {'Com issue', 'Novo', 'Some depois'});
    expect(now['Com issue']!.issue, 455);
    expect(now['Com issue']!.state, BugFindingState.withIssue);
    expect(now['Com issue']!.startLine, 12);
    expect(now['Novo']!.state, BugFindingState.open);
    expect(now['Some depois']!.state, BugFindingState.notFoundAgain);
    expect(second.findings, 2);
    expect((await store.withIssue(ws.id)).map((f) => f.scanId), [second.id]);
  });

  test('E2E da T6: varredura com menos focos não marca "não encontrado de '
      'novo" o que é de um foco que ela não procurou', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (_) => hunt([
      suspicion(BugFocus.logic, title: 'Off-by-one', line: 5),
      suspicion(BugFocus.nulls, title: 'Lista vazia', line: 20),
    ]);
    await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.folder('lib'),
        focuses: [BugFocus.logic, BugFocus.nulls],
        depth: BugScanDepth.quick,
      ),
    );
    fake.answer = (_) => hunt([]);
    final second = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.folder('lib'),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
      ),
    );
    final now = {
      for (final f in await c.read(bugStoreProvider).findings(second.id!))
        f.title: f.state,
    };
    expect(now, {
      'Off-by-one': BugFindingState.notFoundAgain,
      'Lista vazia': BugFindingState.open,
    });
  });

  test('E2E da T6: o mesmo bug com outro título na varredura seguinte '
      'herda a impressão digital (issue e descarte seguem, R13)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    const req = BugScanRequest(
      scope: BugScope.folder('lib'),
      focuses: [BugFocus.resources, BugFocus.logic],
      depth: BugScanDepth.quick,
    );
    fake.answer = (_) => hunt([
      suspicion(
        BugFocus.resources,
        title:
            'importar_planilha não fecha o arquivo quando a planilha '
            'está vazia',
        symbol: 'importar_planilha',
        line: 28,
      ),
      suspicion(
        BugFocus.logic,
        title: 'total_do_pedido ignora o último item do pedido',
        symbol: 'total_do_pedido',
        line: 14,
      ),
    ]);
    final first = await runScan(c, ws, req);
    final store = c.read(bugStoreProvider);
    final old = {for (final f in await store.findings(first.id!)) f.title: f};
    await store.updateFinding(
      old.values.first.copyWith(
        state: BugFindingState.dismissed,
        dismissReason: BugDismissReason.issueCancelled,
      ),
    );
    await store.updateFinding(
      old.values.last.copyWith(issue: 21, state: BugFindingState.withIssue),
    );
    fake.answer = (_) => hunt([
      suspicion(
        BugFocus.resources,
        title:
            'importar_planilha deixa o arquivo aberto quando a planilha '
            'está vazia',
        symbol: 'importar_planilha',
        line: 29,
      ),
      suspicion(
        BugFocus.nulls,
        title:
            'total_do_pedido ignora o último item; pedido com 1 item '
            'custa 0',
        symbol: 'total_do_pedido',
        line: 15,
      ),
      // Same function, another bug: a new fingerprint.
      suspicion(
        BugFocus.logic,
        title: 'Desconto aplicado duas vezes',
        symbol: 'total_do_pedido',
        line: 16,
      ),
    ]);
    final second = await runScan(c, ws, req);
    final now = {for (final f in await store.findings(second.id!)) f.title: f};
    expect(now.keys.toSet(), {
      'total_do_pedido ignora o último item; pedido com 1 item custa 0',
      'Desconto aplicado duas vezes',
    });
    final same =
        now['total_do_pedido ignora o último item; pedido com 1 item custa 0']!;
    expect(same.fingerprint, old.values.last.fingerprint);
    expect(same.issue, 21);
    expect(same.state, BugFindingState.withIssue);
    expect(
      now['Desconto aplicado duas vezes']!.fingerprint,
      isNot(old.values.last.fingerprint),
    );
  });

  test(
    'E2E da T6: entre títulos parecidos, ganha o achado com issue',
    () async {
      final (c, fake, ws) = await bugContainer(root);
      addTearDown(c.dispose);
      const req = BugScanRequest(
        scope: BugScope.folder('lib'),
        focuses: [BugFocus.security],
        depth: BugScanDepth.quick,
      );
      Map<String, Object?> log(String title) => suspicion(
        BugFocus.security,
        title: title,
        symbol: 'Checkout.pagar',
        line: 21,
      );
      fake.answer = (_) =>
          hunt([log('Token do gateway gravado em log a cada cobrança')]);
      final first = await runScan(c, ws, req);
      final store = c.read(bugStoreProvider);
      final withIssue = (await store.findings(first.id!)).single;
      await store.updateFinding(
        withIssue.copyWith(issue: 23, state: BugFindingState.resolved),
      );
      // A later scan wrote it another way and (before the fix) got a new
      // fingerprint, still open.
      final w = withIssue;
      await c
          .read(driftBugStoreProvider)
          .insertFinding(
            BugFinding(
              scanId: w.scanId,
              fingerprint: 'outra',
              title: 'O token do gateway vai para o log a cada cobrança',
              focus: w.focus,
              file: w.file,
              symbol: w.symbol,
              startLine: w.startLine,
              endLine: w.endLine,
              snippet: w.snippet,
              snippetStart: w.snippetStart,
              whatHappens: w.whatHappens,
              howToReproduce: w.howToReproduce,
              severity: w.severity,
              confidence: w.confidence,
              foundAt: w.foundAt,
            ),
            ws.id,
          );
      fake.answer = (_) =>
          hunt([log('Token do gateway vai para o log a cada cobrança')]);
      final third = await runScan(c, ws, req);
      final now = (await store.findings(third.id!)).firstWhere(
        (f) =>
            f.issue == 23 ||
            f.fingerprint == 'outra' && f.state == BugFindingState.open,
      );
      expect(now.fingerprint, withIssue.fingerprint);
      expect(now.issue, 23);
    },
  );

  test('outro escopo não marca "não encontrado de novo"', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (_) => hunt([suspicion(BugFocus.logic, title: 'A')]);
    await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.folder('lib'),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
      ),
    );
    fake.answer = (_) => hunt([]);
    final other = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
      ),
    );
    expect(await c.read(bugStoreProvider).findings(other.id!), isEmpty);
  });

  test('provar (T2): o grave ganha o teste; sem T2, segue sem', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (_) => hunt([
      suspicion(BugFocus.logic, title: 'Grave'),
      suspicion(BugFocus.logic, title: 'Leve', severity: 'baixo', line: 3),
    ]);
    // Without T2 the provider throws UnimplementedError: nothing breaks.
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
      ),
    );
    expect(scan.state, BugScanState.done);
    expect(
      (await c.read(bugStoreProvider).findings(scan.id!))
          .every((f) => f.proof == null),
      isTrue,
    );
  });

  test('escopo sem arquivos termina sem passes', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(scope: BugScope.folder('nada'), focuses: two),
    );
    expect(fake.passes, isEmpty);
    expect(scan.state, BugScanState.done);
    expect(scan.error, 'Nenhum arquivo no escopo.');
  });

  test('falha do provedor fecha a varredura como falhou', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (_) => throw StateError('caiu');
    final scan = await runScan(
      c,
      ws,
      const BugScanRequest(scope: BugScope.repository(), focuses: two),
    );
    expect(scan.state, BugScanState.failed);
    expect(scan.error, contains('caiu'));
  });

  test(
    'estimativa: arquivos e linhas do escopo, tokens e duração (R8)',
    () async {
      final (c, _, ws) = await bugContainer(root);
      addTearDown(c.dispose);
      final e = await c
          .read(bugScanApiProvider)
          .estimate(
            ws,
            const BugScanRequest(scope: BugScope.folder('lib'), focuses: two),
          );
      expect((e.files, e.lines), (2, 43));
      expect(e.tokens, 2 * (43 * 10 + 6000) + 2 * 3 * 4000);
      expect(e.duration, Duration(seconds: (e.tokens / 500).ceil()));
      expect(e.usageAfter, isNull);
    },
  );

  test('E2E da T6: com "Provar com teste" a barra reserva um quarto para '
      'a prova (não fica em 97% enquanto os testes rodam)', () {
    const scope = BugScope.repository();
    final proving = bugStageShares(
      const BugScanRequest(scope: scope, focuses: two),
    );
    expect(proving.proveStart, .75);
    expect(proving.verifyStart + proving.verify, closeTo(.75, 1e-9));
    expect(.05 + proving.hunt, closeTo(proving.verifyStart, 1e-9));
    final noProof = bugStageShares(
      const BugScanRequest(scope: scope, focuses: two, prove: false),
    );
    expect(noProof.hunt, closeTo(.6, 1e-9));
    expect(noProof.verifyStart, closeTo(.65, 1e-9));
    expect(noProof.proveStart, .95);
    final scheduled = bugStageShares(
      const BugScanRequest(
        scope: scope,
        focuses: two,
        depth: BugScanDepth.quick,
        scheduled: true,
      ),
    );
    expect(scheduled.verify, 0);
    expect(scheduled.proveStart, .95);
  });

  test('a atividade sai dos eventos da execução', () {
    final e = ClaudeEvent.fromJson({
      'type': 'assistant',
      'message': {
        'id': 'm1',
        'content': [
          {
            'type': 'tool_use',
            'id': 't1',
            'name': 'Read',
            'input': {'file_path': '$root/lib/a.dart'},
          },
          {
            'type': 'tool_use',
            'id': 't2',
            'name': 'Grep',
            'input': {'pattern': 'save('},
          },
          {'type': 'thinking', 'thinking': 'O await vem antes da trava.'},
          {
            'type': 'tool_use',
            'id': 't3',
            'name': 'StructuredOutput',
            'input': {'suspicions': <Object>[]},
          },
        ],
        'usage': {
          'input_tokens': 10,
          'output_tokens': 5,
          'cache_read_input_tokens': 100,
        },
      },
    });
    expect(bugActivityOf(e, root), [
      'Lê lib/a.dart',
      'Busca "save("',
      'Pensa: O await vem antes da trava.',
      'Escreve o resultado',
    ]);
    expect(bugTokensOf(e), 115);
  });

  test('E2E da T6: a agendada não toca o sino daqui (o agendador já toca, '
      'R21)', () async {
    final (c, fake, ws) = await bugContainer(root);
    addTearDown(c.dispose);
    fake.answer = (_) => hunt([suspicion(BugFocus.logic, severity: 'critico')]);
    const quick = BugScanRequest(
      scope: BugScope.repository(),
      focuses: [BugFocus.logic],
      depth: BugScanDepth.quick,
    );
    await runScan(
      c,
      ws,
      const BugScanRequest(
        scope: BugScope.repository(),
        focuses: [BugFocus.logic],
        depth: BugScanDepth.quick,
        scheduled: true,
      ),
    );
    expect(await c.read(notificationsRepoProvider).recent(), isEmpty);
    await runScan(c, ws, quick);
    expect(await c.read(notificationsRepoProvider).recent(), hasLength(1));
  });

  test('notificação: texto do sino', () {
    final t = bugScanNotice(
      state: BugScanState.done,
      findings: 7,
      refuted: 4,
      scope: const BugScope.folder('lib/features/issues/'),
    );
    expect(t.title, 'Varredura de bugs concluída');
    expect(
      t.body,
      'lib/features/issues/ · 7 achados, 4 suspeitas derrubadas na '
      'conferência',
    );
  });
}
