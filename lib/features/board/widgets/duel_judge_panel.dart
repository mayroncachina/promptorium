// SPEC-124 R1, R2, R7, R8, R10, D1, D2, D9 · O juiz no diálogo do
// Comparar A/B: o selo sobre a tentativa recomendada, a faixa do juiz
// (sugestão, leitura, parecer) e o painel por critério.
import 'package:flutter/material.dart';

import '../../../ui/theme/tokens.dart';
import '../../judge/judge_material.dart' show JudgeInput;
import '../../judge/judge_models.dart';
import '../../judge/judge_service.dart';
import '../../prompt/compare/compare_run.dart' show compareProviderLabel;
import '../../prompt/compare/compare_weight.dart' show compareDuration;
import '../../sessions/widgets/session_style.dart';
import '../duel_judge.dart';

/// Tint of the judge's strips (lilac, as in the canvas).
const _judgeBg = Color(0xFF1E1826);
const _judgeBorder = Color(0xFF4A3A5E);
const _redBg = Color(0xFF2A1715);
const _redBorder = Color(0xFF5A2E2A);

/// "Juiz recomenda A · média" over the recommended attempt (R10): text and
/// icon, read as "Juiz recomenda a tentativa A, confiança média" (R15).
/// Never on a tie (D9).
class DuelJudgeBadge extends StatelessWidget {
  const DuelJudgeBadge({super.key, required this.verdict});

  final JudgeVerdict verdict;

  @override
  Widget build(BuildContext context) {
    final text = [
      judgeBadgeText(verdict),
      if (verdict.partial) 'parcial',
    ].join(' · ');
    return Semantics(
      container: true,
      label: [
        judgeBadgeSpoken(verdict),
        if (verdict.partial) 'parecer parcial',
      ].join(', '),
      excludeSemantics: true,
      child: Container(
        key: ValueKey('duel-judge-badge-${verdict.call.side}'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: _judgeBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppColors.lilac),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.balance, size: 13, color: AppColors.lilac),
            const SizedBox(width: 6),
            Text(
              text,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A strip of the judge: icon, title, line under it and the actions.
class _Strip extends StatelessWidget {
  const _Strip({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const [],
    this.red = false,
    this.icon = true,
  });

  final Widget title;
  final Widget? subtitle;
  final List<Widget> actions;
  final bool red;
  final bool icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    decoration: BoxDecoration(
      color: red ? _redBg : _judgeBg,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: red ? _redBorder : _judgeBorder),
    ),
    child: Row(
      children: [
        if (icon) ...[
          const Icon(Icons.balance, size: 16, color: AppColors.lilac),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [title, ?subtitle],
          ),
        ),
        for (final a in actions) ...[const SizedBox(width: 8), a],
      ],
    ),
  );
}

const _titleStyle = TextStyle(
  fontSize: 12.5,
  fontWeight: FontWeight.w600,
  color: AppColors.text,
);
const _subStyle = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);

/// "Uma tentativa não passou no gate…" (R2).
const duelGateSplitText =
    'Uma tentativa não passou no gate: o parecer provavelmente não muda a '
    'escolha';

/// The strip before the verdict (R1, R2, R12, R14).
class DuelJudgeAskStrip extends StatelessWidget {
  const DuelJudgeAskStrip({
    super.key,
    required this.input,
    required this.estimate,
    required this.waitingFor,
    required this.running,
    required this.onAsk,
    required this.onCancel,
  });

  /// The material (null while it loads).
  final JudgeInput? input;
  final JudgeEstimate? estimate;

  /// The attempt still running ("B"); null when both are done (R1).
  final String? waitingFor;

  /// The judge is reading (R14).
  final DuelJudgeRun? running;
  final VoidCallback? onAsk;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final cost = estimate == null
        ? null
        : '${judgeTokensLabel(estimate!.tokens)} · '
              '${judgeDurationLabel(estimate!.duration)}';
    if (running != null) {
      final e = running!.estimate ?? estimate;
      return _Strip(
        key: const ValueKey('duel-judge-reading'),
        title: Text(
          [
            'Juiz lendo às cegas…',
            if (e != null) judgeTokensLabel(e.tokens),
          ].join(' · '),
          style: _titleStyle,
        ),
        subtitle: const Text(
          'Cancelar a qualquer momento não deixa parecer pela metade. A '
          'escolha segue livre.',
          style: _subStyle,
        ),
        actions: [
          SmallButton(
            key: const ValueKey('duel-judge-cancel'),
            label: 'Cancelar',
            onTap: onCancel,
          ),
        ],
      );
    }
    final ask = SmallButton(
      key: const ValueKey('duel-judge-ask'),
      label: cost == null ? 'Pedir parecer' : 'Pedir parecer · $cost',
      color: AppColors.lilac,
      border: _judgeBorder,
      onTap: waitingFor == null ? onAsk : null,
    );
    if (waitingFor != null) {
      return _Strip(
        key: const ValueKey('duel-judge-waiting'),
        title: Text(
          'A tentativa $waitingFor ainda não terminou.',
          style: _titleStyle,
        ),
        subtitle: const Text(
          'O juiz só lê as duas tentativas prontas.',
          style: _subStyle,
        ),
        actions: [ask],
      );
    }
    final suggestion = input == null ? null : duelSuggestionOf(input!);
    return switch (suggestion) {
      DuelSuggestion.similar => _Strip(
        key: const ValueKey('duel-judge-suggest'),
        title: Text(
          [
            'Tentativas parecidas: o juiz pode ajudar',
            if (estimate != null) judgeTokensLabel(estimate!.tokens),
          ].join(' · '),
          style: _titleStyle,
        ),
        subtitle: Text(
          'As duas passaram no gate e ${duelDiffRatio(input!)}. O juiz lê '
          'os critérios, os diffs e o gate às cegas, somente leitura.',
          style: _subStyle,
        ),
        actions: [ask],
      ),
      DuelSuggestion.gateSplit => _Strip(
        key: const ValueKey('duel-judge-gate-split'),
        red: true,
        icon: false,
        title: const Text(
          '$duelGateSplitText.',
          style: TextStyle(fontSize: 12.5, color: AppColors.text),
        ),
        actions: [ask],
      ),
      _ => _Strip(
        key: const ValueKey('duel-judge-idle'),
        title: const Text('Juiz da comparação', style: _titleStyle),
        subtitle: const Text(
          'Lê os critérios, os diffs e o gate às cegas, somente leitura, e '
          'recomenda; a escolha continua sua.',
          style: _subStyle,
        ),
        actions: [ask],
      ),
    };
  }
}

/// The strip of a verdict (R9, R10, D9): the recommendation, the reason,
/// the drawn order and who judged.
class DuelJudgeVerdictStrip extends StatelessWidget {
  const DuelJudgeVerdictStrip({
    super.key,
    required this.verdict,
    required this.panelShown,
    required this.onTogglePanel,
    required this.onAskAgain,
  });

  final JudgeVerdict verdict;
  final bool panelShown;
  final VoidCallback onTogglePanel;
  final VoidCallback? onAskAgain;

  @override
  Widget build(BuildContext context) {
    final v = verdict;
    final head = v.call == JudgeCall.tie
        ? 'Juiz: empate · ${v.confidence.label}.'
        : 'Juiz recomenda ${v.call.side}, confiança ${v.confidence.label}.';
    final meta = [
      'Ordem sorteada ${v.order.label}',
      if (v.doubleRead) 'leitura dupla',
      if (v.provider != null) compareProviderLabel(v.provider!),
      if (v.model case final m? when m.isNotEmpty) m,
      if (v.effort case final e? when e.isNotEmpty) e,
      '${compareTokensJudge(v.tokens)} tokens',
      if (v.elapsed > Duration.zero) compareDuration(v.elapsed.inMilliseconds),
    ].join(' · ');
    return Semantics(
      container: true,
      label: judgeBadgeSpoken(v),
      child: _Strip(
        key: const ValueKey('duel-judge-verdict'),
        title: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: head, style: _titleStyle),
              if (v.reason.isNotEmpty)
                TextSpan(
                  text: ' ${v.reason}',
                  style: const TextStyle(fontSize: 12.5, color: AppColors.text),
                ),
            ],
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            meta,
            key: const ValueKey('duel-judge-meta'),
            style: _subStyle,
          ),
        ),
        actions: [
          SmallButton(
            key: const ValueKey('duel-judge-view'),
            label: panelShown ? 'Ver diff' : 'Ver parecer',
            color: AppColors.lilac,
            border: _judgeBorder,
            onTap: onTogglePanel,
          ),
          SmallButton(
            key: const ValueKey('duel-judge-again'),
            label: 'Pedir de novo',
            onTap: onAskAgain,
          ),
        ],
      ),
    );
  }
}

/// `950`, `37,2 mil`, `1,3 mi` (the spent tokens, R10).
String compareTokensJudge(int n) {
  String num(double x) => x.toStringAsFixed(1).replaceAll('.', ',');
  if (n < 1000) return '$n';
  if (n < 1000000) return '${num(n / 1000)} mil';
  return '${num(n / 1e6)} mi';
}

/// The panel of the verdict (R7, R8): the partial notice and the table by
/// criterion, with the app's measures on gate, diff, security and cost.
class DuelVerdictPanel extends StatefulWidget {
  const DuelVerdictPanel({super.key, required this.verdict});

  final JudgeVerdict verdict;

  @override
  State<DuelVerdictPanel> createState() => _DuelVerdictPanelState();
}

class _DuelVerdictPanelState extends State<DuelVerdictPanel> {
  bool _allLeftOut = false;

  @override
  Widget build(BuildContext context) {
    final v = widget.verdict;
    return SingleChildScrollView(
      key: const ValueKey('duel-judge-panel'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (v.partial) ...[_partial(v), const SizedBox(height: 10)],
          _table(v),
        ],
      ),
    );
  }

  Widget _partial(JudgeVerdict v) {
    final out = v.leftOut;
    final shown = _allLeftOut ? out : out.take(5).toList();
    final rest = out.length - shown.length;
    return Container(
      key: const ValueKey('duel-judge-partial'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SessionColors.approvalBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: SessionColors.approvalBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.content_cut, size: 15, color: AppColors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(
                        text: 'Parecer parcial. ',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.amberLight,
                        ),
                      ),
                      TextSpan(
                        text:
                            '${v.materialTokens > 0 ? 'O material tinha '
                                      '${judgeTokensLabel(v.materialTokens)} '
                                      'e o teto é '
                                      '${formatJudgeTokens(v.ceilingTokens)}. ' : ''}'
                            'Ficaram primeiro os arquivos que os critérios '
                            'citam, depois o código; saíram testes e '
                            'gerados.',
                      ),
                    ],
                  ),
                  style: const TextStyle(fontSize: 12, color: AppColors.text),
                ),
                if (out.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Fora (${out.length}): '
                      '${[for (final l in shown) l.label, if (rest > 0) '+$rest'].join(' · ')}',
                      key: const ValueKey('duel-judge-left-out'),
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (out.length > 5) ...[
            const SizedBox(width: 8),
            SmallButton(
              key: const ValueKey('duel-judge-left-out-all'),
              label: _allLeftOut ? 'Ver menos' : 'Ver lista',
              onTap: () => setState(() => _allLeftOut = !_allLeftOut),
            ),
          ],
        ],
      ),
    );
  }

  Widget _table(JudgeVerdict v) {
    var n = 0;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          _row(
            header: true,
            cells: [
              for (final h in ['CRITÉRIO', 'A', 'B', 'MOTIVO'])
                Semantics(
                  header: true,
                  child: Text(
                    h,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
            ],
          ),
          for (final c in v.criteria)
            _criterion(c, c.kind == JudgeRowKind.criterion ? ++n : null),
        ],
      ),
    );
  }

  Widget _row({
    required List<Widget> cells,
    bool header = false,
    Color? background,
    Key? key,
  }) => Container(
    key: key,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: background,
      border: header
          ? null
          : const Border(top: BorderSide(color: AppColors.border)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 7, child: cells[0]),
        Expanded(flex: 4, child: cells[1]),
        Expanded(flex: 4, child: cells[2]),
        Expanded(flex: 9, child: cells[3]),
      ],
    ),
  );

  Widget _criterion(JudgeCriterion c, int? number) {
    final label = Semantics(
      header: true,
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            number == null ? c.label : '$number · ${c.label}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.text),
          ),
          if (c.kind.measured)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.border),
              ),
              child: const Text(
                'medida',
                style: TextStyle(fontSize: 10.5, color: AppColors.textMuted),
              ),
            ),
        ],
      ),
    );
    Widget cell(String letter) {
      final m = c.measure;
      if (m == null) return _MarkChip(mark: letter == 'A' ? c.a : c.b);
      final ok = m.okOf(letter);
      final text = letter == 'A' ? m.a : m.b;
      final gate = c.kind == JudgeRowKind.gate;
      return Text(
        gate && ok != null
            ? '${ok ? '✓' : '×'} ${text.split(' · ').first}'
            : text,
        key: ValueKey('duel-judge-measure-${c.key}-$letter'),
        style: TextStyle(
          fontFamily: c.kind == JudgeRowKind.diff || c.kind == JudgeRowKind.cost
              ? AppFonts.mono
              : null,
          fontSize: 12,
          color: ok == null
              ? AppColors.text
              : ok
              ? AppColors.teal
              : AppColors.red,
        ),
      );
    }

    final reason = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          c.reason,
          style: const TextStyle(fontSize: 12.5, color: AppColors.text),
        ),
        if (c.diverged) ...[
          const SizedBox(height: 4),
          Container(
            key: ValueKey('duel-judge-diverged-${c.key}'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: SessionColors.approvalBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: SessionColors.approvalBorder),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 13,
                  color: AppColors.amberLight,
                ),
                SizedBox(width: 4),
                Text(
                  'o juiz divergiu da medida',
                  style: TextStyle(fontSize: 11.5, color: AppColors.amberLight),
                ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          const Text(
            'Vale a medida do app.',
            style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
          ),
        ],
      ],
    );
    return _row(
      key: ValueKey('duel-judge-row-${c.key}'),
      background: c.diverged ? AppColors.amberTint : null,
      cells: [label, cell('A'), cell('B'), reason],
    );
  }
}

class _MarkChip extends StatelessWidget {
  const _MarkChip({required this.mark});

  final JudgeMark mark;

  @override
  Widget build(BuildContext context) {
    final (icon, color, text) = switch (mark) {
      JudgeMark.meets => ('✓', AppColors.teal, 'atende'),
      JudgeMark.fails => ('×', AppColors.red, 'não atende'),
      JudgeMark.unknown => ('?', AppColors.textSecondary, 'não dá p/ saber'),
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: color.withValues(alpha: 0.6)),
        ),
        child: Text(
          '$icon $text',
          semanticsLabel: mark.label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ),
    );
  }
}
