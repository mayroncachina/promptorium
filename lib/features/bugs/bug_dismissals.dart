// SPEC-117 T4 · R20, P1: os descartes do bug finder no repositório.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yaml/yaml.dart';

import 'bug_contract.dart';

/// `.promptorium/bugs-descartados.yml`, relative to the repository root.
const bugDismissalsRelPath = '.promptorium/bugs-descartados.yml';

/// One line of the file (R20): the fingerprint, the title it had, the
/// reason, the day and who dismissed it.
@immutable
class BugDismissal {
  const BugDismissal({
    required this.fingerprint,
    required this.title,
    required this.reason,
    required this.date,
    this.by,
  });

  final String fingerprint;
  final String title;

  /// The [BugDismissReason.key]; kept as written when unknown, so a newer
  /// app's reason survives a rewrite by this one.
  final String reason;

  /// `YYYY-MM-DD`.
  final String date;
  final String? by;

  BugDismissReason? get reasonValue => BugDismissReason.fromKey(reason);

  @override
  bool operator ==(Object other) =>
      other is BugDismissal &&
      other.fingerprint == fingerprint &&
      other.title == title &&
      other.reason == reason &&
      other.date == date &&
      other.by == by;

  @override
  int get hashCode => Object.hash(fingerprint, title, reason, date, by);
}

/// The file as entries. Tolerant: a missing, empty or malformed file is an
/// empty list; entries without `fp` are skipped. Accepts a top-level list
/// or `descartados: [...]`.
List<BugDismissal> parseBugDismissals(String text) {
  Object? doc;
  try {
    doc = loadYaml(text);
  } catch (_) {
    return const [];
  }
  final list = switch (doc) {
    final YamlList l => l,
    final YamlMap m when m['descartados'] is YamlList =>
      m['descartados'] as YamlList,
    _ => null,
  };
  if (list == null) return const [];
  final byFp = <String, BugDismissal>{};
  for (final e in list) {
    if (e is! YamlMap) continue;
    String? s(String k) {
      final v = e[k];
      if (v == null) return null;
      final t = '$v'.trim();
      return t.isEmpty ? null : t;
    }

    final fp = s('fp');
    if (fp == null) continue;
    byFp[fp] = BugDismissal(
      fingerprint: fp,
      title: s('titulo') ?? '',
      reason: s('motivo') ?? BugDismissReason.falsePositive.key,
      date: s('data') ?? '',
      by: s('por'),
    );
  }
  return _sorted(byFp.values);
}

List<BugDismissal> _sorted(Iterable<BugDismissal> entries) =>
    entries.toList()..sort((a, b) => a.fingerprint.compareTo(b.fingerprint));

/// The file for [entries]: a header and one block per entry, sorted by
/// fingerprint so two people adding at once rarely touch the same lines.
String renderBugDismissals(Iterable<BugDismissal> entries) {
  final b = StringBuffer()
    ..writeln(
      '# Achados descartados pelo bug finder do Promptorium (SPEC-117).',
    )
    ..writeln('# As próximas varreduras não mostram de novo o que está aqui.')
    ..writeln('# Commite este arquivo para o time não rever o mesmo achado.');
  final sorted = _sorted(entries);
  if (sorted.isEmpty) {
    b.writeln('[]');
    return b.toString();
  }
  for (final e in sorted) {
    b
      ..writeln('- fp: ${e.fingerprint}')
      ..writeln('  titulo: ${jsonEncode(e.title)}')
      ..writeln('  motivo: ${e.reason}')
      ..writeln('  data: ${jsonEncode(e.date)}');
    if (e.by != null && e.by!.isNotEmpty) {
      b.writeln('  por: ${jsonEncode(e.by)}');
    }
  }
  return b.toString();
}

/// [BugDismissals] over [bugDismissalsRelPath]. Never commits: the person
/// decides whether the file goes to the repository (R20).
class BugDismissalsFile implements BugDismissals {
  BugDismissalsFile({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// Writes of one repository run one after the other.
  final _tails = <String, Future<void>>{};

  File _file(String repoRoot) => File('$repoRoot/$bugDismissalsRelPath');

  Future<List<BugDismissal>> entries(String repoRoot) async {
    final f = _file(repoRoot);
    try {
      if (!await f.exists()) return const [];
      return parseBugDismissals(await f.readAsString());
    } on FileSystemException {
      return const [];
    }
  }

  @override
  Future<Set<String>> fingerprints(String repoRoot) async => {
    for (final e in await entries(repoRoot)) e.fingerprint,
  };

  @override
  Future<void> add(
    String repoRoot,
    String fingerprint, {
    required BugDismissReason reason,
    required String title,
    String? by,
  }) => _serial(repoRoot, () async {
    final now = _clock();
    final date =
        '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    final current = await entries(repoRoot);
    await _write(repoRoot, [
      for (final e in current)
        if (e.fingerprint != fingerprint) e,
      BugDismissal(
        fingerprint: fingerprint,
        title: title.replaceAll(RegExp(r'\s+'), ' ').trim(),
        reason: reason.key,
        date: date,
        by: by?.trim(),
      ),
    ]);
  });

  @override
  Future<void> remove(String repoRoot, String fingerprint) =>
      _serial(repoRoot, () async {
        final current = await entries(repoRoot);
        if (!current.any((e) => e.fingerprint == fingerprint)) return;
        await _write(repoRoot, [
          for (final e in current)
            if (e.fingerprint != fingerprint) e,
        ]);
      });

  Future<void> _serial(String repoRoot, Future<void> Function() action) {
    final next = (_tails[repoRoot] ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) => action());
    _tails[repoRoot] = next.catchError((Object _) {});
    return next;
  }

  /// Through a temporary file: a crash never leaves half a file.
  Future<void> _write(String repoRoot, List<BugDismissal> list) async {
    final f = _file(repoRoot);
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(renderBugDismissals(list));
    await tmp.rename(f.path);
  }
}
