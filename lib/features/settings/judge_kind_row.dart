// SPEC-124 R3, R12, R13, D5, D7, D10 · A linha "Juiz da comparação" de
// Configurações › Provedores: quem julga (provedor, modelo e esforço, e
// quem julga em cada par de lados), "Pedir parecer sozinho", o teto por
// parecer e a Leitura dupla. As opções ficam salvas por workspace.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/run_prefs.dart';
import '../../core/providers/provider_preferences.dart';
import '../../core/providers/structured_run.dart';
import '../../data/providers.dart';
import '../../ui/theme/tokens.dart';
import '../agents/widgets/agent_style.dart';
import '../cost/cost_format.dart' show formatTokenWords;
import '../judge/judge_material.dart'
    show judgeMinCeilingTokens, judgeReserveTokens;
import '../judge/judge_provider.dart';
import '../judge/judge_service.dart';
import '../sessions/widgets/session_style.dart';

/// Labels of the effort choices, in the words of the canvas.
String judgeEffortLabel(String effort) => switch (effort) {
  'low' => 'baixo',
  'medium' => 'médio',
  'high' => 'alto',
  'xhigh' => 'muito alto',
  'max' => 'máximo',
  'minimal' => 'mínimo',
  'none' => 'nenhum',
  _ => 'padrão',
};

/// The "Quem julga" table (R13): who judges each pair of sides.
const judgePairRows = [
  ('Claude × Claude', 'o Codex, se disponível; senão, esta linha'),
  ('Codex × Codex', 'o Claude Code, se disponível; senão, esta linha'),
  (
    'Claude × Codex',
    'sem neutro: esta linha, às cegas, com o aviso de mesmo provedor',
  ),
];

const _autoLabels = {
  JudgeAuto.off: 'Desligado',
  JudgeAuto.board: 'Só no Comparar A/B',
  JudgeAuto.suggested: 'Sempre que sugerido',
};

/// The row "Juiz da comparação" inside "Provedor por tipo".
class JudgeKindRow extends ConsumerStatefulWidget {
  const JudgeKindRow({
    super.key,
    required this.flows,
    required this.codexOffered,
  });

  final ProviderFlows flows;
  final bool codexOffered;

  @override
  ConsumerState<JudgeKindRow> createState() => _JudgeKindRowState();
}

class _JudgeKindRowState extends ConsumerState<JudgeKindRow> {
  final _model = TextEditingController();
  final _ceiling = TextEditingController();
  final _modelFocus = FocusNode();
  final _ceilingFocus = FocusNode();
  String? _ceilingError;

  @override
  void initState() {
    super.initState();
    _modelFocus.addListener(() {
      if (!_modelFocus.hasFocus) _saveModel();
    });
    _ceilingFocus.addListener(() {
      if (!_ceilingFocus.hasFocus) _saveCeiling();
    });
  }

  @override
  void dispose() {
    _model.dispose();
    _ceiling.dispose();
    _modelFocus.dispose();
    _ceilingFocus.dispose();
    super.dispose();
  }

  int? get _ws => ref.read(activeWorkspaceProvider)?.id;

  String get _provider => providerForKind(
    ref.read(appSettingsProvider),
    ProviderKind.judge,
    workspaceId: _ws,
    flows: widget.flows,
  );

  String _modelKey(String provider) => isClaudeCode(provider)
      ? AppSettingKeys.runModel(RunKind.judge.name)
      : '$provider.model.${RunKind.judge.name}';

  String _effortKey(String provider) => isClaudeCode(provider)
      ? AppSettingKeys.runEffort(RunKind.judge.name)
      : '$provider.effort.${RunKind.judge.name}';

  Future<void> _saveModel() async {
    final notifier = ref.read(appSettingsProvider.notifier);
    final v = _model.text.trim();
    final key = _modelKey(_provider);
    if (v.isEmpty) {
      await notifier.remove(key);
    } else {
      await notifier.set(key, v);
    }
  }

  Future<void> _saveCeiling() async {
    final tokens = parseJudgeCeiling(_ceiling.text);
    if (tokens == null) {
      setState(() => _ceilingError = 'Use um número de tokens, como 150 mil.');
      return;
    }
    // M2 do E2E: 18 mil stay for the answer and the reading of the code.
    if (tokens < judgeMinCeilingTokens) {
      setState(
        () => _ceilingError =
            'O teto precisa ser de pelo menos '
            '${formatTokenWords(judgeMinCeilingTokens)}: '
            '${formatTokenWords(judgeReserveTokens)} ficam para a resposta e '
            'a leitura do código.',
      );
      return;
    }
    setState(() => _ceilingError = null);
    await saveJudgeCeiling(ref.read(appSettingsProvider.notifier), _ws, tokens);
    _ceiling.text = formatTokenWords(tokens);
  }

  /// Keeps a field in step with the saved value while it is not edited.
  static void _sync(TextEditingController c, FocusNode f, String value) {
    if (!f.hasFocus && c.text != value) c.text = value;
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appSettingsProvider);
    final notifier = ref.read(appSettingsProvider.notifier);
    final workspace = ref.watch(activeWorkspaceProvider);
    final ws = workspace?.id;
    final saved = providerKindChoice(s, ProviderKind.judge);
    final provider = providerForKind(
      s,
      ProviderKind.judge,
      workspaceId: ws,
      flows: widget.flows,
    );
    final prefs = RunPrefs(s);
    final model = providerModelFrom(prefs, s, provider, RunKind.judge);
    final effort = providerEffortFrom(prefs, s, provider, RunKind.judge);
    final options = JudgeOptions.of(s, ws);
    _sync(_model, _modelFocus, model);
    if (_ceilingError == null) {
      _sync(_ceiling, _ceilingFocus, formatTokenWords(options.ceilingTokens));
    }

    final choices = <(String?, String)>[
      (null, 'Seguir o rodapé'),
      ('claude', 'Claude Code'),
      if ((widget.codexOffered &&
              widget.flows.allows('codex', AppFlow.judge)) ||
          saved == 'codex')
        ('codex', 'Codex'),
    ];
    final efforts = isClaudeCode(provider)
        ? effortChoices
        : _codexEfforts(s, model, effort);

    final who = Column(
      key: const ValueKey('judge-who'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Caption('Quem julga'),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Segmented(
              children: [
                for (final (id, label) in choices)
                  (
                    ValueKey('kind-judge-${id ?? 'follow'}'),
                    label,
                    saved == id,
                    () => id == null
                        ? notifier.remove(ProviderKind.judge.settingKey)
                        : notifier.set(ProviderKind.judge.settingKey, id),
                  ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _Inline('Modelo'),
                SizedBox(
                  width: 150,
                  height: 32,
                  child: TextField(
                    key: const ValueKey('judge-model'),
                    controller: _model,
                    focusNode: _modelFocus,
                    style: const TextStyle(
                      fontFamily: AppFonts.mono,
                      fontSize: 12,
                      color: AppColors.text,
                    ),
                    decoration: agentFieldDecoration('inherit'),
                    onSubmitted: (_) => _saveModel(),
                  ),
                ),
                const SizedBox(width: 12),
                const _Inline('Esforço'),
                _EffortMenu(
                  value: effort,
                  choices: efforts,
                  onChanged: (v) => notifier.set(_effortKey(provider), v),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        const _PairTable(),
        const SizedBox(height: 8),
        Text(
          'Padrão: o provedor que não está nos lados. Agora: '
          '${providerDisplayName(provider)} · $model · '
          '${judgeEffortLabel(effort)}.',
          key: const ValueKey('kind-judge-model'),
          style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
      ],
    );

    final opts = Column(
      key: const ValueKey('judge-options'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(
                text: 'PEDIR PARECER SOZINHO',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                  color: AppColors.textSecondary,
                ),
              ),
              TextSpan(
                text: workspace == null
                    ? ' · todos os workspaces'
                    : ' · workspace ${workspace.name}',
                style: const TextStyle(color: AppColors.textMuted),
              ),
            ],
          ),
          key: const ValueKey('judge-auto-scope'),
          style: const TextStyle(fontSize: 11),
        ),
        const SizedBox(height: 6),
        _Segmented(
          children: [
            for (final a in JudgeAuto.values)
              (
                ValueKey('judge-auto-${a.key}'),
                _autoLabels[a]!,
                options.auto == a,
                () => saveJudgeAuto(notifier, ws, a),
              ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Padrão: desligado. Respeita o teto e nunca escolhe um lado; no '
          'Autopilot, a etapa fica parada até você escolher.',
          style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const _Caption('Teto por parecer'),
            SizedBox(
              width: 96,
              height: 32,
              child: Semantics(
                label: 'Teto por parecer, em tokens',
                child: TextField(
                  key: const ValueKey('judge-ceiling'),
                  controller: _ceiling,
                  focusNode: _ceilingFocus,
                  style: const TextStyle(fontSize: 12, color: AppColors.text),
                  decoration: agentFieldDecoration('150 mil'),
                  onSubmitted: (_) => _saveCeiling(),
                ),
              ),
            ),
            const Text(
              'tokens · acima dele, o parecer sai parcial',
              style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
            ),
          ],
        ),
        if (_ceilingError case final e?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              e,
              key: const ValueKey('judge-ceiling-error'),
              style: const TextStyle(fontSize: 11, color: AppColors.red),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            const _Caption('Leitura dupla'),
            const SizedBox(width: 6),
            SizedBox(
              height: 28,
              child: FittedBox(
                child: Switch(
                  key: const ValueKey('judge-double-read'),
                  value: options.doubleRead,
                  onChanged: (v) => saveJudgeDoubleRead(notifier, ws, v),
                ),
              ),
            ),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                'lê de novo com a ordem trocada; se discordar, empate · '
                'baixa. Gasta o dobro.',
                style: TextStyle(fontSize: 11, color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
      ],
    );

    return Container(
      key: const ValueKey('kind-row-judge'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background,
        border: Border.all(color: AppColors.borderHover),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                ProviderKind.judge.label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(width: 8),
              const _NewTag(),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Pedir parecer no Comparar do Prompt e no Comparar A/B do '
                  'Quadro. Somente leitura.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              SmallButton(
                key: const ValueKey('judge-reset'),
                label: 'Restaurar padrão',
                height: 28,
                onTap: () async {
                  setState(() => _ceilingError = null);
                  await resetJudgeRow(notifier, ws);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, c) => c.maxWidth >= 860
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: who),
                      const SizedBox(width: 16),
                      Expanded(child: opts),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [who, const SizedBox(height: 16), opts],
                  ),
          ),
        ],
      ),
    );
  }

  /// The Codex efforts of [model] from the cached `model/list`, else the
  /// usual ones.
  static List<String> _codexEfforts(
    Map<String, String> s,
    String model,
    String current,
  ) {
    final cache = codexModelsCache(s);
    final fromCache =
        cache?.byId(model)?.efforts ??
        <String>{for (final m in cache?.models ?? const []) ...m.efforts}
            .toList();
    final list = fromCache.isEmpty
        ? const ['low', 'medium', 'high', 'xhigh']
        : fromCache;
    return [
      'default',
      ...list,
      if (current != 'default' && !list.contains(current)) current,
    ];
  }
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: const TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.8,
      color: AppColors.textSecondary,
    ),
  );
}

class _Inline extends StatelessWidget {
  const _Inline(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: Text(
      text,
      style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
    ),
  );
}

class _NewTag extends StatelessWidget {
  const _NewTag();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
    decoration: BoxDecoration(
      border: Border.all(color: AppColors.lilac.withValues(alpha: 0.6)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: const Text(
      'novo',
      style: TextStyle(fontSize: 10.5, color: AppColors.lilac),
    ),
  );
}

/// Toggles side by side, as one segmented control.
class _Segmented extends StatelessWidget {
  const _Segmented({required this.children});

  final List<(Key, String, bool, VoidCallback)> children;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 4,
    runSpacing: 4,
    children: [
      for (final (key, label, on, onTap) in children)
        IntrinsicWidth(
          child: ToggleBox(
            key: key,
            on: on,
            height: 30,
            onTap: onTap,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: on ? AppColors.amber : AppColors.text,
              ),
            ),
          ),
        ),
    ],
  );
}

class _EffortMenu extends StatelessWidget {
  const _EffortMenu({
    required this.value,
    required this.choices,
    required this.onChanged,
  });

  final String value;
  final List<String> choices;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Esforço do juiz: ${judgeEffortLabel(value)}',
    button: true,
    child: PopupMenuButton<String>(
      key: const ValueKey('judge-effort'),
      tooltip: 'Esforço do juiz',
      initialValue: value,
      onSelected: onChanged,
      color: AppColors.panelSolid,
      itemBuilder: (_) => [
        for (final e in choices)
          PopupMenuItem(
            key: ValueKey('judge-effort-$e'),
            value: e,
            height: 32,
            child: Text(
              judgeEffortLabel(e),
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
          ),
      ],
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: AppColors.background,
          border: Border.all(color: AppColors.border),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              judgeEffortLabel(value),
              key: const ValueKey('judge-effort-value'),
              style: const TextStyle(fontSize: 12, color: AppColors.text),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.expand_more,
              size: 16,
              color: AppColors.textSecondary,
            ),
          ],
        ),
      ),
    ),
  );
}

/// "Quem julga" per pair of sides (R13), with the row the current choice
/// always runs (Claude × Codex) highlighted.
class _PairTable extends StatelessWidget {
  const _PairTable();

  /// Claude × Codex: the pair that always runs on this row (D6).
  static const _rowPair = 2;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('judge-pairs'),
    decoration: BoxDecoration(
      border: Border.all(color: AppColors.border),
      borderRadius: BorderRadius.circular(6),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, (pair, rule)) in judgePairRows.indexed)
          Container(
            decoration: BoxDecoration(
              color: i == _rowPair ? AppColors.amberTint : null,
              border: i == 0
                  ? null
                  : const Border(top: BorderSide(color: AppColors.border)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Semantics(
              label: '$pair: $rule',
              excludeSemantics: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 128,
                    child: Text(
                      pair,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      rule,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}
