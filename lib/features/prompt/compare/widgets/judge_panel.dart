// SPEC-124 R7, R8, R10, R13, R15, D5 · "Ver parecer": the table per
// criterion, the reason, the drawn order, who judged, the tokens, the
// partial mark and the same-provider warning. Shared by the Prompt and the
// Quadro (duel_dialog.dart). It never chooses (D1): the choice buttons stay
// where they are.
import 'package:flutter/material.dart';

import '../../../../ui/providers/provider_logos.dart' show providerModelLabel;
import '../../../../ui/theme/tokens.dart';
import '../../../judge/judge_material.dart' show judgePartialBudgetText;
import '../../../judge/judge_models.dart';
import '../../../sessions/widgets/session_style.dart';
import '../compare_weight.dart' show compareDuration, compareTokens;
import 'judge_badge.dart';

/// `medium` → `médio` (the effort as the screens say it).
String judgeEffortLabel(String effort) => switch (effort) {
  'minimal' => 'mínimo',
  'low' => 'baixo',
  'medium' => 'médio',
  'high' => 'alto',
  'xhigh' => 'muito alto',
  'max' => 'máximo',
  _ => effort,
};

/// "Claude Code · Sonnet · médio": who judged (R10).
String judgeWhoLabel(JudgeVerdict v) {
  final p = v.provider;
  if (p == null) return 'não informado';
  final e = v.effort;
  return [
    providerModelLabel(p, v.model),
    if (e != null && e.isNotEmpty && e != 'default') judgeEffortLabel(e),
  ].join(' · ');
}

/// "21,4 mil tokens · 41 s" (R10, R12; never US$).
String judgeSpentLabel(JudgeVerdict v) =>
    '${compareTokens(v.tokens)} tokens · '
    '${compareDuration(v.elapsed.inMilliseconds)}';

/// [text] with each number glued to its unit (M3 do E2E: "1 min 33" and
/// "s" went to different lines).
String judgeKeepUnits(String text) => text.replaceAllMapped(
  RegExp(r'(\d) (min|s|mil|tokens)\b'),
  (m) => '${m[1]}\u00a0${m[2]}',
);

/// "Sonnet · médio · 21,4 mil tokens · 41 s" (the strip's line).
String judgeShortLine(JudgeVerdict v) {
  final model = v.model;
  final e = v.effort;
  return [
    if (model != null && model.isNotEmpty && model != 'inherit')
      v.provider == 'claude'
          ? model[0].toUpperCase() + model.substring(1)
          : model,
    if (e != null && e.isNotEmpty && e != 'default') judgeEffortLabel(e),
    judgeSpentLabel(v),
  ].join(' · ');
}

/// The same-provider warning (R13): the judge runs on the provider of a
/// side. Null when it does not.
({String lead, String body, String? cross})? judgeSameProviderWarning(
  String? judgeProvider,
  Map<String, String> sideProviders,
) {
  if (judgeProvider == null) return null;
  final same = [
    for (final e in sideProviders.entries)
      if (e.value == judgeProvider) e.key,
  ];
  if (same.isEmpty) return null;
  final cross = sideProviders.values.toSet().length > 1;
  return (
    lead: same.length > 1
        ? 'O juiz é do mesmo provedor dos dois lados.'
        : 'O juiz é do mesmo provedor do lado ${same.single}.',
    body:
        'Ele não sabe qual é qual, mas pode preferir o estilo da própria '
        'família.',
    cross: cross
        ? 'Em Claude × Codex não há provedor neutro: vale a linha “Juiz da '
              'comparação” em Provedores.'
        : null,
  );
}

/// The judge's word on one side and one row, with text and icon (R15).
class JudgeMarkChip extends StatelessWidget {
  const JudgeMarkChip(this.mark, {super.key, this.short = false});

  final JudgeMark mark;

  /// "não dá p/ saber" in narrow tables.
  final bool short;

  @override
  Widget build(BuildContext context) {
    final (icon, color, bg, border) = switch (mark) {
      JudgeMark.meets => (
        Icons.check,
        AppColors.teal,
        ReviewColors.acceptBg,
        ReviewColors.acceptBorder,
      ),
      JudgeMark.fails => (
        Icons.close,
        AppColors.red,
        SessionColors.delBg,
        SessionColors.stopBorder,
      ),
      JudgeMark.unknown => (
        Icons.help_outline,
        AppColors.textSecondary,
        Colors.transparent,
        AppColors.borderHover,
      ),
    };
    final text = mark == JudgeMark.unknown && short
        ? 'não dá p/ saber'
        : mark.label;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              text,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _headStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w700,
  letterSpacing: 0.6,
  color: AppColors.textSecondary,
);

/// A column (or row) header of a table, announced as one (R15).
class _Head extends StatelessWidget {
  const _Head(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Text(text.toUpperCase(), style: _headStyle),
    ),
  );
}

/// The table per criterion (R8, R15): one row per criterion, the mark of
/// each side and the reason; measured rows show the app's measure (D2).
class JudgeCriteriaTable extends StatelessWidget {
  const JudgeCriteriaTable({
    super.key,
    required this.verdict,
    required this.sideLabels,
  });

  final JudgeVerdict verdict;

  /// `{'A': 'A · Claude', 'B': 'B · Codex'}`.
  final Map<String, String> sideLabels;

  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(
      fontSize: 12,
      fontFamily: AppFonts.mono,
      color: AppColors.text,
    );
    Widget cell(JudgeCriterion c, String letter) {
      final m = c.measure;
      final mark = c.effective(letter);
      final showMark = m == null || m.okOf(letter) != null;
      return Semantics(
        label:
            '${c.label}, lado $letter: '
            '${m != null ? '${letter == 'A' ? m.a : m.b}, ' : ''}'
            '${showMark ? mark.label : 'medido pelo app'}',
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showMark) JudgeMarkChip(mark),
              if (m != null) ...[
                if (showMark) const SizedBox(height: 4),
                Text(letter == 'A' ? m.a : m.b, style: mono),
              ],
            ],
          ),
        ),
      );
    }

    TableRow row(JudgeCriterion c) => TableRow(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      children: [
        Semantics(
          header: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  c.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
                if (c.kind.measured)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.borderHover),
                    ),
                    child: const Text(
                      'medida',
                      style: TextStyle(
                        fontSize: 10,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        cell(c, 'A'),
        cell(c, 'B'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                c.reason.isEmpty ? '—' : c.reason,
                style: const TextStyle(fontSize: 12, color: AppColors.text),
              ),
              if (c.diverged) ...[
                const SizedBox(height: 4),
                Row(
                  key: ValueKey('judge-diverged-${c.key}'),
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 13,
                      color: AppColors.amber,
                    ),
                    SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        'o juiz divergiu da medida; vale a medida do app',
                        style: TextStyle(fontSize: 11, color: AppColors.amber),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );

    return Container(
      key: const ValueKey('judge-criteria'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Table(
        columnWidths: const {
          0: FlexColumnWidth(1.4),
          1: FlexColumnWidth(1.45),
          2: FlexColumnWidth(1.45),
          3: FlexColumnWidth(2.7),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.top,
        children: [
          TableRow(
            children: [
              const _Head('Critério'),
              _Head(sideLabels['A'] ?? 'A'),
              _Head(sideLabels['B'] ?? 'B'),
              const _Head('Motivo'),
            ],
          ),
          for (final c in verdict.criteria) row(c),
        ],
      ),
    );
  }
}

/// "Leitura dupla" (D5): the two readings, each in its order, and the
/// verdict kept; then the marks of every reading side by side.
class JudgeDoubleRead extends StatelessWidget {
  const JudgeDoubleRead({super.key, required this.verdict});

  final JudgeVerdict verdict;

  @override
  Widget build(BuildContext context) {
    final r1 = verdict.readings.first, r2 = verdict.readings.last;
    String callOf(JudgeReading r) => r.call == JudgeCall.tie
        ? 'empate · ${r.confidence.label}'
        : 'recomenda ${r.call.side} · ${r.confidence.label}';
    Widget card(
      String title,
      String order,
      String call,
      String body, {
      bool kept = false,
      Key? key,
    }) => Expanded(
      child: Container(
        key: key,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.panel,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: kept ? AppColors.borderHover : AppColors.border,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(title.toUpperCase(), style: _headStyle),
            ),
            const SizedBox(height: 6),
            Text(
              order,
              style: const TextStyle(
                fontSize: 12,
                fontFamily: AppFonts.mono,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            JudgeChip(text: call, icon: false),
            const SizedBox(height: 6),
            Text(
              body,
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
          ],
        ),
      ),
    );
    Widget sign(String s) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        s,
        style: const TextStyle(fontSize: 14, color: AppColors.textSecondary),
      ),
    );
    final rows = [
      for (final c in r1.criteria)
        (c, r2.criteria.where((o) => o.key == c.key).firstOrNull),
    ];
    return Column(
      key: const ValueKey('judge-double-read'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              card(
                'Leitura 1',
                'ordem: ${r1.order.label}',
                callOf(r1),
                r1.reason.isEmpty ? '—' : '“${r1.reason}”',
                key: const ValueKey('judge-reading-1'),
              ),
              Center(child: sign('+')),
              card(
                'Leitura 2 · ordem trocada',
                'ordem: ${r2.order.label}',
                callOf(r2),
                r2.reason.isEmpty ? '—' : '“${r2.reason}”',
                key: const ValueKey('judge-reading-2'),
              ),
              Center(child: sign('=')),
              card(
                'Parecer guardado',
                'as duas ordens ficam salvas',
                verdict.call == JudgeCall.tie
                    ? 'empate · ${verdict.confidence.label}'
                    : 'recomenda ${verdict.call.side} · '
                          '${verdict.confidence.label}',
                verdict.readingsDisagree
                    ? 'As leituras discordaram: o parecer é empate com '
                          'confiança baixa.'
                    : 'Quando as leituras concordam, vale o lado comum com a '
                          'menor das duas confianças.',
                kept: true,
                key: const ValueKey('judge-reading-kept'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Table(
            columnWidths: const {0: FlexColumnWidth(1.6)},
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              const TableRow(
                children: [
                  _Head('Critério'),
                  _Head('Leitura 1 · A'),
                  _Head('Leitura 1 · B'),
                  _Head('Leitura 2 · A'),
                  _Head('Leitura 2 · B'),
                ],
              ),
              for (final (c, o) in rows)
                TableRow(
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: AppColors.border)),
                  ),
                  children: [
                    Semantics(
                      header: true,
                      child: Padding(
                        padding: const EdgeInsets.all(10),
                        child: Text(
                          c.label,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                    ),
                    for (final m in [
                      c.effective('A'),
                      c.effective('B'),
                      o?.effective('A') ?? JudgeMark.unknown,
                      o?.effective('B') ?? JudgeMark.unknown,
                    ])
                      Padding(
                        padding: const EdgeInsets.all(10),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: JudgeMarkChip(m, short: true),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The content of "Ver parecer" (R10).
class JudgeVerdictPanel extends StatelessWidget {
  const JudgeVerdictPanel({
    super.key,
    required this.verdict,
    required this.sideLabels,
    required this.sideProviders,
    this.subtitle,
    this.materialNote,
    this.footerHint,
    this.onAskAgain,
    this.onClose,
    this.noun,
  });

  final JudgeVerdict verdict;
  final Map<String, String> sideLabels;

  /// The provider of each side, for the warning of R13.
  final Map<String, String> sideProviders;

  /// "Frete por região · 14:07".
  final String? subtitle;

  /// What the judge read, in one sentence.
  final String? materialNote;

  /// "Escolha em “Continuar com esta”, na coluna."
  final String? footerHint;

  /// "Pedir de novo · sorteia outra ordem"; null hides it (a comparison
  /// already chosen).
  final VoidCallback? onAskAgain;
  final VoidCallback? onClose;
  final String? noun;

  @override
  Widget build(BuildContext context) {
    final v = verdict;
    const label = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    const value = TextStyle(
      fontSize: 12,
      fontFamily: AppFonts.mono,
      color: AppColors.text,
    );
    // M3 do E2E: a gap between the facts, so a wrapped value never runs
    // into the next one ("1 min 33ligada").
    Widget fact(String title, String text, {Key? key}) => Expanded(
      child: Padding(
        padding: const EdgeInsets.only(right: 16),
        child: Column(
          key: key,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(title.toUpperCase(), style: _headStyle),
            ),
            const SizedBox(height: 4),
            Text(text, style: value),
          ],
        ),
      ),
    );
    final warning = judgeSameProviderWarning(v.provider, sideProviders);
    return Column(
      key: const ValueKey('judge-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Icon(Icons.balance, size: 18, color: judgeColor),
            const SizedBox(width: 8),
            Semantics(
              header: true,
              child: const Text(
                'Parecer do juiz',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                ),
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  subtitle!,
                  overflow: TextOverflow.ellipsis,
                  style: label,
                ),
              ),
            ] else
              const Spacer(),
            if (onClose != null)
              SmallButton(
                key: const ValueKey('judge-panel-close'),
                label: 'Fechar',
                onTap: onClose,
              ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: judgeTint,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: judgeBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              JudgeBadge(verdict: v, noun: noun),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  v.reason.isEmpty ? 'O juiz não deu motivo.' : v.reason,
                  key: const ValueKey('judge-panel-reason'),
                  style: const TextStyle(fontSize: 13, color: AppColors.text),
                ),
              ),
            ],
          ),
        ),
        if (v.partial) ...[
          const SizedBox(height: 10),
          _Note(
            key: const ValueKey('judge-partial'),
            icon: Icons.content_cut,
            color: AppColors.amber,
            lead: 'Parecer parcial.',
            body:
                '${judgePartialBudgetText(materialTokens: v.materialTokens, ceilingTokens: v.ceilingTokens)} '
                'Ficou de fora: '
                '${v.leftOut.isEmpty ? 'parte do material' : v.leftOut.map((l) => l.label).join(', ')}.',
          ),
        ],
        const SizedBox(height: 10),
        if (v.doubleRead) ...[
          JudgeDoubleRead(verdict: v),
          const SizedBox(height: 10),
        ],
        JudgeCriteriaTable(verdict: v, sideLabels: sideLabels),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            fact(
              'Ordem sorteada',
              v.doubleRead
                  ? '${v.readings.first.order.label}, depois '
                        '${v.readings.last.order.label}'
                  : v.order.label,
              key: const ValueKey('judge-order'),
            ),
            fact('Juiz', judgeWhoLabel(v), key: const ValueKey('judge-who')),
            fact(
              'Gasto',
              judgeKeepUnits(judgeSpentLabel(v)),
              key: const ValueKey('judge-spent'),
            ),
            fact(
              'Leitura dupla',
              v.doubleRead
                  ? (v.readingsDisagree ? 'ligada · discordaram' : 'ligada')
                  : 'desligada',
            ),
          ],
        ),
        if (v.downgraded) ...[
          const SizedBox(height: 10),
          const _Note(
            key: ValueKey('judge-downgraded'),
            icon: Icons.south,
            color: AppColors.textSecondary,
            lead: 'Confiança rebaixada.',
            body:
                'O juiz disse alta sem um critério em que só um lado '
                'atende; o app baixou para média.',
          ),
        ],
        if (warning != null) ...[
          const SizedBox(height: 10),
          _Note(
            key: const ValueKey('judge-same-provider'),
            icon: Icons.warning_amber_rounded,
            color: AppColors.amber,
            lead: warning.lead,
            body: warning.body,
            extra: warning.cross,
          ),
        ],
        if (materialNote != null) ...[
          const SizedBox(height: 10),
          Text(materialNote!, style: label),
        ],
        if (onAskAgain != null || footerHint != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              if (onAskAgain != null)
                SmallButton(
                  key: const ValueKey('judge-panel-again'),
                  label: 'Pedir de novo · sorteia outra ordem',
                  onTap: onAskAgain,
                ),
              const SizedBox(width: 12),
              Expanded(
                child: footerHint == null
                    ? const SizedBox.shrink()
                    : Text(
                        footerHint!,
                        textAlign: TextAlign.right,
                        style: label,
                      ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({
    super.key,
    required this.icon,
    required this.color,
    required this.lead,
    required this.body,
    this.extra,
  });

  final IconData icon;
  final Color color;
  final String lead;
  final String body;
  final String? extra;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: color == AppColors.amber ? AppColors.amberTint : AppColors.panel,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(
        color: color == AppColors.amber
            ? SessionColors.approvalBorder
            : AppColors.border,
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '$lead ',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: color == AppColors.textSecondary
                            ? AppColors.text
                            : color,
                      ),
                    ),
                    TextSpan(text: body),
                  ],
                ),
                style: const TextStyle(fontSize: 12, color: AppColors.text),
              ),
              if (extra != null) ...[
                const SizedBox(height: 4),
                Text(
                  extra!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

/// Opens "Ver parecer" over the screen (R10).
Future<void> showJudgePanel(
  BuildContext context, {
  required JudgeVerdict verdict,
  required Map<String, String> sideLabels,
  required Map<String, String> sideProviders,
  String? subtitle,
  String? materialNote,
  String? footerHint,
  VoidCallback? onAskAgain,
  String? noun,
}) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    backgroundColor: AppColors.panelSolid,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: const BorderSide(color: AppColors.border),
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: JudgeVerdictPanel(
          verdict: verdict,
          sideLabels: sideLabels,
          sideProviders: sideProviders,
          subtitle: subtitle,
          materialNote: materialNote,
          footerHint: footerHint,
          noun: noun,
          onClose: () => Navigator.pop(context),
          onAskAgain: onAskAgain == null
              ? null
              : () {
                  Navigator.pop(context);
                  onAskAgain();
                },
        ),
      ),
    ),
  ),
);
