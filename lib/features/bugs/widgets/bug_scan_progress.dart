// SPEC-117 T3 · Screen 2: a scan in progress (R9).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart';
import '../bug_contract.dart';
import 'bug_screen_providers.dart';
import 'bug_style.dart';

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

/// The main column of a running scan: header, stages, suspicions.
class BugScanProgressView extends ConsumerStatefulWidget {
  const BugScanProgressView({
    super.key,
    required this.scanId,
    required this.onFinished,
  });

  final int scanId;

  /// The scan finished (done, stopped, capped, failed).
  final VoidCallback onFinished;

  @override
  ConsumerState<BugScanProgressView> createState() =>
      _BugScanProgressViewState();
}

class _BugScanProgressViewState extends ConsumerState<BugScanProgressView> {
  var _finished = false;
  var _stopping = false;

  void _finish() {
    if (_finished) return;
    _finished = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFinished();
    });
  }

  Future<void> _stop() async {
    setState(() => _stopping = true);
    await runBugAction(
      context,
      () => ref.read(bugScanApiProvider).stop(widget.scanId),
      failure: 'Não deu para parar',
    );
    if (mounted) setState(() => _stopping = false);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(bugProgressProvider(widget.scanId), (_, next) {
      if (next.value?.state.finished ?? false) _finish();
    });
    ref.listen(bugScanProvider(widget.scanId), (_, next) {
      if (next.value?.state.finished ?? false) _finish();
    });
    final progress = ref.watch(bugProgressProvider(widget.scanId)).value;
    final scan = ref.watch(bugScanProvider(widget.scanId)).value;
    final request = scan?.request;
    final suspicions = progress?.suspicions ?? const <BugSuspicion>[];

    return Column(
      key: const ValueKey('bug-scan-progress'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.bug_report_outlined,
              size: 18,
              color: AppColors.amber,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: 'Procurando bugs '),
                    if (request != null)
                      ..._scopeSpans(request.scope)
                    else
                      const TextSpan(text: '…'),
                  ],
                ),
                key: const ValueKey('bug-progress-title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (request != null) ...[
              const SizedBox(width: 8),
              BugTag(request.depth.label.toLowerCase()),
            ],
            const Spacer(),
            SmallButton(
              key: const ValueKey('bug-scan-stop'),
              label: _stopping ? 'Parando…' : 'Parar',
              height: 32,
              onTap: _stopping ? null : _stop,
            ),
          ],
        ),
        const SizedBox(height: 14),
        BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        key: const ValueKey('bug-progress-bar'),
                        value: progress?.fraction,
                        minHeight: 5,
                        color: AppColors.teal,
                        backgroundColor: AppColors.border,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${((progress?.fraction ?? 0) * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (progress?.remaining case final r?) ...[
                    const SizedBox(width: 6),
                    Text('~${bugDuration(r)} restantes', style: _muted),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              ..._stages(progress, request, suspicions),
            ],
          ),
        ),
        const SizedBox(height: 16),
        BugLabel('Suspeitas até agora · ${suspicions.length}'),
        const SizedBox(height: 8),
        if (suspicions.isEmpty)
          const BugBox(
            child: Text(
              'Nenhuma suspeita ainda. Elas aparecem aqui assim que o agente '
              'acha algo.',
              style: _muted,
            ),
          )
        else
          BugBox(
            padding: EdgeInsets.zero,
            child: Column(
              key: const ValueKey('bug-suspicions'),
              children: [
                for (final (i, s) in suspicions.indexed)
                  _SuspicionRow(
                    index: i,
                    suspicion: s,
                    last: i == suspicions.length - 1,
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        const Text(
          'Uma suspeita só vira achado depois da conferência. A riscada foi '
          'derrubada: o conferente achou um motivo para não ser bug.',
          style: _muted,
        ),
      ],
    );
  }

  List<InlineSpan> _scopeSpans(BugScope scope) => switch (scope.kind) {
    BugScopeKind.folder => [
      const TextSpan(text: 'em '),
      TextSpan(
        text: scope.value,
        style: const TextStyle(fontFamily: AppFonts.mono),
      ),
    ],
    BugScopeKind.repository => [const TextSpan(text: 'no repositório inteiro')],
    BugScopeKind.since => [
      const TextSpan(text: 'nas mudanças desde '),
      TextSpan(
        text: scope.value,
        style: const TextStyle(fontFamily: AppFonts.mono),
      ),
    ],
    BugScopeKind.spec => [TextSpan(text: 'nos arquivos da ${scope.value}')],
  };

  List<Widget> _stages(
    BugScanProgress? p,
    BugScanRequest? request,
    List<BugSuspicion> suspicions,
  ) {
    final stage = p?.stage ?? BugScanStage.map;
    final depth = request?.depth ?? BugScanDepth.standard;
    final prove = request?.prove ?? true;
    _StageState stateOf(BugScanStage s) {
      if (s == BugScanStage.verify && !depth.verifies) return _StageState.skip;
      if (s == BugScanStage.prove && !prove) return _StageState.skip;
      if (s.index < stage.index) return _StageState.done;
      if (s == stage) return _StageState.running;
      return _StageState.waiting;
    }

    final focuses = request?.focuses ?? const <BugFocus>[];
    var current = p?.focus == null ? -1 : focuses.indexOf(p!.focus!);
    if (current < 0) current = p?.focusIndex ?? 0;
    final count = p?.focusCount == null || p!.focusCount == 0
        ? focuses.length
        : p.focusCount;
    final hunt = stateOf(BugScanStage.hunt);

    String? rightOf(BugScanStage s) => switch ((s, stateOf(s))) {
      (_, _StageState.skip) when s == BugScanStage.verify =>
        'a rápida não confere',
      (_, _StageState.skip) => 'desligado',
      (BugScanStage.hunt, _StageState.running)
          when depth != BugScanDepth.quick && count > 0 =>
        'foco ${current + 1} de $count',
      (BugScanStage.verify, _StageState.waiting) =>
        'começa quando a caça termina',
      (BugScanStage.prove, _StageState.waiting) =>
        'só os altos e críticos que restarem',
      (BugScanStage.verify, _StageState.running) =>
        '${suspicions.where((s) => s.refuted).length} derrubadas',
      _ => null,
    };

    int found(BugFocus f) => suspicions.where((s) => s.focus == f).length;
    String n(int k) => '$k ${k == 1 ? 'suspeita' : 'suspeitas'}';

    return [
      for (final s in BugScanStage.values) ...[
        _StageRow(
          key: ValueKey('bug-stage-${s.name}'),
          state: stateOf(s),
          label:
              s == BugScanStage.hunt &&
                  hunt == _StageState.running &&
                  p?.focus != null &&
                  depth != BugScanDepth.quick
              ? '${s.label} · ${p!.focus!.label}'
              : s.label,
          right: rightOf(s),
        ),
        if (s == BugScanStage.hunt &&
            hunt == _StageState.running &&
            focuses.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 0, 6),
            child: depth == BugScanDepth.quick
                ? const Text(
                    'todos os focos num passe só',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  )
                : Column(
                    key: const ValueKey('bug-stage-focuses'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (i, f) in focuses.indexed)
                        if (i < current)
                          _focusLine(
                            '✓ ${f.label} · ${n(found(f))}',
                            AppColors.textSecondary,
                          )
                        else if (i == current)
                          _focusLine(
                            '● ${f.label} · ${_reading(p)}',
                            AppColors.amber,
                          ),
                      if (current + 1 < focuses.length)
                        _focusLine(
                          focuses
                              .skip(current + 1)
                              .map((f) => f.label)
                              .join(' · '),
                          AppColors.textMuted,
                        ),
                    ],
                  ),
          ),
      ],
    ];
  }

  String _reading(BugScanProgress? p) {
    for (final a in (p?.activity ?? const <String>[]).reversed) {
      final parts = a.trim().split(RegExp(r'\s+'));
      if (parts.length >= 2 && parts.first == 'Read') {
        return 'lendo ${parts[1].split('/').last}…';
      }
    }
    return 'caçando…';
  }

  Widget _focusLine(String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 11.5, color: color),
    ),
  );
}

enum _StageState { done, running, waiting, skip }

class _StageRow extends StatelessWidget {
  const _StageRow({
    super.key,
    required this.state,
    required this.label,
    this.right,
  });

  final _StageState state;
  final String label;
  final String? right;

  @override
  Widget build(BuildContext context) {
    final icon = switch (state) {
      _StageState.done => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: ReviewColors.acceptBg,
          border: Border.all(color: ReviewColors.acceptBorder),
        ),
        child: const Icon(Icons.check, size: 11, color: AppColors.teal),
      ),
      _StageState.running => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: AppColors.amber,
        ),
      ),
      _ => Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.borderHover),
        ),
      ),
    };
    return Semantics(
      label:
          '$label, ${switch (state) {
            _StageState.done => 'feito',
            _StageState.running => 'em andamento',
            _StageState.waiting => 'a seguir',
            _StageState.skip => 'não roda',
          }}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            icon,
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  color: state == _StageState.skip
                      ? AppColors.textMuted
                      : AppColors.text,
                ),
              ),
            ),
            if (right != null)
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    right!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SuspicionRow extends StatelessWidget {
  const _SuspicionRow({
    required this.index,
    required this.suspicion,
    required this.last,
  });

  final int index;
  final BugSuspicion suspicion;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final s = suspicion;
    final refuted = s.refuted;
    final (chip, fg, bg, border) = refuted
        ? (
            'derrubada',
            AppColors.textMuted,
            Colors.transparent,
            AppColors.borderHover,
          )
        : s.verified
        ? (
            'conferida',
            AppColors.teal,
            ReviewColors.acceptBg,
            ReviewColors.acceptBorder,
          )
        : (
            'a conferir',
            AppColors.amber,
            AppColors.amberTint,
            SessionColors.approvalBorder,
          );
    final strike = refuted ? TextDecoration.lineThrough : null;
    final dim = refuted ? AppColors.textMuted : AppColors.text;
    return Container(
      key: ValueKey('bug-suspicion-$index${refuted ? '-refuted' : ''}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: Color(0xFF1E232C))),
      ),
      child: Row(
        children: [
          Container(
            width: 96,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: border),
            ),
            child: Text(chip, style: TextStyle(fontSize: 11, color: fg)),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 5,
            child: Tooltip(
              message: refuted ? 'Derrubada: ${s.refutedBecause}' : '',
              child: Text(
                s.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: dim,
                  decoration: strike,
                  decorationColor: AppColors.textMuted,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Text(
              '${s.file.split('/').last}:${s.line}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: bugMono.copyWith(
                color: refuted ? AppColors.textMuted : AppColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Text(
              bugFocusShort(s.focus),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: refuted ? AppColors.textMuted : AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The side panel of a running scan: what the agent does now (R9).
class BugProgressSide extends ConsumerWidget {
  const BugProgressSide({super.key, required this.scanId});

  final int scanId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(bugProgressProvider(scanId)).value;
    final scan = ref.watch(bugScanProvider(scanId)).value;
    final activity = p?.activity ?? const <String>[];
    final model = scan?.model;
    return Column(
      key: const ValueKey('bug-progress-side'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const BugLabel('O agente agora'),
        const SizedBox(height: 10),
        Container(
          constraints: const BoxConstraints(minHeight: 160),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: activity.isEmpty
              ? const Text('Começando…', style: _muted)
              : Column(
                  key: const ValueKey('bug-activity'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [for (final a in activity) _activityLine(a)],
                ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            const Text(
              'somente leitura',
              style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                textAlign: TextAlign.end,
                [bugTokens(p?.tokens ?? scan?.tokens ?? 0), ?model].join(' · '),
                key: const ValueKey('bug-progress-tokens'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: bugMono.copyWith(color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          key: const ValueKey('bug-progress-leave'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ReviewColors.acceptBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: ReviewColors.acceptBorder),
          ),
          child: const Text(
            'Pode sair da tela. A varredura segue e o sino avisa quando '
            'terminar.',
            style: TextStyle(fontSize: 12, color: Color(0xFFBFEFE3)),
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          '"Parar" guarda as suspeitas já conferidas; as outras ficam '
          'marcadas como não conferidas.',
          style: _muted,
        ),
      ],
    );
  }

  Widget _activityLine(String a) {
    final t = a.trimLeft();
    final i = t.indexOf(' ');
    final (verb, rest) = i < 0
        ? (t, '')
        : (t.substring(0, i), t.substring(i + 1));
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$verb  ',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.text,
              ),
            ),
            TextSpan(text: rest),
          ],
        ),
        style: bugMono.copyWith(color: const Color(0xFFC9CED8)),
      ),
    );
  }
}
