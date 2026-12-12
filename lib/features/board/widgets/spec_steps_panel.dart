import '../../secrets/secret_flow.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../../ui/widgets/app_toast.dart';
import '../../cost/spec_cost.dart';
import '../../cost/widgets/spec_cost_section.dart';
import '../../sessions/session_manager.dart';
import '../../sessions/replay/open_replay.dart';
import '../../sessions/widgets/session_style.dart';
import '../../specs/spec_service.dart' show selectedSpecProvider;
import '../board_rules.dart';
import '../orchestrator/escalation.dart';
import '../orchestrator/orchestrator_rules.dart' show orchestratorPrefsProvider;
import '../spec_runner.dart';
import 'quota_widgets.dart';
import 'gate_report_view.dart';
import 'gate_waived_badge.dart';
import '../../context/widgets/run_context_views.dart';
import 'step_attempts_list.dart';
import 'subagent_status.dart';
import '../board_screen.dart';
import 'run_spec_dialog.dart';
import 'step_decision_dialog.dart';
import 'step_status_motion.dart';
import 'spec_notes.dart';

final _specProvider = StreamProvider.family<Spec?, int>(
  (ref, id) => ref.watch(specsRepoProvider).watchById(id),
);

final _stepRowsProvider = StreamProvider.family<List<SpecStep>, int>(
  (ref, id) => ref.watch(specStepsRepoProvider).watchBySpec(id),
);

Color stepStatusColor(StepStatus s) => switch (s) {
  StepStatus.pending => AppColors.textMuted,
  StepStatus.running => AppColors.teal,
  StepStatus.done => AppColors.blue,
  StepStatus.needsInput => AppColors.amber,
  StepStatus.verifying => AppColors.lilac,
};

/// Card details: the steps with their state and session.
Future<void> showSpecDetailDialog(BuildContext context, int specId) =>
    showAppDialog<void>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (context) => Align(
        alignment: const Alignment(0, -0.3),
        child: Material(
          key: const ValueKey('spec-detail-dialog'),
          color: AppColors.panel,
          shape: RoundedRectangleBorder(
            side: const BorderSide(color: AppColors.border),
            borderRadius: BorderRadius.circular(10),
          ),
          child: SizedBox(
            width: 620,
            height: 560,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: SpecStepsPanel(specId: specId, inDialog: true),
            ),
          ),
        ),
      ),
    );

/// Steps of a spec (Quadro details and the Specs screen): state, session of
/// each step, auto-advance and the run action.
/// Step selected in the Specs screen (its traceability panel opens; UX v2,
/// U5), with its spec: "R2" of one spec is not "R2" of another. Null = none.
class SelectedStep extends Notifier<({int specId, String step})?> {
  @override
  ({int specId, String step})? build() => null;

  void select(int specId, String step) => state = (specId: specId, step: step);

  void clear() => state = null;
}

final selectedStepProvider =
    NotifierProvider<SelectedStep, ({int specId, String step})?>(
      SelectedStep.new,
    );

/// "Voltar ao início da etapa" / "Refazer etapa": lists what will be
/// discarded and asks first.
Future<void> rewindStepAction(
  BuildContext context,
  WidgetRef ref,
  Spec spec,
  StepView step, {
  required bool redo,
}) async {
  final runner = ref.read(specRunnerProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final RewindPreview preview;
  try {
    preview = await runner.rewindPreview(spec.id, step.id);
  } catch (e) {
    messenger?.showAppToast(SnackBar(content: Text('$e')));
    return;
  }
  if (!context.mounted) return;
  final ok = await showAppDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('rewind-dialog'),
      backgroundColor: AppColors.panel,
      title: Text(
        redo ? 'Refazer ${step.id}?' : 'Voltar ao início de ${step.id}?',
        style: const TextStyle(fontSize: 16),
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A sessão da spec é encerrada e o worktree volta ao ponto '
                'em que ${step.id} começou. Etapas que voltam a pendente: '
                '${preview.steps.join(', ')}.'
                '${redo ? ' Depois, uma sessão nova refaz a etapa com o '
                          'resumo da tentativa anterior.' : ''}',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              Text(
                preview.commits.isEmpty
                    ? 'Nenhum commit será descartado.'
                    : 'Commits descartados:',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final c in preview.commits)
                Text(
                  '• $c',
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: AppFonts.mono,
                  ),
                ),
              if (preview.files.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text(
                  'Arquivos sem commit descartados:',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                for (final f in preview.files)
                  Text(
                    '• $f',
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: AppFonts.mono,
                    ),
                  ),
              ],
              if (preview.restoresStash) ...[
                const SizedBox(height: 8),
                const Text(
                  'As alterações sem commit que existiam no início da '
                  'etapa voltam.',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              // SPEC-121 R14: what changed since the last attempt (a line,
              // never a block).
              if (redo) RunContextSinceLastLine(specId: spec.id, step: step.id),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        TextButton(
          key: const ValueKey('rewind-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(
            redo ? 'Descartar e refazer' : 'Descartar e voltar',
            style: const TextStyle(color: AppColors.red),
          ),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    if (redo) {
      await runner.redo(spec.id, step.id);
    } else {
      await runner.rewind(spec.id, step.id);
    }
  } catch (e) {
    messenger?.showAppToast(SnackBar(content: Text('$e')));
  }
}

class SpecStepsPanel extends ConsumerWidget {
  const SpecStepsPanel({
    super.key,
    required this.specId,
    this.inDialog = false,
    this.tracedStep,
  });

  final int specId;
  final bool inDialog;

  /// The step whose trace is open beside the panel (Specs): its attempts
  /// and the way to them are there, not here.
  final String? tracedStep;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = ref.watch(_specProvider(specId)).value;
    if (spec == null) return const SizedBox.shrink();
    final stepRows = ref.watch(_stepRowsProvider(specId));
    final rows = stepRows.value ?? const [];
    final steps = stepsOf(spec, rows);
    final all = ref.watch(specsProvider(spec.workspaceId)).value ?? const [];
    final byCode = specsByCode(all);
    final sessions = [
      for (final s
          in ref.watch(sessionsProvider(spec.workspaceId)).value ??
              const <Session>[])
        if (s.specId == spec.id) s,
    ]..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final data = SpecCardData(
      spec: spec,
      steps: steps,
      sessions: sessions,
      blockers: specBlockers(spec, byCode),
    );
    final (done, total) = progressOf(steps);
    final hasCost = !ref.watch(specCostProvider(spec.id)).isEmpty;
    final last = data.lastSession;
    final busy =
        last != null &&
        ref.watch(sessionManagerProvider.select((m) => m.isAlive(last.id))) &&
        (last.status == SessionStatus.running ||
            last.status == SessionStatus.waitingApproval);
    final canRun =
        !busy &&
        data.blockers.isEmpty &&
        total > 0 &&
        done < total &&
        spec.stage != SpecStage.done;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              spec.code,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: 8),
            Dot(specStageColor(spec.stage)),
            const SizedBox(width: 6),
            Text(
              specStageLabel(spec.stage),
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                // SPEC-081 R8: the cost is in the section Cota below.
                '$done/$total etapas',
                key: const ValueKey('steps-progress'),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
        if (inDialog) ...[
          const SizedBox(height: 4),
          Text(
            spec.title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ],
        if (spec.dependsOn.isNotEmpty) ...[
          const SizedBox(height: 10),
          _DependsOn(
            codes: spec.dependsOn,
            stages: {
              for (final code in spec.dependsOn) code: byCode[code]?.stage,
            },
            // A finished spec is no longer held by its dependencies.
            blockers: spec.stage == SpecStage.done ? const [] : data.blockers,
          ),
        ],
        if (spec.branch != null) ...[
          const SizedBox(height: 6),
          Text(
            'Branch ${spec.branch}',
            style: const TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 11,
              color: AppColors.textMuted,
            ),
          ),
        ],
        const SizedBox(height: 10),
        // SPEC-121 (E2E B1): the steps and all that follows them scroll
        // together above the actions. A fixed list with a tail of
        // unbounded height (the attempts of a stopped step) overflowed and
        // was painted over the step trace below it in Specs.
        Expanded(
          child: SingleChildScrollView(
            // Until the rows load every step reads as pending: what they
            // bring, or another spec, is no status change (R9).
            key: ValueKey('steps-$specId-${stepRows.hasValue}'),
            padding: const EdgeInsets.only(right: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (steps.any((x) => x.status == StepStatus.needsInput))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: QuotaWaitPanel(specId: spec.id),
                  ),
                if (steps.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      'A spec não tem requisitos. Escreva linhas "- R1 · …" '
                      'na seção Requisitos.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                for (var i = 0; i < steps.length; i++) ...[
                  if (i > 0) const Divider(height: 1, color: AppColors.border),
                  _StepRow(
                    key: ValueKey('step-row-${steps[i].id}'),
                    spec: spec,
                    step: steps[i],
                    inDialog: inDialog,
                  ),
                ],
                // SPEC-081 R8: what every origin of the spec cost, below
                // the steps.
                if (hasCost)
                  Padding(
                    key: const ValueKey('spec-cost-scroll'),
                    padding: const EdgeInsets.only(top: 12),
                    child: SpecCostSection(specId: spec.id, sessions: sessions),
                  ),
                Builder(
                  builder: (context) {
                    final subs = watchSubagentStatuses(
                      ref,
                      spec,
                      steps,
                      sessions,
                    );
                    if (subs.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: SubagentReport(statuses: subs),
                    );
                  },
                ),
                // SPEC-052 R7: the history of the agent's progress notes.
                SpecNotesHistory(spec: spec),
                const SizedBox(height: 12),
                Material(
                  color: Colors.transparent,
                  child: CheckboxListTile(
                    key: const ValueKey('steps-auto-advance'),
                    value: spec.autoAdvance,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (v) => ref
                        .read(specsRepoProvider)
                        .setAutoAdvance(spec.id, v ?? true),
                    title: const Text(
                      'Avanço automático: etapa concluída abre a próxima',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                // SPEC-119 R13: what was tried before the ladder stopped. The step
                // whose trace is open beside it ([tracedStep]) shows its attempts
                // there, with the context of each (SPEC-121 R11): not twice.
                for (final st in steps)
                  if (st.gateFailed &&
                      st.status == StepStatus.needsInput &&
                      st.id != tracedStep)
                    StoppedStepSummary(
                      specId: spec.id,
                      step: st.id,
                      report: st.gate!,
                    ),
                // SPEC-121 R11: the attempts with their context live in the step's
                // trace (Specs); here, the way there.
                for (final st in steps)
                  if (st.gateFailed &&
                      st.status == StepStatus.needsInput &&
                      st.id != tracedStep)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: ValueKey('step-context-link-${st.id}'),
                        onPressed: () {
                          ref
                              .read(selectedSpecProvider.notifier)
                              .select(spec.id);
                          ref
                              .read(selectedStepProvider.notifier)
                              .select(spec.id, st.id);
                          ref
                              .read(navigationProvider.notifier)
                              .go(AppSection.specs);
                          if (inDialog) Navigator.of(context).maybePop();
                        },
                        child: Text(
                          'Tentativas e contexto de ${st.id}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.end,
          runSpacing: 6,
          children: [
            if (inDialog) ...[
              SmallButton(
                key: const ValueKey('steps-open-spec'),
                label: 'Abrir spec',
                onTap: () {
                  ref.read(selectedSpecProvider.notifier).select(spec.id);
                  ref.read(navigationProvider.notifier).go(AppSection.specs);
                  Navigator.of(context).pop();
                },
              ),
              const SizedBox(width: 8),
            ],
            if (!busy && steps.any((s) => s.gateFailed)) ...[
              if (steps
                  .where((s) => s.gateFailed)
                  .every((s) => s.gate!.onlyDirtyTree))
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SmallButton(
                    key: const ValueKey('steps-commit-leftovers'),
                    label: 'Commitar o que sobrou',
                    onTap: () => _gateAction(
                      context,
                      () => withSecretGuard(
                        context,
                        ref,
                        () => ref
                            .read(specRunnerProvider)
                            .commitLeftovers(spec.id),
                      ),
                    ),
                  ),
                ),
              // Only the test count failed: the user may accept the drop
              // (SPEC-023 R3).
              if (steps
                  .where((s) => s.gateFailed)
                  .every((s) => s.gate!.onlyTestCount))
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SmallButton(
                    key: const ValueKey('steps-accept-test-drop'),
                    label: 'Aceitar a redução',
                    semanticLabel:
                        'Aceitar a redução da contagem de testes e aprovar '
                        'a etapa',
                    color: AppColors.amber,
                    focusColor: AppColors.amberTint,
                    onTap: () => _gateAction(
                      context,
                      () =>
                          ref.read(specRunnerProvider).acceptTestDrop(spec.id),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SmallButton(
                  key: const ValueKey('steps-gate-fix'),
                  label: 'Corrigir e verificar',
                  onTap: () => _gateAction(
                    context,
                    () => ref.read(specRunnerProvider).fixGate(spec.id),
                  ),
                ),
              ),
              SmallButton(
                key: const ValueKey('steps-recheck'),
                label: 'Verificar de novo',
                onTap: () => _gateAction(
                  context,
                  () => ref.read(specRunnerProvider).recheck(spec.id),
                ),
              ),
              const SizedBox(width: 8),
            ],
            if (canRun)
              AmberButton(
                key: const ValueKey('steps-run'),
                label: sessions.isEmpty ? 'Executar' : 'Continuar',
                onTap: () async {
                  if (inDialog) Navigator.of(context).pop();
                  await runSpec(context, ref, data);
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// Runs a gate action; its failure becomes a snackbar.
Future<void> _gateAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await action();
  } catch (e) {
    messenger?.showAppToast(SnackBar(content: Text('$e')));
  }
}

class _StepRow extends ConsumerWidget {
  const _StepRow({
    super.key,
    required this.spec,
    required this.step,
    required this.inDialog,
  });

  final Spec spec;
  final StepView step;
  final bool inDialog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected =
        !inDialog &&
        ref.watch(selectedStepProvider) == (specId: spec.id, step: step.id);
    final waiting = step.status == StepStatus.needsInput;
    return StepFocusAnchor(
      builder: (context, focus) => InkWell(
        key: ValueKey('step-${step.id}'),
        focusNode: focus,
        onTap: inDialog && !waiting
            ? null
            : () {
                if (!inDialog) {
                  final n = ref.read(selectedStepProvider.notifier);
                  // The trace stays selected behind the modal (SPEC-033 R1).
                  selected && !waiting ? n.clear() : n.select(spec.id, step.id);
                }
                if (waiting) {
                  openStep(
                    context,
                    spec,
                    step,
                    stepOrigin(context),
                    returnFocus: focus,
                  );
                }
              },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: selected ? SessionColors.selectedBg : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: _row(context, ref),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, WidgetRef ref) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      // Ball and gap take the 16 px of the old dot: the text must not rewrap.
      Padding(
        padding: const EdgeInsets.only(top: 2, right: 2),
        child: StepStatusDot(
          key: ValueKey('step-dot-${step.id}'),
          color: stepStatusColor(step.status),
          done: step.isDone,
        ),
      ),
      SizedBox(
        width: 32,
        child: Text(
          step.id,
          style: const TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 12,
            color: AppColors.textSecondary,
          ),
        ),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              step.text,
              style: TextStyle(
                fontSize: 13,
                color: step.isDone ? AppColors.textSecondary : AppColors.text,
              ),
            ),
            if (stepLadderLabel(step, ref.watch(orchestratorPrefsProvider))
                case final ladder?) ...[
              const SizedBox(height: 2),
              Text(
                ladder,
                key: ValueKey('step-ladder-${step.id}'),
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            // SPEC-109 R14: where the quota sent it, else the Codex of its
            // plan.
            SpecDivertLine(specId: spec.id, step: step.id, provider: true),
            StepPlanLine(step: step, specId: spec.id),
            if (step.gate case final g?) ...[
              const SizedBox(height: 4),
              GateChips(report: g, keyPrefix: 'step-gate-${step.id}'),
            ],
            if (step.waived != null && step.isDone) ...[
              const SizedBox(height: 4),
              GateWaivedBadge(steps: [step], keyId: 'step-${step.id}'),
            ],
          ],
        ),
      ),
      const SizedBox(width: 8),
      StepColorTransition(
        color: stepStatusColor(step.status),
        builder: (_, color) => Text(
          stepStatusLabel(step.status),
          key: ValueKey('step-status-${step.id}'),
          style: TextStyle(fontSize: 11, color: color),
        ),
      ),
      if (step.sessionId != null)
        IconButton(
          key: ValueKey('step-session-${step.id}'),
          tooltip: 'Ver sessão',
          iconSize: 14,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.open_in_new, color: AppColors.textSecondary),
          onPressed: () {
            if (inDialog) Navigator.of(context).pop();
            openSession(ref, step.sessionId!);
          },
        ),
      SizedBox(
        width: 24,
        child: PopupMenuButton<String>(
          key: ValueKey('step-menu-${step.id}'),
          padding: EdgeInsets.zero,
          iconSize: 14,
          tooltip: 'Marcar',
          color: AppColors.panelSolid,
          icon: const Icon(Icons.more_horiz, color: AppColors.textSecondary),
          onSelected: (v) => switch (v) {
            'replay' => () {
              final open = openReplay(ref, step.sessionId!);
              if (inDialog) Navigator.of(context).pop();
              return open;
            }(),
            'done' =>
              ref
                  .read(specStepsRepoProvider)
                  .set(spec.id, step.id, StepStatus.done),
            'pending' =>
              ref
                  .read(specStepsRepoProvider)
                  .set(spec.id, step.id, StepStatus.pending),
            _ => rewindStepAction(context, ref, spec, step, redo: v == 'redo'),
          },
          itemBuilder: (_) => [
            if (step.sessionId != null && step.status != StepStatus.running)
              const PopupMenuItem(
                value: 'replay',
                child: Text('Ver replay', style: TextStyle(fontSize: 12)),
              ),
            if (!step.isDone)
              const PopupMenuItem(
                value: 'done',
                child: Text(
                  'Marcar como concluída',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            if (step.status != StepStatus.pending)
              const PopupMenuItem(
                value: 'pending',
                child: Text(
                  'Voltar para pendente',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            if (step.startSha != null &&
                spec.worktreePath != null &&
                spec.stage != SpecStage.done) ...[
              const PopupMenuItem(
                value: 'rewind',
                child: Text(
                  'Voltar ao início da etapa…',
                  style: TextStyle(fontSize: 12),
                ),
              ),
              const PopupMenuItem(
                value: 'redo',
                child: Text('Refazer etapa…', style: TextStyle(fontSize: 12)),
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

/// SPEC-089: "Depende de" block of the spec header, one line per dependency
/// with its code and state; the ones still holding the run in red.
class _DependsOn extends StatelessWidget {
  const _DependsOn({
    required this.codes,
    required this.stages,
    required this.blockers,
  });

  final List<String> codes;
  final Map<String, SpecStage?> stages;
  final List<String> blockers;

  @override
  Widget build(BuildContext context) {
    final held = blockers.isNotEmpty;
    return Container(
      key: const ValueKey('spec-depends-on'),
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: held ? AppColors.red : AppColors.borderHover,
              width: 3,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Depende de',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 6),
            for (final code in codes) ...[
              if (code != codes.first) const SizedBox(height: 4),
              _dependency(code),
            ],
          ],
        ),
      ),
    );
  }

  Widget _dependency(String code) {
    final blocked = blockers.contains(code);
    final stage = stages[code];
    final label = stage == null ? 'Não encontrada' : specStageLabel(stage);
    final status = blocked ? '$label · bloqueia a execução' : label;
    return Wrap(
      key: ValueKey('spec-depends-on-$code'),
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          code,
          style: const TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.text,
          ),
        ),
        Text(
          status,
          style: TextStyle(
            fontSize: 12,
            color: blocked
                ? AppColors.red
                : stage == SpecStage.done
                ? AppColors.teal
                : AppColors.textSecondary,
          ),
        ),
      ],
    );
  }
}
