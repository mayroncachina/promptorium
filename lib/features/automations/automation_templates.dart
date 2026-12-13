// SPEC-120 T5 · Os modelos prontos (R13) e a oferta de converter os
// automáticos antigos (D7, D10, D14).
//
// Six templates; the side of the tab shows the first three ("Bugs depois do
// merge", "Bugs toda semana", "CI falhou → corrigir (perguntar)"), the
// "Nova regra" dialog all of them. The two bug finder templates are also the
// rules of the "Rodar sozinho" boxes of the Bugs tab (D15).
//
// The conversion of `bugs.agendar` and `review.corrigir-ci` is T4's
// ([AutomationLegacyConverter]); this file only says what the old keys
// become, so the dialog can show it.
import '../bugs/bug_contract.dart' show BugScanDepth, BugSchedule;
import '../project/project_config.dart';
import 'automation_rule.dart';

/// A ready rule (R13): a name, a line under it and the rule.
class AutomationTemplate {
  const AutomationTemplate({
    required this.id,
    required this.rule,
    required this.note,
  });

  /// Stable: the id of the rule it creates.
  final String id;
  final AutomationRule rule;

  /// "Era o “Após merge na main” do Rodar sozinho."
  final String note;
}

/// `bugs-apos-merge`: the "Depois do merge" box of the Bugs tab.
const automationAfterMergeId = 'bugs-apos-merge';

/// `bugs-toda-semana`: the "Toda semana" box of the Bugs tab.
const automationWeeklyId = 'bugs-toda-semana';

/// `ci-falhou-corrigir`: what `review.corrigir-ci: automatico` becomes.
const automationFixCiId = 'ci-falhou-corrigir';

const _afterMerge = AutomationRule(
  id: automationAfterMergeId,
  name: 'Bugs depois do merge',
  event: AutomationEvent.merge,
  action: AutomationAction.bugFinder,
  params: AutomationParams(depth: BugScanDepth.quick),
  mode: AutomationMode.automatic,
);

const _weekly = AutomationRule(
  id: automationWeeklyId,
  name: 'Bugs toda semana',
  event: AutomationEvent.schedule,
  action: AutomationAction.bugFinder,
  conditions: AutomationConditions(
    cadence: AutomationCadence.weekly,
    weekday: DateTime.monday,
    hour: 9,
  ),
  params: AutomationParams(depth: BugScanDepth.standard),
  mode: AutomationMode.automatic,
  tokenCap: 120000,
);

const _fixCi = AutomationRule(
  id: automationFixCiId,
  name: 'CI falhou → corrigir',
  event: AutomationEvent.ciFailed,
  action: AutomationAction.fixCi,
  mode: AutomationMode.ask,
  tokenCap: 80000,
);

/// R13 · the templates, the three of the side first.
const automationTemplates = [
  AutomationTemplate(
    id: automationAfterMergeId,
    rule: _afterMerge,
    note: 'Era o “Após merge na main” do Rodar sozinho.',
  ),
  AutomationTemplate(
    id: automationWeeklyId,
    rule: _weekly,
    note: 'Era o “Toda semana” do Rodar sozinho.',
  ),
  AutomationTemplate(
    id: automationFixCiId,
    rule: _fixCi,
    note:
        'Uma correção por commit vermelho. Para se a correção também ficar '
        'vermelha.',
  ),
  AutomationTemplate(
    id: 'critica-ao-criar-spec',
    rule: AutomationRule(
      id: 'critica-ao-criar-spec',
      name: 'Crítica ao criar spec',
      event: AutomationEvent.specCreated,
      action: AutomationAction.critique,
      mode: AutomationMode.automatic,
      tokenCap: 40000,
    ),
    note: 'A crítica fica pronta antes de você abrir a spec.',
  ),
  AutomationTemplate(
    id: 'revisar-apos-comentario',
    rule: AutomationRule(
      id: 'revisar-apos-comentario',
      name: 'Revisar após comentário',
      event: AutomationEvent.prComment,
      action: AutomationAction.review,
      mode: AutomationMode.automatic,
      tokenCap: 50000,
    ),
    note: 'Só PRs de specs e sessões que o app conhece.',
  ),
  AutomationTemplate(
    id: 'avisar-nova-tag',
    rule: AutomationRule(
      id: 'avisar-nova-tag',
      name: 'Avisar nova tag',
      event: AutomationEvent.newTag,
      action: AutomationAction.notify,
      conditions: AutomationConditions(tagPattern: 'v*'),
      mode: AutomationMode.automatic,
    ),
    note: 'Só o sino, sem agente.',
  ),
];

/// The three of the side of the tab (R13).
List<AutomationTemplate> get automationSideTemplates =>
    automationTemplates.take(3).toList();

AutomationTemplate? automationTemplateById(String id) {
  for (final t in automationTemplates) {
    if (t.id == id) return t;
  }
  return null;
}

/// A template already in the file: a rule with its id, or one that does the
/// same (same event and action).
bool automationTemplateInUse(
  AutomationTemplate t,
  Iterable<AutomationRule> rules,
) => rules.any(
  (r) => r.id == t.id || (r.event == t.rule.event && r.action == t.rule.action),
);

/// [t]'s rule with an id free in [taken] (the template's own id when free).
AutomationRule automationRuleFromTemplate(
  AutomationTemplate t,
  Iterable<String> taken,
) => t.rule.copyWith(id: AutomationRule.idFor(t.rule.id, taken));

// --- the old keys (D7, D10) ---------------------------------------------------------

/// An automatic in the old format that can become a rule.
enum AutomationLegacyKind {
  /// `bugs.agendar: apos-merge` or `semanal`.
  bugSchedule,

  /// `review.corrigir-ci: automatico`.
  fixCi,
}

/// One old key and the rule it becomes.
class AutomationLegacyItem {
  const AutomationLegacyItem({
    required this.kind,
    required this.key,
    required this.rule,
    required this.note,
  });

  final AutomationLegacyKind kind;

  /// As written in the file: `bugs.agendar: apos-merge`.
  final String key;

  /// The rule. The CI one stays automatic (D14).
  final AutomationRule rule;
  final String note;
}

/// What the old keys of [config] become (empty when there is none, or when
/// the rule is already in `automacoes:`).
List<AutomationLegacyItem> automationLegacyItems(ProjectConfig config) {
  final rules = config.automations.rules;
  bool has(String id) => rules.any((r) => r.id == id);
  final out = <AutomationLegacyItem>[];
  final schedule = config.bugs.schedule;
  if (schedule != BugSchedule.off) {
    final weekly = schedule == BugSchedule.weekly;
    final id = weekly ? automationWeeklyId : automationAfterMergeId;
    if (!has(id)) {
      final base = weekly ? _weekly : _afterMerge;
      out.add(
        AutomationLegacyItem(
          kind: AutomationLegacyKind.bugSchedule,
          key: 'bugs.agendar: ${schedule.key}',
          rule: base.copyWith(
            // The old schedule always ran quick (SPEC-117 R21).
            params: AutomationParams(
              depth: BugScanDepth.quick,
              focuses: config.bugs.focuses,
            ),
          ),
          note:
              'A caixa “${weekly ? 'Toda semana' : 'Depois do merge'}” do '
              'Rodar sozinho, na aba Bugs, liga esta regra. A profundidade e '
              'os focos de bugs: vêm junto.',
        ),
      );
    }
  }
  if (config.autoFixCi && !has(automationFixCiId)) {
    out.add(
      AutomationLegacyItem(
        kind: AutomationLegacyKind.fixCi,
        key: 'review.corrigir-ci: automatico',
        // D14: the converted rule keeps the choice made before.
        rule: _fixCi.copyWith(mode: AutomationMode.automatic),
        note:
            'Continua com o limite da SPEC-073: uma correção por commit '
            'vermelho, e para se a correção também ficar vermelha.',
      ),
    );
  }
  return out;
}
