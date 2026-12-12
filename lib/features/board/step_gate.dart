import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../core/git/git_service.dart';
import '../../core/process/shell_runner.dart';
import '../project/project_config.dart';
import '../review/restack.dart' show countMarkers;
import 'test_count.dart';

/// One item of the step gate: the commit, the clean tree or a command.
@immutable
class GateCheck {
  const GateCheck({
    required this.name,
    required this.ok,
    this.output = '',
    this.duration = Duration.zero,
    this.command,
    this.count,
  });

  /// `commit`, `arvore`, `testes`, `contagem` (SPEC-023 R2), `lint`, `build`,
  /// `verificar` (criteria) or, in a conflict resolution (SPEC-043 R1),
  /// `marcadores` and `base`.
  final String name;
  final bool ok;
  final String output;
  final Duration duration;

  /// Shell command, for the command checks.
  final String? command;

  /// Passed / skipped tests of the `testes` check (null = no summary).
  final TestCount? count;

  String get label => switch (name) {
    'commit' => 'commit',
    'arvore' => 'árvore limpa',
    'contagem' => 'contagem de testes',
    'marcadores' => 'sem marcadores',
    'base' => 'contém a base',
    _ => name,
  };

  GateCheck copyWith({bool? ok, String? output}) => GateCheck(
    name: name,
    ok: ok ?? this.ok,
    output: output ?? this.output,
    duration: duration,
    command: command,
    count: count,
  );

  Map<String, Object?> toJson() => {
    'nome': name,
    'ok': ok,
    'saida': output,
    'ms': duration.inMilliseconds,
    if (command != null) 'comando': command,
    if (count != null) 'contagem': count!.toJson(),
  };

  static GateCheck fromJson(Map<String, Object?> j) => GateCheck(
    name: '${j['nome'] ?? ''}',
    ok: j['ok'] == true,
    output: '${j['saida'] ?? ''}',
    duration: Duration(milliseconds: (j['ms'] as num?)?.toInt() ?? 0),
    command: j['comando'] as String?,
    count: TestCount.fromJson(j['contagem']),
  );
}

/// Result of [StepGate.run] (stored as JSON in `spec_steps.gate_report`).
@immutable
class GateReport {
  const GateReport({
    required this.checks,
    required this.at,
    this.attempt = 0,
    this.stop,
  });

  final List<GateCheck> checks;
  final DateTime at;

  /// Automatic resends already made when this report was taken.
  final int attempt;

  /// Why the step stopped on this report (SPEC-119 R13); null = it did not
  /// stop, or it stopped before the reason was kept.
  final GateStop? stop;

  /// This report with the reason the step stopped on it.
  GateReport withStop(GateStop? stop) =>
      GateReport(checks: checks, at: at, attempt: attempt, stop: stop);

  bool get ok => checks.every((c) => c.ok);

  List<GateCheck> get failures => [
    for (final c in checks)
      if (!c.ok) c,
  ];

  /// The only problem is uncommitted files ("Commitar o que sobrou").
  bool get onlyDirtyTree =>
      failures.isNotEmpty && failures.every((c) => c.name == 'arvore');

  /// The only problem is fewer tests than before ("Aceitar a redução",
  /// SPEC-023 R3).
  bool get onlyTestCount =>
      failures.isNotEmpty && failures.every((c) => c.name == 'contagem');

  /// Count of the `testes` check (null = not run or no summary).
  TestCount? get testCount =>
      checks.where((c) => c.name == 'testes').firstOrNull?.count;

  /// `testes, lint` / `ok`.
  String get summary => ok ? 'ok' : failures.map((c) => c.label).join(', ');

  String encode() => jsonEncode({
    'em': at.toIso8601String(),
    'tentativa': attempt,
    'checks': [for (final c in checks) c.toJson()],
    if (stop != null) 'parada': stop!.toJson(),
  });

  static GateReport? decode(String? text) {
    if (text == null || text.trim().isEmpty) return null;
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      return GateReport(
        at: DateTime.tryParse('${j['em']}') ?? DateTime(1970),
        attempt: (j['tentativa'] as num?)?.toInt() ?? 0,
        checks: [
          for (final c in (j['checks'] as List? ?? const []))
            if (c is Map) GateCheck.fromJson(c.cast<String, Object?>()),
        ],
        stop: GateStop.fromJson(j['parada']),
      );
    } on FormatException {
      return null;
    }
  }
}

/// What stopped a step on a failed gate (SPEC-119 R13).
enum GateStopKind {
  /// The ladder reached `parar`.
  ladder('escada'),

  /// The step's token cap (R7).
  cap('teto'),

  /// The 5 h window of the provider (R8).
  quota('cota'),

  /// The ladder's `escalar` had no model left (R4).
  top('topo'),

  /// "Verificar de novo": the person's check, without a reaction.
  manual('manual');

  const GateStopKind(this.key);

  /// The value in `gate_report`.
  final String key;

  static GateStopKind? fromKey(Object? key) =>
      values.where((k) => k.key == key).firstOrNull;
}

/// Why a step stopped on a failed gate (SPEC-119 R13), kept in its report
/// (`spec_steps.gate_report`) so the panel, the modal and the card say the
/// real reason after a restart too.
@immutable
class GateStop {
  const GateStop(
    this.kind, {
    this.spent,
    this.cap,
    this.percent,
    this.limit,
    this.resetsAt,
    this.detail,
  });

  final GateStopKind kind;

  /// Tokens of the attempts and the cap ([GateStopKind.cap]).
  final int? spent;
  final int? cap;

  /// Use of the 5 h window, its limit and its renewal ([GateStopKind.quota]).
  final int? percent;
  final int? limit;
  final DateTime? resetsAt;

  /// Why the model ladder ended ([GateStopKind.top]).
  final String? detail;

  /// For the timeline: "teto de 400 mil tokens da etapa (412 mil gastos)".
  String get why => switch (kind) {
    GateStopKind.ladder => 'a escada chegou em "parar"',
    GateStopKind.cap =>
      'teto de ${gateThousands(cap ?? 0)} tokens da etapa '
          '(${gateThousands(spent ?? 0)} gastos)',
    GateStopKind.quota =>
      'janela de 5 h em ${percent ?? 0}% (limite ${limit ?? 0}%)',
    GateStopKind.top => detail ?? 'a escada de modelos chegou ao topo',
    GateStopKind.manual => 'você pediu para verificar de novo',
  };

  /// The bold start of the explanation (mockup 6: "Teto da etapa:").
  String get title => switch (kind) {
    GateStopKind.ladder => 'A escada chegou em "parar".',
    GateStopKind.cap => 'Teto da etapa:',
    GateStopKind.quota => 'Cota:',
    GateStopKind.top => 'Topo da escada de modelos:',
    GateStopKind.manual => 'Verificação pedida por você:',
  };

  /// What follows [title] (empty for the ladder: the summary of the
  /// attempts says it).
  String get body {
    switch (kind) {
      case GateStopKind.ladder:
        return '';
      case GateStopKind.cap:
        return '${gateThousands(spent ?? 0)} de ${gateThousands(cap ?? 0)} '
            'tokens nas tentativas. Nenhuma tentativa nova começou.';
      case GateStopKind.quota:
        final at = resetsAt?.toLocal();
        String two(int n) => n.toString().padLeft(2, '0');
        return 'janela de 5 h em ${percent ?? 0}% (limite ${limit ?? 0}%).'
            '${at == null ? '' : ' Renova às ${two(at.hour)}:${two(at.minute)}.'}'
            ' O app não tentou de novo.';
      case GateStopKind.top:
        final d = detail ?? 'não há modelo acima';
        return '${d[0].toUpperCase()}${d.substring(1)}.';
      case GateStopKind.manual:
        return 'a falha espera você; o app não reage sozinho a um '
            '"Verificar de novo".';
    }
  }

  Map<String, Object?> toJson() => {
    'tipo': kind.key,
    if (spent != null) 'gasto': spent,
    if (cap != null) 'teto': cap,
    if (percent != null) 'cota': percent,
    if (limit != null) 'limite': limit,
    if (resetsAt != null) 'renova': resetsAt!.toIso8601String(),
    if (detail != null) 'motivo': detail,
  };

  static GateStop? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = GateStopKind.fromKey(j['tipo']);
    if (kind == null) return null;
    int? n(Object? v) => v is num ? v.toInt() : null;
    return GateStop(
      kind,
      spent: n(j['gasto']),
      cap: n(j['teto']),
      percent: n(j['cota']),
      limit: n(j['limite']),
      resetsAt: j['renova'] is String
          ? DateTime.tryParse(j['renova'] as String)
          : null,
      detail: j['motivo'] is String ? j['motivo'] as String : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GateStop &&
      other.kind == kind &&
      other.spent == spent &&
      other.cap == cap &&
      other.percent == percent &&
      other.limit == limit &&
      other.resetsAt == resetsAt &&
      other.detail == detail;

  @override
  int get hashCode =>
      Object.hash(kind, spent, cap, percent, limit, resetsAt, detail);
}

/// "412 mil" / "800".
String gateThousands(int n) => n >= 1000 ? '${(n / 1000).round()} mil' : '$n';

/// Last [lines] lines of [text] (the end of a test run has the summary).
String tailLines(String text, int lines) {
  final all = text.trimRight().split('\n');
  if (all.length <= lines) return all.join('\n');
  return '…\n${all.sublist(all.length - lines).join('\n')}';
}

/// Message sent to the session when the gate fails and attempts remain.
String gateRetryMessage(GateReport report, List<String> steps) {
  final b = StringBuffer()
    ..writeln(
      'A verificação do Promptorium falhou: ${report.summary}. '
      'A etapa ainda não foi aceita.',
    );
  for (final c in report.failures) {
    b
      ..writeln()
      ..writeln(
        c.command == null
            ? '### ${c.label}'
            : '### ${c.label} (`${c.command}`)',
      )
      ..writeln('```')
      ..writeln(tailLines(c.output, 40))
      ..writeln('```');
  }
  b
    ..writeln()
    ..writeln(
      'Corrija, faça commit e repita a linha exata: '
      'ETAPA CONCLUÍDA: ${steps.join(', ')}',
    );
  return b.toString().trimRight();
}

/// Checks a step before it is accepted, in its worktree and outside the
/// agent: commit of the step since [run]'s `startSha`, clean tree, then the
/// project's `testes:` / `lint:` / `build:` and the criteria's `verificar:`.
/// Commands stop at the first failure (the rest would only add noise).
/// With `contar-testes` on, the count of `testes:` is compared with
/// [run]'s `baseline` (SPEC-023 R2): a drop fails the `contagem` item, but
/// the other commands still run, so accepting the drop accepts nothing else.
class StepGate {
  StepGate({required this.git, required this.shell});

  final GitService git;
  final ShellRunner shell;

  Future<GateReport> run({
    required String specCode,
    required List<String> steps,
    required String? startSha,
    required ProjectConfig config,
    List<String> extraCommands = const [],
    Map<String, String>? environment,
    int attempt = 0,
    TestCount? baseline,
  }) async {
    final gate = config.gate;
    final checks = <GateCheck>[];
    if (gate.requireCommit) {
      checks.add(await _commit(specCode, steps, startSha));
    }
    if (gate.requireCleanTree) checks.add(await _tree());
    final commands = [
      if (config.testCommand case final c?) ('testes', c),
      if (config.lintCommand case final c?) ('lint', c),
      if (config.buildCommand case final c?) ('build', c),
      for (final c in extraCommands) ('verificar', c),
    ];
    for (final (name, cmd) in commands) {
      final r = await shell(
        cmd,
        cwd: git.repoRoot,
        timeout: gate.timeout,
        environment: environment,
      );
      // The summary is parsed before the output is cut to its tail.
      final count = name == 'testes' && r.ok ? parseTestCount(r.output) : null;
      checks.add(
        GateCheck(
          name: name,
          ok: r.ok,
          output: r.ok ? tailLines(r.output, 20) : r.output,
          duration: r.duration,
          command: cmd,
          count: count,
        ),
      );
      if (!r.ok) break;
      if (name == 'testes' && gate.countTests) {
        checks.add(countCheck(baseline, count, cmd));
      }
    }
    return GateReport(checks: checks, at: DateTime.now(), attempt: attempt);
  }

  /// `rerodar` (SPEC-119 R2): runs again, without the agent, the command
  /// that failed in [previous] and, when it passes now, the commands after
  /// it (the gate stopped at the failure). The items before it are kept.
  /// A report whose first failure is not a command comes back as it is.
  Future<GateReport> rerunFrom(
    GateReport previous, {
    required ProjectConfig config,
    List<String> extraCommands = const [],
    Map<String, String>? environment,
    TestCount? baseline,
  }) async {
    final failed = previous.failures.firstOrNull;
    if (failed == null || failed.command == null) return previous;
    final gate = config.gate;
    final commands = [
      if (config.testCommand case final c?) ('testes', c),
      if (config.lintCommand case final c?) ('lint', c),
      if (config.buildCommand case final c?) ('build', c),
      for (final c in extraCommands) ('verificar', c),
    ];
    final from = commands.indexWhere(
      (e) => e.$1 == failed.name && e.$2 == failed.command,
    );
    if (from == -1) return previous;
    final checks = [
      ...previous.checks.sublist(0, previous.checks.indexOf(failed)),
    ];
    for (final (name, cmd) in commands.sublist(from)) {
      final r = await shell(
        cmd,
        cwd: git.repoRoot,
        timeout: gate.timeout,
        environment: environment,
      );
      final count = name == 'testes' && r.ok ? parseTestCount(r.output) : null;
      checks.add(
        GateCheck(
          name: name,
          ok: r.ok,
          output: r.ok ? tailLines(r.output, 20) : r.output,
          duration: r.duration,
          command: cmd,
          count: count,
        ),
      );
      if (!r.ok) break;
      if (name == 'testes' && gate.countTests) {
        checks.add(countCheck(baseline, count, cmd));
      }
    }
    return GateReport(
      checks: checks,
      at: DateTime.now(),
      attempt: previous.attempt,
    );
  }

  /// Names of the items [runResolution] runs for [config], in order.
  static List<String> resolutionPlan(
    ProjectConfig config, {
    int verifyCount = 0,
  }) => [
    'arvore',
    'marcadores',
    'base',
    if (config.testCommand != null) 'testes',
    if (config.lintCommand != null) 'lint',
    if (config.buildCommand != null) 'build',
    if (verifyCount > 0) 'verificar',
    if (config.testCommand != null && config.gate.countTests) 'contagem',
  ];

  /// Gate of a conflict resolution (SPEC-043 R1), in the worktree and
  /// outside the agent: clean tree, no conflict markers left in [files],
  /// the branch contains [baseSha] (the tip of the base), then `testes:` /
  /// `lint:` / `build:`, the criteria's `verificar:` ([extraCommands]) and
  /// the test count against [baseline]. No step commit is required. Stops
  /// at the first failure; [onProgress] gets the name of each item before
  /// it runs.
  Future<GateReport> runResolution({
    required List<String> files,
    required String baseSha,
    required ProjectConfig config,
    List<String> extraCommands = const [],
    Map<String, String>? environment,
    TestCount? baseline,
    int attempt = 0,
    void Function(String running, List<GateCheck> done)? onProgress,
  }) async {
    final checks = <GateCheck>[];
    GateReport report() =>
        GateReport(checks: checks, at: DateTime.now(), attempt: attempt);
    bool step(GateCheck c) {
      checks.add(c);
      return c.ok;
    }

    onProgress?.call('arvore', checks);
    if (!step(await _tree())) return report();
    onProgress?.call('marcadores', checks);
    if (!step(await _markers(files))) return report();
    onProgress?.call('base', checks);
    if (!step(await _containsBase(baseSha))) return report();
    final commands = [
      if (config.testCommand case final c?) ('testes', c),
      if (config.lintCommand case final c?) ('lint', c),
      if (config.buildCommand case final c?) ('build', c),
      for (final c in extraCommands) ('verificar', c),
    ];
    TestCount? count;
    String? testCommand;
    for (final (name, cmd) in commands) {
      onProgress?.call(name, checks);
      final r = await shell(
        cmd,
        cwd: git.repoRoot,
        timeout: config.gate.timeout,
        environment: environment,
      );
      final parsed = name == 'testes' && r.ok ? parseTestCount(r.output) : null;
      if (name == 'testes') {
        count = parsed;
        testCommand = cmd;
      }
      final ok = step(
        GateCheck(
          name: name,
          ok: r.ok,
          output: r.ok ? tailLines(r.output, 20) : r.output,
          duration: r.duration,
          command: cmd,
          count: parsed,
        ),
      );
      if (!ok) return report();
    }
    if (testCommand != null && config.gate.countTests) {
      onProgress?.call('contagem', checks);
      step(countCheck(baseline, count, testCommand));
    }
    return report();
  }

  Future<GateCheck> _markers(List<String> files) async {
    final left = <String>[];
    for (final path in files) {
      final f = File('${git.repoRoot}/$path');
      if (!f.existsSync()) continue;
      try {
        final n = countMarkers(f.readAsStringSync());
        if (n > 0) left.add('$path: $n marcador(es)');
      } on FileSystemException {
        /* binary or unreadable: nothing to look for */
      } on FormatException {
        /* binary */
      }
    }
    return GateCheck(
      name: 'marcadores',
      ok: left.isEmpty,
      output: left.isEmpty
          ? '${files.length} arquivo(s) sem marcadores'
          : 'Marcadores de conflito esquecidos:\n${left.join('\n')}',
    );
  }

  Future<GateCheck> _containsBase(String baseSha) async {
    try {
      await git.git(['merge-base', '--is-ancestor', baseSha, 'HEAD']);
      return GateCheck(name: 'base', ok: true, output: baseSha);
    } on GitException catch (e) {
      return GateCheck(
        name: 'base',
        ok: false,
        output: e.exitCode == 1
            ? 'A branch não contém a ponta atual da base ($baseSha).'
            : '$e',
      );
    }
  }

  /// `contagem` item: [after] against [before] (SPEC-023 R2); without one
  /// of them it passes, saying why it was not compared (R4).
  static GateCheck countCheck(
    TestCount? before,
    TestCount? after,
    String command,
  ) {
    if (after == null) {
      return GateCheck(
        name: 'contagem',
        ok: true,
        output:
            'contagem não conferida: a saída de `$command` não tem um '
            'resumo reconhecido.',
      );
    }
    if (before == null) {
      return GateCheck(
        name: 'contagem',
        ok: true,
        output:
            'contagem não conferida: a spec não tem gate aprovado anterior '
            'com contagem (agora: $after).',
      );
    }
    return GateCheck(
      name: 'contagem',
      ok: !after.droppedFrom(before),
      output: 'antes: $before · depois: $after',
    );
  }

  Future<GateCheck> _commit(
    String code,
    List<String> steps,
    String? startSha,
  ) async {
    if (startSha == null) {
      return const GateCheck(
        name: 'commit',
        ok: true,
        output: 'Início da etapa desconhecido: commit não conferido.',
      );
    }
    final List<String> subjects;
    try {
      subjects = await git.subjectsSince(startSha);
    } on GitException catch (e) {
      return GateCheck(name: 'commit', ok: false, output: '$e');
    }
    final mine = [
      for (final s in subjects)
        if (s.toUpperCase().startsWith(code.toUpperCase())) s,
    ];
    final missing = [
      for (final st in steps)
        if (!mine.any(
          (s) => RegExp(
            '\\b${RegExp.escape(st)}\\b',
            caseSensitive: false,
          ).hasMatch(s),
        ))
          st,
    ];
    if (missing.isEmpty) {
      return GateCheck(name: 'commit', ok: true, output: mine.join('\n'));
    }
    final seen = subjects.isEmpty
        ? 'Nenhum commit desde o início da etapa.'
        : 'Commits desde o início da etapa:\n${subjects.join('\n')}';
    return GateCheck(
      name: 'commit',
      ok: false,
      output:
          'Falta um commit com a mensagem "$code ${missing.join(', ')}: …".\n'
          '$seen',
    );
  }

  Future<GateCheck> _tree() async {
    try {
      final st = await git.status();
      if (st.isEmpty) return const GateCheck(name: 'arvore', ok: true);
      final shown = st.take(30).map((e) => e.toString()).join('\n');
      final more = st.length > 30 ? '\n… e mais ${st.length - 30}' : '';
      return GateCheck(
        name: 'arvore',
        ok: false,
        output: 'Arquivos sem commit:\n$shown$more',
      );
    } on GitException catch (e) {
      return GateCheck(name: 'arvore', ok: false, output: '$e');
    }
  }
}
