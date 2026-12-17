import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;

import 'enums.dart';
import 'migrations.dart';
import 'schema_versions.dart';

export 'enums.dart';

part 'app_database.g.dart';

/// Current schema (see the migrations; `drift_schemas/` has v8 onwards).
const appSchemaVersion = 47;

/// JSON array of strings stored in a TEXT column (`tasks.dependsOn`,
/// `agent_settings.mcpServers`).
class StringListConverter extends TypeConverter<List<String>, String> {
  const StringListConverter();

  @override
  List<String> fromSql(String fromDb) {
    if (fromDb.trim().isEmpty) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(fromDb);
    } on FormatException {
      return const [];
    }
    return decoded is List ? decoded.map((e) => '$e').toList() : const [];
  }

  @override
  String toSql(List<String> value) => jsonEncode(value);
}

/// `R1 · Cada sessão roda em um worktree` line of a spec (its step).
typedef SpecRequirement = ({String id, String text});

/// JSON array of `{"id": "R1", "text": "…"}` (`specs.requirements`).
class RequirementListConverter
    extends TypeConverter<List<SpecRequirement>, String> {
  const RequirementListConverter();

  @override
  List<SpecRequirement> fromSql(String fromDb) {
    if (fromDb.trim().isEmpty) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(fromDb);
    } on FormatException {
      return const [];
    }
    if (decoded is! List) return const [];
    return [
      for (final e in decoded)
        if (e is Map && e['id'] is String)
          (id: e['id'] as String, text: '${e['text'] ?? ''}'),
    ];
  }

  @override
  String toSql(List<SpecRequirement> value) => jsonEncode([
    for (final r in value) {'id': r.id, 'text': r.text},
  ]);
}

/// A git repository opened in the IDE.
class Workspaces extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Absolute path of the repository root (`git rev-parse --show-toplevel`).
  TextColumn get path => text().unique()();
  TextColumn get name => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// A group of specs of a workspace (SPEC-042). Local to this machine: moving
/// a spec changes no file.
class Sprints extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get name => text()();

  /// What the sprint should deliver (optional).
  TextColumn get goal => text().nullable()();
  TextColumn get state =>
      textEnum<SprintState>().withDefault(Constant(SprintState.planned.name))();

  /// Position in the sprint list.
  IntColumn get position => integer().withDefault(const Constant(0))();
  DateTimeColumn get closedAt => dateTime().nullable()();
}

class Specs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// `SPEC-001`.
  TextColumn get code => text()();
  TextColumn get title => text()();
  TextColumn get status =>
      textEnum<SpecStatus>().withDefault(Constant(SpecStatus.draft.name))();

  /// Path relative to the workspace root.
  TextColumn get path => text()();

  // --- the spec as a card of the Quadro (schema v8) --------------------------

  /// Column of the Quadro.
  TextColumn get stage =>
      textEnum<SpecStage>().withDefault(Constant(SpecStage.backlog.name))();

  /// Mirror of the file's requirements: the steps of the card (`R1`…).
  TextColumn get requirements => text()
      .map(const RequirementListConverter())
      .withDefault(const Constant('[]'))();

  /// Codes of the specs that must be done first (frontmatter `depende-de`).
  TextColumn get dependsOn => text()
      .map(const StringListConverter())
      .withDefault(const Constant('[]'))();

  /// The file has a `## Plano` (SPEC-062 R2, schema v23): "Planejada" in
  /// the list while not approved yet.
  BoolColumn get hasPlan => boolean().withDefault(const Constant(false))();

  /// Frontmatter `fase` (`fundacao`, `mvp`…).
  TextColumn get phase => text().nullable()();

  /// Agent of the step sessions (`--agent`).
  TextColumn get agentName => text().nullable()();

  /// Worktree / branch shared by every step session (`pr/spec-003-<slug>`),
  /// and the branch it came from (merge target). Null = not started.
  TextColumn get worktreePath => text().nullable()();
  TextColumn get branch => text().nullable()();
  TextColumn get baseBranch => text().nullable()();

  /// A finished step opens the session of the next one.
  BoolColumn get autoAdvance => boolean().withDefault(const Constant(true))();

  // --- worktree and review (schema v10) --------------------------------------

  /// Smallest free index among the workspace's live spec worktrees:
  /// `PROMPTORIUM_PORT` = `porta-base` + index.
  IntColumn get worktreeIndex => integer().nullable()();

  /// When the worktree got the `copiar:` files and ran `preparar:` (null =
  /// not prepared yet: the next run prepares it first).
  DateTimeColumn get preparedAt => dateTime().nullable()();

  /// `auto` while the automatic reviewer works on the spec, `human` after
  /// it approved or ran out of rounds (null = no reviewer).
  TextColumn get reviewPhase => text().nullable()();

  /// Correction rounds asked by the automatic reviewer.
  IntColumn get reviewRounds => integer().withDefault(const Constant(0))();

  /// Reason given for "Mergear mesmo assim" with acceptance criteria
  /// unchecked.
  TextColumn get mergeOverride => text().nullable()();

  /// Position in its column of the Quadro (schema v11; null = by code).
  IntColumn get boardOrder => integer().nullable()();

  // --- quality metrics (schema v13) ------------------------------------------

  /// Failures of the step gate sent back to the agent (automatic fixes).
  IntColumn get gateResends => integer().withDefault(const Constant(0))();

  /// Hunks rejected in the Review.
  IntColumn get rejectedHunks => integer().withDefault(const Constant(0))();

  // --- sprint (schema v21) ---------------------------------------------------

  /// Sprint of the spec (null = "Sem sprint"). Not in the file: a sync of the
  /// spec never touches it.
  IntColumn get sprintId => integer().nullable().references(
    Sprints,
    #id,
    onDelete: KeyAction.setNull,
  )();

  // --- origin in the Prompt (SPEC-068 R6, schema v24) ------------------------

  /// Conversation whose answer the spec came from (null = any other way).
  /// Not in the file: the conversation belongs to the app, not the repo.
  IntColumn get originConversationId => integer().nullable()();

  /// Index of the answer among the conversation's answers, and of the spec
  /// among the answer's specs.
  IntColumn get originAnswer => integer().nullable()();
  IntColumn get originItem => integer().nullable()();

  /// Code and title the spec had in the answer (`SPEC-A`): a regenerated
  /// answer with the same pair counts as already created.
  TextColumn get originAlias => text().nullable()();
  TextColumn get originTitle => text().nullable()();

  // --- the Bandeja of the Quadro (SPEC-068 R7, R8, schema v24) --------------

  /// Waits in the Bandeja: a new spec enters here, approving keeps it here,
  /// and only "Levar para o Backlog" puts it on the Quadro. False for every
  /// spec that already existed (they stay where they were).
  BoolColumn get inTray => boolean().withDefault(const Constant(false))();

  // --- the VIBE (SPEC-069 R3, schema v25) ------------------------------------

  /// A spec written by the person or a VIBE ("Fazer como tarefa"). Every
  /// spec that already existed is a spec.
  TextColumn get kind =>
      textEnum<SpecKind>().withDefault(Constant(SpecKind.spec.name))();

  // --- created by the agent (SPEC-052 R6, schema v27) ------------------------
  /// Session of `origem: agente` / `sessao:` in the frontmatter (a spec
  /// created through the Promptorium MCP); null for the others.
  TextColumn get agentSession => text().nullable()();

  // --- the GitHub issue (SPEC-074 R1, R9, R10, schema v28) ------------------

  /// `issue: N` of the frontmatter, filled by every reading of the file.
  IntColumn get issueNumber => integer().nullable()();

  /// State of the issue on GitHub (null = not checked yet). The rest of
  /// this block belongs to the app, like the origin of SPEC-068.
  TextColumn get issueState => textEnum<IssueState>().nullable()();
  DateTimeColumn get issueClosedAt => dateTime().nullable()();

  /// `PR #250`, `à mão` (null = open or unknown).
  TextColumn get issueClosedBy => text().nullable()();

  /// When "Importar issues" (or "Atualizar com a issue") took the issue's
  /// text: an issue edited after it "mudou" (R7).
  DateTimeColumn get issueImportedAt => dateTime().nullable()();

  /// The progress comment could not be published (R10): the next note
  /// tries again.
  BoolColumn get issueCommentPending =>
      boolean().withDefault(const Constant(false))();

  @override
  List<Set<Column>> get uniqueKeys => [
    {workspaceId, code},
  ];
}

/// State of one step (requirement) of a spec (schema v8). The list of steps
/// comes from the file ([Specs.requirements]); this table keeps only state.
class SpecSteps extends Table {
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();

  /// Requirement id (`R1`).
  TextColumn get step => text()();
  TextColumn get status =>
      textEnum<StepStatus>().withDefault(Constant(StepStatus.pending.name))();

  /// Last session that worked on the step.
  TextColumn get sessionId => text().nullable()();
  DateTimeColumn get doneAt => dateTime().nullable()();

  // --- gate and checkpoint (schema v9) ---------------------------------------

  /// HEAD of the worktree when the step's session started (the gate looks
  /// for the step's commit after it; "Voltar ao início da etapa" goes back
  /// to it, also kept as `refs/promptorium/<spec>/<step>-inicio`).
  TextColumn get startSha => text().nullable()();

  /// `git stash create` of the uncommitted changes at that moment.
  TextColumn get startStash => text().nullable()();

  /// JSON of the last `GateReport`.
  TextColumn get gateReport => text().nullable()();

  /// Automatic resends after a failed gate, in the current session.
  IntColumn get gateAttempts => integer().withDefault(const Constant(0))();

  /// Text of a step that is not in the file (schema v10): `REV1`, the
  /// corrections asked by the automatic reviewer, or `R3.1`, a sub-step of
  /// a split requirement (SPEC-033 R16).
  TextColumn get body => text().nullable()();

  // --- plan of the Orquestrador (schema v19, SPEC-035) -----------------------

  /// `StepKind.name` given by the classification (null = no plan: the step
  /// runs with the model of the Executar form).
  TextColumn get kind => text().nullable()();

  /// Model alias and `--effort` of the plan, copied from the rules when the
  /// execution starts: changing a rule later does not touch them (R7).
  TextColumn get planModel => text().nullable()();
  TextColumn get planEffort => text().nullable()();

  /// Provider of the plan (schema v38, SPEC-109): `claude` or `codex`; null
  /// = the Claude Code (the plans of before).
  TextColumn get planProvider => text().nullable()();

  /// Hash of the step's text when it was classified (cache of R3).
  TextColumn get planHash => text().nullable()();

  /// Reason of the classification, in one sentence (R3): shown again when
  /// the kind is reused from this row after a restart.
  TextColumn get planReason => text().nullable()();

  /// The user changed the plan's model of the step ("você escolheu", R4):
  /// a new classification keeps it.
  BoolColumn get userPicked => boolean().withDefault(const Constant(false))();

  /// Rungs climbed after failed gates in the current execution (R9).
  IntColumn get escalations => integer().withDefault(const Constant(0))();

  // --- schema v42 (SPEC-119) --------------------------------------------------

  /// The step went on with a failed gate (`seguir`, R9): the failed report,
  /// as JSON; null = it did not.
  TextColumn get waived => text().nullable()();

  /// The person saw the waived failure in "Pronto para merge?" ("Aceito").
  BoolColumn get waivedAck => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {specId, step};
}

/// End of one attempt of a step (schema v19, SPEC-035 R17): the Histórico
/// of the Orquestrador sums them by kind and period.
@DataClassName('StepRun')
class StepRuns extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();

  /// Requirement id (`R2`, `R3.1`, `REV1`).
  TextColumn get step => text()();

  /// `StepKind.name` (null = the step ran without a plan, in Manual).
  TextColumn get kind => text().nullable()();
  TextColumn get model => text()();
  TextColumn get effort => text().nullable()();
  TextColumn get sessionId => text().nullable()();
  TextColumn get result => textEnum<StepRunResult>()();

  /// Share of the session's cost (estimate of the CLI; split evenly when the
  /// session ran several steps).
  RealColumn get costUsd => real().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  // --- schema v38 (SPEC-109) --------------------------------------------------

  /// Who ran the attempt (the ones of before are the Claude Code's).
  TextColumn get provider => text().withDefault(const Constant('claude'))();

  /// Share of the session's tokens (split like the cost).
  IntColumn get tokensIn => integer().nullable()();
  IntColumn get tokensOut => integer().nullable()();

  /// Why the step was not on the provider of its plan: `quota` (the limit
  /// was reached), `threshold` (preventive) or `second_opinion`; null = it
  /// was.
  TextColumn get diverted => text().nullable()();

  // --- schema v42 (SPEC-119 R12) ----------------------------------------------

  /// The ladder's reaction of an automatic attempt (`GateReaction.key`:
  /// `rerodar`, `corrigir`, `refazer`, `escalar`, `seguir`); null = not an
  /// attempt of the ladder (the rows of before, the end of a session).
  TextColumn get reaction => text().nullable()();

  /// Ladder key of the failure the attempt answered (`testes`, `lint`…).
  TextColumn get gateCheck => text().nullable()();

  /// `failureFingerprint` of that failure (R5).
  TextColumn get fingerprint => text().nullable()();

  /// Tokens the attempt spent, known when its gate ran again (null = not
  /// yet, or not an attempt).
  IntColumn get attemptTokens => integer().nullable()();

  /// When the attempt's gate ran again (its duration starts at
  /// [createdAt]).
  DateTimeColumn get endedAt => dateTime().nullable()();

  // --- schema v43 (SPEC-121 R11) ----------------------------------------------

  /// The record of the context of the run of this row (`run_contexts.id`);
  /// null = the rows of before, or a run without a record.
  IntColumn get contextId => integer().nullable().references(
    RunContexts,
    #id,
    onDelete: KeyAction.setNull,
  )();
}

/// The record of the context of one start of an agent process (schema v43,
/// SPEC-121 D4): hashes and metadata only, as the JSON of `RunContext`.
/// Goes away with its session (D6).
@TableIndex(name: 'run_contexts_session', columns: {#sessionId, #createdAt})
@DataClassName('RunContextRow')
class RunContexts extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The session that started (null = a run of another kind, later).
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// `seq` of the `promptorium_run` event that points to this record.
  IntColumn get eventSeq => integer().nullable()();

  /// `RunContext.formatVersion` of [json].
  IntColumn get format => integer()();
  TextColumn get json => text()();

  /// `RunContext.hash`: equal hashes, equal context.
  TextColumn get hash => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// The app's permission rules of a project (schema v44, SPEC-118 R11, D5):
/// created by "Sempre permitir" on an approval card. This machine only:
/// never sent to the provider nor to the repository. One rule per project
/// and pattern.
@DataClassName('PermissionRuleRow')
class PermissionRules extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The workspace's root (`workspaces.path`).
  TextColumn get projectPath => text()();

  /// Glob (`*` = anything) matched from the start of the command.
  TextColumn get pattern => text()();

  /// `PermissionLevel.key` (always `auto` for now).
  TextColumn get level => text()();

  /// `AppRuleOrigin.key`.
  TextColumn get origin => text()();

  /// Where it was created ("SPEC-031", 'sessão "subir banco"').
  TextColumn get createdWhere => text().nullable()();

  /// What it replaced ("ASK (Comando sem categoria)").
  TextColumn get replaced => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {projectPath, pattern},
  ];
}

/// The record of the permission decisions (schema v45, SPEC-126 R11): who
/// decided each action of a session or a VIBE in "Por níveis" (the rule,
/// the conferente or the person), with the command already masked. Goes
/// away with its session or conversation (cascade).
@TableIndex(name: 'permission_decisions_at', columns: {#createdAt})
@DataClassName('PermissionDecisionRow')
class PermissionDecisions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The session of the action; null for a VIBE ([conversationId]).
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// The conversation of a VIBE; null for a session.
  IntColumn get conversationId => integer().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// What the screens call the run ("SPEC-031 · Pagamento com Stripe").
  TextColumn get sessionTitle => text().withDefault(const Constant(''))();

  /// The workspace's root, for "N neste projeto".
  TextColumn get projectPath => text().nullable()();

  /// The tool call it answered (the timeline's seal); null when unknown.
  TextColumn get toolUseId => text().nullable()();

  /// `Bash`, `Write`… as the provider names it.
  TextColumn get tool => text()();

  /// The action with every secret masked (SPEC-085 R8).
  TextColumn get command => text()();

  /// `ActionCategory.id` of the decisive part.
  TextColumn get category => text()();

  /// `PermissionLevel.key`.
  TextColumn get level => text()();

  /// `DecidedBy.key`: `regra`, `conferente` or `pessoa`.
  TextColumn get decidedBy => text()();

  /// `DecisionOutcome.key`: `liberou`, `aprovou`, `negou`, `recusou`.
  TextColumn get outcome => text()();

  /// The rule that decided (HUMAN ONLY), when known.
  TextColumn get rule => text().nullable()();

  /// `CheckVerdict.name` of the conferente; null when it was not asked.
  TextColumn get verdict => text().nullable()();
  TextColumn get reason => text().nullable()();
  TextColumn get risk => text().nullable()();

  /// Tokens the conferente spent on it (0 = none or reused).
  IntColumn get tokens => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
}

/// The snoozes and dismissals of the box "Para você" (schema v47, SPEC-123
/// R10, R11, D1). The items themselves are derived in memory from their
/// sources; only this state is stored, against their stable key. One row
/// per key.
@DataClassName('NeedSnoozeRow')
class NeedSnoozes extends Table {
  /// `NeedItem.key` (the kind plus the id of the source).
  TextColumn get needKey => text()();

  /// When a snooze ends; null = until the next change of the source (or a
  /// dismissal).
  DateTimeColumn get until => dateTime().nullable()();

  /// `NeedSnoozeOption.key` of a snooze (`hour`, `tomorrow`, `change`);
  /// null for a dismissal.
  TextColumn get mode => text().nullable()();

  /// Set = dismissed (R11); null = snoozed.
  DateTimeColumn get dismissedAt => dateTime().nullable()();

  /// Why, in one line ("a sugestão foi recusada em Débitos e decisões").
  TextColumn get reason => text().nullable()();

  /// `NeedItem.stamp` when it was snoozed or dismissed: a different stamp
  /// brings the item back.
  TextColumn get stamp => text().withDefault(const Constant(''))();

  /// What the tabs "Adiados" and "Dispensados" show when the source is gone
  /// (a refused suggestion): the reference, the title and the workspace.
  TextColumn get ref => text().withDefault(const Constant(''))();
  TextColumn get title => text().withDefault(const Constant(''))();
  IntColumn get workspaceId => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column> get primaryKey => {needKey};
}

/// Autopilot of the Quadro switched on for a workspace (schema v9): turned
/// back on when the app opens.
class AutopilotStates extends Table {
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get since => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {workspaceId};
}

/// Draft of the Review of one item (schema v9): pending comments and
/// accepted hunks, as JSON.
@DataClassName('ReviewDraftRow')
class ReviewDrafts extends Table {
  TextColumn get sessionId => text()();
  TextColumn get data => text()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {sessionId};
}

/// Comment of a review round on a spec (schema v10): the automatic
/// reviewer's or the user's.
@DataClassName('ReviewCommentRow')
class ReviewComments extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// The spec reviewed; null for a PR brought into the app without one
  /// (SPEC-050, schema v26), whose comments go by [sessionId].
  IntColumn get specId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// The session of a PR without spec (SPEC-050 P1).
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// 1, 2… (the round that asked for it).
  IntColumn get round => integer()();

  /// `revisor` (automatic) or `humano`.
  TextColumn get author => text()();

  /// Relative path; null = about the spec as a whole.
  TextColumn get path => text().nullable()();
  IntColumn get line => integer().nullable()();
  TextColumn get body => text()();

  /// `alta` / `media` / `baixa`.
  TextColumn get severity => text().nullable()();

  /// Requirement it is about (`R2`).
  TextColumn get requirement => text().nullable()();

  /// Verdict of the round (`aprovar` / `corrigir`) on its first comment, and
  /// the commit reviewed.
  TextColumn get verdict => text().nullable()();
  TextColumn get commitSha => text().nullable()();
  BoolColumn get resolved => boolean().withDefault(const Constant(false))();
  DateTimeColumn get resolvedAt => dateTime().nullable()();
  TextColumn get externalId => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// Who ran the automatic reviewer's round (SPEC-102 R9, P3, schema v36),
  /// on its verdict line: `claude`, `codex`… and the model it reported.
  /// Null on the rows of before and on the other lines.
  TextColumn get provider => text().nullable()();
  TextColumn get model => text().nullable()();
}

/// Acceptance criterion of a spec checked in the Review (schema v10), by
/// its text in the file.
class SpecCriteria extends Table {
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();
  TextColumn get criterion => text()();
  BoolColumn get checked => boolean().withDefault(const Constant(false))();

  /// `gate`, `revisor` or `humano`.
  TextColumn get checkedBy => text().nullable()();
  DateTimeColumn get checkedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {specId, criterion};
}

/// `SPEC SUGESTÃO: …` written by a step session (schema v11): shown on the
/// card until the user applies or ignores it.
class SpecSuggestions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();
  TextColumn get sessionId => text().nullable()();

  /// Steps of the session that wrote it (`R2`).
  TextColumn get steps => text().nullable()();
  TextColumn get body => text()();

  /// `pendente` / `aplicada` / `ignorada`.
  TextColumn get state => text().withDefault(const Constant('pendente'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// One step run twice in temporary worktrees (best-of-N, schema v14): the
/// user compares A and B and the chosen one goes into the spec's branch.
class SpecDuels extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();

  /// `R2` / `R2,R3`.
  TextColumn get steps => text()();

  /// HEAD of the spec's worktree when the attempts started.
  TextColumn get baseSha => text()();
  TextColumn get sessionA => text().nullable()();
  TextColumn get sessionB => text().nullable()();
  TextColumn get worktreeA => text()();
  TextColumn get worktreeB => text()();
  TextColumn get branchA => text()();
  TextColumn get branchB => text()();

  /// Gate of each attempt (JSON of `GateReport`).
  TextColumn get reportA => text().nullable()();
  TextColumn get reportB => text().nullable()();

  /// `rodando` / `pronto` / `escolhido` / `descartado`.
  TextColumn get state => text().withDefault(const Constant('rodando'))();

  /// `A` / `B` once chosen.
  TextColumn get chosen => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// The judge's verdict (schema v46, SPEC-124 R11): JSON of
  /// `JudgeVerdict`, null until one is asked.
  TextColumn get verdict => text().nullable()();
}

/// Notification shown by the app (schema v12): the history of the
/// notification center, with where its click goes.
@DataClassName('AppNotification')
class Notifications extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text()();
  TextColumn get body => text()();

  /// `AppSection.name` the click goes to.
  TextColumn get section => text().nullable()();

  /// Session selected by the click.
  TextColumn get sessionId => text().nullable()();
  BoolColumn get read => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// Notices waiting to be sent to a session (manual edits, schema v9).
class PendingNotices extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sessionId =>
      text().references(Sessions, #id, onDelete: KeyAction.cascade)();
  TextColumn get body => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class Tasks extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get specId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// `TASK-001` (Fase 8; rows created before use `T-001`).
  TextColumn get code => text()();
  TextColumn get title => text()();
  TextColumn get status =>
      textEnum<TaskStatus>().withDefault(Constant(TaskStatus.backlog.name))();
  TextColumn get agentName => text().nullable()();

  /// Free text of the task (schema v3; e.g. the Prompt answer it came from).
  TextColumn get body => text().nullable()();

  /// Spec requirement the task implements, e.g. `R2` (schema v4, Fase 8:
  /// traceability requirement → task → session → commit).
  TextColumn get requirement => text().nullable()();

  /// Codes of the tasks this one depends on (JSON array).
  TextColumn get dependsOn => text()
      .map(const StringListConverter())
      .withDefault(const Constant('[]'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {workspaceId, code},
  ];
}

/// A Claude Code session (`--session-id <uuid>`).
class Sessions extends Table {
  TextColumn get provider => text().withDefault(const Constant('claude'))();
  TextColumn get externalId => text().nullable()();
  TextColumn get runConfig => text().nullable()();

  /// UUID passed to `--session-id` / `--resume`.
  TextColumn get id => text()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  IntColumn get taskId => integer().nullable().references(
    Tasks,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get agentName => text().nullable()();

  /// Name shown in the list (schema v2). Null for v1 rows.
  TextColumn get title => text().nullable()();

  /// CLI `--permission-mode` value used to (re)start the process (schema v2).
  TextColumn get permissionMode => text().nullable()();
  TextColumn get worktreePath => text()();
  TextColumn get branch => text()();
  TextColumn get status => textEnum<SessionStatus>().withDefault(
    Constant(SessionStatus.running.name),
  )();
  TextColumn get model => text()();

  /// Spec (card) the session works on and the steps it was given (`R2` or
  /// `R2,R3`; schema v8).
  IntColumn get specId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get steps => text().nullable()();

  /// `--effort` used to (re)start the process (schema v7). Null = rows
  /// written before: resumes use the default of Configurações.
  TextColumn get effort => text().nullable()();
  RealColumn get costUsd => real().withDefault(const Constant(0))();
  IntColumn get tokensIn => integer().withDefault(const Constant(0))();
  IntColumn get tokensOut => integer().withDefault(const Constant(0))();
  DateTimeColumn get startedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get endedAt => dateTime().nullable()();

  /// Branch the worktree was created from (merge target of the Review;
  /// schema v5). Null for rows written before / sessions without worktree.
  TextColumn get baseBranch => text().nullable()();

  /// Hash of the merge commit made by the Review (schema v5, Fase 9).
  TextColumn get mergeCommit => text().nullable()();

  /// URL of the pull request opened by the Review (schema v5).
  TextColumn get prUrl => text().nullable()();

  /// PID of the `claude` process while it runs (schema v12): the next
  /// launch ends the ones left behind by a crash of the app.
  IntColumn get pid => integer().nullable()();

  /// Best-of-N attempt it belongs to (schema v14; `spec_duels.id`): its
  /// result does not move the spec's steps, the user picks a winner.
  IntColumn get duelId => integer().nullable()();

  /// Session this one was forked from (schema v35, SPEC-096 R16); null for
  /// sessions that did not come from a fork. Claude and Codex.
  TextColumn get parentSessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.setNull,
  )();

  @override
  Set<Column> get primaryKey => {id};
}

/// Raw stream-json lines of a session, in order.
class SessionEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sessionId =>
      text().references(Sessions, #id, onDelete: KeyAction.cascade)();

  /// 1-based order inside the session.
  IntColumn get seq => integer()();

  /// `type` (and `/subtype`) of the event, e.g. `system/init`.
  TextColumn get type => text()();
  TextColumn get json => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {sessionId, seq},
  ];
}

/// Free conversation of the Prompt screen (Fase 6).
class Conversations extends Table {
  TextColumn get runConfig => text().nullable()();
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get title => text()();
  TextColumn get provider => text().withDefault(const Constant('claude'))();
  TextColumn get model => text()();

  /// Session created from this conversation by "Continuar como sessão".
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// Claude Code session id of the conversation itself (`--session-id` on
  /// the first start, `--resume` afterwards). Schema v3.
  TextColumn get claudeSessionId => text().nullable()();

  /// `PromptMode.name`: ask / plan / edit (schema v3).
  TextColumn get mode => text().withDefault(const Constant('ask'))();
  IntColumn get tokensIn => integer().withDefault(const Constant(0))();
  IntColumn get tokensOut => integer().withDefault(const Constant(0))();

  /// Last cumulative `total_cost_usd` (see plano, Fase 5).
  RealColumn get costUsd => real().withDefault(const Constant(0))();

  /// User messages + Claude answers (list meta).
  IntColumn get messageCount => integer().withDefault(const Constant(0))();

  /// Last activity (history order / grouping). Null = [createdAt].
  DateTimeColumn get updatedAt => dateTime().nullable()();

  /// Spec a refine conversation came from (SPEC-021, schema v17).
  TextColumn get refineSpecCode => text().nullable()();

  /// `RefineSource.name` (`specs` | `board`) of that refine conversation.
  TextColumn get refineOrigin => text().nullable()();

  /// Spec text when the refine conversation was created (SPEC-026 R8,
  /// schema v18). Null for other modes and older conversations.
  TextColumn get refineBaseText => text().nullable()();

  /// When it was archived (SPEC-056 R4, schema v22). Null = active.
  DateTimeColumn get archivedAt => dateTime().nullable()();

  /// The VIBE of the conversation (SPEC-069 R4, schema v25), or the spec it
  /// became ("Virar spec"): the agent runs in that spec's worktree, never in
  /// the workspace root. Null = a free conversation.
  IntColumn get specId => integer().nullable()();
}

/// Raw stream-json lines of a conversation (same format as [SessionEvents]).
class ConversationEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get conversationId =>
      integer().references(Conversations, #id, onDelete: KeyAction.cascade)();
  IntColumn get seq => integer()();
  TextColumn get type => text()();
  TextColumn get json => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {conversationId, seq},
  ];
}

/// `/comando` prompts.
class SavedPrompts extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Without the leading slash: `testes`.
  TextColumn get command => text().unique()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get body => text()();
  IntColumn get uses => integer().withDefault(const Constant(0))();
}

/// Agent options that do not live in the agent's frontmatter (Fase 7).
class AgentSettings extends Table {
  TextColumn get agentName => text()();
  TextColumn get scope => textEnum<AgentScope>()();

  /// CLI value (`default`, `acceptEdits`, `plan`, `auto`, `dontAsk`).
  TextColumn get permissionMode => text().nullable()();
  RealColumn get budgetUsd => real().nullable()();
  IntColumn get maxTurns => integer().nullable()();

  /// MCP server names enabled for the agent (JSON array). No secrets here.
  TextColumn get mcpServers => text()
      .map(const StringListConverter())
      .withDefault(const Constant('[]'))();

  @override
  Set<Column> get primaryKey => {agentName, scope};
}

class McpToolRules extends Table {
  TextColumn get server => text()();
  TextColumn get tool => text()();
  TextColumn get rule => textEnum<McpRule>()();

  @override
  Set<Column> get primaryKey => {server, tool};
}

/// Planning of a project (Projeto screen): one row per workspace.
class ProjectPlans extends Table {
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// `ProjectStep.name` (vision, stack, roadmap, create).
  TextColumn get step => text().withDefault(const Constant('vision'))();

  /// JSON of `ProjectPlanData` (conversation, vision, stack, roadmap).
  TextColumn get data => text().withDefault(const Constant('{}'))();

  /// Claude session of the Visão conversation (`--resume`).
  TextColumn get plannerSessionId => text().nullable()();
  RealColumn get costUsd => real().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  /// Set by "Criar projeto" (files, specs and tasks written).
  DateTimeColumn get materializedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {workspaceId};
}

/// Mini planejamento of "Nova spec" (SPEC-039 R8): one draft per workspace.
class SpecDrafts extends Table {
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// JSON of `SpecDraftData` (conversation and draft).
  TextColumn get data => text().withDefault(const Constant('{}'))();

  /// Claude session of the conversation (`--resume`).
  TextColumn get plannerSessionId => text().nullable()();
  RealColumn get costUsd => real().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {workspaceId};
}

/// Progress notes the agent wrote through the Promptorium MCP
/// (`anotar_andamento`, SPEC-052 R7, schema v27): the newest shows on the
/// card of the Quadro, all of them in the history of the spec. They never
/// conclude a step.
class SpecNotes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get specId =>
      integer().references(Specs, #id, onDelete: KeyAction.cascade)();

  /// Session (or Claude session of a conversation) that wrote it.
  TextColumn get sessionId => text().nullable()();

  /// Steps of the session when it wrote (`R3`, `R2,R3`).
  TextColumn get steps => text().nullable()();
  TextColumn get note => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// Code blocks of an answer saved by the user (SPEC-078 R5, schema v29), by
/// workspace: deleting the workspace deletes them. Nothing goes to the
/// repository.
@TableIndex(name: 'snippets_body_hash', columns: {#workspaceId, #bodyHash})
class Snippets extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get name => text()();

  /// [name] in lower case: unique within the workspace (R4).
  TextColumn get nameKey => text()();

  /// Word of the fence (`sql`); null = plain text.
  TextColumn get language => text().nullable()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get body => text()();

  /// SHA-1 of [body] (P9): "✓ Salvo" of a block without reading the bodies.
  TextColumn get bodyHash => text()();

  /// Conversation or session it came from; null once deleted (the label
  /// stays, R11).
  IntColumn get originConversationId => integer().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get originSessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// Title of the origin when it was saved.
  TextColumn get originLabel => text().nullable()();
  IntColumn get uses => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastUsedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {workspaceId, nameKey},
  ];
}

/// The journal of what finished (SPEC-080 R6, schema v30): by workspace,
/// kept 14 days. The "Retomar de onde parei" card is built from it.
@TableIndex(name: 'activity_events_at', columns: {#workspaceId, #at})
class ActivityEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// spec, gate, pr, ci, release, session, conversation, autopilot.
  TextColumn get kind => text()();

  /// ok, failed, attention.
  TextColumn get outcome => text()();
  TextColumn get title => text()();
  TextColumn get detail => text().withDefault(const Constant(''))();

  /// The robot's seed (SPEC-076 R5); null = an icon.
  TextColumn get seed => text().nullable()();
  IntColumn get specId => integer().nullable()();
  TextColumn get sessionId => text().nullable()();
  IntColumn get conversationId => integer().nullable()();
  IntColumn get prNumber => integer().nullable()();
  TextColumn get releaseTag => text().nullable()();

  /// Events with the same key become one item of the card (R8).
  TextColumn get groupKey => text()();
  DateTimeColumn get at => dateTime()();
}

/// One turn of a session, a conversation or a `claude -p` of the app
/// (SPEC-081 R1, schema v31): its tokens, its estimated cost and its weight
/// in the 5-hour and weekly windows of the plan. Deleting the workspace or
/// the spec deletes it; deleting the session or conversation keeps it.
@TableIndex(name: 'usage_entries_spec', columns: {#specId, #at})
@TableIndex(name: 'usage_entries_workspace', columns: {#workspaceId, #at})
class UsageEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId => integer().nullable().references(
    Workspaces,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get specId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get source => textEnum<UsageSource>()();

  /// Steps of the session (`R2`, `REV1`); null outside a step.
  TextColumn get step => text().nullable()();
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get conversationId => integer().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get model => text().nullable()();
  DateTimeColumn get at => dateTime()();

  /// New input tokens of the turn.
  IntColumn get tokensIn => integer().withDefault(const Constant(0))();
  IntColumn get tokensCacheWrite => integer().withDefault(const Constant(0))();
  IntColumn get tokensCacheRead => integer().withDefault(const Constant(0))();
  IntColumn get tokensOut => integer().withDefault(const Constant(0))();

  /// Estimated cost of the turn (the CLI's `total_cost_usd` difference).
  RealColumn get costUsd => real().withDefault(const Constant(0))();

  /// Weight in the windows (0–1) by the ruler of the moment (R4); null
  /// until a ruler exists.
  RealColumn get fiveHourPct => real().nullable()();
  RealColumn get weekPct => real().nullable()();

  /// Rebuilt from the events of before (R5): weighed by today's ruler.
  BoolColumn get estimated => boolean().withDefault(const Constant(false))();

  /// Who ran the turn (SPEC-097 R8, schema v34): a provider without cost in
  /// US\$ (the Codex) has "custo indisponível", never a measured 0.
  TextColumn get provider => text().withDefault(const Constant('claude'))();

  /// Reasoning output tokens (Codex `reasoningOutputTokens`): part of
  /// [tokensOut], shown apart (SPEC-097 R8).
  IntColumn get tokensReasoning => integer().withDefault(const Constant(0))();
}

/// Restore points of a turn of an agent (SPEC-084 R3, schema v32): the
/// commits live in hidden refs (`refs/promptorium/restore/<owner>/<turn>-…`);
/// this row keeps what the session screen shows. Deleting the session, the
/// conversation (VIBE) or the workspace deletes the rows; the refs left
/// behind go with the next pruning (R13).
@TableIndex(name: 'restore_points_session', columns: {#sessionId, #turn})
class RestorePoints extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// The session of the turn, or the conversation of a VIBE (one of them).
  TextColumn get sessionId => text().nullable().references(
    Sessions,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get conversationId => integer().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// Worktree the turn ran in (the point is of this directory, P8).
  TextColumn get worktreePath => text()();

  /// 1, 2, 3… within the session.
  IntColumn get turn => integer()();

  /// Start of the message that opened the turn (the dialog title).
  TextColumn get prompt => text().withDefault(const Constant(''))();

  /// `seq` of that message in the timeline (the marker, R10).
  IntColumn get eventSeq => integer().nullable()();
  DateTimeColumn get startedAt => dateTime()();

  /// Start of the turn: branch (null = detached HEAD), HEAD and the commit
  /// with the whole working tree (= HEAD when the tree was clean).
  TextColumn get startBranch => text().nullable()();
  TextColumn get startHead => text()();
  TextColumn get startSha => text()();

  /// End of the turn (null while it runs or when it was not recorded).
  DateTimeColumn get endedAt => dateTime().nullable()();
  TextColumn get endBranch => text().nullable()();
  TextColumn get endHead => text().nullable()();
  TextColumn get endSha => text().nullable()();

  /// Uncommitted files kept at the start and their size (the tooltip).
  IntColumn get files => integer().withDefault(const Constant(0))();
  IntColumn get bytes => integer().withDefault(const Constant(0))();

  /// What the turn changed (files, commits): the list of the panel.
  IntColumn get changedFiles => integer().withDefault(const Constant(0))();
  IntColumn get commits => integer().withDefault(const Constant(0))();

  /// JSON array of untracked files above the size limit (R4): not kept.
  TextColumn get largeFiles => text().withDefault(const Constant('[]'))();

  /// `ativo`, `desfeito` or `refeito` (R9, R11).
  TextColumn get state => text().withDefault(const Constant('ativo'))();

  /// "Antes de desfazer" (R8): branch, HEAD and working tree before the
  /// undo, and the working tree right after it (what Refazer compares).
  TextColumn get undoBranch => text().nullable()();
  TextColumn get undoHead => text().nullable()();
  TextColumn get undoSha => text().nullable()();
  TextColumn get undoneHead => text().nullable()();
  TextColumn get undoneSha => text().nullable()();

  /// Last time it was recorded, undone or redone (the 14 days of R13).
  DateTimeColumn get usedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Findings of the Vigia de segredos the user ignored with a reason
/// (SPEC-085 R11, schema v33), by workspace. Only the fingerprint of the
/// value is kept (`sha256` with the app's local salt), never the value.
/// Nothing goes to the repository.
@TableIndex(name: 'secret_waivers_workspace', columns: {#workspaceId})
class SecretWaivers extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// Id of the rule (`stripe`, `env-file`…).
  TextColumn get rule => text()();

  /// Path of the finding, relative to the repository.
  TextColumn get path => text()();

  /// Fingerprint of the value (of the added content, for a sensitive file).
  TextColumn get fingerprint => text()();

  /// `valor` (the same value in any file) or `arquivo` (the rule in this
  /// path).
  TextColumn get scope => text()();
  TextColumn get reason => text()();

  /// Who asked: `sessao:<id>`, `app` or `manual`.
  TextColumn get origin => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  /// Last time it matched a finding; 90 days without a match removes it
  /// (R12).
  DateTimeColumn get lastUsedAt => dateTime().withDefault(currentDateAndTime)();
}

/// Links of the technical debts and pending decisions (SPEC-112 R4, schema
/// v37): only what does not fit in the Markdown table. The file
/// (`DEBITO_TECNICO.md` / `DECISOES_PENDENTES.md`) is the source of truth;
/// a link whose code left the file is an orphan.
@TableIndex(name: 'debt_links_code', columns: {#repoRoot, #code}, unique: true)
class DebtLinks extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// Repository of the item (its main root).
  TextColumn get repoRoot => text()();

  /// `debito` / `decisao`.
  TextColumn get kind => text()();

  /// `DT-09` / `DP-04`; null in a suggestion not yet accepted. Unique per
  /// repository: reserving it keeps the ID from being given twice (R3).
  TextColumn get code => text().nullable()();
  IntColumn get originSpecId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// `Q5`, `P3`.
  TextColumn get originQuestion => text().nullable()();
  TextColumn get originSessionId => text().nullable()();
  TextColumn get originMessageId => text().nullable()();
  IntColumn get originReviewCommentId => integer().nullable().references(
    ReviewComments,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// `DP-01` that generated the debt (R12).
  TextColumn get originDecision => text().nullable()();

  /// `pendente` / `aceita` / `descartada`.
  TextColumn get suggestionState => text().nullable()();

  /// `mcp` / `entrevista` / `rascunho`.
  TextColumn get suggestionSource => text().nullable()();

  /// JSON with the proposed cells.
  TextColumn get suggestionBody => text().nullable()();

  /// Spec or VIBE paying the debt (R15).
  IntColumn get paymentSpecId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// Spec whose step said it paid the debt (R17).
  IntColumn get piggybackSpecId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// `a_confirmar` / `confirmado` / `recusado`.
  TextColumn get piggybackState => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// The interview of "Melhorar com IA" (SPEC-113 R13–R18, schema v39): one
/// per workspace, kept while it is paused so it survives closing the app.
/// The AI never writes the files; the app applies the proposal (T6).
class InstructionInterviews extends Table {
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// JSON of `InterviewData` (rounds, findings, questions, answers, draft,
  /// summary and the proposal).
  TextColumn get data => text().withDefault(const Constant('{}'))();

  /// Provider fixed when it started (R17): `claude` / `codex`.
  TextColumn get provider => text()();

  /// Model the provider reported in the last round.
  TextColumn get model => text().nullable()();

  /// Local id of the thread (`agent.run.<id>.*`): the Claude session, or
  /// the key of the Codex thread (R18).
  TextColumn get threadId => text().nullable()();

  /// sha256 of the root `AGENTS.md` + `CLAUDE.md` when the AI last read
  /// them (R18: changed = it reads them again).
  TextColumn get filesHash => text().nullable()();
  IntColumn get tokens => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  /// Set by "Pausar"; null = open.
  DateTimeColumn get pausedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {workspaceId};
}

/// The approach critique of a decision gate (SPEC-115 R5, schema v40): one
/// row per item of a gate (an option set, the decisions or the plan of a
/// spec). The same input ([inputHash]) shows the stored critique without a
/// new run; "Criticar de novo" replaces it.
@TableIndex(
  name: 'approach_critiques_item',
  columns: {#workspaceId, #gate, #itemKey},
)
@DataClassName('ApproachCritiqueRow')
class ApproachCritiques extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// Spec of the gate; null before it exists (mini planejamento).
  IntColumn get specId => integer().nullable().references(
    Specs,
    #id,
    onDelete: KeyAction.cascade,
  )();

  /// `CritiqueGate.key` (`stepDecision`, `specDecisions`…).
  TextColumn get gate => text()();

  /// Item of the gate, chosen by its screen (`R3`, `decisoes`, `plano`).
  TextColumn get itemKey => text()();

  /// sha256 of the input (gate, item, options, spec and the knowledge base).
  TextColumn get inputHash => text()();

  /// JSON of `ApproachCritique`.
  TextColumn get data => text()();

  /// Who ran it: `claude` / `codex`, the model it reported and the tokens.
  TextColumn get provider => text()();
  TextColumn get model => text().nullable()();
  IntColumn get tokens => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// One run of the bug finder (SPEC-117 P1, schema v41): what it scanned and
/// how it ended. The keys are those of the enums of `bug_contract.dart`.
@TableIndex(name: 'bug_scans_workspace', columns: {#workspaceId, #startedAt})
@DataClassName('BugScanRow')
class BugScans extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();

  /// `BugScopeKind.key` and its value (folder, ref or `SPEC-NNN`).
  TextColumn get scopeKind => text()();
  TextColumn get scopeValue => text().nullable()();

  /// JSON list of `BugFocus.key`.
  TextColumn get focuses => text()();

  /// `BugScanDepth.key`.
  TextColumn get depth => text()();
  BoolColumn get prove => boolean().withDefault(const Constant(true))();
  IntColumn get tokenCap => integer()();
  BoolColumn get scheduled => boolean().withDefault(const Constant(false))();

  /// `BugScanState.key`.
  TextColumn get state => text()();
  TextColumn get provider => text().nullable()();
  TextColumn get model => text().nullable()();
  IntColumn get tokens => integer().withDefault(const Constant(0))();

  /// The commit the scan read (links of the issues, R14).
  TextColumn get headSha => text().nullable()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get finishedAt => dateTime().nullable()();
  IntColumn get findings => integer().withDefault(const Constant(0))();
  IntColumn get refuted => integer().withDefault(const Constant(0))();
  TextColumn get error => text().nullable()();
}

/// One finding of a scan (SPEC-117 R10, schema v41).
@TableIndex(name: 'bug_findings_scan', columns: {#scanId})
@TableIndex(
  name: 'bug_findings_fingerprint',
  columns: {#workspaceId, #fingerprint},
)
@DataClassName('BugFindingRow')
class BugFindings extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get scanId =>
      integer().references(BugScans, #id, onDelete: KeyAction.cascade)();

  /// Copied from the scan: R13 and R16 look findings up by workspace.
  IntColumn get workspaceId =>
      integer().references(Workspaces, #id, onDelete: KeyAction.cascade)();
  TextColumn get fingerprint => text()();
  TextColumn get title => text()();

  /// `BugFocus.key`.
  TextColumn get focus => text()();
  TextColumn get file => text()();
  TextColumn get symbol => text().nullable()();
  IntColumn get startLine => integer()();
  IntColumn get endLine => integer()();
  TextColumn get snippet => text()();
  IntColumn get snippetStart => integer()();
  TextColumn get whatHappens => text()();

  /// JSON list of strings.
  TextColumn get howToReproduce => text()();

  /// `BugSeverity.key` / `BugConfidence.key`.
  TextColumn get severity => text()();
  TextColumn get confidence => text()();
  TextColumn get suggestedFix => text().nullable()();
  TextColumn get verification => text().nullable()();

  /// JSON of `BugProof`.
  TextColumn get proof => text().nullable()();

  /// `BugFindingState.key`.
  TextColumn get state => text()();
  IntColumn get issue => integer().nullable()();
  TextColumn get sessionId => text().nullable()();

  /// `BugDismissReason.key`.
  TextColumn get dismissReason => text().nullable()();
  DateTimeColumn get foundAt => dateTime()();
}

/// The suspicions of a scan that did not become findings (SPEC-117 R6, R8):
/// knocked down by the refuting pass ([refutedBecause], "Ver por quê") or
/// left unverified when the scan stopped.
@TableIndex(name: 'bug_suspicions_scan', columns: {#scanId})
@DataClassName('BugSuspicionRow')
class BugSuspicions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get scanId =>
      integer().references(BugScans, #id, onDelete: KeyAction.cascade)();
  TextColumn get title => text()();

  /// `BugFocus.key`.
  TextColumn get focus => text()();
  TextColumn get file => text()();
  IntColumn get line => integer()();
  TextColumn get refutedBecause => text().nullable()();
  BoolColumn get verified => boolean().withDefault(const Constant(false))();
}

/// Key/value preferences (see `AppSettingKeys`).
class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(
  tables: [
    Workspaces,
    Sprints,
    Specs,
    SpecSteps,
    Tasks,
    Sessions,
    SessionEvents,
    Conversations,
    ConversationEvents,
    SavedPrompts,
    AgentSettings,
    McpToolRules,
    AppSettings,
    ProjectPlans,
    SpecDrafts,
    AutopilotStates,
    ReviewDrafts,
    PendingNotices,
    ReviewComments,
    SpecCriteria,
    SpecSuggestions,
    Notifications,
    SpecDuels,
    StepRuns,
    RunContexts,
    SpecNotes,
    Snippets,
    ActivityEvents,
    UsageEntries,
    RestorePoints,
    SecretWaivers,
    DebtLinks,
    InstructionInterviews,
    ApproachCritiques,
    BugScans,
    BugFindings,
    BugSuspicions,
    PermissionRules,
    PermissionDecisions,
    NeedSnoozes,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// The on-disk database (`<data dir>/promptorium.sqlite`): a pending
  /// "Restaurar backup" is applied first, and a copy is kept before a
  /// migration ([backupBeforeMigration]).
  factory AppDatabase.open() => AppDatabase(
    driftDatabase(
      name: fileName,
      native: const DriftNativeOptions(
        databaseDirectory: _directoryWithRestore,
        setup: backupBeforeMigration,
      ),
    ),
  );

  static Future<Directory> _directoryWithRestore() async {
    final dir = await databaseDirectory();
    applyPendingRestore(dir);
    return dir;
  }

  /// File name without the `.sqlite` extension (driftDatabase adds it).
  static const fileName = 'promptorium';

  @override
  int get schemaVersion => appSchemaVersion;

  Future<bool> _hasTable(String name) async => (await customSelect(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    variables: [Variable.withString(name)],
  ).get()).isNotEmpty;

  Future<bool> _hasColumn(String table, String column) async =>
      (await customSelect(
        'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
        variables: [Variable.withString(table), Variable.withString(column)],
      ).get()).isNotEmpty;

  /// v1 → v8 (hand-written).
  Future<void> _upgradeToV8(Migrator m, int from) async {
    // v2 (Fase 5): session title and permission mode.
    if (from < 2) {
      await m.addColumn(sessions, sessions.title);
      await m.addColumn(sessions, sessions.permissionMode);
    }
    // v3 (Fase 6): Prompt conversations, task body.
    if (from < 3) {
      await m.addColumn(tasks, tasks.body);
      await m.addColumn(conversations, conversations.claudeSessionId);
      await m.addColumn(conversations, conversations.mode);
      await m.addColumn(conversations, conversations.tokensIn);
      await m.addColumn(conversations, conversations.tokensOut);
      await m.addColumn(conversations, conversations.costUsd);
      await m.addColumn(conversations, conversations.messageCount);
      await m.addColumn(conversations, conversations.updatedAt);
      await m.createTable(conversationEvents);
    }
    // v4 (Fase 8): requirement of a task (planner output).
    if (from < 4) {
      await m.addColumn(tasks, tasks.requirement);
    }
    // v5 (Fase 9): base branch, merge commit and PR of a session (Review).
    if (from < 5) {
      await m.addColumn(sessions, sessions.baseBranch);
      await m.addColumn(sessions, sessions.mergeCommit);
      await m.addColumn(sessions, sessions.prUrl);
    }
    // v6: planning of a new project (Projeto screen).
    if (from < 6) {
      await m.createTable(projectPlans);
    }
    // v7: effort of a session; the footer no longer sums tokens per day
    // (the `usage.<yyyy-mm-dd>` rows of app_settings are dropped).
    if (from < 7) {
      await m.addColumn(sessions, sessions.effort);
      if (await _hasTable('app_settings')) {
        await customStatement(
          "DELETE FROM app_settings WHERE key GLOB 'usage.[0-9]*'",
        );
      }
    }
    // v8: the spec is the card of the Quadro; its requirements are the
    // steps. Tasks of a spec become step states and spec dependencies.
    if (from < 8 && await _hasTable('specs')) {
      for (final c in [
        specs.stage,
        specs.requirements,
        specs.dependsOn,
        specs.phase,
        specs.agentName,
        specs.worktreePath,
        specs.branch,
        specs.baseBranch,
        specs.autoAdvance,
      ]) {
        await m.addColumn(specs, c);
      }
      await m.addColumn(sessions, sessions.specId);
      await m.addColumn(sessions, sessions.steps);
      await m.createTable(specSteps);
      if (await _hasTable('tasks')) await migrateTasksToSteps(this);
    } else if (from < 8 && await _hasTable('sessions')) {
      // Partial schemas (migration tests without `specs`): no foreign key
      // to a table that is not there.
      await customStatement(
        'ALTER TABLE sessions ADD COLUMN spec_id INTEGER NULL',
      );
      await m.addColumn(sessions, sessions.steps);
    }
  }

  Future<void> _reviewExternalIndex() async {
    await customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS review_comments_external '
      'ON review_comments(spec_id, external_id) WHERE external_id IS NOT NULL',
    );
    if (await _hasColumn('review_comments', 'session_id')) {
      await customStatement(
        'CREATE UNIQUE INDEX IF NOT EXISTS review_comments_external_session '
        'ON review_comments(session_id, external_id) '
        'WHERE spec_id IS NULL AND external_id IS NOT NULL',
      );
    }
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _reviewExternalIndex();
    },
    onUpgrade: (m, from, to) async {
      // v1 … v8: written by hand (the old tests start from partial schemas).
      if (from < 8) await _upgradeToV8(m, from);
      // v8 onwards: the steps generated from drift_schemas/
      // (`dart run drift_dev schema steps`); checked by
      // test/data/generated_migration_test.dart. The guards stay: a v7 → v8
      // upgrade creates spec_steps whole and partial schemas lack tables.
      await m.runMigrationSteps(
        from: from < 8 ? 8 : from,
        to: to,
        steps: migrationSteps(
          // v9: step gate and checkpoint; durable autopilot, review drafts
          // and notices.
          from8To9: (m, v) async {
            if (await _hasTable('spec_steps')) {
              for (final c in [
                v.specSteps.startSha,
                v.specSteps.startStash,
                v.specSteps.gateReport,
                v.specSteps.gateAttempts,
              ]) {
                if (!await _hasColumn('spec_steps', c.name)) {
                  await m.addColumn(v.specSteps, c);
                }
              }
            }
            if (await _hasTable('workspaces')) {
              await m.createTable(v.autopilotStates);
            }
            await m.createTable(v.reviewDrafts);
            if (await _hasTable('sessions')) {
              await m.createTable(v.pendingNotices);
            }
          },
          // v10: worktree index / preparation, automatic reviewer, review
          // comments by round, criteria, merge override, extra steps.
          from9To10: (m, v) async {
            if (!await _hasTable('specs')) return;
            for (final c in [
              v.specs.worktreeIndex,
              v.specs.preparedAt,
              v.specs.reviewPhase,
              v.specs.reviewRounds,
              v.specs.mergeOverride,
            ]) {
              if (!await _hasColumn('specs', c.name)) {
                await m.addColumn(v.specs, c);
              }
            }
            await m.createTable(v.reviewComments);
            await m.createTable(v.specCriteria);
            if (await _hasTable('spec_steps') &&
                !await _hasColumn('spec_steps', 'body')) {
              await m.addColumn(v.specSteps, v.specSteps.body);
            }
          },
          // v11: order of the cards and suggestions of the sessions.
          from10To11: (m, v) async {
            if (!await _hasTable('specs')) return;
            if (!await _hasColumn('specs', 'board_order')) {
              await m.addColumn(v.specs, v.specs.boardOrder);
            }
            await m.createTable(v.specSuggestions);
          },
          // v12: pid of the running `claude`, notification history.
          from11To12: (m, v) async {
            if (await _hasTable('sessions') &&
                !await _hasColumn('sessions', 'pid')) {
              await m.addColumn(v.sessions, v.sessions.pid);
            }
            await m.createTable(v.notifications);
          },
          from15To16: (m, v) async {
            if (!await _hasTable('review_comments')) return;
            for (final c in [
              v.reviewComments.resolved,
              v.reviewComments.resolvedAt,
              v.reviewComments.externalId,
            ]) {
              if (!await _hasColumn('review_comments', c.name)) {
                await m.addColumn(v.reviewComments, c);
              }
            }
            await _reviewExternalIndex();
          },
          // v17: origin of a refine conversation (SPEC-021).
          from16To17: (m, v) async {
            if (!await _hasTable('conversations')) return;
            for (final c in [
              v.conversations.refineSpecCode,
              v.conversations.refineOrigin,
            ]) {
              if (!await _hasColumn('conversations', c.name)) {
                await m.addColumn(v.conversations, c);
              }
            }
          },
          // v18: spec text at the start of a refine conversation (SPEC-026).
          from17To18: (m, v) async {
            if (await _hasTable('conversations') &&
                !await _hasColumn('conversations', 'refine_base_text')) {
              await m.addColumn(
                v.conversations,
                v.conversations.refineBaseText,
              );
            }
          },
          // v19: plan of the Orquestrador per step and attempts history
          // (SPEC-035).
          from18To19: (m, v) async {
            if (await _hasTable('spec_steps')) {
              for (final c in [
                v.specSteps.kind,
                v.specSteps.planModel,
                v.specSteps.planEffort,
                v.specSteps.planHash,
                v.specSteps.planReason,
                v.specSteps.userPicked,
                v.specSteps.escalations,
              ]) {
                if (!await _hasColumn('spec_steps', c.name)) {
                  await m.addColumn(v.specSteps, c);
                }
              }
            }
            if (await _hasTable('specs')) await m.createTable(v.stepRuns);
          },
          from14To15: (m, v) async {
            if (await _hasTable('sessions')) {
              await m.addColumn(v.sessions, v.sessions.provider);
              await m.addColumn(v.sessions, v.sessions.externalId);
              await m.addColumn(v.sessions, v.sessions.runConfig);
              await customStatement(
                "UPDATE sessions SET external_id = id WHERE provider = 'claude'",
              );
            }
            if (await _hasTable('conversations')) {
              await m.addColumn(v.conversations, v.conversations.runConfig);
            }
          },
          // v14: best-of-N attempts of a step.
          from13To14: (m, v) async {
            if (await _hasTable('specs')) await m.createTable(v.specDuels);
            if (await _hasTable('sessions') &&
                !await _hasColumn('sessions', 'duel_id')) {
              await m.addColumn(v.sessions, v.sessions.duelId);
            }
          },
          // v13: quality metrics of a spec (Projeto → Métricas).
          from12To13: (m, v) async {
            if (!await _hasTable('specs')) return;
            for (final c in [v.specs.gateResends, v.specs.rejectedHunks]) {
              if (!await _hasColumn('specs', c.name)) {
                await m.addColumn(v.specs, c);
              }
            }
          },
          // v20: draft of "Nova spec" (SPEC-039 R8).
          from19To20: (m, v) async {
            await m.createTable(v.specDrafts);
          },
          // v21: sprints of the Quadro (SPEC-042 R1).
          from20To21: (m, v) async {
            if (!await _hasTable('sprints')) await m.createTable(v.sprints);
            // Already there when `specs` was created by the v1 → v8 upgrade.
            if (await _hasTable('specs') &&
                !await _hasColumn('specs', 'sprint_id')) {
              await m.addColumn(v.specs, v.specs.sprintId);
            }
          },
          // v22: archived conversations of the Prompt (SPEC-056 R4).
          from21To22: (m, v) async {
            if (await _hasTable('conversations') &&
                !await _hasColumn('conversations', 'archived_at')) {
              await m.addColumn(v.conversations, v.conversations.archivedAt);
            }
          },
          // v23: specs with a `## Plano` (SPEC-062 R2); filled by the next
          // reading of the files.
          from22To23: (m, v) async {
            if (await _hasTable('specs') &&
                !await _hasColumn('specs', 'has_plan')) {
              await m.addColumn(v.specs, v.specs.hasPlan);
            }
          },
          // v24: where a spec created from a Prompt answer came from
          // (SPEC-068 R6), null for every spec that already exists; and the
          // Bandeja (R7, R8), off for them: the Quadro keeps its cards.
          from23To24: (m, v) async {
            if (!await _hasTable('specs')) return;
            for (final c in [
              v.specs.originConversationId,
              v.specs.originAnswer,
              v.specs.originItem,
              v.specs.originAlias,
              v.specs.originTitle,
              v.specs.inTray,
            ]) {
              if (!await _hasColumn('specs', c.name)) {
                await m.addColumn(v.specs, c);
              }
            }
          },
          // v25: the VIBE (SPEC-069 R3, R4): every spec that exists is a
          // spec, and no conversation works on one yet.
          from24To25: (m, v) async {
            if (await _hasTable('specs') &&
                !await _hasColumn('specs', 'kind')) {
              await m.addColumn(v.specs, v.specs.kind);
            }
            if (await _hasTable('conversations') &&
                !await _hasColumn('conversations', 'spec_id')) {
              await m.addColumn(v.conversations, v.conversations.specId);
            }
          },
          // v26 (SPEC-050 P1): comments of a PR brought into the
          // app without a spec go by session; `spec_id` becomes optional.
          // The table is rebuilt (SQLite cannot drop a NOT NULL), every
          // comment of a spec is kept, and the indexes are made again.
          from25To26: (m, v) async {
            if (!await _hasTable('review_comments')) return;
            await m.alterTable(
              TableMigration(
                v.reviewComments,
                newColumns: [v.reviewComments.sessionId],
              ),
            );
            await _reviewExternalIndex();
          },
          // v27: progress notes of the agent (SPEC-052 R7) and the origin of the
          // specs it creates (R6).
          from26To27: (m, v) async {
            if (!await _hasTable('spec_notes')) {
              await m.createTable(v.specNotes);
            }
            // And the session of a spec created by the agent (R6), filled by
            // the next reading of the files.
            if (await _hasTable('specs') &&
                !await _hasColumn('specs', 'agent_session')) {
              await m.addColumn(v.specs, v.specs.agentSession);
            }
          },
          // v28 (SPEC-074, provisional number): the GitHub issue of a spec.
          // `issue_number` is filled by the next reading of the files; the
          // state is checked by the app.
          from27To28: (m, v) async {
            if (!await _hasTable('specs')) return;
            for (final c in [
              v.specs.issueNumber,
              v.specs.issueState,
              v.specs.issueClosedAt,
              v.specs.issueClosedBy,
              v.specs.issueImportedAt,
              v.specs.issueCommentPending,
            ]) {
              if (!await _hasColumn('specs', c.name)) {
                await m.addColumn(v.specs, c);
              }
            }
          },
          // v29: the snippets of a workspace (SPEC-078 R5) and the index of
          // their hashes (P9).
          from28To29: (m, v) async {
            if (await _hasTable('snippets')) return;
            await m.createTable(v.snippets);
            await m.createIndex(v.snippetsBodyHash);
          },
          // v34: who ran each turn and its reasoning tokens (SPEC-097 R8);
          // the rows of before are Claude's (the default fills them).
          from33To34: (m, v) async {
            if (!await _hasTable('usage_entries')) return;
            for (final c in [
              v.usageEntries.provider,
              v.usageEntries.tokensReasoning,
            ]) {
              if (!await _hasColumn('usage_entries', c.name)) {
                await m.addColumn(v.usageEntries, c);
              }
            }
          },
          // v35: the parent of a forked session (SPEC-096 R16).
          from34To35: (m, v) async {
            if (await _hasTable('sessions') &&
                !await _hasColumn('sessions', 'parent_session_id')) {
              await m.addColumn(v.sessions, v.sessions.parentSessionId);
            }
          },
          // v36: who reviewed each round (SPEC-102 R9, P3); the rows of
          // before stay without it.
          from35To36: (m, v) async {
            if (!await _hasTable('review_comments')) return;
            for (final c in [
              v.reviewComments.provider,
              v.reviewComments.model,
            ]) {
              if (!await _hasColumn('review_comments', c.name)) {
                await m.addColumn(v.reviewComments, c);
              }
            }
          },
          // v37: links of the debts and decisions (SPEC-112 R4). Nothing
          // is imported: the files are the source.
          // v39: the interview of the instructions (SPEC-113 R18).
          // v46: the judge's verdict of a duel (SPEC-124 R11). The rows of
          // before keep the column null.
          from45To46: (m, v) async {
            if (await _hasTable('spec_duels') &&
                !await _hasColumn('spec_duels', 'verdict')) {
              await m.addColumn(v.specDuels, v.specDuels.verdict);
            }
          },
          // v47: the snoozes and dismissals of the box "Para você"
          // (SPEC-123 R10, R11).
          from46To47: (m, v) async {
            if (!await _hasTable('need_snoozes')) {
              await m.createTable(v.needSnoozes);
            }
          },
          // v44: the app's permission rules (SPEC-118 R11). The profile
          // and the adjustments live in app_settings.
          from43To44: (m, v) async {
            if (!await _hasTable('permission_rules')) {
              await m.createTable(v.permissionRules);
            }
          },
          // v45: the record of the permission decisions (SPEC-126 R11).
          from44To45: (m, v) async {
            if (!await _hasTable('permission_decisions')) {
              await m.createTable(v.permissionDecisions);
              await m.createIndex(v.permissionDecisionsAt);
            }
          },
          // v43: the record of the context of each run (SPEC-121 D4). The
          // rows of before have none.
          from42To43: (m, v) async {
            if (!await _hasTable('run_contexts')) {
              await m.createTable(v.runContexts);
              await m.createIndex(v.runContextsSession);
            }
            if (await _hasTable('step_runs') &&
                !await _hasColumn('step_runs', 'context_id')) {
              await m.addColumn(v.stepRuns, v.stepRuns.contextId);
            }
          },
          // v42: the gate policy (SPEC-119 R9, R12). The rows of before
          // keep the new columns null.
          from41To42: (m, v) async {
            if (await _hasTable('spec_steps')) {
              for (final c in [v.specSteps.waived, v.specSteps.waivedAck]) {
                if (!await _hasColumn('spec_steps', c.name)) {
                  await m.addColumn(v.specSteps, c);
                }
              }
            }
            if (await _hasTable('step_runs')) {
              for (final c in [
                v.stepRuns.reaction,
                v.stepRuns.gateCheck,
                v.stepRuns.fingerprint,
                v.stepRuns.attemptTokens,
                v.stepRuns.endedAt,
              ]) {
                if (!await _hasColumn('step_runs', c.name)) {
                  await m.addColumn(v.stepRuns, c);
                }
              }
            }
          },
          // v41: the bug finder (SPEC-117 P1).
          from40To41: (m, v) async {
            if (!await _hasTable('bug_scans')) {
              await m.createTable(v.bugScans);
              await m.createIndex(v.bugScansWorkspace);
            }
            if (!await _hasTable('bug_findings')) {
              await m.createTable(v.bugFindings);
              await m.createIndex(v.bugFindingsScan);
              await m.createIndex(v.bugFindingsFingerprint);
            }
            if (!await _hasTable('bug_suspicions')) {
              await m.createTable(v.bugSuspicions);
              await m.createIndex(v.bugSuspicionsScan);
            }
          },
          // v40: the approach critiques of the gates (SPEC-115 R5).
          from39To40: (m, v) async {
            if (await _hasTable('approach_critiques')) return;
            await m.createTable(v.approachCritiques);
            await m.createIndex(v.approachCritiquesItem);
          },
          from38To39: (m, v) async {
            if (await _hasTable('instruction_interviews')) return;
            await m.createTable(v.instructionInterviews);
          },
          from37To38: (m, v) async {
            // SPEC-109 P1: provider of the plan and of the attempts. Null /
            // 'claude' = what every row of before was.
            if (await _hasTable('spec_steps') &&
                !await _hasColumn('spec_steps', 'plan_provider')) {
              await m.addColumn(v.specSteps, v.specSteps.planProvider);
            }
            if (await _hasTable('step_runs')) {
              for (final c in [
                v.stepRuns.provider,
                v.stepRuns.tokensIn,
                v.stepRuns.tokensOut,
                v.stepRuns.diverted,
              ]) {
                if (!await _hasColumn('step_runs', c.name)) {
                  await m.addColumn(v.stepRuns, c);
                }
              }
            }
          },
          from36To37: (m, v) async {
            if (await _hasTable('debt_links')) return;
            await m.createTable(v.debtLinks);
            await m.createIndex(v.debtLinksCode);
          },
          // v33: waivers of the Vigia de segredos (SPEC-085 R11).
          from32To33: (m, v) async {
            if (await _hasTable('secret_waivers')) return;
            await m.createTable(v.secretWaivers);
            await m.createIndex(v.secretWaiversWorkspace);
          },
          // v32: restore points (SPEC-084 R3).
          from31To32: (m, v) async {
            if (await _hasTable('restore_points')) return;
            await m.createTable(v.restorePoints);
            await m.createIndex(v.restorePointsSession);
          },
          // v30: the journal of what finished (SPEC-080 R6) and its index
          // by workspace and time.
          from29To30: (m, v) async {
            if (await _hasTable('activity_events')) return;
            await m.createTable(v.activityEvents);
            await m.createIndex(v.activityEventsAt);
          },
          // v31: one entry per turn (SPEC-081 R1). Nothing else changes;
          // the history of before is rebuilt after opening (R5).
          from30To31: (m, v) async {
            if (await _hasTable('usage_entries')) return;
            await m.createTable(v.usageEntries);
            await m.createIndex(v.usageEntriesSpec);
            await m.createIndex(v.usageEntriesWorkspace);
          },
        ),
      );
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  /// Forces the connection to open (runs migrations). Used by the splash.
  Future<void> ensureOpen() => customSelect('SELECT 1').get();
}

/// `~/.local/share/promptorium` on Linux: the parent of path_provider's
/// application support dir (`$XDG_DATA_HOME/<application id>`) + `promptorium`.
///
/// Windows (SPEC-129 R9): `%APPDATA%\promptorium`, explicit, so a fix of the
/// `CompanyName` of the executable (which path_provider uses) never moves
/// the data. The folder the earlier builds used
/// (`%APPDATA%\<company>\promptorium`) is moved there once.
Future<Directory> databaseDirectory() async {
  if (Platform.isWindows) {
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      final dir = Directory('$appData\\promptorium');
      if (!dir.existsSync()) {
        try {
          final support = await getApplicationSupportDirectory();
          final old = Directory(
            '${support.parent.path}${Platform.pathSeparator}promptorium',
          );
          if (old.existsSync() &&
              old.path.toLowerCase() != dir.path.toLowerCase()) {
            await old.rename(dir.path);
          }
        } catch (e) {
          // A copy left behind is found again on the next start.
          stderr.writeln('pasta de dados antiga não movida — $e');
        }
      }
      await dir.create(recursive: true);
      return dir;
    }
  }
  final support = await getApplicationSupportDirectory();
  final dir = Directory(
    '${support.parent.path}${Platform.pathSeparator}promptorium',
  );
  await dir.create(recursive: true);
  return dir;
}

// --- backups (F11) -------------------------------------------------------------

/// Before a migration (`user_version` below [appSchemaVersion]) the file is
/// copied to `promptorium.sqlite.bak-v<N>` (`VACUUM INTO`). Runs on the raw
/// connection, outside any transaction (`DriftNativeOptions.setup`).
void backupBeforeMigration(CommonDatabase db) {
  try {
    final version = db.userVersion;
    if (version == 0 || version >= appSchemaVersion) return;
    final main = db
        .select('PRAGMA database_list')
        .where((r) => r['name'] == 'main')
        .firstOrNull;
    final file = '${main?['file'] ?? ''}';
    if (file.isEmpty) return; // in memory
    final bak = backupPath(file, version);
    if (File(bak).existsSync()) return;
    db.execute("VACUUM INTO '${bak.replaceAll("'", "''")}'");
  } catch (_) {
    // A failed backup must not stop the app from opening.
  }
}

String backupPath(String dbFile, int version) => '$dbFile.bak-v$version';

/// Backups next to the database, newest version first.
List<File> listBackups(Directory dir) {
  final re = RegExp(r'\.sqlite\.bak-v(\d+)$');
  final out = [
    for (final e in dir.listSync())
      if (e is File && re.hasMatch(e.path)) e,
  ];
  int v(File f) => int.parse(re.firstMatch(f.path)!.group(1)!);
  return out..sort((a, b) => v(b).compareTo(v(a)));
}

/// File asking the next launch to restore a backup (its path inside).
File restoreRequest(Directory dir) =>
    File('${dir.path}/${AppDatabase.fileName}.sqlite.restore');

/// "Restaurar backup" (Configurações): applied on the next launch, before
/// the database opens. The current file is kept as `.antes-da-restauracao`.
Future<void> requestRestore(Directory dir, File backup) =>
    restoreRequest(dir).writeAsString(backup.path);

void applyPendingRestore(Directory dir) {
  final req = restoreRequest(dir);
  if (!req.existsSync()) return;
  try {
    final backup = File(req.readAsStringSync().trim());
    final db = File('${dir.path}/${AppDatabase.fileName}.sqlite');
    if (backup.existsSync()) {
      final before = '${db.path}.antes-da-restauracao';
      if (db.existsSync()) db.copySync(before);
      // The WAL holds the latest transactions after a crash (R20): it goes
      // with the copy (SQLite reads `<file>-wal` next to it) before going.
      for (final side in ['-wal', '-shm']) {
        final f = File('${db.path}$side');
        final kept = File('$before$side');
        if (kept.existsSync()) kept.deleteSync();
        if (f.existsSync()) {
          if (db.existsSync()) f.copySync(kept.path);
          f.deleteSync();
        }
      }
      backup.copySync(db.path);
    }
  } finally {
    req.deleteSync();
  }
}
