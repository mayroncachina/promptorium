// Correções do E2E da SPEC-123 (os menores): a caixa lê as issues sem abrir
// o Quadro (M1).
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/activities/activities_state.dart'
    show activitiesProvider;
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/issues/issue_state_watcher.dart';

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
}
