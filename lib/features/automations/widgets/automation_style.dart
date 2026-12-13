// SPEC-120 T5 · As peças das telas das automações: a frase em blocos
// ("Quando [evento] se [condições] faça [ação] até [teto]"), os selos de
// modo e de origem, e os textos.
import 'package:flutter/material.dart';

import '../../../ui/theme/tokens.dart';
import '../../bugs/bug_contract.dart' show BugScanDepth;
import '../../cost/cost_format.dart' show formatTokenWords;
import '../automation_rule.dart';
import '../automation_store.dart';

// --- texts ------------------------------------------------------------------------

String _two(int n) => n.toString().padLeft(2, '0');

const automationWeekdayNames = [
  'segunda',
  'terça',
  'quarta',
  'quinta',
  'sexta',
  'sábado',
  'domingo',
];

/// `41 mil`, `200 mil`, `640`.
String automationTokens(int n) => formatTokenWords(n);

/// The event block: `merge na main`, `toda segunda, 09:00`.
String automationEventLabel(AutomationRule rule) {
  if (rule.event != AutomationEvent.schedule) return rule.event.label;
  final c = rule.conditions;
  final hm = '${_two(c.effectiveHour)}:${_two(c.minute)}';
  return c.effectiveCadence == AutomationCadence.daily
      ? 'todo dia, $hm'
      : 'toda ${automationWeekdayNames[c.effectiveWeekday - 1]}, $hm';
}

/// The action block: `bug finder · rápida`, `corrigir CI`.
String automationActionLabel(AutomationRule rule) {
  if (rule.action != AutomationAction.bugFinder) return rule.action.label;
  final depth = switch (rule.params.effectiveDepth) {
    BugScanDepth.quick => 'rápida',
    BugScanDepth.standard => 'padrão',
    BugScanDepth.deep => 'profunda',
  };
  return 'bug finder · $depth';
}

/// The condition blocks (`lib/**`, `v*`, `não eu · pede mudança`); none for
/// the schedule, whose day and hour are in the event block.
List<String> automationConditionLabels(AutomationRule rule) {
  final c = rule.conditions;
  return switch (rule.event) {
    AutomationEvent.merge => [if (c.paths.isNotEmpty) c.paths.join(', ')],
    AutomationEvent.newTag => [
      ?c.tagPattern,
      if (c.paths.isNotEmpty) c.paths.join(', '),
    ],
    AutomationEvent.issueClosed => [
      if (c.labels.isNotEmpty) 'labels: ${c.labels.join(', ')}',
      if (c.closeReason case final r?)
        r == AutomationCloseReason.done ? 'concluída' : 'cancelada',
    ],
    AutomationEvent.ciFailed => [if (c.jobs.isNotEmpty) c.jobs.join(', ')],
    AutomationEvent.prComment => [
      [
        switch (c.author) {
          AutomationConditions.authorNotMe => 'não eu',
          AutomationConditions.authorAnyone => 'qualquer autor',
          final who => who,
        },
        if (c.changesRequested == true) 'pede mudança',
      ].join(' · '),
    ],
    AutomationEvent.specCreated => [
      if (c.specTypes.isNotEmpty) 'tipo: ${c.specTypes.join(', ')}',
    ],
    AutomationEvent.schedule => const [],
  };
}

/// `até 60 mil` / `sem tokens`.
String automationCapLabel(AutomationRule rule) => rule.action.usesTokens
    ? 'até ${automationTokens(rule.tokenCap)}'
    : 'sem tokens';

/// "Corrigir", "Rodar CI", "Rodar": the button of a request (R5).
String automationRunVerb(AutomationAction a) => switch (a) {
  AutomationAction.fixCi => 'Corrigir',
  AutomationAction.rerunCi => 'Rodar CI',
  _ => 'Rodar',
};

String automationCapitalize(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// `hoje 09:12`, `ontem 18:02`, `07/12 09:00`.
String automationWhen(DateTime d, DateTime now) {
  final l = d.toLocal(), n = now.toLocal();
  final day = DateTime(l.year, l.month, l.day);
  final today = DateTime(n.year, n.month, n.day);
  final hm = '${_two(l.hour)}:${_two(l.minute)}';
  if (day == today) return 'hoje $hm';
  if (day == today.subtract(const Duration(days: 1))) return 'ontem $hm';
  return '${_two(l.day)}/${_two(l.month)} $hm';
}

/// `expira em 23 h`, `expira em 40 min`.
String automationExpiresIn(DateTime expiresAt, DateTime now) {
  final left = expiresAt.difference(now);
  if (left.inMinutes < 60) {
    return 'expira em ${left.inMinutes.clamp(1, 59)} min';
  }
  return 'expira em ${left.inHours} h';
}

/// The colour of a result (R15).
Color automationResultColor(AutomationRunResult r) => switch (r) {
  AutomationRunResult.ran => AppColors.teal,
  AutomationRunResult.capped => AppColors.amber,
  AutomationRunResult.ignored => AppColors.textMuted,
  AutomationRunResult.held => AppColors.lilac,
  AutomationRunResult.alreadyRunning => AppColors.blue,
  AutomationRunResult.lost => AppColors.textSecondary,
  AutomationRunResult.failed => AppColors.red,
};

// --- blocks -------------------------------------------------------------------------

enum AutomationBlockKind { event, condition, action, plain }

/// A block of the sentence: teal for the event, amber for the action, mono
/// for a condition.
class AutomationBlock extends StatelessWidget {
  const AutomationBlock(
    this.text, {
    super.key,
    this.kind = AutomationBlockKind.plain,
    this.big = false,
    this.selected = false,
    this.onTap,
  });

  final String text;
  final AutomationBlockKind kind;

  /// The editor's sentence.
  final bool big;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (bg, border, fg) = switch (kind) {
      AutomationBlockKind.event => (
        const Color(0xFF11201D),
        const Color(0xFF2F6B5E),
        AppColors.teal,
      ),
      AutomationBlockKind.action => (
        const Color(0xFF2A1F12),
        const Color(0xFF7A4A1C),
        const Color(0xFFFFC08A),
      ),
      AutomationBlockKind.condition => (
        AppColors.background,
        AppColors.borderHover,
        AppColors.text,
      ),
      AutomationBlockKind.plain => (
        AppColors.surfaceRaised,
        AppColors.borderHover,
        AppColors.text,
      ),
    };
    final box = Container(
      padding: big
          ? const EdgeInsets.symmetric(horizontal: 13, vertical: 8)
          : const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(big ? 8 : 5),
        border: Border.all(
          color: selected ? AppColors.amber : border,
          width: selected ? 2 : 1,
        ),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: big ? 14 : 11.5,
          color: fg,
          fontFamily: kind == AutomationBlockKind.condition
              ? AppFonts.mono
              : null,
        ),
      ),
    );
    if (onTap == null) return box;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: box,
    );
  }
}

/// "Quando [merge na main] se [lib/**] faça [bug finder · rápida] até 60 mil"
/// (R13): read only, the rows and the cards.
class AutomationSentence extends StatelessWidget {
  const AutomationSentence(this.rule, {super.key, this.showCap = true});

  final AutomationRule rule;
  final bool showCap;

  @override
  Widget build(BuildContext context) {
    const word = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final conds = automationConditionLabels(rule);
    return Wrap(
      spacing: 5,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('Quando', style: word),
        AutomationBlock(
          automationEventLabel(rule),
          kind: AutomationBlockKind.event,
        ),
        if (conds.isNotEmpty) ...[
          const Text('se', style: word),
          for (final c in conds)
            AutomationBlock(c, kind: AutomationBlockKind.condition),
        ],
        const Text('faça', style: word),
        AutomationBlock(
          automationActionLabel(rule),
          kind: AutomationBlockKind.action,
        ),
        if (showCap) Text(automationCapLabel(rule), style: word),
      ],
    );
  }
}

/// A small rounded tag ("Automático", "nova do projeto", "por regra · X").
class AutomationTag extends StatelessWidget {
  const AutomationTag(
    this.text, {
    super.key,
    required this.color,
    this.filled = true,
  });

  final String text;
  final Color color;
  final bool filled;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
    decoration: BoxDecoration(
      color: filled ? color.withValues(alpha: .1) : null,
      borderRadius: BorderRadius.circular(5),
      border: Border.all(color: color.withValues(alpha: .55)),
    ),
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11, color: color),
    ),
  );
}

/// `Automático` / `Perguntar` / `Desligada` / `Com erro`.
class AutomationModeTag extends StatelessWidget {
  const AutomationModeTag(this.mode, {super.key, this.off = false});

  const AutomationModeTag.error({super.key}) : mode = null, off = false;

  final AutomationMode? mode;
  final bool off;

  @override
  Widget build(BuildContext context) {
    if (mode == null) {
      return const AutomationTag('Com erro', color: AppColors.textSecondary);
    }
    if (off) {
      return const AutomationTag('Desligada', color: AppColors.textSecondary);
    }
    return AutomationTag(
      mode!.label,
      color: mode == AutomationMode.ask ? AppColors.amber : AppColors.teal,
    );
  }
}

/// R16 · `por regra · Bugs depois do merge`.
class AutomationByRuleTag extends StatelessWidget {
  const AutomationByRuleTag(this.ruleName, {super.key});

  final String? ruleName;

  @override
  Widget build(BuildContext context) => AutomationTag(
    ruleName == null ? 'por regra' : 'por regra · $ruleName',
    color: AppColors.amber,
  );
}

/// The origin of a run (R15): `ao vivo`, `recuperada`, `pedida`.
class AutomationOriginTag extends StatelessWidget {
  const AutomationOriginTag(this.origin, {super.key});

  final AutomationRunOrigin origin;

  @override
  Widget build(BuildContext context) => AutomationTag(
    origin.label,
    color: switch (origin) {
      AutomationRunOrigin.live => AppColors.textSecondary,
      AutomationRunOrigin.recovered => AppColors.lilac,
      AutomationRunOrigin.requested => AppColors.amber,
    },
  );
}

/// Uppercase label of a section ("HOJE, POR REGRAS").
class AutomationLabel extends StatelessWidget {
  const AutomationLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: const TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: .8,
      color: AppColors.textSecondary,
    ),
  );
}

/// A bordered panel.
class AutomationBox extends StatelessWidget {
  const AutomationBox({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.color = AppColors.panel,
    this.border = AppColors.border,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final Color border;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: border),
    ),
    child: child,
  );
}

/// A banner over the list (new rule, changed rule, error, old keys).
class AutomationBanner extends StatelessWidget {
  const AutomationBanner({
    super.key,
    required this.color,
    required this.child,
    this.icon,
    this.actions = const [],
  });

  final Color color;
  final IconData? icon;
  final Widget child;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: color.withValues(alpha: .45)),
    ),
    child: Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 10),
        ],
        Expanded(child: child),
        for (final a in actions) ...[const SizedBox(width: 8), a],
      ],
    ),
  );
}

/// A thin bar (the spend of the day, the 5-hour window).
class AutomationBar extends StatelessWidget {
  const AutomationBar({super.key, required this.value, required this.color});

  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: SizedBox(
      height: 4,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF2A303B)),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: value.clamp(0, 1).toDouble(),
            child: ColoredBox(color: color),
          ),
        ],
      ),
    ),
  );
}

/// The YAML of a rule as `automacoes:` holds it (R17).
class AutomationYamlBlock extends StatelessWidget {
  const AutomationYamlBlock(this.lines, {super.key});

  final List<String> lines;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.background,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.border),
    ),
    child: SelectableText(
      lines.join('\n'),
      style: const TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 12,
        height: 1.5,
        color: AppColors.text,
      ),
    ),
  );
}
