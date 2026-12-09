import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart';
import '../../board/gate_policy.dart';
import '../project_config.dart';

/// Colors of a reaction chip (SPEC-119 canvas): `rerodar` teal (no tokens),
/// `corrigir`/`refazer` neutral, `escalar` lilac, `parar` amber, `seguir`
/// dashed amber; an invalid rung is red.
({Color fg, Color border, Color fill}) reactionColors(
  GateReaction r, {
  bool invalid = false,
}) {
  if (invalid) {
    return (
      fg: AppColors.red,
      border: AppColors.red,
      fill: AppColors.red.withValues(alpha: 0.10),
    );
  }
  return switch (r) {
    GateReaction.rerun => (
      fg: AppColors.teal,
      border: AppColors.teal.withValues(alpha: 0.55),
      fill: AppColors.teal.withValues(alpha: 0.10),
    ),
    GateReaction.escalate => (
      fg: AppColors.lilac,
      border: AppColors.lilac.withValues(alpha: 0.55),
      fill: AppColors.lilac.withValues(alpha: 0.10),
    ),
    GateReaction.stop || GateReaction.proceed => (
      fg: AppColors.amber,
      border: AppColors.amber.withValues(alpha: 0.55),
      fill: AppColors.amber.withValues(alpha: 0.08),
    ),
    GateReaction.fix || GateReaction.redo => (
      fg: AppColors.text,
      border: AppColors.borderHover,
      fill: AppColors.background,
    ),
  };
}

/// One rung as a chip: `corrigir 2`, `escalar`.
class ReactionChip extends StatelessWidget {
  const ReactionChip({
    super.key,
    required this.reaction,
    this.label,
    this.invalid = false,
    this.dim = false,
  });

  final GateReaction reaction;

  /// Text of the chip (default: the reaction word).
  final String? label;
  final bool invalid;

  /// Disabled look ("+ seguir" where it does not apply).
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final c = reactionColors(reaction, invalid: invalid);
    final dashed = reaction == GateReaction.proceed && !invalid;
    final text = Text(
      label ?? reaction.key,
      style: TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 12,
        color: dim ? AppColors.textMuted : c.fg,
      ),
    );
    final pad = const EdgeInsets.symmetric(horizontal: 9, vertical: 3);
    if (dashed) {
      return Opacity(
        opacity: dim ? 0.45 : 1,
        child: CustomPaint(
          painter: _DashedPill(color: c.border),
          child: Container(
            padding: pad,
            decoration: BoxDecoration(
              color: c.fill,
              borderRadius: BorderRadius.circular(999),
            ),
            child: text,
          ),
        ),
      );
    }
    return Opacity(
      opacity: dim ? 0.45 : 1,
      child: Container(
        padding: pad,
        decoration: BoxDecoration(
          color: c.fill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.border),
        ),
        child: text,
      ),
    );
  }
}

class _DashedPill extends CustomPainter {
  _DashedPill({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()..addRRect(rrect.deflate(0.5));
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, d + 3), paint);
        d += 6;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedPill old) => old.color != color;
}

/// A ladder as chips joined by "›".
class LadderChips extends StatelessWidget {
  const LadderChips({super.key, required this.ladder, this.invalidAt});

  final List<GateRung> ladder;

  /// Index of the invalid rung (red), if any.
  final int? invalidAt;

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 4,
    runSpacing: 4,
    children: [
      for (final (i, r) in ladder.indexed) ...[
        if (i > 0)
          const Text(
            '›',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        ReactionChip(
          reaction: r.reaction,
          label: r.text,
          invalid: i == invalidAt,
        ),
      ],
    ],
  );
}

String presetLabel(GatePreset p) => switch (p) {
  GatePreset.cautious => 'Cuidadoso',
  GatePreset.standard => 'Padrão',
  GatePreset.autonomous => 'Autônomo',
  GatePreset.custom => 'Personalizado',
};

String _thousands(int n) => n >= 1000 ? '${(n / 1000).round()} mil' : '$n';

/// "até 400 mil tokens por etapa · para com a janela de 5 h em 90%"
/// (SPEC-119 R15).
String gatePolicyLimits(VerificationConfig v) => [
  v.stepTokenCap > 0
      ? 'até ${_thousands(v.stepTokenCap)} tokens por etapa'
      : 'sem teto de tokens por etapa',
  v.quotaMax > 0
      ? 'para com a janela de 5 h em ${v.quotaMax}%'
      : 'não olha a cota',
].join(' · ');

/// "Se a verificação falhar: Autônomo · até 400 mil tokens por etapa · para
/// com a janela de 5 h em 90%" (SPEC-119 R15).
String gatePolicyLine(VerificationConfig v) =>
    'Se a verificação falhar: ${presetLabel(v.preset)} · ${gatePolicyLimits(v)}';

/// The policy line of the "Executar tudo" preview (SPEC-064) and of the
/// Automático dialog (SPEC-035), with the ladders of tests and lint/build
/// and "ajustar" (SPEC-119 R15).
class GatePolicySummary extends StatelessWidget {
  const GatePolicySummary({
    super.key,
    required this.config,
    required this.onAdjust,
    this.compact = false,
  });

  final ProjectConfig config;
  final VoidCallback onAdjust;

  /// Without the ladders (only the line), for tight places.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final v = config.gate;
    final tests = v.ladderFor(GateKeys.tests);
    final lint = v.ladderFor(GateKeys.lint);
    final build = v.ladderFor(GateKeys.build);
    final sameLintBuild = _sameList(lint, build);
    Widget ladderRow(String label, List<GateRung> l) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3, right: 6),
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(child: LadderChips(ladder: l)),
        ],
      ),
    );
    return Container(
      key: const ValueKey('gate-policy-summary'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.amber.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.amber.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.shield_outlined,
                size: 14,
                color: AppColors.amber,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Se a verificação falhar: ${presetLabel(v.preset)}',
                  key: const ValueKey('gate-policy-summary-title'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('gate-policy-adjust'),
                onTap: onAdjust,
                child: const Text(
                  'ajustar',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.amber,
                    decoration: TextDecoration.underline,
                    decorationColor: AppColors.amber,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${gatePolicyLimits(v)} · uma spec que parar espera você, '
            'as outras seguem',
            key: const ValueKey('gate-policy-summary-limits'),
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
          if (!compact) ...[
            if (config.testCommand != null) ladderRow('testes', tests),
            if (config.lintCommand != null || config.buildCommand != null)
              if (sameLintBuild ||
                  config.lintCommand == null ||
                  config.buildCommand == null)
                ladderRow(
                  [
                    if (config.lintCommand != null) 'lint',
                    if (config.buildCommand != null) 'build',
                  ].join(', '),
                  config.lintCommand != null ? lint : build,
                )
              else ...[
                ladderRow('lint', lint),
                ladderRow('build', build),
              ],
          ],
        ],
      ),
    );
  }
}

bool _sameList(List<GateRung> a, List<GateRung> b) =>
    a.length == b.length &&
    [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);

/// One row of the table: the label, the command and the keys it edits
/// (`commit · árvore` edits both).
typedef _Row = ({String label, String? sub, List<String> keys});

/// "Quando a verificação falha" of Projeto › Configuração (SPEC-119 R14):
/// presets, a ladder per check the project has, the cap and the quota.
class GatePolicySection extends StatefulWidget {
  const GatePolicySection({
    super.key,
    required this.value,
    required this.onChanged,
    this.testCommand,
    this.lintCommand,
    this.buildCommand,
  });

  /// The verification as edited (policy, cap, quota; attempts for the
  /// default ladder).
  final VerificationConfig value;
  final ValueChanged<VerificationConfig> onChanged;

  /// Commands of the form: `testes`, `lint` and `build` only show with one.
  final String? testCommand;
  final String? lintCommand;
  final String? buildCommand;

  @override
  State<GatePolicySection> createState() => _GatePolicySectionState();
}

class _GatePolicySectionState extends State<GatePolicySection> {
  late final _cap = TextEditingController(text: '${widget.value.stepTokenCap}');
  late final _quota = TextEditingController(text: '${widget.value.quotaMax}');

  @override
  void dispose() {
    _cap.dispose();
    _quota.dispose();
    super.dispose();
  }

  VerificationConfig get v => widget.value;

  List<_Row> get _rows => [
    if (widget.testCommand != null)
      (label: 'testes', sub: widget.testCommand, keys: [GateKeys.tests]),
    if (widget.lintCommand != null)
      (label: 'lint', sub: widget.lintCommand, keys: [GateKeys.lint]),
    if (widget.buildCommand != null)
      (label: 'build', sub: widget.buildCommand, keys: [GateKeys.build]),
    if (widget.testCommand != null && v.countTests)
      (label: 'contagem', sub: null, keys: [GateKeys.count]),
    (label: 'verificar', sub: 'dos critérios', keys: [GateKeys.verify]),
    (
      label: 'commit · árvore',
      sub: null,
      keys: [GateKeys.commit, GateKeys.tree],
    ),
    (label: 'conflito', sub: 'resolução', keys: [GateKeys.conflict]),
    if (v.onFailure.ladders.containsKey(GateKeys.fallback) ||
        v.onFailure.errors.containsKey(GateKeys.fallback))
      (label: 'padrao', sub: 'as demais', keys: [GateKeys.fallback]),
  ];

  void _setPreset(GatePreset p) {
    if (p == GatePreset.custom) return;
    widget.onChanged(v.copyWith(onFailure: GatePolicy.ofPreset(p)));
  }

  void _setLadder(List<String> keys, List<GateRung> ladder) {
    final p = v.onFailure;
    final ladders = {...p.ladders};
    final errors = {...p.errors};
    final warnings = {...p.warnings};
    for (final k in keys) {
      ladders[k] = List.unmodifiable(ladder);
      errors.remove(k);
      warnings.remove(k);
    }
    widget.onChanged(
      v.copyWith(
        onFailure: GatePolicy(
          ladders: Map.unmodifiable(ladders),
          errors: Map.unmodifiable(errors),
          warnings: Map.unmodifiable(warnings),
        ),
      ),
    );
  }

  Future<void> _edit(_Row row) async {
    final key = row.keys.first;
    final result = await showGateLadderEditor(
      context,
      checkKey: key,
      label: row.label,
      initial: v.ladderFor(key),
    );
    if (result != null && mounted) _setLadder(row.keys, result);
  }

  void _limitsChanged() {
    final cap = int.tryParse(_cap.text.trim());
    final quota = int.tryParse(_quota.text.trim());
    widget.onChanged(
      v.copyWith(
        stepTokenCap: cap != null && cap >= 0 ? cap : null,
        quotaMax: quota != null && quota >= 0 && quota <= 100 ? quota : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preset = v.preset;
    final policy = v.onFailure;
    return Column(
      key: const ValueKey('gate-policy-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 2),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              const Text(
                'Quando a verificação falha',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              Text(
                'verificacao.quando-falhar',
                style: TextStyle(
                  fontSize: 11,
                  fontFamily: AppFonts.mono,
                  color: AppColors.textSecondary.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
        const Text(
          'Cada verificação tem uma escada: a cada nova falha, o próximo '
          'degrau.',
          style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 8),
        SegmentedButton<GatePreset>(
          key: const ValueKey('gate-policy-preset'),
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: [
            for (final p in [
              GatePreset.cautious,
              GatePreset.standard,
              GatePreset.autonomous,
              if (preset == GatePreset.custom) GatePreset.custom,
            ])
              ButtonSegment(
                value: p,
                label: Text(
                  presetLabel(p),
                  key: ValueKey('gate-preset-${p.name}'),
                ),
              ),
          ],
          selected: {preset},
          onSelectionChanged: (s) => _setPreset(s.first),
        ),
        const SizedBox(height: 4),
        Text(
          switch (preset) {
            GatePreset.cautious => 'Só roda o teste de novo e para.',
            GatePreset.standard => 'O comportamento de hoje.',
            GatePreset.autonomous =>
              'Resolve sozinho o que der, dentro do teto.',
            GatePreset.custom =>
              'Mudou uma linha: o preset virou '
                  'Personalizado.',
          },
          key: const ValueKey('gate-policy-preset-hint'),
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              for (final (i, row) in _rows.indexed)
                _row(row, policy, first: i == 0),
            ],
          ),
        ),
        for (final MapEntry(:key, :value) in policy.errors.entries)
          _note(
            ValueKey('gate-policy-error-$key'),
            AppColors.red,
            '$key: $value. Enquanto estiver assim, a linha usa o padrão.',
          ),
        for (final MapEntry(:key, :value) in policy.warnings.entries)
          _note(
            ValueKey('gate-policy-warning-$key'),
            AppColors.amber,
            '$key: $value.',
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _limit(
              const ValueKey('gate-policy-cap'),
              'Teto por etapa',
              _cap,
              110,
              'tokens, só das tentativas',
            ),
            _limit(
              const ValueKey('gate-policy-quota'),
              'Parar com a janela de 5 h em',
              _quota,
              60,
              '% · 0 = não olhar',
            ),
          ],
        ),
        const SizedBox(height: 10),
        _info(
          const ValueKey('gate-policy-same-failure'),
          'Mais de 1 falha igual seguida pula os "corrigir" que restam e vai '
          'para o próximo degrau. Igual = mesma verificação e mesmas '
          'últimas 40 linhas da saída.',
        ),
        const SizedBox(height: 6),
        _info(
          const ValueKey('gate-policy-manual'),
          'No Manual só valem rerodar e corrigir; depois a etapa para e '
          'espera você. Refazer, escalar e seguir só agem no Automático '
          'e no Executar tudo.',
        ),
      ],
    );
  }

  Widget _row(_Row row, GatePolicy policy, {required bool first}) {
    final key = row.keys.first;
    final error = policy.errors[key];
    return Container(
      key: ValueKey('gate-policy-row-$key'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        border: first
            ? null
            : const Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 130,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.label,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (row.sub != null)
                  Text(
                    row.sub!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textSecondary,
                      fontFamily:
                          row.keys.first == GateKeys.verify ||
                              row.keys.first == GateKeys.conflict ||
                              row.keys.first == GateKeys.fallback
                          ? null
                          : AppFonts.mono,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: LadderChips(
              key: ValueKey('gate-policy-ladder-$key'),
              ladder: v.ladderFor(key),
            ),
          ),
          if (error != null)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Icon(Icons.error_outline, size: 15, color: AppColors.red),
            ),
          SmallButton(
            key: ValueKey('gate-policy-edit-$key'),
            label: 'Editar',
            height: 26,
            onTap: () => _edit(row),
          ),
        ],
      ),
    );
  }

  Widget _note(Key key, Color color, String text) => Container(
    key: key,
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: color.withValues(alpha: 0.45)),
    ),
    child: Text(text, style: TextStyle(fontSize: 12, color: color)),
  );

  Widget _info(Key key, String text) => Container(
    key: key,
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    decoration: BoxDecoration(
      color: AppColors.surfaceRaised,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.border),
    ),
    child: Text(
      text,
      style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
    ),
  );

  Widget _limit(
    Key key,
    String caption,
    TextEditingController c,
    double width,
    String suffix,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        caption,
        style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 2),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: width,
            child: TextField(
              key: key,
              controller: c,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: const TextStyle(fontSize: 13, fontFamily: AppFonts.mono),
              decoration: const InputDecoration(isDense: true),
              onChanged: (_) => _limitsChanged(),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            suffix,
            style: const TextStyle(
              fontSize: 11,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    ],
  );
}

/// The reactions a ladder of [key] may add (R2, R6, D5).
bool reactionAllowed(String key, GateReaction r) =>
    GatePolicy.validate(key, [GateRung(r)]) == null;

/// Side panel that edits the ladder of one check (SPEC-119 canvas 2).
/// Returns the new ladder, or null when cancelled.
Future<List<GateRung>?> showGateLadderEditor(
  BuildContext context, {
  required String checkKey,
  required String label,
  required List<GateRung> initial,
}) => showGeneralDialog<List<GateRung>>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Fechar',
  barrierColor: const Color(0x66000000),
  transitionDuration: const Duration(milliseconds: 160),
  pageBuilder: (_, _, _) => Align(
    alignment: Alignment.centerRight,
    child: GateLadderEditor(checkKey: checkKey, label: label, initial: initial),
  ),
  transitionBuilder: (_, anim, _, child) => SlideTransition(
    position: Tween(
      begin: const Offset(0.15, 0),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
    child: FadeTransition(opacity: anim, child: child),
  ),
);

class GateLadderEditor extends StatefulWidget {
  const GateLadderEditor({
    super.key,
    required this.checkKey,
    required this.label,
    required this.initial,
  });

  final String checkKey;
  final String label;
  final List<GateRung> initial;

  @override
  State<GateLadderEditor> createState() => _GateLadderEditorState();
}

class _GateLadderEditorState extends State<GateLadderEditor> {
  late final List<GateRung> _rungs = [
    for (final r in widget.initial)
      // `corrigir 0` of `tentativas: 0` is edited as 1.
      GateRung(r.reaction, r.times < 1 ? 1 : r.times),
  ];

  String get key => widget.checkKey;

  /// Index of the first rung that is not valid here, and why.
  (int, String)? get _invalid {
    for (final (i, r) in _rungs.indexed) {
      final why = GatePolicy.validate(key, [r]);
      if (why != null) return (i, why);
    }
    return null;
  }

  bool get _endless => !_rungs.any((r) => r.reaction.terminal);

  String get _yaml {
    final list = [..._rungs.map((r) => r.text), if (_endless) 'parar'];
    return 'verificacao:\n  quando-falhar:\n    $key: [${list.join(', ')}]';
  }

  void _add(GateReaction r) => setState(() => _rungs.add(GateRung(r)));

  void _save() {
    final rungs = [..._rungs];
    if (_endless) rungs.add(const GateRung(GateReaction.stop));
    final end = rungs.indexWhere((r) => r.reaction.terminal);
    Navigator.of(context).pop(rungs.sublist(0, end + 1));
  }

  @override
  Widget build(BuildContext context) {
    final invalid = _invalid;
    return Material(
      color: AppColors.panelSolid,
      child: Container(
        key: const ValueKey('gate-ladder-editor'),
        width: 380,
        height: double.infinity,
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: AppColors.borderHover)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'ESCADA DE ${widget.label.toUpperCase()}',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                SmallButton(
                  key: const ValueKey('gate-ladder-close'),
                  label: 'Fechar',
                  height: 26,
                  onTap: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: ListView(
                children: [
                  for (final (i, r) in _rungs.indexed) _rung(i, r, invalid),
                  if (_rungs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'Sem degraus: a etapa para na primeira falha.',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  if (_endless && _rungs.isNotEmpty)
                    const Padding(
                      key: ValueKey('gate-ladder-endless'),
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'A escada não termina em "parar" nem em "seguir": '
                        'o app acrescenta "parar" no fim.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.amber,
                        ),
                      ),
                    ),
                  const SizedBox(height: 14),
                  const Text(
                    'ADICIONAR DEGRAU',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final r in GateReaction.values)
                        _addButton(r, reactionAllowed(key, r)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceRaised,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: const Text(
                      'rerodar roda só o comando, sem o agente: 0 tokens. '
                      'corrigir manda a falha à mesma sessão. refazer volta '
                      'ao início da etapa numa sessão nova, com o mesmo '
                      'modelo. escalar sobe de modelo.',
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'NO CONFIG.YML',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      _yaml,
                      key: const ValueKey('gate-ladder-yaml'),
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                SmallButton(
                  key: const ValueKey('gate-ladder-cancel'),
                  label: 'Cancelar',
                  height: 32,
                  onTap: () => Navigator.of(context).pop(),
                ),
                const Spacer(),
                AmberButton(
                  key: const ValueKey('gate-ladder-save'),
                  label: 'Gravar',
                  height: 32,
                  // Blocked while a rung is not valid here (canvas 2).
                  onTap: invalid == null ? _save : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _rung(int i, GateRung r, (int, String)? invalid) {
    final bad = invalid != null && invalid.$1 == i;
    return Padding(
      key: ValueKey('gate-ladder-rung-$i'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: Text(
              '${i + 1}',
              style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ReactionChip(reaction: r.reaction, invalid: bad),
                if (r.reaction.counted && !bad)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'vezes',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      DropdownButton<int>(
                        key: ValueKey('gate-ladder-times-$i'),
                        value: r.times,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        dropdownColor: AppColors.panelSolid,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontFamily: AppFonts.mono,
                          color: AppColors.text,
                        ),
                        items: [
                          for (var n = 1; n <= 5; n++)
                            DropdownMenuItem(value: n, child: Text('$n')),
                        ],
                        onChanged: (n) => setState(
                          () => _rungs[i] = GateRung(r.reaction, n ?? r.times),
                        ),
                      ),
                    ],
                  ),
                if (bad)
                  Text(
                    invalid.$2,
                    key: ValueKey('gate-ladder-invalid-$i'),
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.red,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          SmallButton(
            key: ValueKey('gate-ladder-remove-$i'),
            label: 'Remover',
            height: 24,
            onTap: () => setState(() => _rungs.removeAt(i)),
          ),
        ],
      ),
    );
  }

  Widget _addButton(GateReaction r, bool allowed) {
    final chip = ReactionChip(reaction: r, label: '+ ${r.key}', dim: !allowed);
    return Tooltip(
      message: allowed ? '' : GatePolicy.validate(key, [GateRung(r)]) ?? '',
      child: InkWell(
        key: ValueKey('gate-ladder-add-${r.key}'),
        borderRadius: BorderRadius.circular(999),
        onTap: allowed ? () => _add(r) : null,
        child: chip,
      ),
    );
  }
}
