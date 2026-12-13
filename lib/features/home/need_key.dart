// SPEC-123 R1, R3, R5 · The kinds, the bands and the stable key of the items
// of the box "Para você". The key is the kind plus the id of the source: it
// survives reopening the app, so the snoozes and dismissals of T2 can be
// stored against it.

/// The four bands of the box, in their order (R3).
enum NeedBand {
  /// "Agente parado": a process waits for the person now.
  agent('Agente parado', 'um processo espera você agora'),

  /// "Entrega travada": nothing waits, but a spec or a PR does not move.
  delivery('Entrega travada', 'nada espera, mas não anda sem você'),

  /// "Para decidir": a decision with no immediate deadline.
  decide('Para decidir', 'sem prazo imediato'),

  /// "Para revisar": suggestions and light pending items.
  review('Para revisar', 'sugestões e pendências leves');

  const NeedBand(this.label, this.hint);

  final String label;

  /// The line next to the title of the band.
  final String hint;

  /// `1` to `4`, the key that filters the band (R9).
  int get number => index + 1;

  /// Only the bands 3 and 4 can be dismissed (R11).
  bool get dismissible => this == decide || this == review;

  /// The longest a snooze can last (R10): one hour in the band 1, where an
  /// agent is stopped waiting; null = no limit.
  Duration? get maxSnooze => this == agent ? const Duration(hours: 1) : null;
}

/// What an item is (R2). The prefix of its [NeedKey].
enum NeedKind {
  /// A `control_request` of a session or a conversation (Prompt, VIBE).
  approval('approval', NeedBand.agent),

  /// An `AskUserQuestion` of an agent.
  question('question', NeedBand.agent),

  /// "Plano pronto" (`ExitPlanMode`).
  plan('plan', NeedBand.agent),

  /// A commit, push or PR stopped by the Vigia de segredos (SPEC-085).
  secret('secret', NeedBand.agent),

  /// A step in `needs_input`: the gate refused it or waits for a choice.
  step('step', NeedBand.agent),

  /// A request of a rule in the mode "perguntar" (SPEC-120 R5, R16): it
  /// waits for "Rodar" or "Ignorar" and expires in 24 h.
  automation('automation', NeedBand.agent),

  /// The two A/B attempts are ready to compare (best-of-N).
  duel('duel', NeedBand.agent),

  /// A merge / rebase conflict of a step or of a session.
  conflict('conflict', NeedBand.delivery),

  /// A watched PR with failing checks, a conflict or changes requested.
  pr('pr', NeedBand.delivery),

  /// A session interrupted (app closed, "Interromper") or failed.
  interrupted('interrupted', NeedBand.delivery),

  /// The `preparar:` of a new worktree failed.
  prep('prep', NeedBand.delivery),

  /// A process of the Atividades that needs the person and no other source
  /// covers (a stuck "Corrigir CI", a failed release).
  activity('activity', NeedBand.delivery),

  /// A spec / session in "Aguardando review".
  review('review', NeedBand.decide),

  /// The open questions of a spec about to run (R4).
  questions('questions', NeedBand.decide),

  /// The issue was cancelled or closed as duplicate with the spec in
  /// progress (SPEC-116 R21).
  issue('issue', NeedBand.decide),

  /// A new high or critical finding of the bug finder (SPEC-117).
  bug('bug', NeedBand.decide),

  /// A pending suggestion of a debt / decision of the agent (SPEC-112).
  debtSuggestion('debt', NeedBand.review),

  /// "Pago de carona?" waiting for the person (SPEC-112 R17).
  piggyback('piggyback', NeedBand.review),

  /// A pending decision (DP) of a spec in progress (D8).
  decision('decision', NeedBand.review);

  const NeedKind(this.prefix, this.band);

  /// The first part of the key. Persisted (T2): do not rename.
  final String prefix;

  /// The band of the kind. [NeedKind.activity] may go up to the band 1
  /// (an agent waving), see `needsFromActivities`.
  final NeedBand band;
}

/// The stable keys (R1, R5), one function per source. Kept as text: the
/// table of T2 stores them.
abstract final class NeedKey {
  /// `approval:session:<id>:<request>`, `question:conv:<id>:<request>`…
  /// The tail is the key of the matching `AgentRequest` (SPEC-086).
  static String request(NeedKind kind, String agentRequestKey) =>
      '${kind.prefix}:$agentRequestKey';

  /// `secret:session:<id>`, `secret:app:<worktree>`.
  static String secret(String pendingKey) => 'secret:$pendingKey';

  /// `step:<specId>:<stepId>`.
  static String step(int specId, String stepId) => 'step:$specId:$stepId';

  /// `automation:<workspaceId>:<request id>` (SPEC-120).
  static String automation(int workspaceId, String requestId) =>
      'automation:$workspaceId:$requestId';

  /// `duel:<duelId>`.
  static String duel(int duelId) => 'duel:$duelId';

  /// `conflict:<specId>:<stepId>` (a step) or `conflict:session:<id>`.
  static String stepConflict(int specId, String stepId) =>
      'conflict:$specId:$stepId';
  static String sessionConflict(String sessionId) =>
      'conflict:session:$sessionId';

  /// `pr:<workspaceId>:<number>`; `pr:session:<id>` when the URL has no
  /// number.
  static String pr(int workspaceId, int? number, String sessionId) =>
      number == null ? 'pr:session:$sessionId' : 'pr:$workspaceId:$number';

  /// `interrupted:<sessionId>`.
  static String interrupted(String sessionId) => 'interrupted:$sessionId';

  /// `prep:<specId>`.
  static String prep(int specId) => 'prep:$specId';

  /// `activity:<activity id>`.
  static String activity(String activityId) => 'activity:$activityId';

  /// `review:<sessionId>`.
  static String review(String sessionId) => 'review:$sessionId';

  /// `questions:<specId>`.
  static String questions(int specId) => 'questions:$specId';

  /// `issue:<workspaceId>:<number>`.
  static String issue(int workspaceId, int number) =>
      'issue:$workspaceId:$number';

  /// `bug:<workspaceId>:<fingerprint>`.
  static String bug(int workspaceId, String fingerprint) =>
      'bug:$workspaceId:$fingerprint';

  /// `debt:<linkId>` (the row of `debt_links`, global).
  static String debtSuggestion(int linkId) => 'debt:$linkId';

  /// `piggyback:<workspaceId>:<DT-09>`.
  static String piggyback(int workspaceId, String code) =>
      'piggyback:$workspaceId:$code';

  /// `decision:<workspaceId>:<DP-04>`.
  static String decision(int workspaceId, String code) =>
      'decision:$workspaceId:$code';

  /// The kind of [key] (null = not a key of the box).
  static NeedKind? kindOf(String key) {
    final prefix = key.split(':').first;
    for (final k in NeedKind.values) {
      if (k.prefix == prefix) return k;
    }
    return null;
  }
}
