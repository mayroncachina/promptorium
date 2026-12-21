import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_dismissals.dart';
import '../../helpers/temp_dir.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('bugs-descartados'));
  tearDown(() => deleteTempDir(dir));

  File file() => File('${dir.path}/$bugDismissalsRelPath');

  test('arquivo ausente = vazio; add grava fp, título, motivo, data e quem, '
      'ordenado pela fp; remove tira a linha (R20)', () async {
    final d = BugDismissalsFile(clock: () => DateTime(2026, 12, 6, 15));
    expect(await d.fingerprints(dir.path), isEmpty);

    await d.add(
      dir.path,
      'ffff000011112222',
      reason: BugDismissReason.notWorth,
      title: 'Timer  do debounce\nsobrevive',
      by: 'Ana',
    );
    await d.add(
      dir.path,
      '0000aaaabbbbcccc',
      reason: BugDismissReason.falsePositive,
      title: 'Token: "x" vaza',
    );
    expect(await d.fingerprints(dir.path), {
      'ffff000011112222',
      '0000aaaabbbbcccc',
    });
    final text = file().readAsStringSync();
    expect(text, startsWith('# Achados descartados'));
    expect(
      text.indexOf('0000aaaabbbbcccc'),
      lessThan(text.indexOf('ffff000011112222')),
    );
    final entries = await d.entries(dir.path);
    expect(entries.first.title, 'Token: "x" vaza');
    expect(entries.first.reasonValue, BugDismissReason.falsePositive);
    expect(entries.first.by, isNull);
    expect(entries.last.title, 'Timer do debounce sobrevive');
    expect(entries.last.reason, 'nao-vale');
    expect(entries.last.date, '2026-12-06');
    expect(entries.last.by, 'Ana');

    // The same fp again replaces the entry, never duplicates it.
    await d.add(
      dir.path,
      'ffff000011112222',
      reason: BugDismissReason.alreadyKnown,
      title: 'Timer do debounce sobrevive',
    );
    expect((await d.entries(dir.path)).length, 2);

    await d.remove(dir.path, 'ffff000011112222');
    expect(await d.fingerprints(dir.path), {'0000aaaabbbbcccc'});
    await d.remove(dir.path, '0000aaaabbbbcccc');
    expect(await d.fingerprints(dir.path), isEmpty);
    expect(parseBugDismissals(file().readAsStringSync()), isEmpty);
  });

  test('round trip de render e parse, e escrita estável', () {
    const entries = [
      BugDismissal(
        fingerprint: 'b1',
        title: 'Aspas "e" dois-pontos: ok',
        reason: 'ja-sabia',
        date: '2026-12-01',
        by: 'Zé',
      ),
      BugDismissal(
        fingerprint: 'a1',
        title: 'Outro',
        reason: 'falso-positivo',
        date: '2026-12-02',
      ),
    ];
    final text = renderBugDismissals(entries);
    final parsed = parseBugDismissals(text);
    expect(parsed, [entries[1], entries[0]]);
    expect(renderBugDismissals(parsed), text);
  });

  test('arquivo malformado ou estranho não quebra', () async {
    expect(parseBugDismissals(''), isEmpty);
    expect(parseBugDismissals('::: [ não é yaml'), isEmpty);
    expect(parseBugDismissals('chave: valor\n'), isEmpty);
    expect(
      parseBugDismissals(
        'descartados:\n  - fp: abc\n    motivo: falso-positivo\n'
        '  - titulo: sem fp\n  - 42\n  - fp: def\n    motivo: futuro\n',
      ).map((e) => (e.fingerprint, e.reason)),
      [('abc', 'falso-positivo'), ('def', 'futuro')],
    );
    file().parent.createSync(recursive: true);
    file().writeAsStringSync('{{{');
    final d = BugDismissalsFile();
    expect(await d.fingerprints(dir.path), isEmpty);
    await d.add(
      dir.path,
      'abc',
      reason: BugDismissReason.falsePositive,
      title: 'x',
    );
    expect(await d.fingerprints(dir.path), {'abc'});
  });
}
