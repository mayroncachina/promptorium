// Correções do E2E da SPEC-123 (os menores): a caixa lê as issues sem abrir
// o Quadro (M1); "Desde a sua última visita" segue a caixa (M2); o toast
// da aprovação não corta o texto (M7).
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/activities/activities_state.dart'
    show activitiesProvider;
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/issues/issue_state_watcher.dart';
import 'package:promptorium/features/home/widgets/needs_me_list.dart'
    show showNeedToast;
import 'package:promptorium/features/notifications/alert_target.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/features/resume/resume_state.dart'
    show withoutHiddenNeeds;
import 'package:promptorium/features/resume/resume_summary.dart';
import 'package:promptorium/features/resume/widgets/since_last_visit.dart'
    show sinceLastVisitItems;

import '../../helpers/test_db.dart';

class _Watcher extends IssueStateWatcher {
  _Watcher(super.ref);

  final watched = <int>[];

  @override
  Future<int> watch(int workspaceId) async {
    watched.add(workspaceId);
    return 0;
  }
}

void main() {
  test('M1: a caixa confere as issues de cada workspace ao abrir, sem o '
      'Quadro', () async {
    final tmp = Directory.systemTemp.createTempSync('promptorium-m1-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    _Watcher? watcher;
    final c = ProviderContainer(
      overrides: [
        databaseOverride(memoryDatabase()),
        activitiesProvider.overrideWith((ref) => const []),
        needWatchesIssuesProvider.overrideWithValue(true),
        issueStateWatcherProvider.overrideWith(
          (ref) => watcher = _Watcher(ref),
        ),
      ],
    );
    addTearDown(c.dispose);
    final ws = await c
        .read(workspacesRepoProvider)
        .add(path: tmp.path, name: 'calc');
    final other = await c
        .read(workspacesRepoProvider)
        .add(path: tmp.path, name: 'sem issue');
    final spec = await c
        .read(specsRepoProvider)
        .insert(
          workspaceId: ws.id,
          code: 'SPEC-013',
          title: 'Divisão',
          path: 'specs/SPEC-013.md',
          requirements: const [(id: 'R1', text: 'a')],
        );
    await c
        .read(specsRepoProvider)
        .update(spec.id, const SpecsCompanion(issueNumber: Value(26)));
    await c
        .read(specsRepoProvider)
        .insert(
          workspaceId: other.id,
          code: 'SPEC-001',
          title: 'Sem issue',
          path: 'specs/SPEC-001.md',
          requirements: const [(id: 'R1', text: 'a')],
        );
    c.listen(needsMeInputProvider, (_, _) {});
    for (var i = 0; i < 50 && (watcher?.watched.isEmpty ?? true); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.read(needsMeInputProvider);
    }
    expect(watcher!.watched, [ws.id]);
    // Again: once per workspace (the watcher keeps its own 10 min timer).
    c.invalidate(needsMeInputProvider);
    c.read(needsMeInputProvider);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(watcher!.watched, [ws.id]);
  });

  test(
    'M2: "Desde a sua última visita" respeita o filtro e os dispensados',
    () {
      ResumeItem r(String key, int ws, ResumeGroup g, {String? session}) =>
          ResumeItem(
            key: key,
            group: g,
            workspaceId: ws,
            tag: 'SPEC',
            title: key,
            line: 'aguardando review',
            action: ResumeAction.review,
            sessionId: session,
          );
      final niveis = r('req:review:s1', 1, ResumeGroup.waiting, session: 's1');
      final done = r('ev:spec:7', 2, ResumeGroup.finished);
      final need = NeedItem(
        key: 'review:s1',
        kind: NeedKind.review,
        workspaceId: 1,
        workspaceName: 'e2e118',
        ref: 'niveis',
        title: 'niveis',
        reason: 'aguardando review',
        since: DateTime(2026, 12, 13),
        target: const AlertTarget(workspaceId: 1, kind: AlertKind.review),
        sessionId: 's1',
      );
      // In the box, every workspace: both.
      expect(
        sinceLastVisitItems(waiting: [niveis], finished: [done], box: [need]),
        [niveis, done],
      );
      // Dismissed (out of the box): the waiting one leaves the band too.
      expect(
        sinceLastVisitItems(waiting: [niveis], finished: [done], box: const []),
        [done],
      );
      // "Só este workspace" on the workspace 2.
      expect(
        sinceLastVisitItems(
          waiting: [niveis],
          finished: [done],
          box: [need],
          workspaceId: 2,
        ),
        [done],
      );
    },
  );

  testWidgets('M7: o toast da aprovação mostra o texto e a nota inteiros', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    showNeedToast(
      ctx,
      'Aprovado',
      ' · git push origin HEAD na niveis. O agente continuou.',
      note: 'o item saiu da caixa, do menu e da bandeja',
    );
    await tester.pumpAndSettle();
    RenderParagraph para(String key) =>
        tester.renderObject(find.byKey(ValueKey(key)));
    expect(para('need-toast-text').didExceedMaxLines, isFalse);
    expect(para('need-toast-note').didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  test('re-E2E: "Enquanto você esteve fora" esconde o review dispensado', () {
    ResumeItem r(String key, String session) => ResumeItem(
      key: key,
      group: ResumeGroup.waiting,
      workspaceId: 1,
      tag: 'SPEC',
      title: key,
      line: 'aguardando review',
      action: ResumeAction.review,
      sessionId: session,
    );
    final niveis = r('req:review:s1', 's1');
    final other = r('req:review:s2', 's2');
    final dismissed = NeedItem(
      key: 'review:s1',
      kind: NeedKind.review,
      workspaceId: 1,
      workspaceName: 'e2e118',
      ref: 'niveis',
      title: 'niveis',
      reason: 'aguardando review',
      since: DateTime(2026, 12, 13),
      target: const AlertTarget(workspaceId: 1, kind: AlertKind.review),
      sessionId: 's1',
    );
    final s = ResumeSummary(waiting: [niveis, other]);
    expect(withoutHiddenNeeds(s, [dismissed]).waiting, [other]);
    // Nothing hidden (or the box not loaded yet): the card keeps all.
    expect(identical(withoutHiddenNeeds(s, const []), s), isTrue);
  });
}
