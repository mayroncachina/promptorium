import '../../core/providers/capabilities.dart';
import '../../core/secrets/secret_guard.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/claude_args.dart';
import '../../core/providers/permission_policy.dart';
import '../../core/claude/usage_tracker.dart' show planWindowExpired;
import '../../core/providers/quota_source.dart' show quotaSnapshotProvider;
import '../../core/providers/provider_availability.dart';
import '../../core/providers/provider_preferences.dart';
import '../../core/claude/claude_event.dart';
import '../../core/claude/run_prefs.dart';
import '../../core/git/agent_trailer.dart';
import '../../core/git/git_service.dart';
import '../../core/git/worktree_setup.dart';
import '../../core/process/shell_runner.dart';
import '../../data/providers.dart';
import '../sessions/app_notifier.dart';
import '../sessions/handoff/continue_link.dart';
import '../sessions/handoff/session_summary.dart' show sessionSummary;
import '../sessions/timeline_provider.dart';
import '../sessions/restore/restore_service.dart' show restoreServiceProvider;
import '../context/run_context_collector.dart' show RunAddition;
import '../sessions/run_context_capture.dart';
import '../sessions/session_manager.dart';
import '../project/spec_auto_planner.dart';
import '../project/project_config.dart';
import '../project/project_memory.dart';
import '../review/auto_reviewer.dart';
import '../debts/debt_files.dart';
import '../debts/debt_reminder.dart';
import '../debts/debt_table.dart';
import '../debts/piggyback.dart';
import '../review/ci_fixer.dart' show ciFixerProvider;
import '../specs/spec_service.dart';
import '../home/needs_me.dart' show needRunWarningsProvider;
import '../specs/workspace_watcher.dart';
import '../settings/orchestrator_history.dart' show historyTokens;
import 'autopilot.dart';
import 'board_rules.dart';
import 'duel_attempt.dart';
import 'duel_judge.dart';
import 'spec_run_provider.dart';
import 'orchestrator/escalation.dart';
import 'orchestrator/orchestrator_rules.dart';
import 'orchestrator/quota_divert.dart';
import 'orchestrator/quota_diverter.dart';
import 'orchestrator/step_classifier.dart';
import 'orchestrator/step_plan.dart';
import 'gate_policy.dart';
import 'step_gate.dart';
import 'test_count.dart';
import 'widgets/step_attempts_list.dart' show gateAttemptsOf, lastStepExecution;
import '../activities/automation_pause.dart';
import '../../core/fs/user_home.dart';

class SpecRunException implements Exception {
  const SpecRunException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Line the agent writes when it finishes the steps it was given.
const stepMarker = 'ETAPA CONCLUÍDA';

/// Line of a step answer that goes to the project memory (F8).
const learningMarker = 'APRENDIZADO';

/// Line of a step answer proposing a change to the spec (F9).
const suggestionMarker = 'SPEC SUGESTÃO';

/// Text of the `SPEC SUGESTÃO: …` lines of [text] (accents / case
/// tolerated).
List<String> parseSuggestions(String? text) => [
  if (text != null)
    for (final m in RegExp(
      r'^\s*SPEC\s+SUGEST[AÃ]O\s*:\s*(.+?)\s*$',
      caseSensitive: false,
      multiLine: true,
    ).allMatches(text))
      m.group(1)!,
];

/// The part of the spec a session needs (F7): objective, its requirements,
/// its `## Fora do escopo` and `## Premissas` (SPEC-023 R13), the blocks of
/// `## Plano` (or the old `## Design`) that mention its steps (or the files of its
/// steps in `## Etapas`), its plan lines and its acceptance criteria. Null
/// = no `## Objetivo` / plan section, or no plan block tied to the steps:
/// the whole spec goes.
/// Commands that check only the steps in [todo] (SPEC-017 R1): the
/// `verificar` of each in `## Etapas` and the `verificar:` of their
/// acceptance criteria, in order, without repeats, without [suite] (the
/// gate runs it) and without manual checks.
List<String> focusedChecks(
  String specText, {
  required List<String> todo,
  String? suite,
}) {
  final plans = SpecDocument.parse(specText).stepPlans;
  final out = <String>[];
  void add(String? cmd) {
    final c = cmd?.trim();
    if (c == null || c.isEmpty || c == suite?.trim()) return;
    if (c.toLowerCase().startsWith('manual')) return;
    if (!out.contains(c)) out.add(c);
  }

  for (final t in todo) {
    add(plans[t]?.verify);
  }
  for (final c in parseCriteria(specText)) {
    if (c.requirements.any(todo.contains)) add(c.verify);
  }
  return out;
}

/// Step 1 of "Ao terminar" (SPEC-017 R1): only the [checks] of the session
/// (or the tests of the changed files), in the foreground; the whole suite
/// is the gate's when it runs [testCommand], else once at the end.
String focusedTestsStep(List<String> checks, String? testCommand) {
  final run = checks.isEmpty
      ? 'rode só os testes dos arquivos que você mudou ou criou'
      : 'rode só os testes desta etapa: ${checks.map((c) => '`$c`').join('; ')}';
  final suite = testCommand == null
      ? 'depois, rode a suíte do projeto uma vez'
      : 'não rode a suíte completa (`$testCommand`): o gate do Promptorium a '
            'roda depois do commit';
  return '1. $run, em primeiro plano (sem `sleep` nem espera em segundo '
      'plano); $suite;';
}

String? focusedSpecText(
  String specText, {
  required List<StepView> steps,
  required List<String> todo,
}) {
  final doc = SpecDocument.parse(specText);
  final objective = doc.objective, design = doc.design;
  if (objective == null || design == null || todo.isEmpty) return null;
  final plans = doc.stepPlans;
  final files = {for (final t in todo) ...?plans[t]?.files};
  bool mentions(String block) =>
      todo.any((t) => RegExp('\\b$t\\b').hasMatch(block)) ||
      files.any((f) => block.contains(f) || block.contains(f.split('/').last));
  final subsections = design.split(RegExp(r'\n(?=###\s)'));
  final blocks = subsections.length > 1
      ? subsections
      : design.split(RegExp(r'\n\s*\n'));
  final linked = [
    for (final b in blocks)
      if (mentions(b)) b.trim(),
  ];
  if (linked.isEmpty) return null;
  final ids = todo.join(', ');
  final criteria = [
    for (final c in parseCriteria(specText))
      if (c.requirements.any(todo.contains)) c,
  ];
  final b = StringBuffer();
  if (doc.title case final t?) {
    b
      ..writeln('# $t')
      ..writeln();
  }
  b
    ..writeln('## Objetivo')
    ..writeln()
    ..writeln(objective)
    ..writeln();
  // What the spec does not do and what it assumes hold for every step
  // (SPEC-023 R13); a section with only the template's hint is absent.
  for (final name in [
    SpecDocument.outOfScopeSection,
    SpecDocument.assumptionsSection,
  ]) {
    final text = doc
        .section(name)
        ?.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .trim();
    if (text == null || text.isEmpty) continue;
    b
      ..writeln('## $name')
      ..writeln()
      ..writeln(text)
      ..writeln();
  }
  b
    ..writeln('## Requisitos desta sessão')
    ..writeln();
  for (final s in steps) {
    if (todo.contains(s.id)) b.writeln('- ${s.id} · ${s.text}');
  }
  b
    ..writeln()
    ..writeln('## Plano (trecho ligado a $ids)')
    ..writeln()
    ..writeln(linked.join('\n\n'));
  final myPlans = [
    for (final t in todo)
      if (plans[t] case final p?) (t, p),
  ];
  if (myPlans.isNotEmpty) {
    b
      ..writeln()
      ..writeln('## Etapas')
      ..writeln();
    for (final (t, p) in myPlans) {
      b.writeln(
        '- $t → ${p.files.join(', ')}'
        '${p.verify == null ? '' : ' · verificar: `${p.verify}`'}',
      );
    }
  }
  if (criteria.isNotEmpty) {
    b
      ..writeln()
      ..writeln('## Critérios de aceite de $ids')
      ..writeln();
    for (final c in criteria) {
      b.writeln(
        '- [ ] ${c.text}'
        '${c.verify == null ? '' : ' · verificar: `${c.verify}`'}',
      );
    }
  }
  return b.toString().trimRight();
}

/// Commands the gate adds for [steps] (F7): the `verificar:` of their lines
/// in `## Etapas` and of the acceptance criteria tied to them, without the
/// manual checks (`verificar: manual …`), which are not shell commands.
List<String> stepVerifyCommands(String specText, List<String> steps) {
  final doc = SpecDocument.parse(specText);
  return {
    for (final s in steps) ?doc.stepPlans[s]?.verify,
    for (final c in parseCriteria(specText))
      if (c.verify != null && c.requirements.any(steps.contains)) c.verify!,
  }.where((c) => !c.trim().toLowerCase().startsWith('manual')).toList();
}

/// Steps listed in the **last** `ETAPA CONCLUÍDA: R1, R2` line of [text]
/// (accents and case tolerated; "R1 e R2" and the sub-step `R3.1` too).
/// Empty = no marker.
Set<String> parseStepMarker(String? text) {
  if (text == null) return const {};
  final re = RegExp(
    r'ETAPAS?\s+CONCLU[IÍ]DAS?\s*:\s*([^\n]+)',
    caseSensitive: false,
  );
  final m = re.allMatches(text).lastOrNull;
  if (m == null) return const {};
  return {
    for (final r in RegExp(
      r'\b(?:REV\d+|R\d+(?:\.\d+)?)\b',
      caseSensitive: false,
    ).allMatches(m.group(1)!))
      r.group(0)!.toUpperCase(),
  };
}

/// `R1,R2` stored in `sessions.steps` → list.
List<String> parseSessionSteps(String? steps) => [
  for (final s in (steps ?? '').split(','))
    if (s.trim().isNotEmpty) s.trim(),
];

/// Approved screens (`## Protótipo`, SPEC-022 R10) of the requirements in
/// [todo]: `R1: docs/mockups/spec-022/R1-lista.html`.
List<String> prototypeReferences(String specText, List<String> todo) {
  final approved = SpecDocument.parse(specText).prototypes;
  return [
    for (final t in todo)
      if (approved[t] case final path?) '$t: $path',
  ];
}

void _writePrototypes(StringBuffer b, String specText, List<String> todo) {
  final refs = prototypeReferences(specText, todo);
  if (refs.isEmpty) return;
  b
    ..writeln()
    ..writeln(
      'Telas aprovadas no protótipo (referência visual a seguir: abra o '
      'HTML e reproduza layout, textos e estados com os componentes do '
      'projeto):',
    );
  for (final r in refs) {
    b.writeln('- $r');
  }
}

/// What a sub-step's session must know (SPEC-033 R16): the requirement,
/// which stays as it is, and the sub-steps with the finished ones checked.
void _writeSubSteps(
  StringBuffer b,
  String id,
  String? parentText,
  List<StepView> steps,
) {
  final parent = parentOf(id);
  b
    ..writeln()
    ..writeln('Esta etapa é uma subetapa do requisito $parent, que não muda:')
    ..writeln('- $parent · ${parentText ?? '(fora da spec)'}')
    ..writeln()
    ..writeln('Subetapas de $parent:');
  for (final s in steps) {
    if (!isSubStep(s.id) || parentOf(s.id) != parent) continue;
    b.writeln(
      '- [${s.isDone ? 'x' : ' '}] ${s.id} · ${s.text}'
      '${s.id == id ? ' (agora)' : ''}',
    );
  }
  b.writeln(
    closesRequirement(id, steps)
        ? 'É a última subetapa: ao concluí-la, o Promptorium verifica os '
              'critérios de $parent.'
        : 'Faça só esta subetapa: os critérios de $parent são verificados '
              'quando a última subetapa terminar.',
  );
}

/// First message of a step session: the spec itself (the file may not be
/// committed, so it is not read from the worktree), what is done, what to do
/// now and how to finish. A sub-step reads the spec through its requirement:
/// the file does not know it.
String specStepPrompt({
  required Spec spec,
  required String specText,
  required List<StepView> steps,
  required List<String> todo,
  List<SpecSubagent> subagents = const [],
  String? testCommand,
  String? previousAttempt,
  String? previousAttemptHeading,
  String? context,
  String? memory,
  String? debtReminder,
}) {
  String line(StepView s) => '${s.id} · ${s.text}';
  final now = [
    for (final s in steps)
      if (todo.contains(s.id)) s,
  ];
  final done = [
    for (final s in steps)
      if (s.isDone) s,
  ];
  final later = [
    for (final s in steps)
      if (!s.isDone && !todo.contains(s.id)) s.id,
  ];
  final ids = todo.join(', ');
  final requirements = SpecDocument.parse(specText).requirements;
  final specTodo = {for (final t in todo) parentOf(t)}.toList();
  final specIds = specTodo.join(', ');
  final b = StringBuffer()
    ..writeln(
      todo.length == 1
          ? 'Implemente a etapa ${todo.single} da spec ${spec.code} — '
                '${spec.title}.'
          : 'Implemente as etapas $ids da spec ${spec.code} — ${spec.title}.',
    )
    ..writeln()
    ..writeln(todo.length == 1 ? 'Etapa de agora:' : 'Etapas de agora:');
  for (final s in now) {
    b.writeln('- ${line(s)}');
  }
  b.writeln();
  if (done.isEmpty) {
    b.writeln('Nenhuma etapa desta spec foi concluída ainda.');
  } else {
    b.writeln('Já concluídas (commits nesta branch):');
    for (final s in done) {
      b.writeln('- ${line(s)}');
    }
  }
  if (later.isNotEmpty) {
    b.writeln(
      'Ficam para as próximas sessões (não implemente agora): '
      '${later.join(', ')}.',
    );
  }
  for (final t in todo.where(isSubStep)) {
    final parent = requirements.where((r) => r.id == parentOf(t)).firstOrNull;
    _writeSubSteps(b, t, parent?.text, steps);
  }
  final plan = subagentPlan(subagents, steps: steps, todo: todo);
  if (plan.isNotEmpty) {
    b
      ..writeln()
      ..writeln(
        'Subagentes desta spec (chame-os pela ferramenta Agent/Task, '
        'com subagent_type igual ao nome):',
      );
    for (final line in plan) {
      b.writeln('- $line');
    }
    b.writeln(
      'Se um revisor reprovar, corrija e chame-o de novo (no máximo 2 '
      'tentativas); se ainda reprovar, termine mesmo assim e descreva o '
      'parecer na resposta final.',
    );
  }
  if (previousAttempt != null && previousAttempt.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln(
        previousAttemptHeading ??
            'Tentativa anterior desta etapa (descartada pelo usuário; o código '
                'voltou ao início da etapa):',
      )
      ..writeln('<tentativa-anterior>')
      ..writeln(previousAttempt.trim())
      ..writeln('</tentativa-anterior>')
      ..writeln('Faça diferente do que não funcionou.');
  }
  if (context != null && context.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln(
        'Decisão da pessoa sobre a etapa que parou (siga esta decisão):',
      )
      ..writeln('<decisao>')
      ..writeln(context.trim())
      ..writeln('</decisao>');
  }
  if (memory != null && memory.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln(
        'Memória do projeto (aprendizados de sessões anteriores; '
        '${ProjectMemory.filePath}):',
      )
      ..writeln(memory.trim());
  }
  // SPEC-112 R17: the open debts of the files the spec cites.
  if (debtReminder != null && debtReminder.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln(debtReminder.trim());
  }
  _writePrototypes(b, specText, specTodo);
  final focused = focusedSpecText(
    specText,
    steps: [
      ...steps,
      for (final r in requirements)
        if (specTodo.contains(r.id) && !todo.contains(r.id))
          StepView(id: r.id, text: r.text),
    ],
    todo: specTodo,
  );
  b
    ..writeln()
    ..writeln(
      focused == null
          ? 'Spec (${spec.path}):'
          : 'Trecho da spec ligado a $specIds (a spec inteira está em '
                '${spec.path}, se precisar):',
    )
    ..writeln('<spec>')
    ..writeln((focused ?? specText).trimRight())
    ..writeln('</spec>')
    ..writeln();
  // Before the last sub-step the requirement's checks cannot pass yet.
  final closing = todo.every(
    (t) => !isSubStep(t) || closesRequirement(t, steps),
  );
  _writeFinish(
    b,
    spec,
    specText,
    todo,
    testCommand,
    checks: closing ? specTodo : todo,
  );
  return b.toString().trimRight();
}

/// "Ao terminar" of a step prompt: focused tests of [checks] ([todo] when
/// null), commit, learning, suggestion and the step marker.
void _writeFinish(
  StringBuffer b,
  Spec spec,
  String specText,
  List<String> todo,
  String? testCommand, {
  List<String>? checks,
}) {
  final ids = todo.join(', ');
  b
    ..writeln('Ao terminar:')
    ..writeln(
      focusedTestsStep(
        focusedChecks(specText, todo: checks ?? todo, suite: testCommand),
        testCommand,
      ),
    )
    ..writeln(
      '2. faça commit com a mensagem "${spec.code} $ids: <resumo do que '
      'mudou>";',
    )
    ..writeln(
      '3. se aprendeu algo que ajuda as próximas sessões (um comando, uma '
      'armadilha, uma convenção do projeto), escreva no máximo uma linha '
      '"$learningMarker: <o que aprendeu>";',
    )
    ..writeln(
      '4. se a spec precisar mudar (requisito grande demais, faltando ou '
      'errado), escreva "$suggestionMarker: <o que mudar>" — o usuário decide;',
    )
    ..writeln('5. termine a resposta com a linha exata: $stepMarker: $ids')
    ..writeln()
    ..writeln(
      'Se faltar informação ou algo impedir a etapa, explique e pergunte, '
      'sem escrever essa linha.',
    );
}

/// Next step sent to the session that just finished one (SPEC-017 R4):
/// only the step, its excerpt of the spec and "Ao terminar" — the rest of
/// the spec is already in the session's context.
String specContinuePrompt({
  required Spec spec,
  required String specText,
  required List<StepView> steps,
  required List<String> todo,
  String? testCommand,
}) {
  final ids = todo.join(', ');
  final later = [
    for (final s in steps)
      if (!s.isDone && !todo.contains(s.id)) s.id,
  ];
  final b = StringBuffer()
    ..writeln(
      'Etapa concluída e verificada. Continue nesta sessão com a '
      '${todo.length == 1 ? 'etapa' : 'etapas'} $ids da spec ${spec.code}.',
    )
    ..writeln();
  for (final s in steps) {
    if (todo.contains(s.id)) b.writeln('- ${s.id} · ${s.text}');
  }
  if (later.isNotEmpty) {
    b.writeln('Ficam para depois (não implemente agora): ${later.join(', ')}.');
  }
  _writePrototypes(b, specText, todo);
  final focused = focusedSpecText(specText, steps: steps, todo: todo);
  if (focused != null) {
    b
      ..writeln()
      ..writeln('Trecho da spec ligado a $ids:')
      ..writeln('<spec>')
      ..writeln(focused.trimRight())
      ..writeln('</spec>');
  } else {
    b
      ..writeln()
      ..writeln('A spec é a mesma do início desta sessão (${spec.path}).');
  }
  b.writeln();
  _writeFinish(b, spec, specText, todo, testCommand);
  return b.toString().trimRight();
}

/// Instructions (one line each) of the [subagents] that apply to the session
/// doing [todo]: start of the spec, before / after each step, after a given
/// step and at the end of the spec (this session finishes the last step).
List<String> subagentPlan(
  List<SpecSubagent> subagents, {
  required List<StepView> steps,
  required List<String> todo,
}) {
  if (subagents.isEmpty || steps.isEmpty || todo.isEmpty) return const [];
  final untouched = steps.every(
    (s) => s.status == StepStatus.pending || todo.contains(s.id),
  );
  final startsSpec = todo.contains(steps.first.id) && untouched;
  final finishesSpec = todo.contains(steps.last.id);
  // A subagent tied to a split requirement runs with its last sub-step.
  final finishing = {
    ...todo,
    for (final t in todo)
      if (closesRequirement(t, steps)) parentOf(t),
  };
  final ids = todo.join(', ');
  String extra(SpecSubagent a) =>
      a.instruction == null ? '' : ' Instrução: ${a.instruction}';
  return [
    for (final a in subagents)
      switch (a.when) {
        SubagentWhen.specStart when startsSpec =>
          '${a.agent}: antes de começar a implementar.${extra(a)}',
        SubagentWhen.beforeEach =>
          '${a.agent}: antes de implementar $ids.${extra(a)}',
        SubagentWhen.afterEach =>
          '${a.agent}: depois de implementar $ids, antes do commit.${extra(a)}',
        SubagentWhen.atStep when a.step != null && finishing.contains(a.step) =>
          '${a.agent}: ao terminar ${a.step}, antes do commit.${extra(a)}',
        SubagentWhen.specEnd when finishesSpec =>
          '${a.agent}: ao terminar tudo (é a última etapa), antes do '
              'commit.${extra(a)}',
        _ => null,
      },
  ].whereType<String>().toList();
}

/// The spec's own subagents plus the project's defaults that it does not
/// already list (same agent and moment).
List<SpecSubagent> mergeSubagents(
  List<SpecSubagent> own,
  List<SpecSubagent> defaults,
) => [
  ...own,
  for (final d in defaults)
    if (!own.any((o) => o.agent == d.agent && o.when == d.when)) d,
];

/// `SPEC-003 · R2 · Extrair PKs…` / `SPEC-003 · R1–R3 · Extração do schema`.
String specSessionTitle(Spec spec, List<StepView> steps, List<String> todo) {
  if (todo.length == 1) {
    final s = steps.where((s) => s.id == todo.single).firstOrNull;
    return '${spec.code} · ${todo.single} · ${s?.text ?? spec.title}';
  }
  return '${spec.code} · ${todo.first}–${todo.last} · ${spec.title}';
}

/// Preparation of a spec's new worktree (card: "Preparando worktree…" or
/// the error with "Tentar de novo").
@immutable
class WorktreePrep {
  const WorktreePrep({this.running = false, this.error, this.command});

  final bool running;

  /// Output of the failed `preparar:`.
  final String? error;
  final String? command;
}

class WorktreePreps extends Notifier<Map<int, WorktreePrep>> {
  @override
  Map<int, WorktreePrep> build() => const {};

  void set(int specId, WorktreePrep? p) =>
      state = p == null ? ({...state}..remove(specId)) : {...state, specId: p};
}

final worktreePrepProvider =
    NotifierProvider<WorktreePreps, Map<int, WorktreePrep>>(WorktreePreps.new);

/// Specs whose gate is running now (one at a time per spec). In memory: a
/// step left `verifying` by a closed app is not in it, so it can run again.
class GatesRunning extends Notifier<Set<int>> {
  @override
  Set<int> build() => const {};

  /// False when [specId] already has a gate running.
  bool add(int specId) {
    if (state.contains(specId)) return false;
    state = {...state, specId};
    return true;
  }

  void remove(int specId) => state = {...state}..remove(specId);
}

final gateRunningProvider = NotifierProvider<GatesRunning, Set<int>>(
  GatesRunning.new,
);

/// Ref of the checkpoint of [step] (`refs/promptorium/SPEC-003/R2-inicio`).
String checkpointRef(String specCode, String step) =>
    'refs/promptorium/$specCode/$step-inicio';

/// Ref that keeps the snapshot of the uncommitted files at the start of
/// [step] alive (`refs/promptorium/SPEC-003/R2-estado`; without it `git gc`
/// could prune it).
String checkpointStateRef(String specCode, String step) =>
    'refs/promptorium/$specCode/$step-estado';

/// Ref that keeps what an attempt cut by the quota left (SPEC-109 R5).
String quotaAttemptRef(String specCode, String step) =>
    'refs/promptorium/$specCode/$step-cota';

/// The package of a session that takes over another one's step (SPEC-109
/// R5, SPEC-099): the link between the two, with its text.
@immutable
class SpecHandoff {
  const SpecHandoff(this.record);

  final ContinuationRecord record;
}

/// What [SpecRunner.rewind] would discard.
@immutable
class RewindPreview {
  const RewindPreview({
    required this.commits,
    required this.files,
    required this.steps,
    required this.restoresStash,
  });

  final List<String> commits;
  final List<String> files;

  /// Steps that go back to pending.
  final List<String> steps;

  /// The changes uncommitted at the start of the step come back.
  final bool restoresStash;
}

/// Timeline line of a gate result: `Verificação: ✓ commit · ✗ testes (12 s)`.
String gateNote(GateReport r) {
  String secs(Duration d) => d.inSeconds >= 1 ? ' (${d.inSeconds} s)' : '';
  final items = [
    for (final c in r.checks)
      '${c.ok ? '✓' : '✗'} ${c.label}${secs(c.duration)}',
  ];
  return 'Verificação ${r.ok ? 'aprovada' : 'falhou'}: ${items.join(' · ')}';
}

/// Runs a spec step by step: one session per step (or one for a small spec)
/// in the spec's own worktree, and moves the card / steps from the sessions'
/// events (called by `SessionManager`).
class SpecRunner {
  SpecRunner(this._ref);

  final Ref _ref;

  /// A project command at least this slow goes to the memory (F8). Tests
  /// lower it so a real command does not have to take 5 s.
  @visibleForTesting
  static int slowCommandSeconds = 5;

  SessionManager get _manager => _ref.read(sessionManagerProvider.notifier);

  /// Opens the session of the next steps of [specId] and returns its id.
  /// [mode] / [model] / [effort] null = those of the spec's last session,
  /// else the defaults. [agent] is stored on the spec. [context] goes into
  /// the prompt of the step: what the person decided (SPEC-033 R10).
  ///
  /// In Automático (the steps have a plan, SPEC-035 R8) the session runs
  /// with the provider, model and effort of the plan of its first step, or
  /// with its reserve when the quota says so (SPEC-109 R5, R6), and only
  /// neighbours with the same plan go with it; the [provider] / [model] /
  /// [effort] given are ignored, unless [keepModel] (the escalation,
  /// "Refazer etapa", "Executar agora com…"). A duel keeps the model the
  /// step used last (R20). [divert] says why a [keepModel] session is not on
  /// the provider of its plan; [handoff] is the package it receives. [previousAttemptHeading] replaces the line before the previous
  /// attempt in the prompt.
  Future<String> runNext(
    int specId, {
    ClaudePermissionMode? mode,
    String? provider,
    String? model,
    String? effort,
    String? agent,
    bool ignoreBlockers = false,
    bool reviewUnblocks = false,
    String? previousAttempt,
    String? previousAttemptHeading,
    String? context,
    bool duel = false,
    bool keepModel = false,
    SpecDivert? divert,
    SpecHandoff? handoff,
  }) => _startOnce(
    specId,
    () => _runNext(
      specId,
      mode: mode,
      provider: provider,
      model: model,
      effort: effort,
      agent: agent,
      ignoreBlockers: ignoreBlockers,
      reviewUnblocks: reviewUnblocks,
      previousAttempt: previousAttempt,
      previousAttemptHeading: previousAttemptHeading,
      context: context,
      duel: duel,
      keepModel: keepModel,
      divert: divert,
      handoff: handoff,
    ),
  );

  /// "Executar em dobro (A/B)" with a provider, model and effort per attempt
  /// (SPEC-108 R11).
  Future<String> runDuel(
    int specId,
    DuelAttempts attempts, {
    bool reviewUnblocks = false,
  }) => _startOnce(
    specId,
    () => _runNext(
      specId,
      duel: true,
      attempts: attempts,
      reviewUnblocks: reviewUnblocks,
    ),
  );

  /// Specs whose session is being opened now (SPEC-071 R6): between the
  /// request and the live session there are the classifier, the worktree
  /// and `preparar:`, and the card is only "Em execução" after that. They
  /// count in the parallel limit of the autopilot and a second request for
  /// one of them is refused.
  final Set<int> _starting = {};

  /// See [_starting].
  Set<int> get starting => Set.unmodifiable(_starting);

  bool isStarting(int specId) => _starting.contains(specId);

  Future<String> _startOnce(int specId, Future<String> Function() job) async {
    if (!_starting.add(specId)) {
      throw const SpecRunException('Esta spec já está iniciando.');
    }
    try {
      return await job();
    } finally {
      _starting.remove(specId);
    }
  }

  Future<String> _runNext(
    int specId, {
    ClaudePermissionMode? mode,
    String? provider,
    String? model,
    String? effort,
    String? agent,
    bool ignoreBlockers = false,
    bool reviewUnblocks = false,
    String? previousAttempt,
    String? previousAttemptHeading,
    String? context,
    bool duel = false,
    DuelAttempts? attempts,
    bool keepModel = false,
    SpecDivert? divert,
    SpecHandoff? handoff,
  }) async {
    final diverter = _ref.read(quotaDiverterProvider);
    final specs = _ref.read(specsRepoProvider);
    var spec = await specs.getById(specId);
    if (spec == null) throw const SpecRunException('Spec não encontrada.');
    final ws = await _ref
        .read(workspacesRepoProvider)
        .getById(spec.workspaceId);
    if (ws == null) throw const SpecRunException('Workspace não encontrado.');
    _checkPlanLock(spec);
    final service = _ref.read(specServiceProvider);
    await service.sync(ws);
    spec = (await specs.getById(specId))!;
    final text = await service.read(ws, spec);
    if (text == null) {
      throw SpecRunException('O arquivo ${spec.path} não existe.');
    }
    final watcher = _ref.read(workspaceWatcherProvider.notifier);
    if (watcher.changedOnDisk(specId)) {
      throw SpecRunException(
        '${spec.code} foi alterada no disco durante a execução: confirme a '
        'alteração no cartão antes de continuar.',
      );
    }
    watcher.markStart(specId, text);

    String? baseBranch;
    // Already started (has its worktree): its dependencies no longer block.
    if (!ignoreBlockers && spec.worktreePath == null) {
      final all = await specs.watchByWorkspace(ws.id).first;
      final byCode = specsByCode(all);
      final blockers = specBlockers(
        spec,
        byCode,
        reviewUnblocks: reviewUnblocks,
      );
      if (reviewUnblocks && blockers.isEmpty && spec.worktreePath == null) {
        // Dependencies still in Review are not merged: the new branch starts
        // from theirs so their code is there.
        final pending = [
          for (final c in spec.dependsOn)
            if (byCode[c] case final d?
                when d.stage == SpecStage.review && d.branch != null)
              d.branch!,
        ];
        if (pending.length > 1) {
          throw SpecRunException(
            '${spec.code} depende de várias specs em Review; faça o merge '
            'de ao menos uma antes.',
          );
        }
        baseBranch = pending.firstOrNull;
      }
      if (blockers.isNotEmpty) {
        throw SpecRunException(
          '${spec.code} depende de ${blockers.join(', ')}, que ainda não '
          'estão em Feito.',
        );
      }
    }
    if (await _ref.read(specDuelsRepoProvider).openOf(specId) != null) {
      throw SpecRunException(
        '${spec.code} tem uma comparação A/B aberta: escolha A ou B (ou '
        'descarte) antes de continuar.',
      );
    }
    final config = ProjectConfig.loadSync(ws.path);
    final sessions = await _ref.read(sessionsRepoProvider).bySpec(specId);
    final live = sessions.where(
      (s) =>
          _manager.isAlive(s.id) &&
          (s.status == SessionStatus.running ||
              s.status == SessionStatus.waitingApproval),
    );
    if (live.isNotEmpty) {
      throw SpecRunException(
        '${spec.code} já tem uma sessão rodando (${live.first.title}).',
      );
    }
    // The session ended its turn but its steps are still in the gate: a new
    // session would redo them and run tests beside the gate's.
    if (_ref.read(gateRunningProvider).contains(specId)) {
      throw SpecRunException(
        '${spec.code} está em verificação: espere o resultado.',
      );
    }

    final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
    final steps = stepsOf(spec, rows);
    if (steps.isEmpty) {
      throw SpecRunException(
        '${spec.code} não tem requisitos (linhas "- R1 · …") para executar.',
      );
    }
    final prefs = _ref.read(runPrefsProvider);
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    final last = sessions.isEmpty ? null : sessions.last;
    final settingsMap = _ref.read(appSettingsProvider);
    // SPEC-101 R2: the provider chosen at the first Executar stays for the
    // whole run, whatever the footer or the kind say later.
    // A plan stored by Automático (the dialog's choice) says the provider
    // of each step (SPEC-109 R10), unless the run already has its own (a
    // Manual run on the Codex).
    final chosen =
        recordedSpecProvider(settingsMap, specId) == null && runsInAuto(rows)
        ? ProviderCapabilities.claude.providerId
        : specRunProviderFor(
            settingsMap,
            specId,
            last: last,
            requested: provider,
            workspaceId: ws.id,
            flows: _ref.read(providerFlowsProvider),
          );
    // A run recorded on another provider is a Manual one (SPEC-101 R5); the
    // runs in Automático are recorded as `claude`, whatever the steps use.
    final claudeRun = isClaudeCode(chosen);
    final todo = nextSteps(
      steps,
      singleSessionMax: prefs.singleSessionMaxSteps,
      plans: claudeRun ? _plans(steps, rows, orchestrator) : const {},
    );
    if (todo.isEmpty) {
      throw SpecRunException(
        'Todas as etapas de ${spec.code} já estão feitas.',
      );
    }
    final plan = claudeRun ? stepRunPlan(todo.first, rows, orchestrator) : null;
    if (plan != null) await _freezePlan(specId, todo, rows, orchestrator);
    // SPEC-109 R5–R8: what the quota says at the boundary of the step, never
    // in the middle of one. Off (the default) = the plan.
    final decision = plan == null || keepModel || duel
        ? null
        : await diverter.decide(plan);
    if (decision != null && decision.waits) {
      throw SpecRunException(await _waitForQuota(specId, todo, decision));
    }

    if (agent != null) {
      await specs.setAgent(specId, agent);
      spec = (await specs.getById(specId))!;
    }
    final wt = await _worktree(
      ws,
      spec,
      baseBranch: baseBranch ?? config.baseBranch,
    );
    spec = (await specs.getById(specId))!;
    final env = worktreeEnvironment(
      root: ws.path,
      worktree: wt.path,
      specCode: spec.code,
      port: config.worktree.basePort == null || spec.worktreeIndex == null
          ? null
          : config.worktree.basePort! + spec.worktreeIndex!,
    );
    if (spec.preparedAt == null) await _prepare(spec, ws, wt.path, config, env);
    final debtReminder = await _debtReminder(ws.path, text, config);
    await _markStart(spec, wt.path, todo);
    // "Plano anterior" lasts until the spec starts (SPEC-037 R13).
    _ref.read(specAutoPlannerProvider.notifier).clearFailure(specId);
    final settings = _ref.read(appSettingsProvider.notifier);
    // R20: a duel keeps the provider and the model the step used last.
    final used = plan == null || !duel
        ? null
        : sessions
              .where(
                (x) =>
                    x.id ==
                    rows
                        .where((r) => r.step == todo.first)
                        .firstOrNull
                        ?.sessionId,
              )
              .firstOrNull;
    final String runProvider = plan == null
        ? chosen
        : keepModel
        ? provider ?? plan.rule.provider
        : used?.provider ?? decision?.rule?.provider ?? plan.rule.provider;
    final rule = decision?.rule ?? plan?.rule;
    // SPEC-109 R1, R9: a planned step never goes to another provider in
    // silence.
    if (plan != null && !isClaudeCode(runProvider)) {
      if (await diverter.blocked(runProvider) case final why?) {
        throw SpecRunException(
          '${todo.join(', ')} está no ${planProviderLabel(runProvider)}, que '
          'não pode rodar agora: $why.',
        );
      }
    }
    // Recorded once a session of the run exists (a failed start records
    // nothing, so the dialog can still pick another provider).
    Future<void> record() async {
      if (recordedSpecProvider(_ref.read(appSettingsProvider), specId) ==
          null) {
        await settings.set(
          specProviderKey(specId),
          plan == null ? runProvider : chosen,
        );
      }
    }

    // Same provider as the last session: its model and effort go on. In
    // Automático the providers alternate (SPEC-109 R10): the last session on
    // this one.
    final sameLast = plan == null
        ? (last?.provider == runProvider ? last : null)
        : sessions.where((x) => x.provider == runProvider).lastOrNull;
    String runModel;
    String? runEffort;
    if (!isClaudeCode(runProvider)) {
      // SPEC-101 R3: a model of the Codex catalog, never `inherit` nor a
      // Claude alias.
      runModel = codexRunModel(
        settingsMap,
        requested: plan == null
            ? model ?? sameLast?.model
            : keepModel
            ? model
            : used?.model ?? rule!.model,
      );
      runEffort = codexRunEffort(
        settingsMap,
        runModel,
        requested: plan == null
            ? effort ?? sameLast?.effort
            : keepModel
            ? effort
            : used != null
            ? used.effort
            : rule!.effort,
      );
    } else if (plan == null) {
      runModel =
          model ??
          sameLast?.model ??
          providerModelFrom(
            prefs,
            _ref.read(appSettingsProvider),
            runProvider,
            RunKind.session,
          );
      runEffort = effort ?? sameLast?.effort;
    } else if (keepModel && model != null) {
      runModel = model;
      runEffort = effort;
    } else if (duel) {
      // R20: the model the step used last, else its plan.
      runModel = used?.model ?? plan.rule.model;
      runEffort = used == null ? plan.rule.effort : used.effort;
    } else {
      runModel = rule!.model;
      runEffort = rule.effort;
    }
    // SPEC-101 R6: subagents are only of the Claude Code; the agent goes
    // translated where the provider takes it (SPEC-106 R8).
    final caps = capabilitiesFor(runProvider);
    final specSubagents = mergeSubagents(
      SpecDocument.parse(text).subagents,
      config.subagents,
    );
    // SPEC-109 R10: in Automático the agent only goes on the Claude Code
    // (decision 7), as the plan says.
    final planOnCodex = plan != null && !isClaudeCode(runProvider);
    final runAgent =
        caps.supports(ProviderCapability.agentFiles) && !planOnCodex
        ? spec.agentName ?? config.agent
        : null;
    final autoMode = plan == null
        ? null
        : settings.get(AppSettingKeys.specAutoMode(specId));
    final ClaudePermissionMode runMode;
    if (isClaudeCode(runProvider)) {
      runMode =
          mode ??
          // SPEC-109 R10: the YOLO a step on the Codex may be forced to
          // (decision 15) never reaches the Claude Code (SPEC-108 too).
          ClaudePermissionMode.fromCli(
            plan == null || sameLast == last
                ? sameLast?.permissionMode
                : autoMode ?? sameLast?.permissionMode,
          ) ??
          ClaudePermissionMode.fromCli(
            settings.get(permissionModePreferenceKey(runProvider)),
          ) ??
          ClaudePermissionMode.defaultMode;
    } else {
      // R4: Editar or YOLO (the worktree is the spec's); without the OS
      // sandbox only YOLO runs (decision 15).
      final sandbox =
          _ref
              .read(providerAvailabilityProvider(runProvider))
              .value
              ?.sandboxWarning ==
          null;
      runMode = codexRunMode(
        mode ??
            // In Automático, the mode of the run whatever its provider.
            ClaudePermissionMode.fromCli(
              plan == null
                  ? sameLast?.permissionMode
                  : last?.permissionMode ?? autoMode,
            ) ??
            ClaudePermissionMode.fromCli(
              settings.get(permissionModePreferenceKey(runProvider)),
            ),
        sandbox: sandbox,
      );
    }
    // SPEC-108 R11: each attempt of a duel may run on its provider.
    _AttemptRun runOf(DuelAttempt? attempt) => _attemptRun(
      attempt ?? DuelAttempt(provider: runProvider),
      provider: runProvider,
      model: runModel,
      effort: runEffort,
      mode: runMode,
    );
    ProviderCapabilities capsOf(DuelAttempt? attempt) =>
        attempt == null ? caps : capabilitiesFor(attempt.provider);
    final memory = ProjectMemory.loadSync(ws.path).toPrompt();
    NewSessionRequest request({
      required String path,
      required String branch,
      String suffix = '',
      int? duelId,
      Map<String, String>? environment,
      DuelAttempt? attempt,
    }) {
      final subagents = capsOf(attempt).supports(ProviderCapability.subagents)
          ? specSubagents
          : const <SpecSubagent>[];
      final prompt = specStepPrompt(
        spec: spec!,
        specText: text,
        steps: steps,
        todo: todo,
        subagents: subagents,
        testCommand: config.testCommand,
        previousAttempt: previousAttempt,
        previousAttemptHeading: previousAttemptHeading,
        context: context,
        memory: memory,
        debtReminder: debtReminder,
      );
      final subagentLines = subagentPlan(subagents, steps: steps, todo: todo);
      return NewSessionRequest(
        workspace: ws,
        provider: runOf(attempt).provider,
        title: '${specSessionTitle(spec, steps, todo)}$suffix',
        prompt: prompt,
        // SPEC-121 R7, R8: what the app added, by label (hash only).
        runContext: RunContextExtras(
          stepKind: plan?.kind.name,
          quotaDivert: decision?.reason?.stored,
          additions: [
            RunAddition('modelo do prompt da etapa', prompt),
            if (subagentLines.isNotEmpty)
              RunAddition(
                'instruções de subagente: ${subagentLines.length}',
                subagentLines.join('\n'),
              ),
            if (memory.trim().isNotEmpty)
              RunAddition('memória do projeto', memory),
            if (previousAttempt != null && previousAttempt.trim().isNotEmpty)
              RunAddition('tentativa anterior', previousAttempt),
            if (context != null && context.trim().isNotEmpty)
              RunAddition('texto livre do Executar', context),
            if (debtReminder != null && debtReminder.trim().isNotEmpty)
              RunAddition('lembrete de débitos', debtReminder),
          ],
        ),
        parentSessionId: handoff?.record.fromId,
        startEvent: handoff?.record.toJson(),
        agent: capsOf(attempt).supports(ProviderCapability.agentFiles)
            ? runAgent
            : null,
        model: attempt == null ? runModel : runOf(attempt).model,
        effort: attempt == null ? runEffort : runOf(attempt).effort,
        permissionMode: attempt == null ? runMode : runOf(attempt).mode,
        specId: specId,
        steps: todo.join(','),
        worktreePath: path,
        branch: branch,
        baseBranch: wt.base,
        environment: environment ?? env,
        duelId: duelId,
      );
    }

    if (!duel) {
      final id = await _manager.create(
        request(path: wt.path, branch: wt.branch),
      );
      await record();
      if (plan != null) {
        await _noteDivert(
          id,
          specId,
          todo,
          runProvider: runProvider,
          rule: StepRule(runModel, runEffort ?? '', provider: runProvider),
          plan: plan.rule,
          decision: decision,
          divert: divert,
        );
      } else {
        await diverter.setWait(specId, null);
        if (diverter.divertOf(specId) != null) {
          await diverter.setDivert(specId, null);
        }
      }
      await _claudeOnlyNote(
        id,
        spec,
        caps,
        agent: spec.agentName ?? config.agent,
        subagents: {for (final a in specSubagents) a.agent}.toList(),
        planned: planOnCodex,
      );
      return id;
    }
    final id = await _startDuel(
      spec,
      ws,
      config,
      specWorktree: wt,
      todo: todo,
      request: request,
      attempts: attempts,
    );
    await record();
    return id;
  }

  /// SPEC-112 R17: the reminder line of the open debts of the files the
  /// spec cites (null when `debitos.lembrar_na_execucao` is off). A file that
  /// cannot be read leaves the prompt as before.
  Future<String?> _debtReminder(
    String root,
    String specText,
    ProjectConfig config,
  ) async {
    if (!config.debts.remindOnRun) return null;
    try {
      final doc = await DebtFiles.read(
        root,
        config.debts.debtsPath,
        DebtKind.debt,
      );
      return debtReminderFor(
        specText: specText,
        open: doc.debts,
        config: config.debts,
      );
    } on Object {
      return null;
    }
  }

  /// SPEC-112 R17: "paguei o DT-05" in the answer of a step marks
  /// "pago de carona?" on the open debt; the person confirms.
  Future<void> _piggyback(Session s, int specId, String? answer) async {
    if (answer == null ||
        !answer.contains(RegExp('DT-', caseSensitive: false))) {
      return;
    }
    try {
      final ws = await _ref.read(workspacesRepoProvider).getById(s.workspaceId);
      if (ws == null) return;
      final cfg = ProjectConfig.loadSync(ws.path).debts;
      final doc = await DebtFiles.read(ws.path, cfg.debtsPath, DebtKind.debt);
      await markPiggybacks(
        _ref.read(debtLinksRepoProvider),
        repoRoot: ws.path,
        specId: specId,
        answer: answer,
        open: {
          for (final d in doc.debts)
            if (!d.paid) d.code,
        },
      );
    } on Object catch (e) {
      debugPrint('pago de carona: $e');
    }
  }

  /// SPEC-101 R6: once per run, the timeline says that the spec's agent
  /// and subagents stay with the Claude Code. SPEC-106: the agent goes
  /// translated to the Codex; only the subagents stay (R9).
  Future<void> _claudeOnlyNote(
    String sessionId,
    Spec spec,
    ProviderCapabilities caps, {
    String? agent,
    required List<String> subagents,
    bool planned = false,
  }) async {
    final hasAgent = agent != null && agent.isNotEmpty;
    final dropsAgent =
        hasAgent && (planned || !caps.supports(ProviderCapability.agentFiles));
    final dropsSubs =
        subagents.isNotEmpty && !caps.supports(ProviderCapability.subagents);
    if (!dropsAgent && !dropsSubs) return;
    final settings = _ref.read(appSettingsProvider.notifier);
    final key = specClaudeOnlyNoteKey(spec.id);
    if (settings.get(key) == '1') return;
    await settings.set(key, '1');
    await _manager.note(
      sessionId,
      dropsAgent
          ? claudeOnlyAgentsNote(
              agent: agent,
              subagents: dropsSubs,
              provider: caps.displayName,
            )
          : codexSubagentsNotice(subagents),
    );
  }

  /// The run's provider ends with it (P1): at Review or on a rewind.
  Future<void> _clearRunProvider(int specId) async {
    final settings = _ref.read(appSettingsProvider.notifier);
    await settings.remove(specProviderKey(specId));
    await settings.remove(specClaudeOnlyNoteKey(specId));
    await settings.remove('spec.$specId.autoManualNote');
  }

  /// Executar waits while the agent writes the plan (SPEC-037 R10, R13).
  void _checkPlanLock(Spec spec) {
    final lock = _ref.read(specAutoPlannerProvider).lockOf(spec.id);
    if (lock != null) {
      throw SpecRunException('${spec.code} aguarda: ${lock.reason}.');
    }
  }

  /// Model and effort of the plan of each of [steps] (empty in Manual).
  static Map<String, StepRule?> _plans(
    List<StepView> steps,
    Iterable<SpecStep> rows,
    OrchestratorPrefs prefs,
  ) => runsInAuto(rows)
      ? {for (final s in steps) s.id: stepRunPlan(s.id, rows, prefs)?.rule}
      : const {};

  /// A step of [todo] without a plan of its own (a sub-step, a `REV<n>`)
  /// keeps the one it runs with now: a rule changed later does not touch
  /// it (R7), and the next steps compare with it.
  Future<void> _freezePlan(
    int specId,
    List<String> todo,
    List<SpecStep> rows,
    OrchestratorPrefs prefs,
  ) async {
    final repo = _ref.read(specStepsRepoProvider);
    for (final step in todo) {
      final own = rows.where((r) => r.step == step).firstOrNull;
      if (own?.planModel != null) continue;
      final p = stepRunPlan(step, rows, prefs);
      if (p == null) continue;
      await repo.setPlan(
        specId,
        step,
        kind: p.kind.name,
        model: p.rule.model,
        effort: p.rule.effort,
        provider: p.rule.provider,
      );
    }
  }

  /// SPEC-123 R4: reads the file of [specId] and puts it in the box when it
  /// has open questions (clears it when it has none). Returns how many.
  /// Never fails the run: a file it cannot read counts as none.
  Future<int> noteOpenQuestions(int specId) async {
    try {
      final spec = await _ref.read(specsRepoProvider).getById(specId);
      if (spec == null) return 0;
      final ws = await _ref
          .read(workspacesRepoProvider)
          .getById(spec.workspaceId);
      if (ws == null) return 0;
      return noteOpenQuestionsOf(ws, spec);
    } catch (e) {
      debugPrint('perguntas em aberto de $specId: $e');
      return 0;
    }
  }

  /// [noteOpenQuestions] with the rows at hand: the file is read
  /// synchronously (a spec is small), so "Executar" opens its dialog in the
  /// same beat as before.
  int noteOpenQuestionsOf(Workspace ws, Spec spec) {
    try {
      final text = _ref.read(specServiceProvider).readSync(ws, spec);
      return _ref.read(needRunWarningsProvider.notifier).check(spec.id, text);
    } catch (e) {
      debugPrint('perguntas em aberto de ${spec.code}: $e');
      return 0;
    }
  }

  /// "Executar tudo" and the autopilot (SPEC-035 R19): with "Abrir Executar
  /// em Automático" on, the steps are classified and the plan is stored
  /// before the run; when the classification fails the spec runs with the
  /// model of Sessões and its timeline says why. Off = [runNext], as before.
  Future<String> runAuto(int specId, {bool reviewUnblocks = false}) =>
      _startOnce(
        specId,
        () => _runAuto(specId, reviewUnblocks: reviewUnblocks),
      );

  Future<String> _runAuto(int specId, {bool reviewUnblocks = false}) async {
    // SPEC-123 R4: the Autopilot, "Executar tudo" and the palette start
    // without a dialog: a spec with open questions goes to the box.
    await noteOpenQuestions(specId);
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    final spec = orchestrator.autoByDefault
        ? await _ref.read(specsRepoProvider).getById(specId)
        : null;
    if (spec == null) {
      return _runNext(specId, reviewUnblocks: reviewUnblocks);
    }
    // SPEC-101 R5, R14: a spec on the Codex (recorded, or new with the
    // kind "Executar spec" there) runs in Manual; the timeline says why
    // once.
    final sessions = await _ref.read(sessionsRepoProvider).bySpec(specId);
    final provider = specRunProviderFor(
      _ref.read(appSettingsProvider),
      specId,
      last: sessions.lastOrNull,
      workspaceId: spec.workspaceId,
      flows: _ref.read(providerFlowsProvider),
    );
    // SPEC-109 R12: with some rule on the Codex the Orquestrador uses both
    // providers, so a spec that has not started yet goes in Automático.
    final fresh =
        sessions.isEmpty &&
        recordedSpecProvider(_ref.read(appSettingsProvider), specId) == null;
    if (!isClaudeCode(provider) && !(fresh && orchestrator.usesCodex)) {
      final id = await _runNext(
        specId,
        reviewUnblocks: reviewUnblocks,
        provider: provider,
      );
      final settings = _ref.read(appSettingsProvider.notifier);
      final key = 'spec.$specId.autoManualNote';
      if (settings.get(key) != '1') {
        await settings.set(key, '1');
        await _manager.note(id, autoOnlyClaudeNote);
      }
      return id;
    }
    _checkPlanLock(spec);
    final repo = _ref.read(specStepsRepoProvider);
    final rows = await repo.bySpec(specId);
    final steps = stepsOf(spec, rows);
    final classifier = _ref.read(stepClassifierProvider.notifier);
    StepClassifierResult result;
    try {
      result = await classifier.classify(spec, steps, rows: rows);
    } finally {
      classifier.cancel(specId);
    }
    if (result.error == null) {
      await storePlanEntries(
        repo,
        specId,
        buildStepPlan(
          spec: spec,
          steps: steps,
          kinds: result.kinds,
          prefs: orchestrator,
        ),
      );
      await storeReviewRule(
        _ref.read(appSettingsProvider.notifier),
        specId,
        null,
      );
      return _runNext(
        specId,
        reviewUnblocks: reviewUnblocks,
        provider: 'claude',
      );
    }
    await clearStoredPlan(repo, specId);
    final prefs = _ref.read(runPrefsProvider);
    final manualClaude = isClaudeCode(provider);
    final model = prefs.model(RunKind.session);
    final effort = prefs.effort(RunKind.session);
    final id = await _runNext(
      specId,
      reviewUnblocks: reviewUnblocks,
      provider: provider,
      model: manualClaude ? model : null,
      effort: !manualClaude || effort.isEmpty ? null : effort,
    );
    await _manager.note(
      id,
      'Orquestrador: não deu para classificar as etapas (${result.error}); '
      'a spec roda com o modelo de Sessões'
      '${manualClaude ? ' ($model)' : ' do ${planProviderLabel(provider)}'}.',
      error: true,
    );
    return id;
  }

  // --- best-of-N (F15) -------------------------------------------------------

  /// What one attempt runs with (SPEC-108 R11): its own choice over the
  /// configuration of the run, or over the defaults of its provider when
  /// it is another one. The mode is the run's, or the one preferred for
  /// that provider; the Codex runs in Editar or YOLO (SPEC-101 R4).
  _AttemptRun _attemptRun(
    DuelAttempt a, {
    required String provider,
    required String model,
    required String? effort,
    required ClaudePermissionMode mode,
  }) {
    final settings = _ref.read(appSettingsProvider);
    final same = a.provider == provider;
    final preferred = same
        ? mode
        : ClaudePermissionMode.fromCli(
            settings[permissionModePreferenceKey(a.provider)],
          );
    if (!isClaudeCode(a.provider)) {
      final m = codexRunModel(
        settings,
        requested: a.model ?? (same ? model : null),
      );
      return (
        provider: a.provider,
        model: m,
        effort: codexRunEffort(
          settings,
          m,
          requested: a.effort ?? (same ? effort : null),
        ),
        mode: codexRunMode(
          preferred,
          sandbox:
              _ref
                  .read(providerAvailabilityProvider(a.provider))
                  .value
                  ?.sandboxWarning ==
              null,
        ),
      );
    }
    return (
      provider: a.provider,
      model:
          a.model ??
          (same
              ? model
              : providerModelFrom(
                  _ref.read(runPrefsProvider),
                  settings,
                  a.provider,
                  RunKind.session,
                )),
      effort: a.effort ?? (same ? effort : null),
      mode: preferred ?? ClaudePermissionMode.defaultMode,
    );
  }

  /// Two temporary worktrees from the spec's HEAD, one session in each;
  /// returns the first session's id.
  Future<String> _startDuel(
    Spec spec,
    Workspace ws,
    ProjectConfig config, {
    required ({String path, String branch, String? base}) specWorktree,
    required List<String> todo,
    required NewSessionRequest Function({
      required String path,
      required String branch,
      String suffix,
      int? duelId,
      Map<String, String>? environment,
      DuelAttempt? attempt,
    })
    request,
    DuelAttempts? attempts,
  }) async {
    final factory = _ref.read(gitServiceFactoryProvider);
    final root = factory(ws.path);
    final base = await factory(specWorktree.path).headSha();
    if (base == null) {
      throw const SpecRunException('O worktree da spec não tem commits.');
    }
    // Each attempt gets its own PROMPTORIUM_PORT, outside the indices of the
    // live spec worktrees (A and B run at the same time).
    final used = [
      for (final o
          in await _ref.read(specsRepoProvider).watchByWorkspace(ws.id).first)
        if (o.worktreePath != null) o.worktreeIndex,
    ];
    final indexA = nextWorktreeIndex(used);
    final indexB = nextWorktreeIndex([...used, indexA]);
    final created = <CreatedWorktree>[];
    final envs = <Map<String, String>>[];
    try {
      for (final (v, index) in [('a', indexA), ('b', indexB)]) {
        final wt = await root.addWorktree(
          sessionSlug(
            '${spec.code.toLowerCase()} $v',
            _ref.read(sessionIdGeneratorProvider)(),
          ),
          baseBranch: specWorktree.branch,
        );
        created.add(wt);
        final env = worktreeEnvironment(
          root: ws.path,
          worktree: wt.path,
          specCode: spec.code,
          port: config.worktree.basePort == null
              ? null
              : config.worktree.basePort! + index,
        );
        envs.add(env);
        final r =
            await WorktreeSetup(
              root: root,
              shell: _ref.read(shellRunnerProvider),
            ).run(
              wt.path,
              copy: config.worktree.copy,
              prepare: config.worktree.prepare,
              timeout: config.gate.timeout,
              environment: env,
            );
        if (!r.ok) {
          throw SpecRunException(
            'Falha ao preparar o worktree $v: '
            '${tailLines(r.prepare!.output, 5)}',
          );
        }
      }
    } catch (e) {
      for (final wt in created) {
        await _dropWorktree(root, wt.path, wt.branch);
      }
      if (e is SpecRunException) rethrow;
      throw SpecRunException('Falha ao criar os worktrees A/B: $e');
    }
    final duels = _ref.read(specDuelsRepoProvider);
    final duel = await duels.insert(
      SpecDuelsCompanion.insert(
        specId: spec.id,
        steps: todo.join(','),
        baseSha: base,
        worktreeA: created[0].path,
        worktreeB: created[1].path,
        branchA: created[0].branch,
        branchB: created[1].branch,
      ),
    );
    final a = await _manager.create(
      request(
        path: created[0].path,
        branch: created[0].branch,
        suffix: ' · A',
        duelId: duel.id,
        environment: envs[0],
        attempt: attempts?.a,
      ),
    );
    final b = await _manager.create(
      request(
        path: created[1].path,
        branch: created[1].branch,
        suffix: ' · B',
        duelId: duel.id,
        environment: envs[1],
        attempt: attempts?.b,
      ),
    );
    await duels.update(
      duel.id,
      SpecDuelsCompanion(sessionA: Value(a), sessionB: Value(b)),
    );
    return a;
  }

  Future<void> _dropWorktree(
    GitService root,
    String path,
    String branch,
  ) async {
    try {
      await root.removeWorktree(path, force: true);
    } on GitException catch (e) {
      debugPrint('worktree $path não removido — $e');
    }
    try {
      await root.deleteBranch(branch, force: true);
    } on GitException catch (e) {
      debugPrint('branch $branch não removida — $e');
    }
  }

  /// End of an attempt's turn: its gate (when the project has one and the
  /// marker came) is stored; both done → the user compares.
  Future<void> _duelResult(Session s, Result r) async {
    final duels = _ref.read(specDuelsRepoProvider);
    final duel = await duels.getById(s.duelId!);
    if (duel == null || duel.state != 'rodando') return;
    final isA = duel.sessionA == s.id;
    final steps = parseSessionSteps(s.steps);
    final marked = r.isSuccess ? parseStepMarker(r.result) : const <String>{};
    final config = await _config(s.workspaceId);
    final spec = await _ref.read(specsRepoProvider).getById(duel.specId);
    if (spec == null) return;
    final views = stepsOf(
      spec,
      await _ref.read(specStepsRepoProvider).bySpec(spec.id),
    );
    GateReport report;
    if (!steps.every(marked.contains)) {
      report = GateReport(
        at: DateTime.now(),
        checks: const [
          GateCheck(
            name: 'marcador',
            ok: false,
            output: 'A sessão terminou sem ETAPA CONCLUÍDA.',
          ),
        ],
      );
    } else if (config != null &&
        config.gateEnabled &&
        !steps.any((x) => _skipsGate(x, views))) {
      await _manager.note(s.id, 'Verificando a tentativa ${isA ? 'A' : 'B'}…');
      report =
          await StepGate(
            git: _ref.read(gitServiceFactoryProvider)(s.worktreePath),
            shell: _ref.read(shellRunnerProvider),
          ).run(
            specCode: spec.code,
            steps: steps,
            startSha: duel.baseSha,
            config: config,
            baseline: await testBaseline(spec.id),
          );
      await _manager.note(s.id, gateNote(report), error: !report.ok);
    } else {
      report = GateReport(at: DateTime.now(), checks: const []);
    }
    await duels.update(
      duel.id,
      isA
          ? SpecDuelsCompanion(reportA: Value(report.encode()))
          : SpecDuelsCompanion(reportB: Value(report.encode())),
    );
    final now = (await duels.getById(duel.id))!;
    if (now.reportA != null && now.reportB != null) {
      await duels.update(
        duel.id,
        const SpecDuelsCompanion(state: Value('pronto')),
      );
      for (final step in steps) {
        await _ref
            .read(specStepsRepoProvider)
            .set(spec.id, step, StepStatus.needsInput);
      }
      unawaited(
        _ref
            .read(appNotifierProvider)
            .show(
              'Comparar A/B',
              '${spec.code}: as duas tentativas terminaram.',
            ),
      );
      // SPEC-124 R3, D8: with "Pedir parecer sozinho" on, the judge reads
      // the attempts; the choice stays the person's.
      unawaited(
        _ref
            .read(duelJudgeProvider.notifier)
            .onDuelReady(duel.id)
            .catchError((Object e) => debugPrint('juiz do duelo — $e')),
      );
    }
  }

  /// "Escolher A/B": the chosen attempt goes into the spec's branch, both
  /// temporary worktrees go away and the spec continues.
  Future<void> chooseDuel(int duelId, String variant) async {
    final duels = _ref.read(specDuelsRepoProvider);
    final duel = await duels.getById(duelId);
    if (duel == null || duel.state == 'escolhido') return;
    final spec = await _ref.read(specsRepoProvider).getById(duel.specId);
    final ws = spec == null
        ? null
        : await _ref.read(workspacesRepoProvider).getById(spec.workspaceId);
    if (spec?.worktreePath == null || ws == null) {
      throw const SpecRunException('A spec não tem worktree.');
    }
    final a = variant == 'A';
    final branch = a ? duel.branchA : duel.branchB;
    final session = a ? duel.sessionA : duel.sessionB;
    for (final id in [duel.sessionA, duel.sessionB]) {
      if (id != null) await _manager.release(id);
    }
    final factory = _ref.read(gitServiceFactoryProvider);
    final specGit = factory(spec!.worktreePath!);
    try {
      try {
        await specGit.git(['merge', '--ff-only', branch]);
      } on GitException {
        await specGit.git(['merge', '--no-edit', branch]);
      }
    } on GitException catch (e) {
      // A conflicted merge must not leave the spec worktree half-merged.
      try {
        await specGit.git(['merge', '--abort']);
      } on GitException {
        // No merge in progress.
      }
      throw SpecRunException('Falha ao trazer a tentativa $variant: $e');
    }
    final root = factory(ws.path);
    await _dropWorktree(root, duel.worktreeA, duel.branchA);
    await _dropWorktree(root, duel.worktreeB, duel.branchB);
    await duels.update(
      duel.id,
      SpecDuelsCompanion(
        state: const Value('escolhido'),
        chosen: Value(variant),
        // SPEC-124 R11: whether the choice followed the verdict.
        verdict: Value(switch (duelVerdictOf(duel)) {
          final v? => jsonEncode(v.choose(variant).toJson()),
          null => duel.verdict,
        }),
      ),
    );
    final steps = parseSessionSteps(duel.steps);
    final repo = _ref.read(specStepsRepoProvider);
    final report = a ? duel.reportA : duel.reportB;
    await repo.setGate(spec.id, steps, report: report);
    for (final step in steps) {
      await repo.set(spec.id, step, StepStatus.done, sessionId: session);
    }
    await _closeRequirements(spec.id, steps, sessionId: session);
    for (final id in [duel.sessionA, duel.sessionB]) {
      if (id == null) continue;
      await _ref
          .read(sessionsRepoProvider)
          .setStatus(id, SessionStatus.stopped);
    }
    final chosen = session == null
        ? null
        : await _ref.read(sessionsRepoProvider).getById(session);
    if (chosen != null) await _continue(chosen);
  }

  /// "Descartar A/B": both attempts go away; the steps are pending again.
  Future<void> discardDuel(int duelId) async {
    final duels = _ref.read(specDuelsRepoProvider);
    final duel = await duels.getById(duelId);
    if (duel == null) return;
    final spec = await _ref.read(specsRepoProvider).getById(duel.specId);
    final ws = spec == null
        ? null
        : await _ref.read(workspacesRepoProvider).getById(spec.workspaceId);
    for (final id in [duel.sessionA, duel.sessionB]) {
      if (id == null) continue;
      await _manager.release(id);
      await _ref
          .read(sessionsRepoProvider)
          .setStatus(id, SessionStatus.stopped);
    }
    if (ws != null) {
      final root = _ref.read(gitServiceFactoryProvider)(ws.path);
      await _dropWorktree(root, duel.worktreeA, duel.branchA);
      await _dropWorktree(root, duel.worktreeB, duel.branchB);
    }
    await duels.update(
      duel.id,
      const SpecDuelsCompanion(state: Value('descartado')),
    );
    if (spec != null) {
      await _ref
          .read(specStepsRepoProvider)
          .reset(spec.id, parseSessionSteps(duel.steps));
    }
  }

  /// First run in a new worktree: `copiar:` and `preparar:` of the config
  /// (the card shows "Preparando worktree…"). Failure keeps the worktree
  /// unprepared: "Tentar de novo" runs it again.
  Future<void> _prepare(
    Spec spec,
    Workspace ws,
    String worktree,
    ProjectConfig config,
    Map<String, String> env,
  ) async {
    final wc = config.worktree;
    final prep = _ref.read(worktreePrepProvider.notifier);
    if (wc.copy.isNotEmpty || wc.prepare != null) {
      prep.set(spec.id, const WorktreePrep(running: true));
      final r =
          await WorktreeSetup(
            root: _ref.read(gitServiceFactoryProvider)(ws.path),
            shell: _ref.read(shellRunnerProvider),
          ).run(
            worktree,
            copy: wc.copy,
            prepare: wc.prepare,
            timeout: config.gate.timeout,
            environment: env,
          );
      if (!r.ok) {
        prep.set(
          spec.id,
          WorktreePrep(error: r.prepare!.output, command: wc.prepare),
        );
        throw SpecRunException(
          'Falha ao preparar o worktree (${wc.prepare}): '
          '${tailLines(r.prepare!.output, 5)}',
        );
      }
    }
    prep.set(spec.id, null);
    await _ref.read(specsRepoProvider).setPrepared(spec.id, DateTime.now());
  }

  /// The spec's worktree: the stored one when it still exists, else a new
  /// `pr/spec-003-<slug>-<tail>` from the root's current branch.
  Future<({String path, String branch, String? base})> _worktree(
    Workspace ws,
    Spec spec, {
    String? baseBranch,
  }) async {
    final git = _ref.read(gitServiceFactoryProvider)(ws.path);
    if (spec.worktreePath != null && spec.branch != null) {
      final known = await git.listWorktrees();
      if (known.any(
            (w) => samePath(w.path, spec.worktreePath!) && !w.prunable,
          ) &&
          await Directory(spec.worktreePath!).exists()) {
        return (
          path: spec.worktreePath!,
          branch: spec.branch!,
          base: spec.baseBranch,
        );
      }
    }
    try {
      final base = baseBranch ?? await git.currentBranch();
      final id = _ref.read(sessionIdGeneratorProvider)();
      final created = await git.addWorktree(
        sessionSlug(
          '${spec.code.toLowerCase()} ${slugify(spec.title, maxLength: 24)}',
          id,
        ),
        baseBranch: baseBranch,
      );
      final others = await _ref
          .read(specsRepoProvider)
          .watchByWorkspace(ws.id)
          .first;
      await _ref
          .read(specsRepoProvider)
          .setWorktree(
            spec.id,
            path: created.path,
            branch: created.branch,
            baseBranch: base,
            index: nextWorktreeIndex([
              for (final o in others)
                if (o.id != spec.id && o.worktreePath != null) o.worktreeIndex,
            ]),
          );
      await _ref.read(specsRepoProvider).setPrepared(spec.id, null);
      return (path: created.path, branch: created.branch, base: base);
    } on GitException catch (e) {
      throw SpecRunException('Falha ao criar o worktree da spec: $e');
    }
  }

  /// Where [steps] start: `HEAD` of the worktree (the gate looks for their
  /// commit after it), kept also as `refs/promptorium/<spec>/<step>-inicio`,
  /// and the uncommitted files, untracked ones included ([GitService.snapshot],
  /// kept as `<step>-estado`) — the checkpoint of "Voltar ao início da etapa".
  Future<void> _markStart(
    Spec spec,
    String worktree,
    List<String> steps,
  ) async {
    String? sha, stash;
    final git = _ref.read(gitServiceFactoryProvider)(worktree);
    try {
      sha = await git.headSha();
      stash = await git.snapshot();
      for (final step in steps) {
        if (sha != null) {
          await git.updateRef(checkpointRef(spec.code, step), sha);
        }
        if (stash != null) {
          await git.updateRef(checkpointStateRef(spec.code, step), stash);
        }
      }
    } on GitException catch (e) {
      debugPrint('${spec.code}: início da etapa não gravado — $e');
    }
    // SPEC-084 R17: the first turn of the step reuses this snapshot.
    if (sha != null) {
      _ref.read(restoreServiceProvider).offerCheckpoint(worktree, sha, stash);
    }
    await _ref
        .read(specStepsRepoProvider)
        .markStart(spec.id, steps, sha: sha, stash: stash);
  }

  // --- checkpoint ------------------------------------------------------------

  /// [step] and every step after it in the file: what going back to the
  /// start of [step] undoes.
  Future<(Spec, List<StepView>, SpecStep)> _rewindTarget(
    int specId,
    String step,
  ) async {
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (spec == null) throw const SpecRunException('Spec não encontrada.');
    if (spec.worktreePath == null) {
      throw SpecRunException('${spec.code} não tem worktree (já mergeada?).');
    }
    final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
    final row = rows.where((r) => r.step == step).firstOrNull;
    if (row?.startSha == null) {
      throw SpecRunException('$step não tem ponto de início gravado.');
    }
    final steps = stepsOf(spec, rows);
    final i = steps.indexWhere((s) => s.id == step);
    return (spec, steps.sublist(i < 0 ? 0 : i), row!);
  }

  /// What "Voltar ao início da etapa" would discard: commits after the
  /// start, uncommitted files and the steps that go back to pending.
  Future<RewindPreview> rewindPreview(int specId, String step) async {
    final (spec, after, row) = await _rewindTarget(specId, step);
    final git = _ref.read(gitServiceFactoryProvider)(spec.worktreePath!);
    try {
      return RewindPreview(
        commits: await git.subjectsSince(row.startSha!),
        files: [for (final e in await git.status()) e.path],
        steps: [
          for (final s in after)
            if (s.status != StepStatus.pending || s.id == step) s.id,
        ],
        restoresStash: row.startStash != null,
      );
    } on GitException catch (e) {
      throw SpecRunException('Não foi possível ler o worktree: $e');
    }
  }

  /// "Voltar ao início da etapa": stops the spec's live session, resets the
  /// worktree to the step's start (plus the changes that were uncommitted
  /// then) and turns [step] and the later steps back to pending, with the
  /// requirements of the sub-steps among them.
  Future<void> rewind(int specId, String step) async {
    final (spec, after, row) = await _rewindTarget(specId, step);
    for (final s in await _ref.read(sessionsRepoProvider).bySpec(specId)) {
      if (_manager.isAlive(s.id)) await _manager.release(s.id);
      if (!s.status.isTerminal) {
        await _ref
            .read(sessionsRepoProvider)
            .setStatus(s.id, SessionStatus.stopped);
      }
    }
    final git = _ref.read(gitServiceFactoryProvider)(spec.worktreePath!);
    try {
      await git.resetHard(row.startSha!);
      if (row.startStash != null) await git.restoreSnapshot(row.startStash!);
    } on GitException catch (e) {
      throw SpecRunException('Falha ao voltar o worktree: $e');
    }
    await _ref.read(specStepsRepoProvider).reset(specId, {
      for (final s in after) ...[s.id, parentOf(s.id)],
    });
    if (spec.stage == SpecStage.review) {
      await _ref.read(specsRepoProvider).setStage(specId, SpecStage.running);
    }
    // P1: the next Executar starts from the last session's provider.
    await _clearRunProvider(specId);
    // SPEC-109 R8: the person acted (or the step goes on elsewhere).
    await _ref.read(quotaDiverterProvider).setWait(specId, null);
  }

  /// "Refazer etapa": [rewind], then a new session for the step with the
  /// previous attempt (last answer and gate) in the prompt, with the model
  /// the step used last (an escalated one included, SPEC-035 R20).
  Future<String> redo(int specId, String step) async {
    final previous = await _previousAttempt(specId, step);
    final sessions = await _ref.read(sessionsRepoProvider).bySpec(specId);
    final row = await _ref.read(specStepsRepoProvider).byStep(specId, step);
    final last =
        sessions.where((s) => s.id == row?.sessionId).firstOrNull ??
        sessions.lastOrNull;
    final auto = runsInAuto(
      await _ref.read(specStepsRepoProvider).bySpec(specId),
    );
    await rewind(specId, step);
    // SPEC-101 R7: the same provider and, on the Codex, the step's model.
    return runNext(
      specId,
      provider: last?.provider,
      mode: ClaudePermissionMode.fromCli(last?.permissionMode),
      model: last?.model,
      effort: last?.effort,
      ignoreBlockers: true,
      previousAttempt: previous,
      // In Automático the provider goes too (SPEC-109 R10).
      keepModel: last != null && (isClaudeCode(last.provider) || auto),
    );
  }

  /// Most characters of the diff of a failed attempt sent to the next rung.
  static const escalationDiffChars = 12000;

  /// Last answer of the step's session and its last gate, for the prompt of
  /// "Refazer etapa"; with [diff], also what the attempt changed since the
  /// start of the step (the escalation, SPEC-035 R10).
  Future<String?> _previousAttempt(
    int specId,
    String step, {
    bool diff = false,
  }) async {
    final row = (await _ref.read(specStepsRepoProvider).bySpec(specId))
        .where((r) => r.step == step)
        .firstOrNull;
    if (row == null) return null;
    final b = StringBuffer();
    if (row.sessionId case final id?) {
      final events = await _ref.read(sessionsRepoProvider).events(id);
      final result = events
          .where((e) => e.type.startsWith('result'))
          .lastOrNull;
      if (result != null) {
        try {
          final j = jsonDecode(result.json);
          final text = j is Map ? '${j['result'] ?? ''}'.trim() : '';
          if (text.isNotEmpty) {
            b
              ..writeln('Última resposta:')
              ..writeln(_clip(text, 1500));
          }
        } on FormatException {
          // ignore
        }
      }
    }
    final gate = GateReport.decode(row.gateReport);
    if (gate != null && !gate.ok) {
      b.writeln('Verificação falhou: ${gate.summary}.');
      for (final c in gate.failures) {
        b
          ..writeln('${c.label}:')
          ..writeln(tailLines(c.output, 20));
      }
    }
    final spec = diff && row.startSha != null
        ? await _ref.read(specsRepoProvider).getById(specId)
        : null;
    if (spec?.worktreePath case final path?) {
      try {
        final d = await _ref
            .read(gitServiceFactoryProvider)(path)
            .diff(base: row.startSha);
        if (d.trim().isNotEmpty) {
          b
            ..writeln()
            ..writeln('Diff da tentativa (contra o início da etapa):')
            ..writeln('```diff')
            ..writeln(_clip(d.trimRight(), escalationDiffChars))
            ..writeln('```');
        }
      } on GitException catch (e) {
        debugPrint('${spec!.code} $step: diff da tentativa não lido — $e');
      }
    }
    final text = b.toString().trim();
    return text.isEmpty ? null : text;
  }

  static String _clip(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  // --- session events (SessionManager) ---------------------------------------

  Future<Session?> _specSession(String id) async {
    final s = await _ref.read(sessionsRepoProvider).getById(id);
    return s?.specId == null ? null : s;
  }

  /// Running / waiting approval: its steps run, the card is in execution.
  Future<void> onActive(String sessionId) => _guard(sessionId, () async {
    // SPEC-073 R7 (P3): fixing the CI is upkeep of the PR; the spec stays
    // in Review.
    if (_ref.read(ciFixerProvider.notifier).isFixing(sessionId)) return;
    final s = await _specSession(sessionId);
    if (s == null) return;
    final steps = _ref.read(specStepsRepoProvider);
    final rows = {for (final r in await steps.bySpec(s.specId!)) r.step: r};
    for (final step in parseSessionSteps(s.steps)) {
      if (rows[step]?.status == StepStatus.done) continue;
      await steps.set(
        s.specId!,
        step,
        StepStatus.running,
        sessionId: sessionId,
      );
    }
    final spec = await _ref.read(specsRepoProvider).getById(s.specId!);
    if (spec != null && spec.stage != SpecStage.running) {
      await _ref.read(specsRepoProvider).setStage(spec.id, SpecStage.running);
    }
  });

  /// End of a turn: steps named in `ETAPA CONCLUÍDA` are done (after the
  /// gate, when the project has one), the others of the session wait for
  /// the user. A sub-step skips the gate unless it is the last of its
  /// requirement (SPEC-033 R16). All steps done → Review; this session's
  /// steps done and auto-advance on → next session.
  Future<void> onResult(
    String sessionId,
    Result r,
  ) => _guard(sessionId, () async {
    if (_ref.read(ciFixerProvider.notifier).isFixing(sessionId)) return;
    final s = await _specSession(sessionId);
    if (s == null) return;
    if (s.duelId != null) {
      // An attempt of a best-of-N: the user picks the winner.
      unawaited(Future<void>.microtask(() => _duelResult(s, r)));
      return;
    }
    final specId = s.specId!;
    final mine = parseSessionSteps(s.steps);
    final marked = r.isSuccess ? parseStepMarker(r.result) : const <String>{};
    final repo = _ref.read(specStepsRepoProvider);
    final rows = {for (final x in await repo.bySpec(specId)) x.step: x};
    final config = await _config(s.workspaceId);
    final gated = config != null && config.gateEnabled;
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    final views = spec == null
        ? const <StepView>[]
        : stepsOf(spec, rows.values);
    for (final text in parseSuggestions(r.result)) {
      await _ref
          .read(specSuggestionsRepoProvider)
          .add(
            specId: specId,
            body: text,
            sessionId: sessionId,
            steps: s.steps,
          );
    }
    await _piggyback(s, specId, r.result);
    if (parseLearning(r.isSuccess ? r.result : null) case final l?) {
      final ws = await _ref.read(workspacesRepoProvider).getById(s.workspaceId);
      if (ws != null) {
        await ProjectMemory.record(
          ws.path,
          MemoryEntry(
            text: l,
            origin: '${spec?.code ?? 'spec'} ${mine.join(', ')}',
            date: DateTime.now(),
          ),
        );
      }
    }
    if (!isClaudeCode(s.provider) &&
        config != null &&
        config.git.markAgentCommits) {
      await _trailerCheck(s, [for (final m in mine) ?rows[m]]);
    }
    // A `corrigir` turn that ended without the marker still goes to the
    // gate: the failed check, not the marker, says if it worked.
    final retried = <String>{
      if (r.isSuccess && gated)
        for (final MapEntry(:key, :value) in _trails.entries)
          if (key.startsWith('$specId/')) ...value.awaiting,
    }.intersection(mine.toSet());
    // The `corrigir` turn ended, well or not: its steps stop waiting for
    // it. After an error the step waits for the person, and a later turn
    // without the marker must not resume the ladder on its own.
    for (final MapEntry(:key, :value) in _trails.entries) {
      if (!key.startsWith('$specId/') || value.awaiting.isEmpty) continue;
      value.awaiting = [
        for (final st in value.awaiting)
          if (!mine.contains(st)) st,
      ];
    }
    final unmarked = retried.difference(marked);
    if (unmarked.isNotEmpty) {
      await _manager.note(
        sessionId,
        'Sem ETAPA CONCLUÍDA na correção de ${unmarked.join(', ')}: '
        'verifica mesmo assim.',
      );
    }
    final toVerify = <String>[];
    final passed = <String>[];
    for (final step in mine) {
      if (rows[step]?.status == StepStatus.done) continue;
      final ok = marked.contains(step) || retried.contains(step);
      final verify = ok && gated && !_skipsGate(step, views);
      if (verify) toVerify.add(step);
      if (ok && !verify) passed.add(step);
      await repo.set(
        specId,
        step,
        !ok
            ? StepStatus.needsInput
            : verify
            ? StepStatus.verifying
            : StepStatus.done,
        sessionId: sessionId,
      );
    }
    await _recordRuns(s, passed, StepRunResult.passed);
    if (toVerify.isEmpty && await _quotaStop(s, result: r)) return;
    if (toVerify.isNotEmpty) {
      // Outside the session's event queue: the gate may take minutes and
      // its retry message goes through that queue.
      unawaited(Future<void>.microtask(() => _verify(s, toVerify, config!)));
      return;
    }
    await _closeRequirements(specId, mine, sessionId: sessionId);
    await _continue(s);
  });

  /// Sessions already warned of commits without the trailer (R11).
  final Set<String> _trailerNoted = {};

  /// SPEC-101 R11: a commit of the step without `Promptorium-Agente` (the
  /// sandbox did not pass the variable to `git`) is reported once in the
  /// timeline; the app never writes the trailer afterwards.
  Future<void> _trailerCheck(Session s, List<SpecStep> rows) async {
    if (_trailerNoted.contains(s.id)) return;
    final starts = [for (final r in rows) ?r.startSha];
    if (starts.isEmpty) return;
    try {
      final log = await _ref
          .read(gitServiceFactoryProvider)(s.worktreePath)
          .commitOrigins('${starts.first}..HEAD');
      if (log.commits.every((c) => c.trailer != null)) return;
    } on GitException catch (e) {
      debugPrint('sessão ${s.id}: trailers não conferidos — $e');
      return;
    }
    _trailerNoted.add(s.id);
    await _manager.note(
      s.id,
      'Commits desta etapa sem o trailer do agente: o sandbox do '
      '${capabilitiesFor(s.provider).displayName} não repassou '
      'PROMPTORIUM_AGENTE ao git.',
      error: true,
    );
  }

  /// A sub-step with others still open concludes without the gate: the
  /// requirement is verified as a whole, with the last one (SPEC-033 R16).
  static bool _skipsGate(String step, List<StepView> steps) =>
      isSubStep(step) && !closesRequirement(step, steps);

  /// The requirements of the sub-steps in [steps] whose sub-steps are all
  /// done are done too.
  Future<void> _closeRequirements(
    int specId,
    List<String> steps, {
    String? sessionId,
  }) async {
    final repo = _ref.read(specStepsRepoProvider);
    final rows = subStepRows(await repo.bySpec(specId));
    for (final parent in {
      for (final s in steps)
        if (isSubStep(s)) parentOf(s),
    }) {
      final own = rows.where((r) => parentOf(r.step) == parent);
      if (own.every((r) => r.status == StepStatus.done)) {
        await repo.set(specId, parent, StepStatus.done, sessionId: sessionId);
      }
    }
  }

  Future<ProjectConfig?> _config(int workspaceId) async {
    final ws = await _ref.read(workspacesRepoProvider).getById(workspaceId);
    return ws == null ? null : ProjectConfig.loadSync(ws.path);
  }

  /// After a session's steps changed: all steps done → Review (and the
  /// autopilot looks for the next spec); this session's steps done and
  /// auto-advance on → next session.
  Future<void> _continue(Session s) async {
    final specId = s.specId!;
    final repo = _ref.read(specStepsRepoProvider);
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (spec == null) return;
    final steps = stepsOf(spec, await repo.bySpec(specId));
    if (steps.isNotEmpty && steps.every((x) => x.isDone)) {
      await _ref.read(specsRepoProvider).setStage(specId, SpecStage.review);
      // P1: the run ends at Review; `REVn` and Corrigir CI go on in the
      // spec's sessions, which keep their provider.
      await _clearRunProvider(specId);
      final config = await _config(spec.workspaceId);
      if (config != null && config.reviewer.enabled) {
        // The automatic reviewer goes first (F5); the user's Review after.
        await _ref
            .read(specsRepoProvider)
            .setReview(specId, phase: ReviewPhase.auto);
        unawaited(
          Future<void>.microtask(
            () => _ref.read(autoReviewerProvider).review(specId),
          ),
        );
      }
      unawaited(
        Future<void>.microtask(
          () => _ref.read(autopilotProvider.notifier).tick(spec.workspaceId),
        ),
      );
      return;
    }
    final mineDone = parseSessionSteps(s.steps)
        .every((step) => steps.any((x) => x.id == step && x.isDone));
    if (mineDone && spec.autoAdvance) {
      // Outside the session's event queue: releasing its process (or
      // sending to it) waits for that queue.
      unawaited(
        Future<void>.microtask(() async {
          // SPEC-076 R8, P10: "Pausar após o turno" holds the next step.
          if (_ref.read(pauseAfterTurnProvider.notifier).take(s.id)) {
            await _manager.note(
              s.id,
              'Pausada após o turno: a próxima etapa não começou.',
            );
            return;
          }
          if (!await _continueHere(s, spec, steps)) await _advance(s);
        }),
      );
    }
  }

  /// Sends the next step to [s] itself when its context is below the
  /// limit, it is alive, it is Claude and its gate passed at the first try
  /// (SPEC-017 R4), unless a sub-step is involved: each one has its own
  /// session (SPEC-033 R16). The decision goes to its timeline. False = a
  /// new session (as before).
  Future<bool> _continueHere(Session s, Spec spec, List<StepView> steps) async {
    final prefs = _ref.read(runPrefsProvider);
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    final stored = await _ref.read(specStepsRepoProvider).bySpec(spec.id);
    // A run recorded on another provider is a Manual one (SPEC-101 R5).
    final planned = isClaudeCode(
      recordedSpecProvider(_ref.read(appSettingsProvider), spec.id) ??
          (runsInAuto(stored) ? 'claude' : s.provider),
    );
    final todo = nextSteps(
      steps,
      singleSessionMax: prefs.singleSessionMaxSteps,
      plans: planned ? _plans(steps, stored, orchestrator) : const {},
    );
    if (todo.isEmpty) return false;
    final ids = todo.join(', ');
    // SPEC-101 R10, P2: the limit of Execução de specs, and on the Codex
    // at most 70% of the window its model reports.
    final configured = prefs.continueContextTokens;
    final window = isClaudeCode(s.provider)
        ? null
        : _manager.contextWindow(s.id);
    final limit = effectiveContinueLimit(
      configured,
      provider: s.provider,
      window: window,
    );
    final context = _manager.contextTokens(s.id);
    final rows = {for (final x in stored) x.step: x};
    // SPEC-035 R8 / R13: another model or effort is another session (an
    // escalated session goes back to the plan too).
    final own = planned ? stepRunPlan(todo.first, stored, orchestrator) : null;
    // SPEC-109 R6, R7: the boundary of the step. A step that has to wait
    // for quota goes to [_advance], which says it.
    final decision = own == null
        ? null
        : await _ref.read(quotaDiverterProvider).decide(own);
    final plan = decision == null ? null : decision.rule ?? own!.rule;
    final current = StepRule(s.model, s.effort ?? '', provider: s.provider);
    String k(int tokens) => '${(tokens / 1000).round()} mil';
    final why = [...todo, ...parseSessionSteps(s.steps)].any(isSubStep)
        ? 'cada subetapa roda numa sessão própria'
        : decision != null && decision.waits
        ? 'a cota acabou'
        : decision != null && decision.diverted && plan != current
        ? decision.why(own!.rule.provider)
        : plan != null && plan != current
        ? 'o plano muda de ${current.labelBeside(plan)} para '
              '${plan.labelBeside(current)}'
        : limit <= 0
        ? 'continuar na mesma sessão está desligado'
        : !_manager.isAlive(s.id)
        ? 'a sessão foi encerrada'
        : parseSessionSteps(s.steps)
              .any((step) => (rows[step]?.gateAttempts ?? 0) > 0)
        ? 'a verificação precisou de reenvio'
        : context == null
        ? 'sem medição do contexto'
        : context >= limit
        ? 'contexto ${k(context)} passou do limite de ${k(limit)}'
        : null;
    if (why != null) {
      await _manager.note(s.id, '$ids vai para uma sessão nova: $why.');
      return false;
    }
    if (await _ref
        .read(autopilotProvider.notifier)
        .checkBudget(s.workspaceId)) {
      return true;
    }
    final ws = await _ref.read(workspacesRepoProvider).getById(s.workspaceId);
    final text = ws == null
        ? null
        : await _ref.read(specServiceProvider).read(ws, spec);
    if (ws == null || text == null) return false;
    await _manager.note(
      s.id,
      window == null
          ? '$ids continua nesta sessão (contexto ${k(context!)} de '
                '${k(limit)}).'
          : '$ids continua nesta sessão (contexto ${k(context!)} de '
                '${k(window)}, limite efetivo ${k(limit)}).',
    );
    await _markStart(spec, s.worktreePath, todo);
    final all = [...parseSessionSteps(s.steps), ...todo];
    await _manager.setSteps(
      s.id,
      all.join(','),
      specSessionTitle(spec, steps, all),
    );
    for (final step in todo) {
      await _ref
          .read(specStepsRepoProvider)
          .set(spec.id, step, StepStatus.running, sessionId: s.id);
    }
    await _manager.send(
      s.id,
      specContinuePrompt(
        spec: spec,
        specText: text,
        steps: steps,
        todo: todo,
        testCommand: ProjectConfig.loadSync(ws.path).testCommand,
      ),
    );
    return true;
  }

  GatesRunning get _gates => _ref.read(gateRunningProvider.notifier);

  /// Runs the gate of [steps] (marked by the agent) in the spec's worktree:
  /// passed → done; failed → the reaction ladder of the project decides
  /// (SPEC-119: rerun, fix in the same session, redo, escalate, stop or go
  /// on with the failure). Without `quando-falhar` the ladder is today's:
  /// resend `tentativas` times, then, in Automático, a rung of the model
  /// ladder ([_afterFailure], SPEC-035 R9), then wait for the person. The
  /// last sub-step of a requirement brings its commit; the commands and the
  /// criteria are the requirement's, which is done when the gate passes
  /// (SPEC-033 R16). [escalate] false ("Verificar de novo") only waits: no
  /// automatic reaction.
  Future<void> _verify(
    Session s,
    List<String> steps,
    ProjectConfig config, {
    bool escalate = true,
  }) async {
    final specId = s.specId!;
    if (!_gates.add(specId)) return;
    try {
      final spec = await _ref.read(specsRepoProvider).getById(specId);
      if (spec == null) return;
      final repo = _ref.read(specStepsRepoProvider);
      final rows = {for (final x in await repo.bySpec(specId)) x.step: x};
      final first = rows[steps.first];
      final attempts = first?.gateAttempts ?? 0;
      final requirements = {for (final st in steps) parentOf(st)}.toList();
      await _manager.note(s.id, 'Verificando ${steps.join(', ')}…');
      final ws = await _ref
          .read(workspacesRepoProvider)
          .getById(spec.workspaceId);
      final text = ws == null
          ? null
          : await _ref.read(specServiceProvider).read(ws, spec);
      final gate = StepGate(
        git: _ref.read(gitServiceFactoryProvider)(s.worktreePath),
        shell: _ref.read(shellRunnerProvider),
      );
      final extra = text == null
          ? const <String>[]
          : stepVerifyCommands(text, requirements);
      final environment = ws == null
          ? null
          : worktreeEnvironment(
              root: ws.path,
              worktree: s.worktreePath,
              specCode: spec.code,
            );
      final baseline = await testBaseline(specId);
      var report = await gate.run(
        specCode: spec.code,
        steps: steps,
        startSha: first?.startSha,
        config: config,
        attempt: attempts,
        baseline: baseline,
        extraCommands: extra,
        environment: environment,
      );
      final trail = await _trailOf(specId, steps.first, attempts);
      trail.awaiting = const [];
      while (true) {
        // R11: the open attempt ended with this report.
        await _closeAttempts(s, trail);
        if (report.ok && ws != null) {
          // How long the project's commands take (F8).
          for (final c in report.checks) {
            if (c.command == null || c.name == 'verificar') continue;
            final secs = c.duration.inSeconds;
            if (secs < slowCommandSeconds) continue;
            await ProjectMemory.record(
              ws.path,
              MemoryEntry(
                text: '`${c.command}` (${c.name}) passa em ~$secs s',
                origin: 'verificação',
                date: DateTime.now(),
              ),
              replacing: (e) => e.text.startsWith('`${c.command}` (${c.name})'),
            );
          }
        }
        if (report.ok && text != null) {
          await _checkCriteria(spec, text, requirements);
        }
        await repo.setGate(specId, steps, report: report.encode());
        await _manager.note(s.id, gateNote(report), error: !report.ok);
        if (report.ok) {
          _trails.remove(_trailKey(specId, steps.first));
          await repo.setWaived(specId, steps, report: null);
          for (final step in steps) {
            await repo.set(specId, step, StepStatus.done, sessionId: s.id);
          }
          await _recordRuns(s, steps, StepRunResult.passed);
          await _closeRequirements(specId, steps, sessionId: s.id);
          await _continue(s);
          return;
        }
        final next = await _decide(
          s,
          spec,
          config,
          report,
          trail,
          steps.first,
          react: escalate,
        );
        if (next.decision.reaction != GateReaction.rerun) {
          await _react(s, spec, steps, report, trail, next);
          return;
        }
        // `rerodar` (R2, D4): the command again, without the agent.
        final d = next.decision;
        await _noteAttempt(s, steps, trail, d);
        await repo.setGate(
          specId,
          steps,
          report: report.encode(),
          attempts: trail.fixes,
        );
        await _manager.note(
          s.id,
          'Verificação: ✗ ${report.failures.first.label} · ${d.label}'
          '${d.sameFailure ? ' · mesma falha' : ''} · 0 tokens',
        );
        report = await gate.rerunFrom(
          report,
          config: config,
          extraCommands: extra,
          environment: environment,
          baseline: baseline,
        );
      }
    } catch (e) {
      debugPrint('spec $specId: verificação não concluída — $e');
      for (final step in steps) {
        await _ref
            .read(specStepsRepoProvider)
            .set(specId, step, StepStatus.needsInput);
      }
    } finally {
      _gates.remove(specId);
    }
  }

  // --- política quando o gate falha (SPEC-119) -------------------------------

  /// Automatic attempts of a step's gate, by `specId/step` (the first step
  /// of the session). In memory: the rows of `step_runs` with the reaction
  /// are T3; [_trailOf] rebuilds the count of resends from `gate_attempts`
  /// after a restart.
  final Map<String, _GateTrail> _trails = {};

  static String _trailKey(int specId, String step) => '$specId/$step';

  /// The trail of [step]. `gate_attempts` (the `corrigir` resends) back at 0
  /// (a new session, "Corrigir e verificar", an escalation, the person's
  /// "Voltar ao início") restarts it, except after the ladder's own
  /// `refazer` ([_GateTrail.carry]).
  Future<_GateTrail> _trailOf(int specId, String step, int stored) async {
    final key = _trailKey(specId, step);
    var trail = _trails[key];
    if (trail != null && stored == 0 && trail.attempts.isNotEmpty) {
      if (trail.carry) {
        trail.carry = false;
      } else {
        // After the ladder's `escalar` the new model starts the ladder
        // again (as today's resends), but the cap keeps counting (R7).
        final old = trail;
        final spent = old.escalated ? old.spent : 0;
        trail = _GateTrail()
          .._closed = spent
          // The escalated session is the attempt: it counts whole, and the
          // open `escalar` row ends at its first gate.
          ..countWhole = old.escalated
          ..openRows.addAll(old.escalated ? old.openRows : const [])
          ..openSpent = old.escalated ? old.openSpent : 0
          ..openLabel = old.escalated ? old.openLabel : ''
          ..openReaction = old.escalated ? old.openReaction : null;
        _trails[key] = trail;
      }
    }
    if (trail == null) {
      trail = _GateTrail();
      if (stored > 0) {
        // App restarted in the middle: the attempts already made count.
        try {
          trail.attempts.addAll(
            restoredGateAttempts(
              await _ref.read(stepRunsRepoProvider).bySpec(specId),
              step,
              stored,
            ),
          );
        } catch (e) {
          debugPrint('spec $specId: tentativas de $step não lidas — $e');
          trail.attempts.addAll(restoredGateAttempts(const [], step, stored));
        }
      }
      _trails[key] = trail;
    }
    return trail;
  }

  /// What the ladder does now about [report] (R1–R8). [react] false: stop.
  Future<_GateStep> _decide(
    Session s,
    Spec spec,
    ProjectConfig config,
    GateReport report,
    _GateTrail trail,
    String step, {
    required bool react,
  }) async {
    final session = await _ref.read(sessionsRepoProvider).getById(s.id) ?? s;
    trail.see(session);
    final failed = report.failures.first;
    if (!react) {
      return _GateStep(
        GateDecision(
          reaction: GateReaction.stop,
          key: GateKeys.of(failed.name),
          fingerprint: failureFingerprint(failed),
        ),
        stop: const GateStop(GateStopKind.manual),
      );
    }
    final rows = await _ref.read(specStepsRepoProvider).bySpec(spec.id);
    final auto = runsInAuto(rows);
    // R6a: refazer, seguir and escalar only in Automático / Executar tudo.
    final manual =
        !auto && !_ref.read(autopilotProvider.notifier).isOn(spec.workspaceId);
    // Resends rebuilt after a restart count under the failing key.
    final key = GateKeys.of(failed.name);
    final history = [
      for (final a in trail.attempts)
        a.fingerprint.isEmpty && a.key == GateKeys.fallback
            ? GateAttempt(reaction: a.reaction, key: key, fingerprint: '')
            : a,
    ];
    final canEscalate = manual || await _canEscalate(session, step, rows);
    final decision = nextReaction(
      policy: config.gate.onFailure,
      report: report,
      attempts: config.gate.attempts,
      history: history,
      manual: manual,
      canEscalate: canEscalate,
    );
    if (!decision.reaction.callsAgent) {
      // `escalar` skipped for lack of a rung (not by Manual): the stop
      // says why, as before the ladder ("Opus é o topo da escada", R4).
      return _GateStep(
        decision,
        stop: decision.reaction == GateReaction.stop
            ? const GateStop(GateStopKind.ladder)
            : null,
        topOfLadder:
            !canEscalate && decision.skipped.contains(GateReaction.escalate),
      );
    }
    // R8: the 5 h window of the provider about to run. With the desvio by
    // quota on (SPEC-109 R5) and a reserve that can take the turn, the turn
    // that hits the limit goes to the other provider, as today; without
    // one the step stops at `cota-maxima`.
    int? quota;
    DateTime? resetsAt;
    if (!(auto &&
        _ref.read(quotaDiverterProvider).onQuota &&
        await _quotaReserveReady(step, rows))) {
      final w = _ref.read(quotaSnapshotProvider(session.provider))?.window(300);
      final used = w?.usedPercent;
      if (used != null && !planWindowExpired(w!.resetsAt, DateTime.now())) {
        quota = used.round();
        resetsAt = w.resetsAt;
      }
    }
    final why = gateBudgetStopOf(
      next: decision.reaction,
      spentTokens: trail.spent,
      stepTokenCap: config.gate.stepTokenCap,
      quotaMax: config.gate.quotaMax,
      quotaPercent: quota,
      resetsAt: resetsAt,
    );
    if (why == null) return _GateStep(decision);
    return _GateStep(
      GateDecision(
        reaction: GateReaction.stop,
        key: decision.key,
        fingerprint: decision.fingerprint,
        sameFailure: decision.sameFailure,
      ),
      stop: why,
    );
  }

  /// The desvio por cota (SPEC-109 R5) has where to send [step]'s turn: the
  /// reserve of its kind, with quota and available (as [_opinionReserve]).
  Future<bool> _quotaReserveReady(String step, List<SpecStep> rows) async {
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    final plan = stepRunPlan(step, rows, orchestrator);
    if (plan == null) return false;
    final reserve = orchestrator.fallback(plan.kind, from: plan.rule.provider);
    if (reserve == null) return false;
    final diverter = _ref.read(quotaDiverterProvider);
    final out = quotaOut(
      reserve.provider,
      _ref.read(quotaSnapshotProvider(reserve.provider)),
      DateTime.now(),
      hit: diverter.hitOf(reserve.provider),
    );
    return out == null && await diverter.blocked(reserve.provider) == null;
  }

  /// Whether the ladder's `escalar` has a model to go to ([_afterFailure]
  /// would escalate or wait for "Escalar para Opus"): without one the rung
  /// is skipped, not taken as a silent stop.
  Future<bool> _canEscalate(
    Session session,
    String step,
    List<SpecStep> rows,
  ) async {
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    if (orchestrator.maxEscalations == 0) return false;
    final plan = stepRunPlan(step, rows, orchestrator);
    if (plan == null) return false;
    final escalations =
        rows.where((r) => r.step == step).firstOrNull?.escalations ?? 0;
    return nextRung(
          _ruleOf(session, plan.rule),
          escalations,
          orchestrator,
          plan: plan.rule,
          reserve: await _opinionReserve(plan),
        ) !=
        null;
  }

  /// Records an automatic attempt of [steps] (R11, R12): in the trail and
  /// as one `step_runs` row per step, with the reaction, the check and the
  /// fingerprint. The row stays open until the gate runs again
  /// ([_closeAttempts]): then it gets its tokens and its end.
  Future<void> _noteAttempt(
    Session s,
    List<String> steps,
    _GateTrail trail,
    GateDecision decision,
  ) async {
    trail.attempts.add(
      GateAttempt(
        reaction: decision.reaction,
        key: decision.key,
        fingerprint: decision.fingerprint,
      ),
    );
    final result = switch (decision.reaction) {
      GateReaction.rerun => StepRunResult.rerun,
      GateReaction.fix => StepRunResult.retried,
      GateReaction.redo => StepRunResult.redone,
      GateReaction.escalate => StepRunResult.escalated,
      _ => null,
    };
    if (result == null) return;
    try {
      final specId = s.specId!;
      final session = await _ref.read(sessionsRepoProvider).getById(s.id) ?? s;
      final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
      final orchestrator = _ref.read(orchestratorPrefsProvider);
      trail.openSpent = trail.spent;
      trail.openLabel = decision.label;
      trail.openReaction = decision.reaction;
      for (final step in steps) {
        final id = await _ref
            .read(stepRunsRepoProvider)
            .add(
              specId: specId,
              step: step,
              kind: stepRunPlan(step, rows, orchestrator)?.kind.name,
              model: session.model,
              effort: session.effort,
              sessionId: session.id,
              result: result,
              provider: session.provider,
              reaction: decision.reaction.key,
              gateCheck: decision.key,
              fingerprint: decision.fingerprint,
            );
        trail.openRows.add(id);
        await _linkContext(id, session.id);
      }
    } catch (e) {
      debugPrint('sessão ${s.id}: tentativa não gravada — $e');
    }
  }

  /// The gate of [s] ran again: the open attempts end, with the tokens
  /// spent since they started, split among their rows (R11).
  Future<void> _closeAttempts(Session s, _GateTrail trail) async {
    if (trail.openRows.isEmpty) return;
    try {
      final session = await _ref.read(sessionsRepoProvider).getById(s.id) ?? s;
      trail.see(session);
      final rows = [...trail.openRows];
      trail.openRows.clear();
      final rerun = trail.attempts.lastOrNull?.reaction == GateReaction.rerun;
      // An `escalar` row keeps the model that failed (the History counts
      // the escalation there, R12); the new model is the next row's.
      final keepModel = rerun || trail.openReaction == GateReaction.escalate;
      trail.openReaction = null;
      final spent = rerun ? 0 : trail.spent - trail.openSpent;
      final tokens = spent < 0 ? 0 : spent;
      // R11: "Corrigir 1 de 2 · 38 mil tokens" (`rerodar` said its 0 when
      // it ran).
      if (!rerun && trail.openLabel.isNotEmpty) {
        final label = trail.openLabel;
        await _manager.note(
          s.id,
          '${label[0].toUpperCase()}${label.substring(1)} · '
          '${historyTokens(tokens)} tokens',
        );
      }
      for (final id in rows) {
        await _ref
            .read(stepRunsRepoProvider)
            .finishAttempt(
              id,
              tokens: tokens ~/ rows.length,
              model: keepModel ? null : session.model,
              provider: keepModel ? null : session.provider,
              // E2E B7: the session of the row is the one of its record
              // (a `refazer` answered in a new session).
              sessionId: keepModel ? null : session.id,
            );
        // SPEC-121: the run that answered is the session that ran it.
        if (!keepModel) await _linkContext(id, session.id);
      }
    } catch (e) {
      debugPrint('sessão ${s.id}: tentativa não fechada — $e');
    }
  }

  /// Applies a [next] that is not `rerodar` (R2).
  Future<void> _react(
    Session s,
    Spec spec,
    List<String> steps,
    GateReport report,
    _GateTrail trail,
    _GateStep next,
  ) async {
    final specId = spec.id;
    final repo = _ref.read(specStepsRepoProvider);
    final d = next.decision;
    final ids = steps.join(', ');
    if (d.sameFailure && d.skipped.contains(GateReaction.fix)) {
      await _manager.note(s.id, 'Mesma falha: pula para ${d.reaction.key}.');
    }
    switch (d.reaction) {
      case GateReaction.fix:
        await _noteAttempt(s, steps, trail, d);
        await repo.setGate(
          specId,
          steps,
          report: report.encode(),
          attempts: trail.fixes,
        );
        await _ref.read(specsRepoProvider).countGateResend(specId);
        await _manager.note(
          s.id,
          'Reenvio ${d.round} de ${d.of}: a falha de $ids volta para esta '
          'sessão.',
        );
        // The end of this turn runs the gate even without `ETAPA
        // CONCLUÍDA`: otherwise the ladder would stall there.
        trail.awaiting = [...steps];
        await _manager.send(s.id, gateRetryMessage(report, steps));
      case GateReaction.redo:
        await _noteAttempt(s, steps, trail, d);
        trail.carry = true;
        await _manager.note(
          s.id,
          'Refazer ${d.round} de ${d.of}: $ids volta ao início da etapa, '
          'numa sessão nova com a tentativa anterior no prompt.',
        );
        // The end of the session that failed (the attempt has its own row).
        await _recordRuns(s, steps, StepRunResult.redone);
        // The next session needs the gate free.
        _gates.remove(specId);
        await redo(specId, steps.first);
      case GateReaction.escalate:
        await _noteAttempt(s, steps, trail, d);
        trail.escalated = true;
        for (final st in steps) {
          await repo.set(specId, st, StepStatus.needsInput, sessionId: s.id);
        }
        await _afterFailure(s, steps, escalate: true);
      case GateReaction.proceed:
        // D3: done, with the failed report kept; no criteria and no test
        // baseline (R10: both only take passed reports).
        _trails.remove(_trailKey(specId, steps.first));
        await _manager.note(
          s.id,
          'Seguiu com falha · ${report.failures.first.label}: $ids fica '
          'feita, com o relatório da falha para você ver antes do merge.',
          error: true,
        );
        // R9: the failed report waits for the person in "Pronto para
        // merge?".
        await repo.setWaived(specId, steps, report: report.encode());
        for (final st in steps) {
          await repo.set(specId, st, StepStatus.done, sessionId: s.id);
        }
        await _recordRuns(s, steps, StepRunResult.waived);
        await _closeRequirements(specId, steps, sessionId: s.id);
        await _continue(s);
      case GateReaction.stop || GateReaction.rerun:
        // R13: the reason, in the report, for the panel, the modal and the
        // card (a restart keeps it).
        await repo.setGate(
          specId,
          steps,
          report: report
              .withStop(next.stop ?? const GateStop(GateStopKind.ladder))
              .encode(),
        );
        for (final st in steps) {
          await repo.set(specId, st, StepStatus.needsInput, sessionId: s.id);
        }
        // R13: what was tried.
        final summary = trail.attempts.isEmpty
            ? ''
            : gateTrailSummary(
                trail.attempts,
                report,
                sameFailure: d.sameFailure,
              );
        if (next.topOfLadder && next.why == null) {
          // [_afterFailure] says why the step waits (the top of the
          // ladder, no escalation left), as before SPEC-119 (R4).
          if (summary.isNotEmpty) {
            await _manager.note(s.id, 'Tentativas de $ids: $summary.');
          }
          await _afterFailure(s, steps, escalate: true);
          return;
        }
        if (summary.isNotEmpty || next.why != null) {
          await _manager.note(
            s.id,
            '$ids aguarda você'
            '${next.why == null ? '' : ': ${next.why}'}'
            '${summary.isEmpty ? '.' : '. $summary'}',
          );
        }
        await _afterFailure(s, steps, escalate: false);
    }
  }

  // --- escalation (SPEC-035 R9–R13, R16) -------------------------------------

  /// Model and effort [s] runs with (the effort of [plan] when it has none).
  static StepRule _ruleOf(Session s, StepRule plan) =>
      StepRule(s.model, s.effort ?? plan.effort, provider: s.provider);

  /// The rule a second opinion would run with (SPEC-109 R4): the reserve of
  /// the kind, when it is on and the other provider can run the step.
  Future<StepRule?> _opinionReserve(StepRunPlan plan) async {
    final prefs = _ref.read(orchestratorPrefsProvider);
    if (!prefs.secondOpinion) return null;
    final reserve = prefs.fallback(plan.kind, from: plan.rule.provider);
    if (reserve == null) return null;
    final diverter = _ref.read(quotaDiverterProvider);
    final out = quotaOut(
      reserve.provider,
      _ref.read(quotaSnapshotProvider(reserve.provider)),
      DateTime.now(),
      hit: diverter.hitOf(reserve.provider),
    );
    if (out != null || await diverter.blocked(reserve.provider) != null) {
      return null;
    }
    return reserve;
  }

  /// [steps] failed the gate with no resend left and wait for the person.
  /// In Automático, with a rung left, they go up the ladder (R9), or wait
  /// for "Escalar para Opus" (R12); at the top, or with no escalation left,
  /// they keep waiting with the report of the last attempt (R16). With 0
  /// escalations nothing changes.
  Future<void> _afterFailure(
    Session s,
    List<String> steps, {
    required bool escalate,
  }) async {
    final specId = s.specId!;
    final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
    final orchestrator = _ref.read(orchestratorPrefsProvider);
    final plan = stepRunPlan(steps.first, rows, orchestrator);
    if (plan == null || !escalate || orchestrator.maxEscalations == 0) {
      await _recordRuns(s, steps, StepRunResult.failed);
      return;
    }
    final session = await _ref.read(sessionsRepoProvider).getById(s.id) ?? s;
    final current = _ruleOf(session, plan.rule);
    final escalations =
        rows.where((r) => r.step == steps.first).firstOrNull?.escalations ?? 0;
    final rung = nextRung(
      current,
      escalations,
      orchestrator,
      plan: plan.rule,
      reserve: await _opinionReserve(plan),
    );
    final ids = steps.join(', ');
    if (rung == null) {
      final reason = escalationStopReason(current, escalations, orchestrator);
      await _markStop(
        specId,
        steps,
        GateStop(GateStopKind.top, detail: reason),
      );
      await _recordRuns(s, steps, StepRunResult.failed);
      await _manager.note(s.id, '$ids aguarda você: $reason.');
      return;
    }
    if (rung.ask) {
      await _manager.note(
        s.id,
        '$ids aguarda você antes de escalar de '
        '${current.labelBeside(rung.rule)} para '
        '${rung.rule.labelBeside(current)} '
        '("${rung.actionLabel}").',
      );
      return;
    }
    // The next session needs the gate free.
    _gates.remove(specId);
    await _escalate(session, steps, rung, from: current);
  }

  /// Keeps [stop] in the failed reports of [steps] (R13).
  Future<void> _markStop(int specId, List<String> steps, GateStop stop) async {
    final repo = _ref.read(specStepsRepoProvider);
    final rows = await repo.bySpec(specId);
    for (final step in steps) {
      final raw = rows.where((r) => r.step == step).firstOrNull?.gateReport;
      final report = GateReport.decode(raw);
      if (report == null || report.ok) continue;
      await repo.setGate(specId, [
        step,
      ], report: report.withStop(stop).encode());
    }
  }

  /// The rung a step waiting after a failed gate in Automático can go to
  /// ("Escalar para Opus" of the modal, R12); null = none.
  Future<EscalationRung?> pendingEscalation(int specId, String step) async {
    try {
      final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
      final row = rows.where((r) => r.step == step).firstOrNull;
      if (row == null ||
          row.status != StepStatus.needsInput ||
          row.sessionId == null) {
        return null;
      }
      final gate = GateReport.decode(row.gateReport);
      if (gate == null || gate.ok) return null;
      final orchestrator = _ref.read(orchestratorPrefsProvider);
      final plan = stepRunPlan(step, rows, orchestrator);
      if (plan == null) return null;
      final session = await _ref
          .read(sessionsRepoProvider)
          .getById(row.sessionId!);
      if (session == null) return null;
      return nextRung(
        _ruleOf(session, plan.rule),
        row.escalations,
        orchestrator,
        plan: plan.rule,
        reserve: await _opinionReserve(plan),
      );
    } catch (e) {
      debugPrint('spec $specId: escalada de $step não lida — $e');
      return null;
    }
  }

  /// "Escalar para Opus" (R12): [step], waiting after a failed gate, goes up
  /// one rung; returns the new session's id.
  Future<String> escalate(int specId, String step) async {
    final rung = await pendingEscalation(specId, step);
    final row = await _ref.read(specStepsRepoProvider).byStep(specId, step);
    final session = row?.sessionId == null
        ? null
        : await _ref.read(sessionsRepoProvider).getById(row!.sessionId!);
    if (rung == null || session == null) {
      throw SpecRunException('$step não tem para onde escalar.');
    }
    if (_ref.read(gateRunningProvider).contains(specId)) {
      throw const SpecRunException('A verificação ainda está rodando.');
    }
    final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
    final plan = stepRunPlan(step, rows, _ref.read(orchestratorPrefsProvider));
    return _escalate(session, [step], rung, from: _ruleOf(session, plan!.rule));
  }

  /// R10: a new session with the model of [rung], back at the start of the
  /// first of [steps], with the report and the diff of the attempt of
  /// [failed] in the prompt. The plan does not change: the next step goes
  /// back to it (R13).
  Future<String> _escalate(
    Session failed,
    List<String> steps,
    EscalationRung rung, {
    required StepRule from,
  }) async {
    final specId = failed.specId!;
    final first = steps.first;
    final repo = _ref.read(specStepsRepoProvider);
    final previous = await _previousAttempt(specId, first, diff: true);
    await _recordRuns(failed, steps, StepRunResult.escalated);
    for (final step in steps) {
      await repo.incrementEscalations(specId, step);
    }
    final prefs = _ref.read(orchestratorPrefsProvider);
    final max = prefs.maxEscalations;
    final row = await repo.byStep(specId, first);
    final plan = row?.planModel == null
        ? from
        : StepRule(
            row!.planModel!,
            row.planEffort ?? from.effort,
            provider: row.planProvider ?? 'claude',
          );
    // Diverted by quota, the ladder is the one of the other provider.
    final trail = escalationTrailLabel(
      rung.secondOpinion || from.provider != plan.provider
          ? [from, rung.rule]
          : escalationTrail(plan, row?.escalations ?? rung.number, prefs),
    );
    final note =
        'Escalada ${rung.number} de $max'
        '${rung.secondOpinion ? ' (segunda opinião)' : ''}: '
        '$first sobe de ${from.labelBeside(rung.rule)} para '
        '${rung.rule.labelBeside(from)} ($trail), numa '
        'sessão nova no início da etapa.';
    // It stays where the quota sent it, or goes for a second opinion (R4).
    final divert = rung.secondOpinion
        ? SpecDivert(
            step: first,
            from: plan.provider,
            to: rung.rule,
            reason: DivertReason.secondOpinion,
            why: 'Segunda opinião no topo da escada',
          )
        : _ref.read(quotaDiverterProvider).divertOf(specId);
    await _manager.note(failed.id, note);
    await rewind(specId, first);
    final id = await runNext(
      specId,
      mode: from.isClaude && rung.rule.isClaude
          ? ClaudePermissionMode.fromCli(failed.permissionMode)
          : null,
      provider: rung.rule.provider,
      model: rung.rule.model,
      effort: rung.rule.effort,
      keepModel: true,
      ignoreBlockers: true,
      divert: divert,
      previousAttempt: previous,
      previousAttemptHeading:
          'Tentativa anterior desta etapa, com ${from.labelBeside(rung.rule)}: '
          'a verificação '
          'reprovou depois dos reenvios, o código voltou ao início da etapa e '
          'ela passou para ${rung.rule.labelBeside(from)}. Use o relatório e o '
          'diff como informação, não como ponto de partida:',
    );
    await _manager.note(id, note);
    return id;
  }

  /// One `step_runs` row per step of [steps] for the end of an attempt in
  /// [s] (SPEC-035 R17): kind of the plan (null in Manual), model, effort
  /// and the session's cost split evenly among the session's steps.
  Future<void> _recordRuns(
    Session s,
    List<String> steps,
    StepRunResult result, {
    DivertReason? diverted,
  }) async {
    if (steps.isEmpty) return;
    try {
      final specId = s.specId!;
      final session = await _ref.read(sessionsRepoProvider).getById(s.id) ?? s;
      final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
      final orchestrator = _ref.read(orchestratorPrefsProvider);
      final count = parseSessionSteps(session.steps).length;
      final parts = count < 1 ? 1 : count;
      final share = session.costUsd / parts;
      final stored = _ref.read(quotaDiverterProvider).divertOf(specId);
      for (final step in steps) {
        final runId = await _ref
            .read(stepRunsRepoProvider)
            .add(
              specId: specId,
              step: step,
              kind: stepRunPlan(step, rows, orchestrator)?.kind.name,
              model: session.model,
              effort: session.effort,
              sessionId: session.id,
              result: result,
              // Decision 5: the Codex has no cost in US\$.
              costUsd: isClaudeCode(session.provider) ? share : null,
              provider: session.provider,
              tokensIn: session.tokensIn ~/ parts,
              tokensOut: session.tokensOut ~/ parts,
              // Why it did not run on its plan's provider (SPEC-109 R13).
              diverted:
                  (diverted ??
                          (stored != null &&
                                  stored.step == step &&
                                  stored.to.provider == session.provider
                              ? stored.reason
                              : null))
                      ?.stored,
            );
        await _linkContext(runId, session.id);
      }
    } catch (e) {
      debugPrint('sessão ${s.id}: tentativa não gravada — $e');
    }
  }

  /// Criteria of [steps] with a `verificar:` that just passed are checked.
  Future<void> _checkCriteria(
    Spec spec,
    String text,
    List<String> steps,
  ) async {
    for (final c in parseCriteria(text)) {
      if (c.verify != null && c.requirements.any(steps.contains)) {
        await _ref
            .read(reviewCommentsRepoProvider)
            .setCriterion(spec.id, c.text, checked: true, by: 'gate');
      }
    }
  }

  /// Test count of the most recent approved gate among the steps of
  /// [specId] (SPEC-023 R2); null = none yet (the first one only records).
  Future<TestCount?> testBaseline(int specId) async {
    GateReport? best;
    for (final row in await _ref.read(specStepsRepoProvider).bySpec(specId)) {
      final r = GateReport.decode(row.gateReport);
      if (r == null || !r.ok || r.testCount == null) continue;
      if (best == null || r.at.isAfter(best.at)) best = r;
    }
    return best?.testCount;
  }

  /// Steps of the spec's last session that wait for the user after a gate
  /// (needs input / verifying with a report).
  Future<(Session, List<String>)?> _gatedSteps(int specId) async {
    final sessions = await _ref.read(sessionsRepoProvider).bySpec(specId);
    if (sessions.isEmpty) return null;
    final s = sessions.last;
    final rows = {
      for (final x in await _ref.read(specStepsRepoProvider).bySpec(specId))
        x.step: x,
    };
    final steps = [
      for (final step in parseSessionSteps(s.steps))
        if (rows[step] case final r?
            when r.status != StepStatus.done && r.gateReport != null)
          step,
    ];
    return steps.isEmpty ? null : (s, steps);
  }

  /// "Verificar de novo": runs the gate again for the steps the last one
  /// refused (the user fixed something by hand). No automatic resend.
  Future<void> recheck(int specId) async {
    final found = await _gatedSteps(specId);
    if (found == null) {
      throw const SpecRunException('Nenhuma etapa aguardando verificação.');
    }
    final (s, steps) = found;
    final config = await _config(s.workspaceId);
    if (config == null) return;
    final repo = _ref.read(specStepsRepoProvider);
    final rows = {for (final x in await repo.bySpec(specId)) x.step: x};
    // Attempts used up: a failure now waits for the user again.
    await repo.setGate(
      specId,
      steps,
      report: rows[steps.first]?.gateReport,
      attempts: config.gate.attempts,
    );
    for (final step in steps) {
      await repo.set(specId, step, StepStatus.verifying);
    }
    await _verify(s, steps, config, escalate: false);
  }

  /// "Corrigir e verificar": the steps the last gate refused go back to
  /// their session (resumed when it has no process) with the failure; the
  /// end of its turn (with `ETAPA CONCLUÍDA` or not, as the ladder's
  /// `corrigir`) runs the gate again, with the attempts restarted, and a
  /// pass goes on as usual (next step, Review, autopilot).
  Future<void> fixGate(int specId) async {
    if (_ref.read(gateRunningProvider).contains(specId)) {
      throw const SpecRunException('A verificação ainda está rodando.');
    }
    final found = await _gatedSteps(specId);
    if (found == null) {
      throw const SpecRunException('Nenhuma etapa aguardando verificação.');
    }
    final (s, steps) = found;
    if (_manager.isAlive(s.id) &&
        (s.status == SessionStatus.running ||
            s.status == SessionStatus.waitingApproval)) {
      throw SpecRunException('A sessão ${s.title} ainda está rodando.');
    }
    final repo = _ref.read(specStepsRepoProvider);
    final rows = {for (final x in await repo.bySpec(specId)) x.step: x};
    final raw = rows[steps.first]?.gateReport;
    final report = GateReport.decode(raw);
    if (report == null || report.ok) {
      throw const SpecRunException('Nenhuma etapa aguardando verificação.');
    }
    await repo.setGate(specId, steps, report: raw, attempts: 0);
    // As the ladder's `corrigir`: the end of this turn runs the gate even
    // without `ETAPA CONCLUÍDA`, or the step would wait in silence.
    (await _trailOf(specId, steps.first, 0)).awaiting = [...steps];
    await _manager.send(s.id, gateRetryMessage(report, steps));
  }

  /// "Corrigir agora" of a step that went on with a failed gate (`seguir`,
  /// SPEC-119 R9): the step goes back to waiting with the waived report and
  /// the failure goes to its session, as "Corrigir e verificar".
  Future<void> fixWaived(int specId, String step) async {
    if (_ref.read(gateRunningProvider).contains(specId)) {
      throw const SpecRunException('A verificação ainda está rodando.');
    }
    final repo = _ref.read(specStepsRepoProvider);
    final row = (await repo.bySpec(specId))
        .where((r) => r.step == step)
        .firstOrNull;
    final raw = row?.waived;
    final report = GateReport.decode(raw);
    if (row == null || report == null || report.ok) {
      throw SpecRunException('$step não seguiu com falha.');
    }
    final id = row.sessionId;
    final s = id == null
        ? null
        : await _ref.read(sessionsRepoProvider).getById(id);
    if (s == null) {
      throw SpecRunException('A sessão de $step não existe mais.');
    }
    if (_manager.isAlive(s.id) &&
        (s.status == SessionStatus.running ||
            s.status == SessionStatus.waitingApproval)) {
      throw SpecRunException('A sessão ${s.title} ainda está rodando.');
    }
    await repo.setWaived(specId, [step], report: null);
    await repo.setGate(specId, [step], report: raw, attempts: 0);
    await repo.set(specId, step, StepStatus.needsInput, sessionId: s.id);
    (await _trailOf(specId, step, 0)).awaiting = [step];
    await _manager.send(s.id, gateRetryMessage(report, [step]));
  }

  /// "Commitar o que sobrou": commits every uncommitted file of the spec's
  /// worktree with the step's message, then verifies again.
  Future<void> commitLeftovers(int specId) async {
    final found = await _gatedSteps(specId);
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (found == null || spec == null) {
      throw const SpecRunException('Nenhuma etapa aguardando verificação.');
    }
    final (s, steps) = found;
    // SPEC-048 R4: may mix the person's and the agent's edits → "app".
    final ws = await _ref.read(workspacesRepoProvider).getById(s.workspaceId);
    final mark =
        ws != null &&
        ProjectConfig.loadSync(ws.path).git.markAgentCommits &&
        gitSupportsAgentTrailer(await _ref.read(gitVersionProvider.future));
    // SPEC-085 R5: the Vigia de segredos before the app's commit.
    await _ref
        .read(secretGuardProvider)
        .check(
          s.worktreePath,
          SecretCheckKind.commit,
          workspaceId: s.workspaceId,
          origin: SecretOrigin.app,
          specId: spec.id,
          title: '${spec.code} · ${spec.title}',
        );
    try {
      await _ref
          .read(gitServiceFactoryProvider)(s.worktreePath)
          .commitAll(
            '${spec.code} ${steps.join(', ')}: arquivos restantes da etapa',
            trailer: mark
                ? agentTrailerLine(
                    appTrailerModel,
                    stepOrigin(spec.code, steps),
                  )
                : null,
          );
    } on GitException catch (e) {
      throw SpecRunException('Falha ao fazer o commit: $e');
    }
    await recheck(specId);
  }

  /// "Aceitar a redução" (SPEC-023 R3): the last gate failed only on the
  /// test count; the user accepts it. The steps are done, the report is
  /// stored as approved (its count is the next baseline) and the session's
  /// timeline records the numbers and who accepted.
  Future<void> acceptTestDrop(int specId) async {
    final found = await _gatedSteps(specId);
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (found == null || spec == null) {
      throw const SpecRunException('Nenhuma etapa aguardando verificação.');
    }
    final (s, steps) = found;
    final repo = _ref.read(specStepsRepoProvider);
    final rows = {for (final x in await repo.bySpec(specId)) x.step: x};
    final report = GateReport.decode(rows[steps.first]?.gateReport);
    if (report == null || !report.onlyTestCount) {
      throw const SpecRunException(
        'A verificação não falhou só pela contagem de testes.',
      );
    }
    final drop = report.failures.single.output;
    final accepted = GateReport(
      at: report.at,
      attempt: report.attempt,
      checks: [
        for (final c in report.checks)
          c.name == 'contagem'
              ? c.copyWith(ok: true, output: '$drop · redução aceita')
              : c,
      ],
    );
    await repo.setGate(specId, steps, report: accepted.encode());
    await _manager.note(
      s.id,
      'Contagem de testes de ${steps.join(', ')} ($drop): redução aceita '
      'pelo usuário.',
    );
    final ws = await _ref
        .read(workspacesRepoProvider)
        .getById(spec.workspaceId);
    final text = ws == null
        ? null
        : await _ref.read(specServiceProvider).read(ws, spec);
    if (text != null) {
      await _checkCriteria(spec, text, [for (final st in steps) parentOf(st)]);
    }
    for (final step in steps) {
      await repo.set(specId, step, StepStatus.done, sessionId: s.id);
    }
    await _closeRequirements(specId, steps, sessionId: s.id);
    await _continue(s);
  }

  /// Stopped by the user: its running steps go back to pending. Failed:
  /// they wait for the user.
  Future<void> onEnded(String sessionId, SessionStatus status) =>
      _guard(sessionId, () async {
        final s = await _specSession(sessionId);
        if (s == null || s.duelId != null) return;
        final repo = _ref.read(specStepsRepoProvider);
        final rows = {for (final x in await repo.bySpec(s.specId!)) x.step: x};
        for (final step in parseSessionSteps(s.steps)) {
          if (rows[step]?.status != StepStatus.running) continue;
          await repo.set(
            s.specId!,
            step,
            status == SessionStatus.stopped
                ? StepStatus.pending
                : StepStatus.needsInput,
          );
        }
        // SPEC-109 R5: the process died at the limit, without a result.
        if (status == SessionStatus.failed) await _quotaStop(s);
      });

  // --- desvio por cota (SPEC-109 R5–R8) --------------------------------------

  /// The session [s] ended its turn at the limit of its provider ([result]
  /// null = the process died): the step it was doing goes to the other one,
  /// or waits for the renewals. False = nothing to do (the default: the
  /// desvio is off), and the step waits as before.
  Future<bool> _quotaStop(Session s, {Result? result}) async {
    final diverter = _ref.read(quotaDiverterProvider);
    if (!diverter.onQuota) return false;
    final specId = s.specId!;
    final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
    // Only in Automático: a Manual run stays on its provider (decision 4).
    if (!runsInAuto(rows) ||
        !isClaudeCode(
          recordedSpecProvider(_ref.read(appSettingsProvider), specId) ??
              'claude',
        )) {
      return false;
    }
    final seen = _manager.quotaHit(s.id);
    final hit = result == null
        ? seen
        : await diverter.hitOfTurn(s.provider, result, seen);
    if (hit == null) return false;
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (spec == null) return false;
    final mine = parseSessionSteps(s.steps);
    final open = [
      for (final v in stepsOf(spec, rows))
        if (mine.contains(v.id) && !v.isDone) v.id,
    ];
    if (open.isEmpty) return false;
    await diverter.recordHit(hit);
    if (_ref.read(pauseAfterTurnProvider.notifier).take(s.id)) return false;
    // Outside the session's event queue, which ending it waits for.
    unawaited(
      Future<void>.microtask(() async {
        try {
          await _divert(s, spec, open);
        } catch (e) {
          debugPrint('${spec.code}: desvio por cota não feito — $e');
          await _manager.note(
            s.id,
            '${open.join(', ')} aguarda você: o desvio por cota não foi feito '
            '($e).',
            error: true,
          );
          for (final step in open) {
            await _ref
                .read(specStepsRepoProvider)
                .set(specId, step, StepStatus.needsInput);
          }
        }
      }),
    );
    return true;
  }

  /// R5: [steps] of [s], cut by the quota, go back to their start and to a
  /// new session on the other provider, with the package of SPEC-099. It is
  /// neither a failure nor an escalation.
  Future<void> _divert(Session s, Spec spec, List<String> steps) async {
    final specId = spec.id;
    final first = steps.first;
    final repo = _ref.read(specStepsRepoProvider);
    final diverter = _ref.read(quotaDiverterProvider);
    final rows = await repo.bySpec(specId);
    final plan = stepRunPlan(
      first,
      rows,
      _ref.read(orchestratorPrefsProvider),
    )!;
    // What the app does at the end of the turn (the commit of a Codex turn,
    // the restore point) lands before anything is undone.
    await _manager.release(s.id);
    await _manager.turnSettled(s.id);
    final decision = await diverter.decide(plan);
    final rule = decision.rule;
    // A second opinion cut by the quota is not redone with the plan that
    // already failed.
    final opinion =
        diverter.divertOf(specId)?.reason == DivertReason.secondOpinion &&
        s.provider != plan.rule.provider;
    if (rule == null || rule.provider == s.provider || opinion) {
      final hit = diverter.hitOf(s.provider);
      final message = await _waitForQuota(
        specId,
        steps,
        rule == null
            ? decision
            : DivertDecision.wait([
                QuotaBlock(
                  s.provider,
                  out: QuotaOut(
                    s.provider,
                    minutes: hit?.minutes,
                    resetsAt: hit?.resetsAt,
                  ),
                ),
              ]),
        sessionId: s.id,
      );
      await _manager.note(s.id, message, error: true);
      return;
    }
    final row = rows.where((r) => r.step == first).firstOrNull;
    if (row?.startSha == null) {
      throw SpecRunException('$first não tem ponto de início gravado');
    }
    // The rewind is automatic: only ever in the worktree of the spec.
    final ws = await _ref
        .read(workspacesRepoProvider)
        .getById(spec.workspaceId);
    final path = spec.worktreePath;
    if (ws == null || path == null || s.worktreePath != path) {
      throw const SpecRunException('a sessão não está no worktree da spec');
    }
    if (await diverter.notOwnWorktree(ws.path, path) case final why?) {
      throw SpecRunException(why);
    }
    final from = _ruleOf(s, plan.rule);
    final kept = await diverter.keepAttempt(
      path,
      row!.startSha!,
      quotaAttemptRef(spec.code, first),
      maxChars: escalationDiffChars,
    );
    final package = await _quotaPackage(s, spec, kept);
    await _recordRuns(
      s,
      steps,
      StepRunResult.diverted,
      diverted: DivertReason.quota,
    );
    final why = decision.diverted
        ? decision.why(plan.rule.provider)
        : 'Cota do ${planProviderLabel(s.provider)} esgotada; a do '
              '${planProviderLabel(rule.provider)} renovou';
    final note =
        '$why · $first seguiu no ${planProviderLabel(rule.provider)} · '
        '${rule.label}. A tentativa interrompida não conta como reprovação '
        'nem como escalada.';
    await _manager.note(s.id, note);
    await rewind(specId, first);
    final id = await runNext(
      specId,
      provider: rule.provider,
      model: rule.model,
      effort: rule.effort,
      keepModel: true,
      ignoreBlockers: true,
      divert: decision.diverted
          ? SpecDivert(
              step: first,
              from: plan.rule.provider,
              to: rule,
              reason: decision.reason!,
              why: why,
              until: decision.until,
            )
          : null,
      handoff: SpecHandoff(
        ContinuationRecord(
          fromId: s.id,
          fromTitle: s.title ?? s.id,
          fromProvider: s.provider,
          toProvider: rule.provider,
          path: ContinuePath.summary,
          at: DateTime.now(),
          text: package,
        ),
      ),
      previousAttempt: package,
      previousAttemptHeading:
          'Tentativa anterior desta etapa, no '
          '${planProviderLabel(s.provider)} (${from.label}), interrompida '
          'porque a cota dele acabou (não foi reprovada). O código voltou ao '
          'início da etapa. Use o pacote como informação, não como ponto de '
          'partida:',
    );
    await _manager.note(id, note);
    await _manager.note(
      id,
      'Voltou ao início de $first (worktree em '
      '${checkpointRef(spec.code, first)}).'
      '${kept.ref == null ? '' : ' O que a tentativa deixou está em ${kept.ref}.'}',
    );
  }

  /// The package of "Passar o trabalho entre agentes" (SPEC-099) for the
  /// new session: the summary of the one that stopped, the partial diff and
  /// the state of git. The spec and the finished steps are in the prompt of
  /// the step.
  Future<String> _quotaPackage(
    Session s,
    Spec spec,
    ({String diff, List<String> files, String? ref}) kept,
  ) async {
    final b = StringBuffer();
    try {
      final summary = sessionSummary(
        title: s.title ?? s.id,
        provider: s.provider,
        items: _ref.read(sessionTimelineProvider(s.id)).items,
        root: s.worktreePath,
      );
      b.writeln(
        summary.replaceFirst(RegExp(r'\n*Continue a partir daqui\.\s*$'), ''),
      );
    } catch (e) {
      debugPrint('sessão ${s.id}: resumo não montado — $e');
    }
    b
      ..writeln()
      ..writeln(
        'Git: branch ${spec.branch ?? s.branch}, de volta ao início da etapa. '
        '${kept.files.isEmpty ? 'A tentativa não deixou alterações.' : 'A tentativa mexeu em ${kept.files.length} '
                  '${kept.files.length == 1 ? 'arquivo' : 'arquivos'}: '
                  '${kept.files.take(20).join(', ')}.'}',
      );
    if (kept.ref case final ref?) {
      b.writeln('O estado dela está guardado em $ref.');
    }
    if (kept.diff.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Diff parcial (contra o início da etapa):')
        ..writeln('```diff')
        ..writeln(kept.diff)
        ..writeln('```');
    }
    return b.toString().trim();
  }

  /// R8: [steps] wait for the person with the renewals; nothing goes to
  /// another provider by itself. Returns the text of the reason.
  Future<String> _waitForQuota(
    int specId,
    List<String> steps,
    DivertDecision decision, {
    String? sessionId,
  }) async {
    final wait = SpecQuotaWait(
      step: steps.first,
      blocks: decision.blocks,
      sessionId: sessionId,
    );
    for (final step in steps) {
      await _ref
          .read(specStepsRepoProvider)
          .set(specId, step, StepStatus.needsInput);
    }
    await _ref.read(quotaDiverterProvider).setWait(specId, wait);
    final message =
        '${steps.join(', ')} aguarda você: '
        '${wait.title[0].toLowerCase()}${wait.title.substring(1)} '
        '(${wait.detail()}).';
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    unawaited(
      _ref
          .read(appNotifierProvider)
          .show('Aguardando você', '${spec?.code ?? 'Spec'}: $message')
          .catchError((_) => null),
    );
    return message;
  }

  /// The timeline and the card of a session that started in Automático: a
  /// diversion (R5, R6) or the way back to the plan (R7).
  Future<void> _noteDivert(
    String id,
    int specId,
    List<String> todo, {
    required String runProvider,
    required StepRule rule,
    required StepRule plan,
    DivertDecision? decision,
    SpecDivert? divert,
  }) async {
    final diverter = _ref.read(quotaDiverterProvider);
    await diverter.setWait(specId, null);
    final before = diverter.divertOf(specId);
    if (decision != null && decision.diverted) {
      final why = decision.why(plan.provider);
      await diverter.setDivert(
        specId,
        SpecDivert(
          step: todo.first,
          from: plan.provider,
          to: rule,
          reason: decision.reason!,
          why: why,
          until: decision.until,
        ),
      );
      if (decision.reason == DivertReason.threshold) {
        // The plan's provider never ran it: the Histórico counts that it
        // left (R13).
        await _recordLeft(specId, todo, plan);
      }
      final until = decision.until;
      await _manager.note(
        id,
        '$why · ${todo.join(', ')} começou no '
        '${planProviderLabel(rule.provider)} · ${rule.label}'
        '${until == null ? '' : ' · o desvio vale até ${quotaClock(until)}'}.',
      );
      return;
    }
    if (divert != null && runProvider != plan.provider) {
      await diverter.setDivert(
        specId,
        SpecDivert(
          step: todo.first,
          from: divert.from,
          to: rule,
          reason: divert.reason,
          why: divert.why,
          until: divert.until,
        ),
      );
      return;
    }
    if (before == null) return;
    await diverter.setDivert(specId, null);
    if (runProvider == plan.provider &&
        before.to.provider != runProvider &&
        before.reason != DivertReason.secondOpinion) {
      await _manager.note(
        id,
        'Cota do ${planProviderLabel(runProvider)} renovou · '
        '${todo.join(', ')} volta ao plano: ${rule.fullLabel}.',
      );
    }
  }

  /// SPEC-121 R11: points [stepRunId] to the context record of the run of
  /// [sessionId]. Never throws (the record is a help, not the run).
  Future<void> _linkContext(int stepRunId, String sessionId) async {
    try {
      final cid = await _manager.runContextOf(sessionId);
      if (cid != null) {
        await _ref.read(runContextsRepoProvider).linkStepRun(stepRunId, cid);
      }
    } catch (e) {
      debugPrint('tentativa $stepRunId: contexto não ligado — $e');
    }
  }

  /// One `step_runs` row per step that left [plan] before starting (R6).
  Future<void> _recordLeft(
    int specId,
    List<String> steps,
    StepRule plan,
  ) async {
    try {
      final rows = await _ref.read(specStepsRepoProvider).bySpec(specId);
      final prefs = _ref.read(orchestratorPrefsProvider);
      for (final step in steps) {
        await _ref
            .read(stepRunsRepoProvider)
            .add(
              specId: specId,
              step: step,
              kind: stepRunPlan(step, rows, prefs)?.kind.name,
              model: plan.model,
              effort: plan.effort,
              provider: plan.provider,
              result: StepRunResult.diverted,
              diverted: DivertReason.threshold.stored,
            );
      }
    } catch (e) {
      debugPrint('spec $specId: desvio não gravado — $e');
    }
  }

  /// "Retomar quando renovar" (R8, P5): scheduled for the first renewal
  /// known; null = cancel. Refused with "Pausar automáticos" (R12).
  Future<void> scheduleResume(int specId, {bool on = true}) async {
    final diverter = _ref.read(quotaDiverterProvider);
    final wait = diverter.waitOf(specId);
    if (wait == null) return;
    if (!on) return diverter.setWait(specId, wait.withResume(null));
    if (automationPaused(_ref)) {
      throw const SpecRunException(
        '"Pausar automáticos" está ligado: nada é agendado.',
      );
    }
    final at = wait.firstRenewal;
    if (at == null) {
      throw const SpecRunException('Nenhuma renovação com horário conhecido.');
    }
    await diverter.setWait(specId, wait.withResume(at));
  }

  /// Every minute (`main.dart`): the specs whose scheduled renewal came go
  /// on, unless the person acted before or the automatics are paused.
  Future<void> resumeDue({DateTime? now}) async {
    if (automationPaused(_ref)) return;
    final at = now ?? DateTime.now();
    final diverter = _ref.read(quotaDiverterProvider);
    for (final MapEntry(key: specId, value: wait) in diverter.waits.entries) {
      final due = wait.resumeAt;
      if (due == null || due.isAfter(at)) continue;
      await diverter.setWait(specId, null);
      final row = await _ref
          .read(specStepsRepoProvider)
          .byStep(specId, wait.step);
      final spec = await _ref.read(specsRepoProvider).getById(specId);
      if (row?.status != StepStatus.needsInput ||
          spec == null ||
          spec.stage == SpecStage.review ||
          spec.stage == SpecStage.done) {
        continue;
      }
      try {
        await _resumeWaiting(spec, wait);
      } catch (e) {
        debugPrint('${spec.code}: retomada agendada não feita — $e');
      }
    }
  }

  /// The step that waited goes on from its start: what a cut attempt left
  /// is undone first (kept in its ref), in the worktree of the spec only.
  Future<String> _resumeWaiting(
    Spec spec,
    SpecQuotaWait wait, {
    StepRule? rule,
  }) async {
    final step = wait.step;
    final diverter = _ref.read(quotaDiverterProvider);
    final row = await _ref.read(specStepsRepoProvider).byStep(spec.id, step);
    final session = wait.sessionId == null
        ? null
        : await _ref.read(sessionsRepoProvider).getById(wait.sessionId!);
    String? package, heading;
    // A step that never started has nothing to undo.
    if (session != null &&
        row?.startSha != null &&
        spec.worktreePath != null &&
        samePath(session.worktreePath, spec.worktreePath!)) {
      final ws = await _ref
          .read(workspacesRepoProvider)
          .getById(spec.workspaceId);
      final why = ws == null
          ? 'workspace não encontrado'
          : await diverter.notOwnWorktree(ws.path, spec.worktreePath!);
      if (why != null) throw SpecRunException(why);
      await _manager.release(session.id);
      await _manager.turnSettled(session.id);
      final kept = await diverter.keepAttempt(
        spec.worktreePath!,
        row!.startSha!,
        quotaAttemptRef(spec.code, step),
        maxChars: escalationDiffChars,
      );
      package = await _quotaPackage(session, spec, kept);
      heading =
          'Tentativa anterior desta etapa, no '
          '${planProviderLabel(session.provider)}, interrompida porque a cota '
          'acabou (não foi reprovada). O código voltou ao início da etapa. '
          'Use o pacote como informação, não como ponto de partida:';
      await rewind(spec.id, step);
    } else {
      await _ref
          .read(specStepsRepoProvider)
          .set(spec.id, step, StepStatus.pending);
      await diverter.setWait(spec.id, null);
    }
    return runNext(
      spec.id,
      provider: rule?.provider,
      model: rule?.model,
      effort: rule?.effort,
      keepModel: rule != null,
      ignoreBlockers: true,
      previousAttempt: package,
      previousAttemptHeading: heading,
    );
  }

  /// "Executar agora com…" (R8): the step that waits runs with [rule], an
  /// explicit choice of the person (the quota is not asked again).
  Future<String> runNow(int specId, StepRule rule) async {
    final wait = _ref.read(quotaDiverterProvider).waitOf(specId);
    final spec = await _ref.read(specsRepoProvider).getById(specId);
    if (wait == null || spec == null) {
      throw const SpecRunException('A etapa não aguarda mais a cota.');
    }
    return _resumeWaiting(spec, wait, rule: rule);
  }

  /// The choices of "Executar agora com…": the plan of the step and its
  /// reserve.
  Future<List<StepRule>> runNowChoices(int specId) async {
    final wait = _ref.read(quotaDiverterProvider).waitOf(specId);
    if (wait == null) return const [];
    final prefs = _ref.read(orchestratorPrefsProvider);
    final plan = stepRunPlan(
      wait.step,
      await _ref.read(specStepsRepoProvider).bySpec(specId),
      prefs,
    );
    if (plan == null) return const [];
    return [plan.rule, ?prefs.fallback(plan.kind, from: plan.rule.provider)];
  }

  /// Next session of the spec, with the same mode / model / effort; the
  /// finished one's idle process is closed first.
  Future<void> _advance(Session done) async {
    try {
      // The autopilot's daily budget also stops the next step.
      if (await _ref
          .read(autopilotProvider.notifier)
          .checkBudget(done.workspaceId)) {
        return;
      }
      await _manager.release(done.id);
      // In Automático the next step runs with its own plan (SPEC-035 R8),
      // not with the model of this session (maybe escalated, R13).
      final auto = runsInAuto(
        await _ref.read(specStepsRepoProvider).bySpec(done.specId!),
      );
      // SPEC-108 R11: the attempt chosen in a duel may be of another
      // provider; the run goes on with its own, without that attempt's
      // model, effort and mode.
      final recorded = recordedSpecProvider(
        _ref.read(appSettingsProvider),
        done.specId!,
      );
      final other = recorded != null && recorded != done.provider;
      await runNext(
        done.specId!,
        // The mode of each provider (SPEC-109 R10, SPEC-108 R11).
        mode: auto || other
            ? null
            : ClaudePermissionMode.fromCli(done.permissionMode),
        model: auto || other ? null : done.model,
        effort: auto || other ? null : done.effort,
        // Already started (maybe with a dependency still in Review).
        ignoreBlockers: true,
      );
    } catch (e) {
      debugPrint('spec ${done.specId}: próxima etapa não iniciada — $e');
      // SPEC-109 R8: why the next step waits.
      // SPEC-135 R10: the provider may be gone by now (slow git).
      if (e is SpecRunException &&
          _ref.mounted &&
          _ref.read(quotaDiverterProvider).waitOf(done.specId!) != null) {
        await _manager.note(done.id, e.message, error: true);
      }
    }
  }

  Future<void> _guard(String id, Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      debugPrint('sessão $id: spec não atualizada — $e');
    }
  }
}

/// Provider, model, effort and mode of one attempt (SPEC-108 R11).
typedef _AttemptRun = ({
  String provider,
  String model,
  String? effort,
  ClaudePermissionMode mode,
});

final specRunnerProvider = Provider(SpecRunner.new);

/// The rung a step waiting after a failed gate can go to ("Escalar para
/// Opus" of the modal, SPEC-035 R12), by `(spec id, step id)`.
final pendingEscalationProvider = FutureProvider.autoDispose
    .family<EscalationRung?, (int, String)>(
      (ref, target) =>
          ref.read(specRunnerProvider).pendingEscalation(target.$1, target.$2),
    );

/// The automatic attempts of [step] to rebuild after a restart (SPEC-119
/// R11): those its `step_runs` rows record in the last execution, since the
/// last `escalar` (the new model starts the ladder again), plus the
/// `corrigir` resends counted in [stored] (`gate_attempts`) without a row
/// (a record from before SPEC-119). `rerodar` stays `rerodar`.
@visibleForTesting
List<GateAttempt> restoredGateAttempts(
  Iterable<StepRun> runs,
  String step,
  int stored,
) {
  final last = lastStepExecution(runs, step);
  final up = last.lastIndexWhere(
    (r) => r.reaction == GateReaction.escalate.key,
  );
  final attempts = gateAttemptsOf(last.skip(up + 1));
  final fixes = attempts.where((a) => a.reaction == GateReaction.fix).length;
  return [
    ...attempts,
    for (var i = fixes; i < stored; i++)
      const GateAttempt(
        reaction: GateReaction.fix,
        key: GateKeys.fallback,
        fingerprint: '',
      ),
  ];
}

/// Automatic attempts of one step's gate and the tokens they spent
/// (SPEC-119 R7: the first run of the step does not count).
class _GateTrail {
  final List<GateAttempt> attempts = [];

  /// The `corrigir` resends ([SpecStep.gateAttempts]): `rerodar` does not
  /// call the agent, `refazer` and `escalar` open a session of their own.
  int get fixes => attempts.where((a) => a.reaction == GateReaction.fix).length;

  /// Steps a `corrigir` was sent for, until the gate runs again: the end
  /// of that turn verifies them even without the step marker.
  List<String> awaiting = const [];

  /// The ladder's `refazer` reset `gate_attempts`; keep the trail once.
  bool carry = false;

  /// The ladder escalated: the next trail of the step keeps [spent].
  bool escalated = false;

  /// The first session seen counts whole (the escalated one): it is an
  /// attempt, not the step's first run.
  bool countWhole = false;

  /// `step_runs` rows of the attempt still open (R11) and [spent] when it
  /// started.
  final List<int> openRows = [];
  int openSpent = 0;

  /// "corrigir 1 de 2" of the open attempt, for its line (R11).
  String openLabel = '';

  /// Reaction of the open attempt.
  GateReaction? openReaction;

  String? _session;
  int _base = 0;
  int _last = 0;
  int _closed = 0;

  /// Tokens of the attempts so far.
  int get spent => _closed + _last - _base;

  /// Takes the tokens of [s], the session that just failed the gate. The
  /// first session counts from its first failure; a session opened by the
  /// ladder (`refazer`) counts whole.
  void see(Session s) {
    final tokens = s.tokensIn + s.tokensOut;
    if (_session != s.id) {
      if (_session != null) _closed += _last - _base;
      _base = attempts.isEmpty && !countWhole ? tokens : 0;
      _session = s.id;
    }
    _last = tokens;
  }
}

/// A decision of the ladder and, for a stop by the cap or the quota, why.
class _GateStep {
  const _GateStep(this.decision, {this.stop, this.topOfLadder = false});

  final GateDecision decision;

  /// Why the step stops, when it does (R13): kept in its report.
  final GateStop? stop;

  /// The cap or the quota stopped it (R7, R8): the note says so.
  String? get why =>
      stop?.kind == GateStopKind.cap || stop?.kind == GateStopKind.quota
      ? stop!.why
      : null;

  /// The ladder's `escalar` was skipped because no rung is left (the top,
  /// no escalation left): the stop explains it ([SpecRunner._afterFailure]).
  final bool topOfLadder;
}
