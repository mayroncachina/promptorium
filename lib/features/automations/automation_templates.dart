// SPEC-120 T5 · Os modelos do diálogo "Nova regra" (R13).
//
// The three templates of the tab are T4's ([AutomationTemplates]: "Bugs
// depois do merge", "Bugs toda semana", "CI falhou → corrigir"); the dialog
// adds three more, one per action that reads (critique, review, notice). The
// two bug finder templates are also the rules of the "Rodar sozinho" boxes
// of the Bugs tab (D15).
import 'automation_migration.dart' show AutomationTemplates;
import 'automation_rule.dart';

/// A ready rule (R13): the rule and a line under it.
class AutomationTemplate {
  const AutomationTemplate({required this.rule, required this.note});

  final AutomationRule rule;

  /// "Era o “Após merge na main” do Rodar sozinho."
  final String note;

  /// Stable: the id of the rule it creates.
  String get id => rule.id;
}

/// R13 · every template, the three of the side first.
final automationTemplates = [
  AutomationTemplate(
    rule: AutomationTemplates.bugsAfterMerge(),
    note: 'Era o “Após merge na main” do Rodar sozinho.',
  ),
  AutomationTemplate(
    rule: AutomationTemplates.bugsWeekly(),
    note: 'Era o “Toda semana” do Rodar sozinho.',
  ),
  AutomationTemplate(
    rule: AutomationTemplates.ciFix(),
    note:
        'Uma correção por commit vermelho. Para se a correção também ficar '
        'vermelha.',
  ),
  AutomationTemplate(
    rule: AutomationRule.create(
      id: 'critica-ao-criar-spec',
      name: 'Crítica ao criar spec',
      event: AutomationEvent.specCreated,
      action: AutomationAction.critique,
      tokenCap: 40000,
    ),
    note: 'A crítica fica pronta antes de você abrir a spec.',
  ),
  AutomationTemplate(
    rule: AutomationRule.create(
      id: 'revisar-apos-comentario',
      name: 'Revisar após comentário',
      event: AutomationEvent.prComment,
      action: AutomationAction.review,
      tokenCap: 50000,
    ),
    note: 'Só PRs de specs e sessões que o app conhece.',
  ),
  AutomationTemplate(
    rule: AutomationRule.create(
      id: 'avisar-nova-tag',
      name: 'Avisar nova tag',
      event: AutomationEvent.newTag,
      action: AutomationAction.notify,
      conditions: const AutomationConditions(tagPattern: 'v*'),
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

/// [r] does what [t] does: the same event and action (and, for a
/// schedule, the same cadence), whatever its id or name.
bool automationTemplateMatches(AutomationTemplate t, AutomationRule r) {
  if (r.event != t.rule.event || r.action != t.rule.action) return false;
  if (r.event == AutomationEvent.schedule) {
    return r.conditions.effectiveCadence == t.rule.conditions.effectiveCadence;
  }
  return true;
}

/// A template already in the file: a rule with its id, or one that does the
/// same ([automationTemplateMatches]).
bool automationTemplateInUse(
  AutomationTemplate t,
  Iterable<AutomationRule> rules,
) => rules.any((r) => r.id == t.id || automationTemplateMatches(t, r));

/// The rule of the file that is [t]'s: the one with its id, else the first
/// one that does the same (a rule created from the template under another
/// id, or written by hand). Null when there is none.
T? automationTemplateRule<T>(
  AutomationTemplate t,
  Iterable<T> items,
  AutomationRule? Function(T) ruleOf,
) {
  for (final i in items) {
    if (ruleOf(i)?.id == t.id) return i;
  }
  for (final i in items) {
    final r = ruleOf(i);
    if (r != null && automationTemplateMatches(t, r)) return i;
  }
  return null;
}

/// [t]'s rule with an id free in [taken] (the template's own id when free).
AutomationRule automationRuleFromTemplate(
  AutomationTemplate t,
  Iterable<String> taken,
) => t.rule.copyWith(id: AutomationRule.idFor(t.rule.id, taken));

/// N4 of the re-E2E: the tag of a template whose rule is on here. When the
/// rule runs in another mode than the template's (the CI rule converted as
/// automatic, the template asks), the tag says the rule's mode instead of a
/// plain "em uso" that reads as the template's.
String automationTemplateUseLabel(AutomationTemplate t, AutomationRule r) =>
    r.mode == t.rule.mode ? 'em uso' : 'em uso · ${r.mode.label.toLowerCase()}';

/// The tooltip of [automationTemplateUseLabel].
String automationTemplateUseTip(AutomationTemplate t, AutomationRule r) =>
    r.mode == t.rule.mode
    ? 'Regra ${r.name}'
    : 'Regra ${r.name}, no modo ${r.mode.label} '
          '(o modelo usa ${t.rule.mode.label})';
