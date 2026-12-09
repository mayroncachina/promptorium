/// Pure classification shared by the header, panel and merge controls.
enum ReadinessLevel { ok, aviso, bloqueio, naoVerificado }

enum ReadinessOrigin { servico, tela }

class ReadinessItem {
  const ReadinessItem(
    this.id,
    this.label,
    this.level,
    this.detail, {
    this.blocking = false,
    this.origin = ReadinessOrigin.servico,
    this.action,
    this.targets = const [],
  });
  final String id, label, detail;
  final ReadinessLevel level;
  final bool blocking;
  final ReadinessOrigin origin;
  final String? action;

  /// What the action opens (the failing steps of `verificacoes`).
  final List<String> targets;
  ReadinessLevel get effective => level == ReadinessLevel.naoVerificado
      ? (blocking ? ReadinessLevel.bloqueio : ReadinessLevel.aviso)
      : level;
}

class MergeReadiness {
  const MergeReadiness(this.items);
  final List<ReadinessItem> items;
  List<ReadinessItem> get blockers =>
      items.where((i) => i.effective == ReadinessLevel.bloqueio).toList();
  List<ReadinessItem> get warnings =>
      items.where((i) => i.effective == ReadinessLevel.aviso).toList();

  /// Criteria and the conflict resolution (SPEC-043 R5) are the blockers
  /// the user may override, with a reason.
  bool get canOverride =>
      blockers.isNotEmpty &&
      blockers.every(
        (i) =>
            const {'criterios', 'resolucao', 'base'}.contains(i.id) &&
            i.level != ReadinessLevel.naoVerificado,
      );
  ReadinessLevel get level => blockers.isNotEmpty
      ? ReadinessLevel.bloqueio
      : warnings.isNotEmpty
      ? ReadinessLevel.aviso
      : ReadinessLevel.ok;
  String get summary => blockers.isNotEmpty
      ? 'Bloqueado · ${blockers.length} bloqueios · ${warnings.length} avisos'
      : warnings.isNotEmpty
      ? 'Com avisos · ${warnings.length}'
      : 'Pronto para merge';
}

class ReadinessInputs {
  const ReadinessInputs({
    this.hasSpec = false,
    this.reviewing = false,
    this.reviewerFailed = false,
    this.reviewerAuthor,
    this.pendingCriteria = const [],
    this.failedGates = const [],
    this.waivedSteps = const [],
    this.waivedDetail = '',
    this.prProblem,
    this.openComments = 0,
    this.debtComments = const [],
    this.stackedOn,
    this.rootProblem,
    this.worktreeProblem,
    this.uncommitted = 0,
    this.hasResolution = false,
    this.resolutionProblem,
    this.unknown = const {},
    this.imported = false,
    this.prChecks,
    this.prConflict,
    this.prReview,
    this.baseProblem,
    this.gateProblem,
    this.gateCommands = '',
  });

  /// A PR brought into the app without a spec (SPEC-050 R6): only checks,
  /// conflicts and the review decision of the PR, the base and the
  /// project's gate. [prChecks], [prConflict], [prReview], [baseProblem]
  /// and [gateProblem] are the problems of each (null = OK); the gate not
  /// run yet on the current commit goes in [unknown] (`gate`).
  final bool imported;
  final String? prChecks, prConflict, prReview, baseProblem, gateProblem;

  /// `flutter test e flutter analyze` (the gate's commands, for the label).
  final String gateCommands;

  /// The agent resolved (or is resolving) a conflict of this item
  /// (SPEC-043 R5); [resolutionProblem] null = approved on the current tip,
  /// else `estado · detalhe`.
  final bool hasResolution;
  final String? resolutionProblem;
  final bool hasSpec, reviewing;

  /// The automatic reviewer failed and handed the spec to the user.
  final bool reviewerFailed;

  /// Who reviewed the last round and what it said (SPEC-102 R9): "Codex ·
  /// segunda opinião · pediu correções"; null for rounds of before.
  final String? reviewerAuthor;
  final List<String> pendingCriteria, failedGates;

  /// Steps that went on with a failed check and wait for the person to
  /// accept or fix them (SPEC-119 R9); [waivedDetail] says which checks.
  final List<String> waivedSteps;
  final String waivedDetail;
  final String? prProblem, stackedOn, rootProblem, worktreeProblem;
  final int openComments, uncommitted;

  /// Codes of the debts the comments of the spec became (SPEC-112 R8): they
  /// left [openComments] and no longer hold the merge.
  final List<String> debtComments;
  final Map<String, String> unknown;
}

MergeReadiness evaluateReadiness(ReadinessInputs f) {
  ReadinessItem item(
    String id,
    String label,
    String? problem, {
    bool blocking = false,
    String? action,
    ReadinessOrigin origin = ReadinessOrigin.servico,
    List<String> targets = const [],
  }) => ReadinessItem(
    id,
    label,
    f.unknown.containsKey(id)
        ? ReadinessLevel.naoVerificado
        : problem == null
        ? ReadinessLevel.ok
        : blocking
        ? ReadinessLevel.bloqueio
        : ReadinessLevel.aviso,
    f.unknown[id] ?? problem ?? 'OK',
    blocking: blocking,
    origin: origin,
    action: action,
    targets: targets,
  );
  final reviewing = item(
    'revisor',
    'Revisor automático',
    f.reviewing ? 'O revisor automático ainda está revisando' : null,
    blocking: true,
    origin: ReadinessOrigin.tela,
    action: 'Pular revisor',
  );
  final reviewer =
      reviewing.level == ReadinessLevel.ok && f.reviewerAuthor != null
      ? ReadinessItem(
          reviewing.id,
          reviewing.label,
          reviewing.level,
          f.reviewerAuthor!,
          blocking: reviewing.blocking,
          origin: reviewing.origin,
          action: reviewing.action,
        )
      : reviewing;
  if (f.imported) {
    return MergeReadiness([
      item(
        'base',
        'Branch do PR',
        f.baseProblem,
        blocking: true,
        action: 'Atualizar…',
      ),
      item('decisao', 'Review do PR', f.prReview, action: 'Abrir no GitHub'),
      item(
        'gate',
        f.gateCommands.isEmpty
            ? 'Gate do projeto'
            : 'Gate do projeto · ${f.gateCommands}',
        f.gateProblem,
        action: 'Verificar',
      ),
      item('checks', 'Checks do PR', f.prChecks, action: 'Verificar PR'),
      item('conflitos', 'Conflitos', f.prConflict, blocking: true),
      if (f.hasResolution)
        item(
          'resolucao',
          'Resolução do conflito',
          f.resolutionProblem,
          blocking: true,
        ),
      item(
        'worktree',
        'Worktree',
        f.worktreeProblem ??
            (f.uncommitted > 0
                ? '${f.uncommitted} alterações serão commitadas'
                : null),
        blocking:
            f.worktreeProblem != null || f.unknown.containsKey('worktree'),
      ),
    ]);
  }
  return MergeReadiness([
    if (f.hasSpec) ...[
      if (reviewer.level == ReadinessLevel.ok && f.reviewerFailed)
        const ReadinessItem(
          'revisor',
          'Revisor automático',
          ReadinessLevel.aviso,
          'O revisor automático falhou e passou para você',
          blocking: true,
          origin: ReadinessOrigin.tela,
        )
      else
        reviewer,
      item(
        'criterios',
        'Critérios de aceite',
        f.pendingCriteria.isEmpty
            ? null
            : '${f.pendingCriteria.length} critérios sem marcar',
        blocking: true,
        action: 'Marcar critérios',
      ),
      item(
        'verificacoes',
        'Verificações das etapas',
        f.failedGates.isEmpty ? null : 'Falharam: ${f.failedGates.join(', ')}',
        action: 'Abrir etapa',
        targets: f.failedGates,
      ),
      // SPEC-119 R9: pending until the person accepts or fixes each one;
      // a warning, not a blocker (D3: never reaches the merge unseen).
      if (f.waivedSteps.isNotEmpty || f.unknown.containsKey('seguiram'))
        item(
          'seguiram',
          'Etapas que seguiram com falha · ${f.waivedSteps.length}',
          f.waivedSteps.isEmpty
              ? null
              : f.waivedDetail.isEmpty
              ? '${f.waivedSteps.join(', ')} · pendente até você abrir e decidir'
              : '${f.waivedDetail} · pendente até você abrir e decidir',
          targets: f.waivedSteps,
        ),
      _withDebts(
        item(
          'comentarios',
          'Comentários abertos',
          f.openComments == 0 ? null : '${f.openComments} comentários abertos',
          action: 'Ver comentários',
        ),
        f.debtComments,
      ),
    ],
    if (f.hasResolution)
      item(
        'resolucao',
        'Resolução do conflito',
        f.resolutionProblem,
        blocking: true,
        action: switch (f.resolutionProblem?.split(' · ').first) {
          'reprovada' => 'Corrigir e verificar',
          'desatualizada' => 'Resolver de novo',
          _ => null,
        },
      ),
    item('pr', 'PR', f.prProblem, action: 'Verificar PR'),
    item(
      'empilhada',
      'Spec empilhada',
      f.stackedOn == null ? null : 'Faça o merge de ${f.stackedOn} primeiro',
      blocking: true,
      action: 'Abrir dependência',
    ),
    item('raiz', 'Repositório principal', f.rootProblem, blocking: true),
    item(
      'worktree',
      'Worktree',
      f.worktreeProblem ??
          (f.uncommitted > 0
              ? '${f.uncommitted} alterações serão commitadas'
              : null),
      blocking: f.worktreeProblem != null || f.unknown.containsKey('worktree'),
    ),
  ]);
}

/// "2 comentários abertos · 1 virou débito: DT-12" (SPEC-112 R8): the level
/// stays the one of the open comments.
ReadinessItem _withDebts(ReadinessItem i, List<String> codes) {
  if (codes.isEmpty || i.level == ReadinessLevel.naoVerificado) return i;
  final debts =
      '${codes.length} ${codes.length == 1 ? 'virou débito' : 'viraram débito'}'
      ': ${codes.join(', ')}';
  return ReadinessItem(
    i.id,
    i.label,
    i.level,
    i.level == ReadinessLevel.ok ? debts : '${i.detail} · $debts',
    blocking: i.blocking,
    origin: i.origin,
    action: i.action,
    targets: i.targets,
  );
}
