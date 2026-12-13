import 'dart:async';

import '../../ui/providers/provider_logos.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/capabilities.dart' show isClaudeCode;
import '../../data/providers.dart';
import '../../ui/shell/navigation.dart';
import '../../ui/theme/motion.dart';
import '../../ui/theme/glass.dart';
import '../../ui/theme/tokens.dart';
import '../../ui/widgets/app_toast.dart';
import '../sessions/session_composer_draft.dart';
import '../sessions/session_manager.dart';
import '../specs/workspace_watcher.dart';
import '../specs/widgets/spec_sync_bar.dart';
import '../review/auto_reviewer.dart' show ReviewPhase, reviewerLabel;
import '../sessions/widgets/session_style.dart';
import '../project/project_config.dart' show projectConfigProvider;
import '../project/spec_auto_planner.dart';
import '../../ui/widgets/app_icon.dart';
import '../specs/widgets/spec_action_banner.dart' show ActionSpinner;
import '../activities/activities_screen.dart' show openActivities;
import '../activities/activities_state.dart' show activitiesProvider;
import '../activities/widgets/board_robots.dart';
import '../home/need_readers.dart' show needCardProvider;
import 'autopilot.dart';
import 'orchestrator/quota_diverter.dart' show specQuotaWaitProvider;
import 'board_rules.dart';
import '../vibe/widgets/vibe_card.dart' show VibeCard;
import 'spec_runner.dart'
    show gateRunningProvider, specRunnerProvider, worktreePrepProvider;
import 'step_gate.dart' show GateReport, tailLines;
import 'widgets/step_attempts_list.dart' show gateStopText;
import '../../ui/widgets/app_pressable.dart';
import 'sprint_rules.dart';
import 'sprint_state.dart';
import 'widgets/ci_badge.dart';
import 'widgets/spec_notes.dart';
import 'widgets/board_card_flight.dart';
import '../issues/issue_state_watcher.dart';
import '../bugs/bug_issue_watcher.dart' show bugIssueCheckProvider;
import '../issues/widgets/issue_badge.dart';
import 'widgets/card_extras.dart';
import 'duel_judge.dart' show duelVerdictOf, judgeBadgeText;
import 'widgets/duel_dialog.dart';
import 'widgets/duel_start_dialog.dart';
import 'widgets/gate_fix_badge.dart';
import 'widgets/gate_waived_badge.dart';
import 'widgets/gate_report_view.dart';
import 'widgets/legacy_tasks_dialog.dart';
import 'widgets/run_spec_dialog.dart';
import 'widgets/quota_widgets.dart';
import 'widgets/schedule_dialog.dart';
import 'widgets/autopilot_preview.dart';
import 'widgets/spec_steps_panel.dart';
import 'widgets/step_decision_dialog.dart';
import 'widgets/step_status_motion.dart';
import 'widgets/subagent_status.dart';
import 'attention_shake.dart';
import 'widgets/spec_node.dart' show specAttentionReason;
import 'widgets/spec_canvas.dart';
import 'widgets/spec_focus_view.dart';
import 'widgets/sprint_dialogs.dart';
import 'widgets/sprint_selector.dart';
import 'widgets/board_tray.dart';
import 'widgets/board_view_switch.dart';
import 'widgets/wave_graph.dart' show dependencyWaves, nextWave;
import '../debts/widgets/debt_file_chip.dart' show SpecCardDebts;

/// Step rows of every spec of a workspace.
final specStepsProvider = StreamProvider.family<List<SpecStep>, int>(
  (ref, workspaceId) =>
      ref.watch(specStepsRepoProvider).watchByWorkspace(workspaceId),
);

/// Old tasks the schema v8 could not turn into steps.
final legacyTasksProvider = StreamProvider.family<List<Task>, int>(
  (ref, workspaceId) => ref.watch(tasksRepoProvider).watchLegacy(workspaceId),
);

/// Column dot colors.
Color specStageColor(SpecStage s) => switch (s) {
  SpecStage.backlog => AppColors.textMuted,
  SpecStage.running => AppColors.teal,
  SpecStage.review => AppColors.amber,
  SpecStage.done => AppColors.blue,
};

/// Everything a card shows, computed once per build.
@immutable
class SpecCardData {
  const SpecCardData({
    required this.spec,
    required this.steps,
    required this.sessions,
    required this.blockers,
    this.autopilotWait = const [],
  });

  final Spec spec;

  /// With "Executar tudo" on: the dependencies it waits for, by the rule
  /// chosen (Review or Feito) (SPEC-064 R4).
  final List<String> autopilotWait;
  final List<StepView> steps;

  /// Sessions of the spec, oldest first.
  final List<Session> sessions;
  final List<String> blockers;

  Session? get lastSession => sessions.isEmpty ? null : sessions.last;

  /// Step the card highlights: the one running / waiting, else the next.
  StepView? get current =>
      steps
          .where(
            (s) =>
                s.status == StepStatus.running ||
                s.status == StepStatus.verifying ||
                s.status == StepStatus.needsInput,
          )
          .firstOrNull ??
      steps.where((s) => !s.isDone).firstOrNull;
}

/// Card open in the side panel of the Quadro (UX v2, U8; null = none).
class BoardSelectedSpec extends Notifier<int?> {
  @override
  int? build() => null;

  void select(int? id) => state = id;
}

final boardSelectedSpecProvider = NotifierProvider<BoardSelectedSpec, int?>(
  BoardSelectedSpec.new,
);

/// Card to scroll into view once the Quadro builds it ("Voltar à spec",
/// SPEC-021 R4); cleared by the card.
final boardFocusSpecProvider = NotifierProvider<BoardSelectedSpec, int?>(
  BoardSelectedSpec.new,
);

/// Filters of the Quadro (UX v2, U8): only cards that need the user, one
/// phase, one agent (null = any).
@immutable
class BoardFilter {
  const BoardFilter({this.attention = false, this.phase, this.agent});

  final bool attention;
  final String? phase;
  final String? agent;

  bool get isEmpty => !attention && phase == null && agent == null;

  BoardFilter copyWith({
    bool? attention,
    String? Function()? phase,
    String? Function()? agent,
  }) => BoardFilter(
    attention: attention ?? this.attention,
    phase: phase == null ? this.phase : phase(),
    agent: agent == null ? this.agent : agent(),
  );
}

class BoardFilterController extends Notifier<BoardFilter> {
  /// Cleared when the workspace changes (its phases / agents are others).
  @override
  BoardFilter build() {
    ref.watch(activeWorkspaceProvider.select((w) => w?.id));
    return const BoardFilter();
  }

  void set(BoardFilter f) => state = f;
}

final boardFilterProvider =
    NotifierProvider<BoardFilterController, BoardFilter>(
      BoardFilterController.new,
    );

/// "Ocultar concluídas" of the active workspace (SPEC-019): hides the
/// cards in Feito from Colunas and Canvas. Saved per workspace in
/// `app_settings` (`board.hideDone.<id>`); off when nothing was saved.
class BoardHideDone extends Notifier<bool> {
  int? _workspaceId;

  @override
  bool build() {
    _workspaceId = ref.watch(activeWorkspaceProvider.select((w) => w?.id));
    final id = _workspaceId;
    if (id == null) return false;
    return ref
            .read(appSettingsProvider.notifier)
            .get(AppSettingKeys.boardHideDone(id)) ==
        '1';
  }

  Future<void> set(bool hide) async {
    state = hide;
    final id = _workspaceId;
    if (id == null) return;
    await ref
        .read(appSettingsProvider.notifier)
        .set(AppSettingKeys.boardHideDone(id), hide ? '1' : '0');
  }

  Future<void> toggle() => set(!state);
}

final boardHideDoneProvider = NotifierProvider<BoardHideDone, bool>(
  BoardHideDone.new,
);

/// Folder of the Foco view collapsed to the numbers (SPEC-036 R5). Saved per
/// workspace, like "Ocultar concluídas"; open when nothing was saved.
class BoardFolderCollapsed extends Notifier<bool> {
  int? _workspaceId;

  @override
  bool build() {
    _workspaceId = ref.watch(activeWorkspaceProvider.select((w) => w?.id));
    final id = _workspaceId;
    if (id == null) return false;
    return ref
            .read(appSettingsProvider.notifier)
            .get(AppSettingKeys.boardFolderCollapsed(id)) ==
        '1';
  }

  Future<void> set(bool collapsed) async {
    state = collapsed;
    final id = _workspaceId;
    if (id == null) return;
    await ref
        .read(appSettingsProvider.notifier)
        .set(AppSettingKeys.boardFolderCollapsed(id), collapsed ? '1' : '0');
  }

  Future<void> toggle() => set(!state);
}

final boardFolderCollapsedProvider =
    NotifierProvider<BoardFolderCollapsed, bool>(BoardFolderCollapsed.new);

/// Whether the card waits for the user: a step in `needs_input`, a pending
/// approval, a failed worktree preparation, the spec changed on disk or an
/// A/B ready to compare.
bool needsAttention(
  SpecCardData d, {
  required bool waitingApproval,
  required bool prepFailed,
  required bool changedOnDisk,
  required bool duelReady,
}) =>
    d.spec.stage != SpecStage.done &&
    (d.steps.any((s) => s.status == StepStatus.needsInput) ||
        waitingApproval ||
        prepFailed ||
        changedOnDisk ||
        duelReady);

/// The spec has a session running or a step under way (SPEC-036 R12). A step
/// that waits for the person is still under way (R13).
bool isSpecRunning(SpecCardData d, {required bool Function(String id) alive}) =>
    d.spec.stage != SpecStage.done &&
    (d.steps.any(
          (s) =>
              s.status == StepStatus.running ||
              s.status == StepStatus.verifying ||
              s.status == StepStatus.needsInput,
        ) ||
        d.sessions.any(
          (s) =>
              alive(s.id) &&
              (s.status == SessionStatus.running ||
                  s.status == SessionStatus.waitingApproval),
        ));

/// Shared attention text; all waiting steps belong to the same session.
String boardAttentionReason(
  SpecCardData d, {
  bool waitingApproval = false,
  bool prepFailed = false,
  bool changedOnDisk = false,
  bool duelReady = false,
  String? judge,
}) {
  // SPEC-124 D8: the verdict asked by "Pedir parecer sozinho" shows on the
  // card; the choice stays the person's.
  if (duelReady) {
    return judge == null ? 'A/B prontas para comparar' : 'A/B prontas · $judge';
  }
  if (changedOnDisk) return 'spec alterada no disco';
  if (prepFailed) return 'falha ao preparar o worktree';
  if (waitingApproval) return 'aguardando aprovação';
  final waiting = d.steps
      .where((s) => s.status == StepStatus.needsInput)
      .toList();
  if (waiting.isEmpty) return 'Precisa de você';
  final ids = waiting.map((s) => s.id).join(' e ');
  if (waiting.any((s) => s.gateFailed)) return '$ids · verificação falhou';
  return waiting.length == 1 ? '$ids aguardando você' : '$ids aguardam você';
}

/// The three ways of seeing the Quadro: the columns, the dependency waves
/// and the folder with the stage (SPEC-036 R1).
enum BoardView { columns, graph, focus }

class BoardGraphView extends Notifier<BoardView> {
  @override
  BoardView build() => BoardView.columns;

  void set(BoardView view) => state = view;
}

final boardGraphViewProvider = NotifierProvider<BoardGraphView, BoardView>(
  BoardGraphView.new,
);

/// Cards of one column in their saved order (`specs.board_order`; the rest
/// by code).
List<SpecCardData> orderedCards(Iterable<SpecCardData> cards) =>
    cards.toList()..sort((a, b) => compareBoardOrder(a.spec, b.spec));

/// Order of the cards of a column: `board_order`, then the code.
int compareBoardOrder(Spec a, Spec b) {
  final oa = a.boardOrder, ob = b.boardOrder;
  if (oa != null && ob != null && oa != ob) return oa.compareTo(ob);
  if (oa != null && ob == null) return -1;
  if (oa == null && ob != null) return 1;
  return a.code.compareTo(b.code);
}

/// "↑ / ↓" on [id]: the whole column ([order], filters ignored) with [id]
/// moved next to [neighbor], the card shown above / below it.
List<int> moveInColumn(List<int> order, int id, int neighbor, int delta) {
  final ids = [...order]..remove(id);
  final at = ids.indexOf(neighbor);
  if (at < 0) return order;
  return ids..insert(delta > 0 ? at + 1 : at, id);
}

/// `/` or `Ctrl+F`: focuses the search of the folder (SPEC-036 R6).
class _FolderSearchIntent extends Intent {
  const _FolderSearchIntent();
}

/// Not enabled inside a text field, so that the key reaches it.
class _FolderSearchAction extends Action<_FolderSearchIntent> {
  @override
  bool isEnabled(_FolderSearchIntent intent) =>
      _focusView.currentState != null &&
      primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() ==
          null;

  @override
  Object? invoke(_FolderSearchIntent intent) {
    _focusView.currentState?.focusSearch();
    return null;
  }
}

final _focusView = GlobalKey<SpecFocusViewState>();

/// Quadro: one card per approved spec; its requirements are the steps
/// (docs/plano-specs-no-quadro.md).
class BoardScreen extends ConsumerWidget {
  const BoardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ws = ref.watch(activeWorkspaceProvider);
    if (ws == null) {
      return const _Empty('Selecione um workspace na barra de título.');
    }
    // SPEC-074 R9: opening the Quadro checks the linked issues.
    ref.watch(boardIssueCheckProvider(ws.id));
    // SPEC-117 R16: and the issues of the bug finder's findings.
    ref.watch(bugIssueCheckProvider(ws.id));
    final specs = ref.watch(specsProvider(ws.id)).value ?? const <Spec>[];
    final rows = ref.watch(specStepsProvider(ws.id)).value ?? const [];
    final sessions =
        ref.watch(sessionsProvider(ws.id)).value ?? const <Session>[];
    final legacy = ref.watch(legacyTasksProvider(ws.id)).value ?? const [];
    final replanFailures = [
      for (final f
          in ref
              .watch(specAutoPlannerProvider.select((s) => s.failures))
              .values)
        if (f.workspaceId == ws.id) f,
    ];
    final byCode = specsByCode(specs);
    // SPEC-064 R4: with "Executar tudo" on, who waits for whom.
    final pilotOn = ref.watch(
      autopilotProvider.select((s) => s.contains(ws.id)),
    );
    ref.watch(appSettingsProvider);
    final unblock = ref.read(autopilotProvider.notifier).unblockAtOf(ws.id);
    final cards = [
      for (final s in specs)
        if (isOnBoard(s))
          SpecCardData(
            spec: s,
            steps: stepsOf(s, rows),
            sessions: [
              for (final x in sessions.reversed)
                if (x.specId == s.id) x,
            ]..sort((a, b) => a.startedAt.compareTo(b.startedAt)),
            // A spec already started keeps going (its dependency may be in
            // Review, released by the autopilot).
            blockers: s.worktreePath == null
                ? specBlockers(s, byCode)
                : const [],
            autopilotWait:
                pilotOn &&
                    s.stage == SpecStage.backlog &&
                    s.worktreePath == null
                ? specBlockers(
                    s,
                    byCode,
                    reviewUnblocks: unblock == UnblockAt.review,
                  )
                : const [],
          ),
    ];
    final drafts = specs.where(isInTray).length;
    final trayOpen = ref.watch(boardTrayOpenProvider);
    final filter = ref.watch(boardFilterProvider);
    final manager = ref.watch(sessionManagerProvider);
    final preps = ref.watch(worktreePrepProvider);
    final changed = ref.watch(workspaceWatcherProvider);
    final duels = ref.watch(openDuelsProvider(ws.id)).value ?? const [];
    bool attention(SpecCardData d) {
      final last = d.lastSession;
      return needsAttention(
        d,
        waitingApproval:
            last != null &&
            manager.isAlive(last.id) &&
            last.status == SessionStatus.waitingApproval,
        prepFailed: preps[d.spec.id]?.error != null,
        changedOnDisk: changed.contains(d.spec.id),
        duelReady: duels.any(
          (x) => x.specId == d.spec.id && x.state == 'pronto',
        ),
      );
    }

    final attentionCount = cards.where(attention).length;
    final sprint = ref.watch(boardSprintFilterProvider);
    final hideDone = ref.watch(boardHideDoneProvider);
    final filtered = [
      for (final d in cards)
        if (sprint.matches(d.spec) &&
            (!filter.attention || attention(d)) &&
            (filter.phase == null || d.spec.phase == filter.phase) &&
            (filter.agent == null || d.spec.agentName == filter.agent))
          d,
    ];
    // N of the chip: concluded cards hidden after the other filters.
    final hiddenDone = hideDone
        ? filtered.where((d) => d.spec.stage == SpecStage.done).length
        : 0;
    final visible = hideDone
        ? [
            for (final d in filtered)
              if (d.spec.stage != SpecStage.done) d,
          ]
        : filtered;
    final parallel = ref
        .watch(projectConfigProvider(ws.path))
        .value
        ?.autopilot
        .parallel;
    final selectedId = ref.watch(boardSelectedSpecProvider);
    final view = ref.watch(boardGraphViewProvider);
    final selected = cards.where((d) => d.spec.id == selectedId).firstOrNull;
    // A spec opened from Início, the palette or a notification (SPEC-042 R9).
    if (selected != null && !sprint.matches(selected.spec)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ref
            .read(boardSprintProvider.notifier)
            .set(sprintFilterOf(selected.spec));
      });
    }
    final elsewhere = sprint.isAll
        ? 0
        : cards.where((d) => !sprint.matches(d.spec) && attention(d)).length;
    // SPEC-054 R2: the cards on screen that need the person, in the order
    // of the attention queue (wave, then code, as SPEC-030 R8).
    final shakeWaves = dependencyWaves([for (final d in cards) d.spec]);
    final shakeCards = visible.where(attention).toList()
      ..sort((a, b) {
        final w = (shakeWaves[a.spec.id] ?? 0).compareTo(
          shakeWaves[b.spec.id] ?? 0,
        );
        return w == 0 ? a.spec.code.compareTo(b.spec.code) : w;
      });
    final body = cards.isEmpty
        ? _Empty(
            drafts == 0
                ? 'Nenhuma spec ainda. Crie uma em Specs ou planeje '
                      'o projeto em Projeto.'
                : 'Nenhuma spec no quadro. Aprove uma spec e leve-a da '
                      'Bandeja para o Backlog.',
          )
        : visible.isEmpty && hiddenDone > 0
        ? _Empty(
            hiddenDone == 1
                ? 'Nenhum cartão em andamento. 1 spec concluída está oculta.'
                : 'Nenhum cartão em andamento. $hiddenDone specs concluídas '
                      'estão ocultas.',
            action: (
              key: 'board-show-done',
              label: 'Mostrar concluídas',
              onTap: () => ref.read(boardHideDoneProvider.notifier).set(false),
            ),
          )
        : !sprint.isAll && !cards.any((d) => sprint.matches(d.spec))
        ? _Empty(
            'Esta sprint ainda não tem specs.',
            action: (
              key: 'board-sprint-organize',
              label: 'Organizar sprints',
              onTap: () => showOrganizeSprintsDialog(
                context,
                ref,
                specs: [for (final d in cards) d.spec],
                sprints: ref.read(sprintsProvider(ws.id)).value ?? const [],
              ),
            ),
          )
        : visible.isEmpty
        ? const _Empty('Nenhum cartão passa pelos filtros.')
        : view == BoardView.graph
        ? SpecCanvas(
            cards: visible,
            all: [for (final d in cards) d.spec],
            attention: attention,
            highlightNext: ref.watch(
              autopilotProvider.select((s) => s.contains(ws.id)),
            ),
            attentionCount: attentionCount,
          )
        : view == BoardView.focus
        ? SpecFocusView(
            key: _focusView,
            cards: visible,
            all: cards,
            attention: attention,
          )
        : _Board(
            cards: visible,
            all: [for (final d in cards) d.spec],
            attention: attention,
            parallel: parallel,
          );
    // SPEC-068 R7: the Bandeja opens left of the Backlog.
    Widget withTray(Widget child) => !trayOpen
        ? child
        : Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BoardTray(workspaceId: ws.id, specs: specs),
              Expanded(child: child),
            ],
          );
    return Shortcuts(
      shortcuts: const {
        CharacterActivator('/'): _FolderSearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _FolderSearchIntent(),
      },
      child: Actions(
        actions: {_FolderSearchIntent: _FolderSearchAction()},
        child: ColoredBox(
          color: AppColors.background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SpecSyncBar(
                workspace: ws,
                specs: specs,
                selected: selected?.spec,
              ),
              _Header(
                workspaceId: ws.id,
                workspacePath: ws.path,
                total: cards.length,
                drafts: drafts,
                cards: cards,
                attentionCount: attentionCount,
                hiddenDone: hiddenDone,
                parallel: parallel,
                attention: attention,
              ),
              if (elsewhere > 0)
                _SprintNotice(
                  count: elsewhere,
                  onTap: () {
                    ref
                        .read(boardSprintProvider.notifier)
                        .set(const SprintFilter.all());
                    ref
                        .read(boardFilterProvider.notifier)
                        .set(filter.copyWith(attention: true));
                  },
                ),
              for (final f in replanFailures)
                _ReplanWarning(workspace: ws, failure: f),
              if (legacy.isNotEmpty)
                _LegacyBanner(
                  count: legacy.length,
                  onOpen: () => showLegacyTasksDialog(context, ws, legacy),
                ),
              Expanded(
                // SPEC-054: one host for the board, side panel or not, so
                // selecting a card keeps the turns and the counts.
                child: AttentionShakeHost(
                  queue: [for (final d in shakeCards) d.spec.id],
                  reasons: {
                    for (final d in shakeCards)
                      d.spec.id: specAttentionReason(ref, d),
                  },
                  selected: selectedId,
                  child: withTray(
                    selected == null || view != BoardView.columns
                        ? body
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: body),
                              Container(
                                key: const ValueKey('board-side-panel'),
                                width: 360,
                                padding: const EdgeInsets.all(16),
                                decoration: const BoxDecoration(
                                  color: AppColors.panel,
                                  border: Border(
                                    left: BorderSide(color: AppColors.border),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: IconButton(
                                        key: const ValueKey('board-side-close'),
                                        tooltip: 'Fechar',
                                        iconSize: 16,
                                        visualDensity: VisualDensity.compact,
                                        icon: const Icon(
                                          Icons.close,
                                          color: AppColors.textSecondary,
                                        ),
                                        onPressed: () => ref
                                            .read(
                                              boardSelectedSpecProvider
                                                  .notifier,
                                            )
                                            .select(null),
                                      ),
                                    ),
                                    Expanded(
                                      child: SpecStepsPanel(
                                        specId: selected.spec.id,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What waits for the person in other sprints (SPEC-042 R9).
class _SprintNotice extends StatelessWidget {
  const _SprintNotice({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    key: const ValueKey('board-sprint-notice'),
    color: AppColors.amberTint,
    child: InkWell(
      onTap: onTap,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.border)),
        ),
        child: Row(
          spacing: 10,
          children: [
            const Icon(Icons.chat_bubble, size: 14, color: AppColors.amber),
            Text(
              count == 1
                  ? '1 em outra sprint precisa de você'
                  : '$count em outras sprints precisam de você',
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
            const Text(
              'Ver em Todas',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: AppColors.amber,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text, {this.action});

  final String text;
  final ({String key, String label, VoidCallback onTap})? action;

  @override
  Widget build(BuildContext context) {
    final a = action;
    return ColoredBox(
      color: AppColors.background,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
            if (a != null) ...[
              const SizedBox(height: 10),
              TextButton(
                key: ValueKey(a.key),
                onPressed: a.onTap,
                child: Text(a.label),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Width of the Quadro's bar below which the filters fold into one
/// "Filtros" chip (SPEC-053 R9): about a 1240 px window.
const foldFiltersBelow = 1120.0;

class _Header extends ConsumerWidget {
  const _Header({
    required this.workspaceId,
    required this.workspacePath,
    required this.total,
    required this.drafts,
    required this.cards,
    required this.attentionCount,
    required this.hiddenDone,
    required this.parallel,
    required this.attention,
  });

  final bool Function(SpecCardData) attention;
  final int workspaceId;
  final String workspacePath;
  final int total;
  final int drafts;
  final List<SpecCardData> cards;
  final int attentionCount;

  /// Concluded cards hidden by "Ocultar concluídas" (SPEC-019 R5).
  final int hiddenDone;
  final int? parallel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(
      autopilotProvider.select((s) => s.contains(workspaceId)),
    );
    final pilot = ref.read(autopilotProvider.notifier);
    final filter = ref.watch(boardFilterProvider);
    final filters = ref.read(boardFilterProvider.notifier);
    final phases = {for (final d in cards) ?d.spec.phase}.toList()..sort();
    final agents = {for (final d in cards) ?d.spec.agentName}.toList()..sort();
    // Autopilot strip: running / limit, wave, spent today.
    final specs = [for (final d in cards) d.spec];
    final waves = dependencyWaves(specs);
    final next = nextWave(specs, waves);
    final waveCount = waves.isEmpty
        ? 0
        : waves.values.fold(0, (m, v) => v > m ? v : m) + 1;
    final running = cards
        .where((d) => d.spec.stage == SpecStage.running)
        .length;
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final spent = cards.fold<double>(
      0,
      (a, d) =>
          a +
          d.sessions
              .where((s) => !s.startedAt.isBefore(day))
              .fold(0.0, (x, s) => x + s.costUsd),
    );
    final budget = ref
        .watch(projectConfigProvider(workspacePath))
        .value
        ?.autopilot
        .dailyBudgetUsd;
    final waiting = cards.where((d) => d.autopilotWait.isNotEmpty).length;
    final strip = [
      // SPEC-064 R5.
      if (on) 'Executando · $running rodando · $waiting esperando',
      if (!on)
        parallel == null
            ? '$running em execução'
            : '$running de $parallel em paralelo',
      if (next != null && waveCount > 1) 'onda ${next + 1} de $waveCount',
      '${formatCost(spent)}${budget == null ? '' : ' / ${formatCost(budget)}'} hoje',
    ].join(' · ');

    Widget chip(String label, bool on, VoidCallback onTap, String keyName) =>
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Material(
            key: ValueKey('board-filter-$keyName'),
            color: on ? AppColors.amberTint : Colors.transparent,
            shape: StadiumBorder(
              side: BorderSide(color: on ? AppColors.amber : AppColors.border),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: Container(
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                alignment: Alignment.center,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    color: on ? AppColors.amber : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        );
    Widget menuChip<T>(
      String label,
      T? value,
      List<T> options,
      void Function(T?) onPick,
      String keyName,
    ) => PopupMenuButton<String>(
      key: ValueKey('board-filter-$keyName'),
      tooltip: label,
      color: AppColors.panelSolid,
      onSelected: (v) =>
          onPick(v == '' ? null : options.firstWhere((o) => '$o' == v)),
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: '',
          child: Text('todas', style: TextStyle(fontSize: 12)),
        ),
        for (final o in options)
          PopupMenuItem(
            value: '$o',
            child: Text('$o', style: const TextStyle(fontSize: 12)),
          ),
      ],
      child: Container(
        height: 26,
        margin: const EdgeInsets.only(right: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: value == null ? Colors.transparent : AppColors.amberTint,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: value == null ? AppColors.border : AppColors.amber,
          ),
        ),
        child: Text(
          '$label: ${value ?? 'todas'}',
          style: TextStyle(
            fontSize: 11,
            color: value == null ? AppColors.textSecondary : AppColors.amber,
          ),
        ),
      ),
    );

    final hideDone = ref.watch(boardHideDoneProvider);
    final filterChips = <Widget>[
      chip(
        attentionCount == 0
            ? 'Precisam de mim'
            : 'Precisam de mim · $attentionCount',
        filter.attention,
        () => filters.set(filter.copyWith(attention: !filter.attention)),
        'attention',
      ),
      chip(
        hideDone ? 'Ocultar concluídas · $hiddenDone' : 'Ocultar concluídas',
        hideDone,
        () => ref.read(boardHideDoneProvider.notifier).toggle(),
        'hide-done',
      ),
      // A value set stays visible so it can be cleared.
      if (phases.isNotEmpty || filter.phase != null)
        menuChip(
          'Fase',
          filter.phase,
          phases,
          (v) => filters.set(filter.copyWith(phase: () => v)),
          'phase',
        ),
      if (agents.isNotEmpty || filter.agent != null)
        menuChip(
          'Agente',
          filter.agent,
          agents,
          (v) => filters.set(filter.copyWith(agent: () => v)),
          'agent',
        ),
    ];
    // SPEC-053 R9: in a narrow bar the filters fold into one chip.
    final activeFilters = [
      filter.attention,
      hideDone,
      filter.phase != null,
      filter.agent != null,
    ].where((x) => x).length;
    Widget foldedFilters() => PopupMenuButton<String>(
      key: const ValueKey('board-filters-folded'),
      tooltip: 'Filtros',
      color: AppColors.panelSolid,
      onSelected: (v) {
        if (v == 'attention') {
          filters.set(filter.copyWith(attention: !filter.attention));
        } else if (v == 'hide-done') {
          ref.read(boardHideDoneProvider.notifier).toggle();
        } else if (v.startsWith('phase:')) {
          final x = v.substring(6);
          filters.set(filter.copyWith(phase: () => x.isEmpty ? null : x));
        } else if (v.startsWith('agent:')) {
          final x = v.substring(6);
          filters.set(filter.copyWith(agent: () => x.isEmpty ? null : x));
        }
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem(
          value: 'attention',
          checked: filter.attention,
          child: Text(
            attentionCount == 0
                ? 'Precisam de mim'
                : 'Precisam de mim · $attentionCount',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        CheckedPopupMenuItem(
          value: 'hide-done',
          checked: hideDone,
          child: const Text(
            'Ocultar concluídas',
            style: TextStyle(fontSize: 12),
          ),
        ),
        if (phases.isNotEmpty || filter.phase != null) ...[
          const PopupMenuDivider(),
          for (final o in ['', ...phases])
            CheckedPopupMenuItem(
              value: 'phase:$o',
              checked: (filter.phase ?? '') == o,
              child: Text(
                'Fase: ${o.isEmpty ? 'todas' : o}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
        if (agents.isNotEmpty || filter.agent != null) ...[
          const PopupMenuDivider(),
          for (final o in ['', ...agents])
            CheckedPopupMenuItem(
              value: 'agent:$o',
              checked: (filter.agent ?? '') == o,
              child: Text(
                'Agente: ${o.isEmpty ? 'todos' : o}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      ],
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: activeFilters > 0 ? AppColors.amberTint : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: activeFilters > 0 ? AppColors.amber : AppColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.filter_list,
              size: 14,
              color: activeFilters > 0
                  ? AppColors.amber
                  : AppColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              activeFilters == 0 ? 'Filtros' : 'Filtros · $activeFilters',
              style: TextStyle(
                fontSize: 11,
                color: activeFilters > 0
                    ? AppColors.amber
                    : AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final folded = box.maxWidth < foldFiltersBelow;
          final leftRow = Row(
            key: const ValueKey('board-bar-left'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Quadro',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 10),
              Text(
                '$total',
                key: const ValueKey('board-total'),
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 14),
              SprintSelector(
                workspaceId: workspaceId,
                specs: specs,
                waiting: (s) =>
                    cards.any((d) => d.spec.id == s.id && attention(d)),
              ),
              const SizedBox(width: 14),
              if (folded)
                foldedFilters()
              else
                // The filters give way first when the room runs out.
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: filterChips,
                    ),
                  ),
                ),
            ],
          );
          // Folded, the left zone has no flexible part: with large text it
          // is clipped at the edge of its room instead of overflowing.
          final left = folded
              ? UnconstrainedBox(
                  constrainedAxis: Axis.vertical,
                  alignment: Alignment.centerLeft,
                  clipBehavior: Clip.hardEdge,
                  child: leftRow,
                )
              : leftRow;
          // The strip shortens with an ellipsis (R9).
          final stripRow = Row(
            key: const ValueKey('board-bar-strip'),
            mainAxisSize: MainAxisSize.min,
            children: [
              // SPEC-076 R14.
              Flexible(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: BoardAgentsCount(workspaceId: workspaceId),
                ),
              ),
              Flexible(
                flex: 3,
                child: Text(
                  on ? 'Autopilot · $strip' : strip,
                  key: const ValueKey('board-strip'),
                  textWidthBasis: TextWidthBasis.longestLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11,
                    color: on ? AppColors.teal : AppColors.textMuted,
                  ),
                ),
              ),
            ],
          );
          // Agendar and Executar tudo never leave the bar (R9), and neither
          // does the Bandeja, which replaced "N em rascunho fora do quadro"
          // (SPEC-068 R7).
          final actions = Row(
            key: const ValueKey('board-bar-right'),
            mainAxisSize: MainAxisSize.min,
            children: [
              BoardTrayButton(count: drafts, compact: folded),
              const SizedBox(width: 8),
              // SPEC-112 R14.
              BoardDebtsChip(
                workspaceId: workspaceId,
                root: workspacePath,
                compact: folded,
              ),
              Builder(
                builder: (context) {
                  ref.watch(appSettingsProvider);
                  final schedule = pilot.scheduleOf(workspaceId);
                  final label = schedule == null ? 'Agendar' : schedule.label;
                  return Tooltip(
                    message: label,
                    child: TextButton.icon(
                      key: const ValueKey('board-schedule'),
                      onPressed: () =>
                          showScheduleDialog(context, ref, workspaceId),
                      icon: const Icon(Icons.schedule, size: 16),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: on
                    ? 'Parar: desliga o automático e interrompe as sessões '
                          'das specs'
                    : 'Executar tudo: mostra quem começa agora, quem espera '
                          'e por quê antes de começar',
                child: AppPressable(
                  child: FilledButton.icon(
                    key: const ValueKey('board-autopilot'),
                    // SPEC-064 R1: a preview first.
                    onPressed: () => on
                        ? pilot.stop(workspaceId)
                        : showAutopilotPreview(context, ref, workspaceId),
                    icon: Icon(on ? Icons.stop : Icons.play_arrow, size: 16),
                    label: Text(on ? 'Parar' : 'Executar tudo'),
                  ),
                ),
              ),
            ],
          );
          return SizedBox(
            height: BoardViewSwitch.height + 4,
            child: CustomMultiChildLayout(
              delegate: BoardBarLayout(),
              children: [
                LayoutId(id: BoardBarLayout.left, child: left),
                LayoutId(
                  id: BoardBarLayout.center,
                  child: const BoardViewSwitch(),
                ),
                LayoutId(id: BoardBarLayout.strip, child: stripRow),
                LayoutId(id: BoardBarLayout.actions, child: actions),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A round of SPEC-037 R13 that failed: the spec kept its plan and can run.
class _ReplanWarning extends ConsumerWidget {
  const _ReplanWarning({required this.workspace, required this.failure});

  final Workspace workspace;
  final ReplanFailure failure;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = failure.commitFailed
        ? 'O plano de ${failure.code} foi atualizado, mas o commit falhou: '
              '${failure.cause} Sem o commit, a worktree da execução parte do '
              'plano antigo.'
        : 'Não foi possível atualizar o plano de ${failure.code}. A spec '
              'manteve o plano anterior e pode ser executada.';
    return Container(
      key: ValueKey('board-replan-warning-${failure.code}'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      decoration: const BoxDecoration(
        color: AppColors.amberTint,
        border: Border(bottom: BorderSide(color: SessionColors.approvalBorder)),
      ),
      child: Row(
        children: [
          AppIcon(AppIcons.warning, size: 15, color: AppColors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Tooltip(
              message: failure.cause,
              child: Text(
                text,
                style: const TextStyle(fontSize: 12, color: AppColors.text),
              ),
            ),
          ),
          if (!failure.commitFailed) ...[
            const SizedBox(width: 10),
            SmallButton(
              key: ValueKey('board-replan-retry-${failure.code}'),
              label: 'Tentar de novo',
              height: 30,
              onTap: () => unawaited(
                ref
                    .read(specAutoPlannerProvider.notifier)
                    .retryReplan(workspace, failure.specId),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LegacyBanner extends StatelessWidget {
  const _LegacyBanner({required this.count, required this.onOpen});

  final int count;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('board-legacy'),
    margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: SessionColors.approvalBg,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: SessionColors.approvalBorder),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            count == 1
                ? '1 tarefa antiga não pertence a nenhuma etapa.'
                : '$count tarefas antigas não pertencem a nenhuma etapa.',
            style: const TextStyle(fontSize: 12, color: AppColors.amber),
          ),
        ),
        SmallButton(
          key: const ValueKey('board-legacy-open'),
          label: 'Revisar',
          height: 26,
          onTap: onOpen,
        ),
      ],
    ),
  );
}

class _Board extends StatelessWidget {
  const _Board({
    required this.cards,
    required this.all,
    required this.attention,
    required this.parallel,
  });

  final List<SpecCardData> cards;

  /// Every spec of the board (dependency waves of the Backlog groups).
  final List<Spec> all;
  final bool Function(SpecCardData) attention;
  final int? parallel;

  static const _gap = 14.0;
  static const _pad = 20.0;
  static const _minCol = 240.0;

  /// Below this height the columns no longer fit their header and a card:
  /// the whole Board scrolls vertically instead of clipping.
  static const _minHeight = 360.0;

  Widget? _flying(int id) {
    final data = cards.where((d) => d.spec.id == id).firstOrNull;
    return data == null ? null : SpecCard(data: data);
  }

  @override
  Widget build(BuildContext context) => BoardFlights(
    stages: {for (final d in cards) d.spec.id: d.spec.stage},
    cardOf: _flying,
    child: _layout(),
  );

  Widget _layout() => LayoutBuilder(
    builder: (context, c) {
      final avail = c.maxWidth - 2 * _pad - 3 * _gap;
      final colW = math.max(_minCol, avail / 4);
      final width = colW * 4 + 3 * _gap + 2 * _pad;
      final board = SizedBox(
        width: width,
        height: math.max(c.maxHeight, _minHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _pad, vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final s in SpecStage.values) ...[
                if (s != SpecStage.backlog) const SizedBox(width: _gap),
                SizedBox(
                  width: colW,
                  child: _Column(
                    stage: s,
                    width: colW,
                    cards: attentionFirst(
                      orderedCards([
                        for (final d in cards)
                          if (d.spec.stage == s) d,
                      ]),
                      attention,
                    ),
                    waves: s == SpecStage.backlog ? dependencyWaves(all) : null,
                    limit: s == SpecStage.running ? parallel : null,
                    byId: {for (final x in all) x.id: x},
                    order: [
                      for (final spec
                          in all.where((x) => x.stage == s).toList()
                            ..sort(compareBoardOrder))
                        spec.id,
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
      final wide = width <= c.maxWidth + 0.5
          ? board
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: board,
            );
      if (c.maxHeight >= _minHeight) return wide;
      return Scrollbar(
        thumbVisibility: true,
        child: SingleChildScrollView(
          key: const ValueKey('board-vertical-scroll'),
          child: wide,
        ),
      );
    },
  );
}

/// Cards that wait for the user first, the rest in their saved order
/// (UX v2, U8).
List<SpecCardData> attentionFirst(
  List<SpecCardData> cards,
  bool Function(SpecCardData) attention,
) => [
  for (final d in cards)
    if (attention(d)) d,
  for (final d in cards)
    if (!attention(d)) d,
];

/// Rows of a column: a group label ("Prontas · onda 2", "Bloqueadas") or a
/// card. Only the Backlog is grouped.
List<Object> columnRows(
  SpecStage stage,
  List<SpecCardData> cards,
  Map<int, int>? waves,
) {
  if (stage != SpecStage.backlog || waves == null) return cards;
  final ready = [
    for (final d in cards)
      if (d.blockers.isEmpty) d,
  ];
  final blocked = [
    for (final d in cards)
      if (d.blockers.isNotEmpty) d,
  ];
  String wave(List<SpecCardData> list) {
    final ws = {for (final d in list) (waves[d.spec.id] ?? 0) + 1}.toList()
      ..sort();
    return ws.isEmpty
        ? ''
        : ws.length == 1
        ? ' · onda ${ws.single}'
        : ' · ondas ${ws.first}–${ws.last}';
  }

  return [
    if (ready.isNotEmpty) 'Prontas${wave(ready)}',
    ...ready,
    if (blocked.isNotEmpty) 'Bloqueadas${wave(blocked)}',
    ...blocked,
  ];
}

class _Column extends ConsumerWidget {
  const _Column({
    required this.stage,
    required this.width,
    required this.cards,
    required this.order,
    this.waves,
    this.limit,
    this.byId = const {},
  });

  final SpecStage stage;
  final double width;
  final List<SpecCardData> cards;

  /// Every spec of the board, to tell a valid drop (SPEC-071 R9).
  final Map<int, Spec> byId;

  /// Why the spec [id] cannot be dropped here (null = it can).
  String? _whyNot(int? id) {
    final spec = id == null ? null : byId[id];
    return spec == null ? null : manualMoveBlock(spec, stage);
  }

  /// Ids of every spec of the column in board order (hidden by the filters
  /// too): what "↑ / ↓" saves.
  final List<int> order;

  /// Dependency waves (Backlog only: "Prontas · onda N" / "Bloqueadas").
  final Map<int, int>? waves;

  /// `autopilot.paralelo` (Em execução only: "3 / 3").
  final int? limit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focus = ref.watch(boardFocusSpecProvider);
    final focusHere = focus != null && cards.any((c) => c.spec.id == focus);
    return DragTarget<int>(
      key: ValueKey('board-column-${stage.name}'),
      onWillAcceptWithDetails: (d) =>
          !cards.any((c) => c.spec.id == d.data) &&
          byId.containsKey(d.data) &&
          _whyNot(d.data) == null,
      onAcceptWithDetails: (d) {
        if (_whyNot(d.data) != null) return;
        BoardFlights.of(context).drop(d.data, d.offset, width - 20);
        ref.read(specsRepoProvider).setStage(d.data, stage);
      },
      builder: (context, candidate, rejected) => Container(
        // A glass column (SPEC-049 R3).
        decoration: BoxDecoration(
          color: AppColors.panel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: candidate.isNotEmpty
                ? AppColors.amber
                : GlassColors.hairline,
          ),
        ),
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
              child: Row(
                children: [
                  Dot(specStageColor(stage)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      specStageLabel(stage).toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: sectionTitleStyle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _ColumnCount(stage: stage, count: cards.length, limit: limit),
                  if (limit != null) ...[
                    const Spacer(),
                    const Text(
                      'limite do Autopilot',
                      style: TextStyle(
                        fontSize: 10,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // SPEC-071 R9: an invalid column does not light up and says why.
            if (rejected.whereType<int>().map(_whyNot).nonNulls.firstOrNull
                case final why?)
              Container(
                key: ValueKey('board-column-why-${stage.name}'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceRaised,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: GlassColors.hairline),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.block,
                      size: 14,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        why,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: cards.isEmpty
                  ? const Center(
                      child: Text(
                        'Arraste specs para cá',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.textMuted,
                        ),
                      ),
                    )
                  : ListView.separated(
                      // "Voltar à spec" (SPEC-021 R4): build the whole column
                      // while a card of it waits to be scrolled into view.
                      scrollCacheExtent: focusHere
                          ? const ScrollCacheExtent.pixels(1e6)
                          : null,
                      itemCount: columnRows(stage, cards, waves).length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, r) {
                        final row = columnRows(stage, cards, waves)[r];
                        if (row is String) {
                          return Padding(
                            key: ValueKey('board-group-$row'),
                            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                            child: Text(
                              row,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.textMuted,
                              ),
                            ),
                          );
                        }
                        final d = row as SpecCardData;
                        // Neighbours as shown (attention first, Prontas /
                        // Bloqueadas), saved into the full column order.
                        final shown = [
                          for (final x in columnRows(stage, cards, waves))
                            if (x is SpecCardData) x,
                        ];
                        final i = shown.indexOf(d);
                        Future<void> move(int delta) async {
                          final j = i + delta;
                          if (j < 0 || j >= shown.length) return;
                          await ref
                              .read(specsRepoProvider)
                              .setBoardOrder(
                                moveInColumn(
                                  order,
                                  d.spec.id,
                                  shown[j].spec.id,
                                  delta,
                                ),
                              );
                        }

                        final card = SpecCard(
                          data: d,
                          onMove: shown.length > 1 ? move : null,
                          isFirst: i == 0,
                          isLast: i == shown.length - 1,
                        );
                        return BoardCardSlot(
                          key: ValueKey('board-slot-${d.spec.id}'),
                          id: d.spec.id,
                          child: Draggable<int>(
                            key: ValueKey('board-card-${d.spec.code}'),
                            data: d.spec.id,
                            feedback: Material(
                              color: Colors.transparent,
                              child: SizedBox(
                                width: width - 20,
                                child: Opacity(opacity: 0.9, child: card),
                              ),
                            ),
                            childWhenDragging: Opacity(
                              opacity: 0.35,
                              child: card,
                            ),
                            child: AttentionShake(
                              specId: d.spec.id,
                              child: card,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Cards in a column ("3 / 3" under the Autopilot limit); a new number fades
/// over the old one in `base` (SPEC-034 R7).
class _ColumnCount extends StatelessWidget {
  const _ColumnCount({
    required this.stage,
    required this.count,
    required this.limit,
  });

  final SpecStage stage;
  final int count;
  final int? limit;

  @override
  Widget build(BuildContext context) {
    final limit = this.limit;
    final label = limit == null ? '$count' : '$count / $limit';
    return AnimatedSwitcher(
      duration: AppMotion.duration(context, AppMotion.base),
      reverseDuration: AppMotion.duration(context, AppMotion.baseExit),
      switchInCurve: AppMotion.enter,
      switchOutCurve: AppMotion.exit,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        children: [...previous, ?current],
      ),
      child: KeyedSubtree(
        key: ValueKey(label),
        child: Text(
          label,
          key: ValueKey('board-column-count-${stage.name}'),
          style: TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 11,
            color: limit != null && count >= limit
                ? AppColors.amber
                : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Card of a spec: code, phase, title, progress, current step, blockers,
/// agent, cost and the action that fits its state.
class SpecCard extends ConsumerWidget {
  const SpecCard({
    super.key,
    required this.data,
    this.onMove,
    this.isFirst = false,
    this.isLast = false,
  });

  final SpecCardData data;

  /// Moves the card up (-1) / down (+1) in its column (null = no menu item).
  final Future<void> Function(int delta)? onMove;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // SPEC-069 R9: a VIBE has its own card, that opens its conversation.
    if (data.spec.kind == SpecKind.vibe) return VibeCard(spec: data.spec);
    final spec = data.spec;
    final last = data.lastSession;
    final alive =
        last != null &&
        ref.watch(sessionManagerProvider.select((m) => m.isAlive(last.id)));
    final liveStatus = alive ? last.status : null;
    final busy =
        liveStatus == SessionStatus.running ||
        liveStatus == SessionStatus.waitingApproval;
    final (done, total) = progressOf(data.steps);
    final current = data.current;
    final blocked = data.blockers.isNotEmpty && spec.stage != SpecStage.done;
    final waitingUser = current?.status == StepStatus.needsInput;
    final prep = ref.watch(worktreePrepProvider.select((m) => m[spec.id]));

    final changedOnDisk = ref.watch(
      workspaceWatcherProvider.select((s) => s.contains(spec.id)),
    );
    final duel =
        (ref.watch(openDuelsProvider(spec.workspaceId)).value ??
                const <SpecDuel>[])
            .where((d) => d.specId == spec.id)
            .firstOrNull;

    var meta = '';
    var metaColor = AppColors.textSecondary;
    var border = AppColors.border;
    if (spec.stage == SpecStage.done) {
      meta = 'concluída';
    } else if (duel != null) {
      meta = duel.state == 'pronto'
          ? 'A/B prontas para comparar'
          : 'A/B rodando · ${duel.steps}';
      metaColor = AppColors.lilac;
    } else if (changedOnDisk && !busy) {
      meta = 'spec alterada no disco';
      metaColor = AppColors.amber;
      border = SessionColors.approvalBorder;
    } else if (prep?.running ?? false) {
      meta = 'Preparando worktree…';
      metaColor = AppColors.lilac;
    } else if (prep?.error != null) {
      meta = 'falha ao preparar o worktree';
      metaColor = AppColors.red;
      border = SessionColors.stopBorder;
    } else if (busy) {
      final dur = DateTime.now().difference(last!.startedAt);
      meta = liveStatus == SessionStatus.waitingApproval
          ? 'aguardando aprovação'
          : '${current?.id ?? ''} rodando · ${formatDuration(dur)}';
      if (liveStatus == SessionStatus.waitingApproval) {
        metaColor = AppColors.amber;
        border = SessionColors.approvalBorder;
      } else {
        border = SessionColors.runningToolBorder;
      }
    } else if (current?.status == StepStatus.verifying) {
      meta = '${current!.id} verificando';
      metaColor = AppColors.lilac;
    } else if (waitingUser) {
      meta = current!.gateFailed
          ? '${current.id} · verificação falhou'
          : '${current.id} aguardando você';
      metaColor = AppColors.amber;
      border = SessionColors.approvalBorder;
    } else if (data.autopilotWait.isNotEmpty) {
      // SPEC-064 R4: "Executar tudo" starts it when these are released.
      meta = 'espera ${data.autopilotWait.join(', ')}';
      metaColor = AppColors.amber;
      border = SessionColors.approvalBorder;
    } else if (blocked) {
      meta = 'bloqueada por ${data.blockers.join(', ')}';
      metaColor = AppColors.red;
    } else if (total == 0) {
      meta = 'sem requisitos';
      metaColor = AppColors.red;
    } else if (spec.stage == SpecStage.review) {
      meta =
          reviewerLabel(spec, running: true) ??
          (spec.reviewRounds > 0
              ? 'pronta para review · ${spec.reviewRounds} correção(ões) do revisor'
              : 'pronta para review');
      if (spec.reviewPhase == ReviewPhase.auto) metaColor = AppColors.lilac;
    } else {
      meta = done == 0 ? 'pronta' : 'próxima: ${current?.id ?? '—'}';
    }

    final attention = needsAttention(
      data,
      waitingApproval: liveStatus == SessionStatus.waitingApproval,
      prepFailed: prep?.error != null,
      changedOnDisk: changedOnDisk,
      duelReady: duel?.state == 'pronto',
    );
    if (attention) {
      meta = boardAttentionReason(
        data,
        waitingApproval: liveStatus == SessionStatus.waitingApproval,
        prepFailed: prep?.error != null,
        changedOnDisk: changedOnDisk,
        duelReady: duel?.state == 'pronto',
        judge: switch (duel == null ? null : duelVerdictOf(duel)) {
          final v? => judgeBadgeText(v),
          null => null,
        },
      );
    }
    // SPEC-123 R17: the item of the box for this spec. A card that already
    // needs attention keeps the reason of SPEC-030 R4, read from the same
    // steps; one that does not (open questions, a cancelled issue, a pending
    // decision) takes "Para você · <reason>" from the box. Snoozed, the card
    // shows "adiado", but its border and pulse follow the source (D7).
    final need = spec.stage == SpecStage.done
        ? null
        : ref.watch(needCardProvider(spec.id));
    if (need != null && !attention && !busy && need.ownReason) {
      meta = need.reason;
      if (!need.snoozed) metaColor = AppColors.amber;
    }

    final gate = ref.watch(
      gateRunningProvider.select((g) => g.contains(spec.id)),
    );
    final planLock = ref.watch(
      specAutoPlannerProvider.select((s) => s.lockOf(spec.id)),
    );
    if (planLock != null) border = SessionColors.approvalBorder;
    final canRun =
        !busy &&
        !gate &&
        !blocked &&
        planLock == null &&
        total > 0 &&
        done < total &&
        spec.stage != SpecStage.done;
    final selected = ref.watch(boardSelectedSpecProvider) == spec.id;
    if (ref.watch(boardFocusSpecProvider) == spec.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        ref.read(boardFocusSpecProvider.notifier).select(null);
        Scrollable.ensureVisible(
          context,
          alignment: 0.3,
          duration: const Duration(milliseconds: 200),
        );
      });
    }
    return AppPressable(
      borderRadius: BorderRadius.circular(8),
      hoverTint: AppPressable.tint,
      // A card with a warning keeps its colour.
      hoverBorder: border == AppColors.border ? AppColors.borderHover : null,
      hoverShadow: AppPressable.cardShadow,
      child: InkWell(
        key: ValueKey('board-open-${spec.code}'),
        borderRadius: BorderRadius.circular(8),
        // The side panel (U8): same card again closes it.
        onTap: () => ref
            .read(boardSelectedSpecProvider.notifier)
            .select(selected ? null : spec.id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          // A glass card; a state border (running, needs you) also glows
          // (SPEC-049 R3, R4).
          decoration: BoxDecoration(
            color: selected
                ? SessionColors.selectedBg
                : AppColors.surfaceRaised,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected && border == AppColors.border
                  ? SessionColors.selectedBorder
                  : border == AppColors.border
                  ? GlassColors.hairline
                  : border,
            ),
            boxShadow: [
              if (border != AppColors.border)
                BoxShadow(color: border.withValues(alpha: .18), blurRadius: 18),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // SPEC-076 R13: the agent's robot on the top right.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            // The left group takes the free space: the issue badge
                            // ("#188 fechada") does not share it with a Spacer.
                            Expanded(
                              child: Row(
                                children: [
                                  Text(
                                    spec.code,
                                    style: const TextStyle(
                                      fontFamily: AppFonts.mono,
                                      fontSize: 11,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                  // SPEC-101 R15: who works on it, beside
                                  // the robot; a Claude-only spec has none.
                                  if (cardProviderBadge(spec, last)
                                      case final p?) ...[
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: ProviderChip(
                                        p,
                                        key: ValueKey(
                                          'board-provider-badge-${spec.code}',
                                        ),
                                        dense: true,
                                      ),
                                    ),
                                  ],
                                  // SPEC-074 R1.
                                  if (spec.issueNumber != null) ...[
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Listener(
                                        onPointerDown: AppPressable.claim,
                                        child: IssueBadge(
                                          spec: spec,
                                          compact: true,
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (spec.phase != null) ...[
                                    const SizedBox(width: 6),
                                    _Chip(spec.phase!),
                                  ],
                                  // SPEC-123 R17: snoozed in the box.
                                  if (need?.snoozed ?? false) ...[
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: _NeedSnoozedBadge(
                                        key: ValueKey(
                                          'board-need-snoozed-${spec.code}',
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 6),
                                  Listener(
                                    onPointerDown: AppPressable.claim,
                                    child: GateFixBadge(
                                      data: data,
                                      compact: true,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  GateWaivedBadge(
                                    steps: data.steps,
                                    compact: true,
                                    keyId: spec.code,
                                  ),
                                ],
                              ),
                            ),
                            // SPEC-081 R6 (P2): no cost on the card; it
                            // is in the panel the click opens, in quota.
                            Listener(
                              onPointerDown: AppPressable.claim,
                              child: _CardMenu(
                                data: data,
                                canRun: canRun,
                                onMove: onMove,
                                isFirst: isFirst,
                                isLast: isLast,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          spec.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Listener(
                    onPointerDown: AppPressable.claim,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6, top: 2),
                      child: CardRobot(
                        specId: spec.id,
                        workspaceId: spec.workspaceId,
                        code: spec.code,
                        stage: spec.stage,
                        // SPEC-076 R23: the robot opens the Atividades.
                        onTap: () {
                          final a = cardActivityOf(
                            ref.read(activitiesProvider),
                            spec.id,
                          );
                          if (a != null) openActivities(ref, a.id);
                        },
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Listener(
                onPointerDown: AppPressable.claim,
                child: _Progress(
                  done: done,
                  total: total,
                  specCode: spec.code,
                  steps: data.steps,
                  onStep: (s, context, focus) => openStep(
                    context,
                    spec,
                    s,
                    stepOrigin(context),
                    returnFocus: focus,
                  ),
                ),
              ),
              Builder(
                builder: (context) {
                  final subs = watchSubagentStatuses(
                    ref,
                    spec,
                    data.steps,
                    data.sessions,
                  );
                  if (subs.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: SubagentChips(statuses: subs),
                  );
                },
              ),
              if (current != null && spec.stage != SpecStage.done) ...[
                const SizedBox(height: 6),
                Text(
                  '${current.id} · ${current.text}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
                // SPEC-109 R5, R14: where the quota sent the step.
                SpecDivertLine(specId: spec.id, step: current.id),
                if (current.gate case final g?) ...[
                  const SizedBox(height: 4),
                  GateChips(report: g, keyPrefix: 'board-gate-${spec.code}'),
                ],
              ],
              if (busy && last != null) ...[
                const SizedBox(height: 4),
                LiveToolLine(session: last, specCode: spec.code),
              ],
              // SPEC-052 R7: the agent's newest progress note.
              if (spec.stage != SpecStage.done) SpecNoteLine(spec: spec),
              SuggestionBanner(spec: spec),
              // SPEC-112 R16, R17: debts in the files it changed and
              // "pago de carona?".
              Listener(
                onPointerDown: AppPressable.claim,
                child: SpecCardDebts(spec: spec, sessionId: last?.id),
              ),
              // SPEC-073 R7: the CI of the spec's PR.
              Listener(
                onPointerDown: AppPressable.claim,
                child: CiBadge(data: data),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _AgentAvatar(spec.agentName),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      spec.agentName ?? 'sem agente',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 2,
                    child: Text(
                      meta,
                      key: ValueKey('board-meta-${spec.code}'),
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: metaColor),
                    ),
                  ),
                  // SPEC-094 R15: who ran it last (glyph, never state).
                  if (last != null && hasProviderIdentity(last.provider)) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: providerBrandName(last.provider),
                      child: ProviderGlyph(
                        last.provider,
                        key: ValueKey('board-provider-${spec.code}'),
                      ),
                    ),
                  ],
                ],
              ),
              // SPEC-076 R13: the agent's request, answered from here.
              Listener(
                onPointerDown: AppPressable.claim,
                child: CardBalloon(specId: spec.id, code: spec.code),
              ),
              BoardSpecAction(data: data),
            ],
          ),
        ),
      ),
    );
  }
}

/// Provider of the badge of a card in execution (SPEC-101 R15): the
/// provider of its session when it is not the Claude Code; null otherwise.
String? cardProviderBadge(Spec spec, Session? last) =>
    spec.stage == SpecStage.running &&
        last != null &&
        !isClaudeCode(last.provider) &&
        hasProviderIdentity(last.provider)
    ? last.provider
    : null;

/// Shared by columns and the canvas detail panel.
class BoardSpecAction extends ConsumerWidget {
  const BoardSpecAction({super.key, required this.data, this.height = 28});
  final SpecCardData data;

  /// Button height: 28 on the card, 44 in the canvas panel.
  final double height;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = data.spec, last = data.lastSession;
    final alive =
        last != null &&
        ref.watch(sessionManagerProvider.select((m) => m.isAlive(last.id)));
    final busy =
        alive &&
        (last.status == SessionStatus.running ||
            last.status == SessionStatus.waitingApproval);
    final current = data.current;
    final waitingUser = current?.status == StepStatus.needsInput;
    final prep = ref.watch(worktreePrepProvider.select((m) => m[spec.id]));
    final changedOnDisk = ref.watch(
      workspaceWatcherProvider.select((s) => s.contains(spec.id)),
    );
    final duel =
        (ref.watch(openDuelsProvider(spec.workspaceId)).value ?? <SpecDuel>[])
            .where((d) => d.specId == spec.id)
            .firstOrNull;
    final (done, total) = progressOf(data.steps);
    final gate = ref.watch(
      gateRunningProvider.select((g) => g.contains(spec.id)),
    );
    final canRun =
        !busy &&
        !gate &&
        data.blockers.isEmpty &&
        total > 0 &&
        done < total &&
        spec.stage != SpecStage.done;
    final planLock = ref.watch(
      specAutoPlannerProvider.select((s) => s.lockOf(spec.id)),
    );
    final previousPlan = ref.watch(
      specAutoPlannerProvider.select(
        (s) => s.failures[spec.id]?.commitFailed == false,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (planLock != null)
          _PlanLine(
            key: ValueKey('board-plan-lock-${spec.code}'),
            text: planLock.reason,
            icon: const ActionSpinner(),
          )
        else if (previousPlan)
          _PlanLine(
            key: ValueKey('board-plan-previous-${spec.code}'),
            text: 'Plano anterior',
            icon: AppIcon(AppIcons.warning, size: 14, color: AppColors.amber),
          ),
        if (alive && last.status == SessionStatus.waitingApproval)
          _ActionButton(
            height: height,
            key: ValueKey('board-approvals-${spec.code}'),
            label: 'Abrir aprovações',
            onTap: () => openSession(ref, last.id),
          )
        else ...[
          if (duel != null && duel.state == 'pronto') ...[
            const SizedBox(height: 8),
            _ActionButton(
              height: height,
              key: ValueKey('board-duel-${spec.code}'),
              label: 'Comparar A/B',
              onTap: () => showDuelDialog(context, duel),
            ),
          ] else if (changedOnDisk) ...[
            const SizedBox(height: 6),
            const Text(
              'O arquivo da spec mudou enquanto ela rodava. Confirme para '
              'as próximas etapas usarem o texto novo.',
              style: TextStyle(fontSize: 11, color: AppColors.amber),
            ),
            const SizedBox(height: 6),
            _ActionButton(
              height: height,
              key: ValueKey('board-confirm-change-${spec.code}'),
              label: 'Confirmar alteração',
              onTap: () =>
                  ref.read(workspaceWatcherProvider.notifier).confirm(spec.id),
            ),
          ] else if (prep?.error != null) ...[
            const SizedBox(height: 6),
            Text(
              tailLines(prep!.error!, 3),
              key: ValueKey('board-prep-error-${spec.code}'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 10,
                color: AppColors.red,
              ),
            ),
            const SizedBox(height: 8),
            _ActionButton(
              height: height,
              key: ValueKey('board-prep-retry-${spec.code}'),
              label: 'Tentar de novo',
              onTap: () => runSpec(context, ref, data),
            ),
          ] else if (waitingUser &&
              !busy &&
              ref.watch(specQuotaWaitProvider(spec.id))?.step ==
                  current!.id) ...[
            // SPEC-109 R8: nothing to answer, the quota ended.
            const SizedBox(height: 8),
            QuotaWaitPanel(specId: spec.id, compact: true),
          ] else if (waitingUser && !busy && current!.sessionId != null) ...[
            // SPEC-119 R13 (mockup 6): why the gate's ladder stopped.
            if (current.gateFailed && current.gate?.stop != null) ...[
              const SizedBox(height: 8),
              GateStopBox(step: current.id, report: current.gate!),
            ],
            const SizedBox(height: 8),
            _ActionButton(
              height: height,
              key: ValueKey('board-answer-${spec.code}'),
              label: 'Responder na sessão',
              onTap: () => openSession(ref, current.sessionId!),
            ),
          ] else if (canRun) ...[
            const SizedBox(height: 8),
            _ActionButton(
              height: height,
              key: ValueKey('board-run-${spec.code}'),
              label: data.sessions.isEmpty
                  ? 'Executar'
                  : 'Continuar · ${current?.id ?? ''}',
              onTap: planLock != null
                  ? null
                  : () => runSpec(context, ref, data),
            ),
          ] else if (spec.stage == SpecStage.review) ...[
            const SizedBox(height: 8),
            _ActionButton(
              height: height,
              key: ValueKey('board-review-${spec.code}'),
              label: 'Ver review',
              onTap: () =>
                  ref.read(navigationProvider.notifier).go(AppSection.review),
            ),
          ],
        ],
      ],
    );
  }
}

/// The card's box of a step stopped on its gate (SPEC-119 R13, mockup 6):
/// "Teto da etapa: 412 mil de 400 mil tokens nas tentativas…".
class GateStopBox extends StatelessWidget {
  const GateStopBox({super.key, required this.step, required this.report});

  final String step;
  final GateReport report;

  @override
  Widget build(BuildContext context) {
    final (title, body) = gateStopText(report);
    final failure = report.failures.firstOrNull;
    final rest = body.isNotEmpty
        ? body
        : failure == null
        ? ''
        : 'Última falha: ${failure.label}.';
    return Container(
      key: ValueKey('board-gate-stop-$step'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.amberTint,
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$step · $title ',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                color: AppColors.amberLight,
              ),
            ),
            TextSpan(text: rest),
          ],
        ),
        style: const TextStyle(fontSize: 11, color: AppColors.text),
      ),
    );
  }
}

/// Selects [sessionId] and goes to Sessões. A non-empty [draft] waits in the
/// message field, unsent (SPEC-033 R12).
void openSession(WidgetRef ref, String sessionId, {String? draft}) {
  if (draft != null && draft.isNotEmpty) {
    ref.read(sessionComposerDraftProvider.notifier).put(sessionId, draft);
  }
  ref.read(selectedSessionProvider.notifier).select(sessionId);
  ref.read(navigationProvider.notifier).go(AppSection.sessions);
}

/// Same as [openSession] for callers whose widget may be gone (snackbar
/// actions).
void openSessionIn(ProviderContainer container, String sessionId) {
  container.read(selectedSessionProvider.notifier).select(sessionId);
  container.read(navigationProvider.notifier).go(AppSection.sessions);
}

/// Line of the card about its plan (SPEC-037 R13).
class _PlanLine extends StatelessWidget {
  const _PlanLine({super.key, required this.text, required this.icon});

  final String text;
  final Widget icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      children: [
        icon,
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 11, color: AppColors.amber),
          ),
        ),
      ],
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    decoration: BoxDecoration(
      color: AppColors.border,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 10, color: AppColors.textSecondary),
    ),
  );
}

/// "adiado" on a card whose items the box snoozed (SPEC-123 R17).
class _NeedSnoozedBadge extends StatelessWidget {
  const _NeedSnoozedBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    decoration: BoxDecoration(
      color: AppColors.border,
      borderRadius: BorderRadius.circular(4),
    ),
    child: const Text(
      'adiado',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 10, color: AppColors.textSecondary),
    ),
  );
}

class _AgentAvatar extends StatelessWidget {
  const _AgentAvatar(this.agent);

  final String? agent;

  @override
  Widget build(BuildContext context) => Container(
    width: 18,
    height: 18,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      color: AppColors.border,
      shape: BoxShape.circle,
    ),
    child: Text(
      (agent == null || agent!.isEmpty) ? '–' : agent![0].toUpperCase(),
      style: const TextStyle(fontSize: 10, color: AppColors.text),
    ),
  );
}

/// Colour of one segment of the card's progress (UX v2, U8): one colour
/// per state (SPEC-065 R1).
Color stepSegmentColor(StepView s) => s.gateFailed
    ? AppColors.red
    : switch (s.status) {
        StepStatus.done => AppColors.teal,
        StepStatus.running => AppColors.amber,
        StepStatus.verifying => AppColors.lilac,
        StepStatus.needsInput => AppColors.amberLight,
        StepStatus.pending => AppColors.border,
      };

/// A session or the gate is working on the step: its segment pulses
/// (SPEC-065 R2).
bool isStepActive(StepView s) =>
    !s.gateFailed &&
    (s.status == StepStatus.running || s.status == StepStatus.verifying);

class _Progress extends StatelessWidget {
  const _Progress({
    required this.done,
    required this.total,
    required this.specCode,
    required this.steps,
    this.onStep,
  });

  final int done;
  final int total;
  final String specCode;
  final List<StepView> steps;

  /// Tap on a segment (opens the step), with what opens it.
  final void Function(StepView step, BuildContext context, FocusNode focus)?
  onStep;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: steps.isEmpty
            ? ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: const LinearProgressIndicator(
                  value: 0,
                  minHeight: 5,
                  backgroundColor: AppColors.border,
                ),
              )
            : Row(
                key: ValueKey('board-segments-$specCode'),
                children: [
                  for (final (i, s) in steps.indexed)
                    Expanded(
                      child: Tooltip(
                        message: '${s.id} · ${stepStatusLabel(s.status)}',
                        child: StepFocusAnchor(
                          builder: (context, focus) => InkWell(
                            key: ValueKey('board-step-$specCode-${s.id}'),
                            focusNode: focus,
                            onTap: onStep == null
                                ? null
                                : () => onStep!(s, context, focus),
                            child: Padding(
                              // Taller than the 5 px bar, so it is easy to hit.
                              padding: EdgeInsets.fromLTRB(
                                i == 0 ? 0 : 3,
                                4,
                                0,
                                4,
                              ),
                              child: StepPulse(
                                key: ValueKey('board-pulse-$specCode-${s.id}'),
                                active: isStepActive(s),
                                child: StepColorTransition(
                                  color: stepSegmentColor(s),
                                  builder: (_, color) => Container(
                                    height: 5,
                                    decoration: BoxDecoration(
                                      color: color,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
      ),
      const SizedBox(width: 8),
      Text(
        '$done/$total',
        key: ValueKey('board-progress-$specCode'),
        style: const TextStyle(
          fontFamily: AppFonts.mono,
          fontSize: 11,
          color: AppColors.textSecondary,
        ),
      ),
    ],
  );
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.label,
    required this.onTap,
    this.height = 28,
  });

  final String label;

  /// Null: disabled, in the panel's colors.
  final VoidCallback? onTap;
  final double height;

  @override
  Widget build(BuildContext context) => SmallButton(
    label: label,
    height: height,
    fontSize: height > 30 ? 13 : 12,
    expand: true,
    color: onTap == null ? AppColors.textDisabled : AppColors.amber,
    border: onTap == null ? AppColors.border : SessionColors.approvalBorder,
    background: onTap == null ? AppColors.panel : SessionColors.approvalBg,
    onTap: onTap,
  );
}

class _CardMenu extends ConsumerWidget {
  const _CardMenu({
    required this.data,
    required this.canRun,
    this.onMove,
    this.isFirst = false,
    this.isLast = false,
  });

  final SpecCardData data;
  final bool canRun;
  final Future<void> Function(int delta)? onMove;
  final bool isFirst;
  final bool isLast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = data.spec;
    final hasSprints =
        ref.watch(sprintsProvider(spec.workspaceId)).value?.isNotEmpty ?? false;
    return SizedBox(
      width: 22,
      height: 18,
      child: PopupMenuButton<String>(
        key: ValueKey('board-menu-${spec.code}'),
        padding: EdgeInsets.zero,
        iconSize: 14,
        tooltip: 'Ações',
        color: AppColors.panelSolid,
        icon: const Icon(Icons.more_horiz, color: AppColors.textSecondary),
        onSelected: (v) async {
          final repo = ref.read(specsRepoProvider);
          switch (v) {
            case 'run':
              await runSpec(context, ref, data, ask: true);
            case 'auto':
              await repo.setAutoAdvance(spec.id, !spec.autoAdvance);
            case 'details':
              ref.read(boardSelectedSpecProvider.notifier).select(spec.id);
            case 'duel':
              final messenger = ScaffoldMessenger.maybeOf(context);
              // SPEC-108 R11: each attempt picks its provider first.
              final runner = ref.read(specRunnerProvider);
              final attempts = await showDuelStartDialog(context, spec);
              if (attempts == null) return;
              try {
                await runner.runDuel(spec.id, attempts, reviewUnblocks: true);
              } catch (e) {
                messenger?.showAppToast(SnackBar(content: Text('$e')));
              }
            case 'up':
              await onMove?.call(-1);
            case 'down':
              await onMove?.call(1);
            case 'sprint':
              if (context.mounted) await _moveToSprint(context, ref, spec);
            default:
              final s = SpecStage.values.asNameMap()[v];
              if (s != null && manualMoveBlock(spec, s) == null) {
                await repo.setStage(spec.id, s);
              }
          }
        },
        itemBuilder: (_) => [
          if (canRun) ...[
            const PopupMenuItem(
              value: 'run',
              child: Text(
                'Executar com opções…',
                style: TextStyle(fontSize: 12),
              ),
            ),
            const PopupMenuItem(
              value: 'duel',
              child: Text(
                'Executar em dobro (A/B)',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          PopupMenuItem(
            value: 'auto',
            child: Text(
              spec.autoAdvance
                  ? 'Pausar avanço automático'
                  : 'Ligar avanço automático',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const PopupMenuItem(
            value: 'details',
            child: Text('Etapas e sessões', style: TextStyle(fontSize: 12)),
          ),
          if (onMove != null && !isFirst)
            const PopupMenuItem(
              value: 'up',
              child: Text('Subir na coluna', style: TextStyle(fontSize: 12)),
            ),
          if (onMove != null && !isLast)
            const PopupMenuItem(
              value: 'down',
              child: Text('Descer na coluna', style: TextStyle(fontSize: 12)),
            ),
          // SPEC-071 R9: only the columns a person may move it to.
          for (final s in SpecStage.values)
            if (s != spec.stage && manualMoveBlock(spec, s) == null)
              PopupMenuItem(
                value: s.name,
                child: Text(
                  'Mover para ${specStageLabel(s)}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          if (hasSprints)
            const PopupMenuItem(
              value: 'sprint',
              child: Text('Mover para sprint', style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  /// The sprints as a second menu, next to the card (SPEC-042 R5).
  Future<void> _moveToSprint(
    BuildContext context,
    WidgetRef ref,
    Spec spec,
  ) async {
    final sprints = ref.read(sprintsProvider(spec.workspaceId)).value;
    if (sprints == null) return;
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final at = box.localToGlobal(box.size.bottomRight(Offset.zero));
    final picked = await showMenu<int>(
      context: context,
      color: AppColors.panel,
      position: RelativeRect.fromRect(
        at & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        for (final s in openSprints(sprints))
          PopupMenuItem(
            key: ValueKey('card-sprint-${s.id}'),
            value: s.id,
            enabled: s.id != spec.sprintId,
            child: Text(
              s.id == spec.sprintId ? '${s.name} · Atual' : s.name,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        PopupMenuItem(
          key: const ValueKey('card-sprint-none'),
          value: -1,
          enabled: spec.sprintId != null,
          child: const Text('Sem sprint', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
    if (picked == null || !context.mounted) return;
    await moveSpecsToSprint(
      context,
      ref,
      specs: [spec],
      target: sprints.where((s) => s.id == picked).firstOrNull,
      sprints: sprints,
      all: ref.read(specsProvider(spec.workspaceId)).value ?? [spec],
    );
  }
}
