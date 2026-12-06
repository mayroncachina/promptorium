import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promptorium/core/providers/structured_run.dart'
    show StructuredCancelled;
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_scan_service.dart';

import '../../core/git/git_test_utils.dart';
import '../../helpers/test_db.dart';

/// Provedor falso dos passes: grava cada passe e responde [answer]. Com
/// [gate], espera o gate (ou o cancelamento do passe) antes de responder.
class FakeBugRunner {
  final passes = <BugPass>[];
  Object? Function(BugPass pass)? answer;
  int Function(BugPass pass) tokens = (_) => 1000;

  /// Gate por índice de passe.
  final gates = <int, Completer<void>>{};

  /// Avisa quando o passe de índice N começa.
  final started = <int, Completer<void>>{};

  Future<BugPassOutput> call(BugPass pass) async {
    final i = passes.length;
    passes.add(pass);
    started.putIfAbsent(i, Completer.new).complete();
    if (gates[i] case final g?) {
      var cancelled = false;
      await Future.any([
        g.future,
        if (pass.cancelled != null)
          pass.cancelled!.then((_) => cancelled = true),
      ]);
      if (cancelled) throw const StructuredCancelled();
    }
    return (
      data: (answer ?? defaultAnswer)(pass),
      provider: 'claude',
      model: 'opus',
      tokens: tokens(pass),
    );
  }

  /// Uma suspeita por foco do passe de caça (em lib/a.dart) e, na
  /// conferência, derruba a suspeita de "nulos".
  static Object? defaultAnswer(BugPass pass) => pass.kind == BugPassKind.hunt
      ? hunt([for (final f in pass.focuses) suspicion(f)])
      : refuteWhere(pass, (title) => title.contains('nulos'));
}

Map<String, Object?> suspicion(
  BugFocus f, {
  String? title,
  String file = 'lib/a.dart',
  String symbol = 'Repo.save',
  int line = 10,
  String severity = 'alto',
  String confidence = 'alta',
}) => {
  'title': title ?? 'Bug de ${f.key}',
  'focus': f.key,
  'file': file,
  'symbol': symbol,
  'startLine': line,
  'endLine': line + 1,
  'whatHappens': 'Quebra quando ${f.label}.',
  'howToReproduce': ['Abra', 'Clique duas vezes'],
  'severity': severity,
  'confidence': confidence,
  'suggestedFix': '--- a/$file\n+++ b/$file\n@@ -1 +1 @@\n-x\n+y',
};

Map<String, Object?> hunt(List<Map<String, Object?>> items) => {
  'suspicions': items,
  'filesRead': ['lib/a.dart'],
};

/// Verdicts for a refuting pass: knocks down the titles matching [down].
Map<String, Object?> refuteWhere(BugPass pass, bool Function(String) down) {
  final titles = RegExp(
    r'^## \[(\d+)\] (.*)$',
    multiLine: true,
  ).allMatches(pass.prompt).map((m) => (int.parse(m[1]!), m[2]!));
  return {
    'verdicts': [
      for (final (i, t) in titles)
        {
          'index': i,
          'kept': !down(t),
          'reason': down(t)
              ? 'O chamador já trata o caso em lib/b.dart:3.'
              : 'Procurei chamadores; nenhum trata.',
        },
    ],
  };
}

/// Repositório temporário com código, um arquivo gerado e uma pasta
/// ignorada pelo `.gitignore`.
Future<String> bugRepo(Directory parent) async {
  final root = await createRepo(parent);
  File('$root/lib/a.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(
      '${[for (var i = 1; i <= 40; i++) 'a linha $i'].join('\n')}\n',
    );
  File('$root/lib/b.dart').writeAsStringSync('b1\nb2\nb3\n');
  File('$root/lib/b.g.dart').writeAsStringSync('gerado\n');
  File('$root/tool/c.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync('c1\n');
  File('$root/.gitignore').writeAsStringSync('secret/\n');
  File('$root/secret/s.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync('s\n');
  await gitIn(root, ['add', '.']);
  await gitIn(root, ['commit', '-q', '-m', 'código']);
  return root;
}

class FakeDismissals implements BugDismissals {
  FakeDismissals(this.set);

  final Set<String> set;

  @override
  Future<Set<String>> fingerprints(String repoRoot) async => set;

  @override
  Future<void> add(
    String repoRoot,
    String fingerprint, {
    required BugDismissReason reason,
    required String title,
    String? by,
  }) async => set.add(fingerprint);

  @override
  Future<void> remove(String repoRoot, String fingerprint) async =>
      set.remove(fingerprint);
}

/// Container com banco em memória, o workspace em [root] e o provedor falso.
Future<(ProviderContainer, FakeBugRunner, Workspace)> bugContainer(
  String root, {
  BugDismissals? dismissals,
  AppDatabase? db,
}) async {
  final database = db ?? memoryDatabase();
  final id = await database
      .into(database.workspaces)
      .insert(WorkspacesCompanion.insert(path: root, name: 'repo'));
  final ws = await (database.select(
    database.workspaces,
  )..where((w) => w.id.equals(id))).getSingle();
  final fake = FakeBugRunner();
  final c = ProviderContainer(
    overrides: [
      databaseOverride(database),
      bugPassRunnerProvider.overrideWithValue(fake.call),
      if (dismissals != null)
        bugDismissalsProvider.overrideWithValue(dismissals),
    ],
  );
  await c.read(appSettingsProvider.notifier).load();
  return (c, fake, ws);
}

/// Starts a scan and waits for its end.
Future<BugScan> runScan(
  ProviderContainer c,
  Workspace ws,
  BugScanRequest request,
) async {
  final api = c.read(bugScanApiProvider);
  final id = await api.start(ws, request);
  await api.progress(id).drain<void>();
  return (await c.read(bugStoreProvider).scan(id))!;
}
