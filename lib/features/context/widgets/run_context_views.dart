import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/git/git_service.dart';
import '../../../core/system/worktree_launcher.dart'
    show worktreeLauncherProvider;
import '../../../data/providers.dart';
import '../../../data/repos/run_contexts_repo.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../project/project_config.dart' show ProjectConfig;
import '../../sessions/session_manager.dart';
import '../run_context.dart';
import '../run_context_collector.dart';
import '../run_context_diff.dart';

/// The views of the record of the context of a run (SPEC-121 R10–R14).

/// Blue of "contexto mudou": none of the reaction colors (SPEC-119).
const runContextBlue = Color(0xFF7FA6F2);

const _mono = TextStyle(fontFamily: AppFonts.mono, fontSize: 11.5);

/// "contexto mudou" (R11) / "desde a última tentativa mudou" (R14).
class RunContextChangedBadge extends StatelessWidget {
  const RunContextChangedBadge({super.key, this.label = 'contexto mudou'});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: runContextBlue.withValues(alpha: 0.12),
      border: Border.all(color: runContextBlue.withValues(alpha: 0.6)),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      label,
      maxLines: 1,
      style: const TextStyle(fontSize: 10.5, color: runContextBlue),
    ),
  );
}

/// "carregado" (proof of the agent, full border) or "previsto"
/// (configuration, dashed look) (D2).
class RunContextEvidenceBadge extends StatelessWidget {
  const RunContextEvidenceBadge(this.evidence, {super.key});

  final RunContextEvidence evidence;

  @override
  Widget build(BuildContext context) {
    final loaded = evidence == RunContextEvidence.loaded;
    final color = loaded ? AppColors.teal : AppColors.textMuted;
    final label = Text(
      evidence.key,
      style: TextStyle(fontSize: 10, color: color),
    );
    if (loaded) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: AppColors.teal.withValues(alpha: 0.08),
          border: Border.all(color: AppColors.teal.withValues(alpha: 0.7)),
          borderRadius: BorderRadius.circular(4),
        ),
        child: label,
      );
    }
    return CustomPaint(
      painter: _DashedBorder(color.withValues(alpha: 0.8)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: label,
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  const _DashedBorder(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4)),
      );
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 5) {
        canvas.drawPath(m.extractPath(d, d + 2.5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
}

/// Metadata line of an item: "180 linhas · 7,1 KiB · commit 4e1d0b2".
String runContextItemMeta(RunContextItem i) {
  String size(int b) => b < 1024
      ? '$b B'
      : '${(b / 1024).toStringAsFixed(1).replaceAll('.', ',')} KiB';
  final parts = <String>[
    if (i.lines != null) '${i.lines} linhas',
    if (i.size != null) size(i.size!),
    if (i.attrs[RunContextAttrs.head] case final h?)
      'HEAD ${h.length > 7 ? h.substring(0, 7) : h}',
    if (i.attrs[RunContextAttrs.dirty] == 'sim') 'sujo',
    ?i.attrs[RunContextAttrs.origin],
    if (i.attrs[RunContextAttrs.enabled] == 'nao') 'desligada',
    ?i.attrs[RunContextAttrs.transport],
    if (i.attrs[RunContextAttrs.tools] case final t?) '$t ferramentas',
    ?i.attrs[RunContextAttrs.state],
    if (i.attrs[RunContextAttrs.cut] != null) 'cortado em 32 KiB',
  ];
  if (i.group == RunContextGroup.execution && i.summary != null) {
    return i.summary!;
  }
  if (parts.isEmpty && i.summary != null) return i.summary!;
  return parts.join(' · ');
}

/// "Contexto desta execução" (R10): the record by group, with the short
/// hash and loaded / planned of each item. [records] oldest first; a
/// resumed session has more than one and gets a selector.
class RunContextCard extends StatefulWidget {
  const RunContextCard({super.key, required this.records});

  final List<SavedRunContext> records;

  @override
  State<RunContextCard> createState() => _RunContextCardState();
}

class _RunContextCardState extends State<RunContextCard> {
  int? _chosen;

  @override
  Widget build(BuildContext context) {
    final records = widget.records;
    if (records.isEmpty) {
      return const Padding(
        key: ValueKey('run-context-empty'),
        padding: EdgeInsets.all(12),
        child: Text(
          'Esta execução não tem registro do contexto. Execuções anteriores '
          'à 0.31.0, ou que falharam antes de começar, não guardaram.',
          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
      );
    }
    final index = (_chosen ?? records.length - 1).clamp(0, records.length - 1);
    final saved = records[index];
    final ctx = saved.context;
    return Column(
      key: const ValueKey('run-context-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'CONTEXTO DESTA EXECUÇÃO',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                  color: AppColors.textMuted,
                ),
              ),
            ),
            Text(
              'registro ${saved.hash.length > 7 ? saved.hash.substring(0, 7) : saved.hash}',
              key: const ValueKey('run-context-hash'),
              style: _mono.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ),
        if (records.length > 1) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<int>(
              key: const ValueKey('run-context-selector'),
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: [
                for (var i = 0; i < records.length; i++)
                  ButtonSegment(
                    value: i,
                    label: Text(
                      '${i + 1} · ${runContextWhen(records[i].context.at)} · '
                      '${_modelOf(records[i].context) ?? '—'}',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
              ],
              selected: {index},
              onSelectionChanged: (s) => setState(() => _chosen = s.first),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final g in RunContextGroup.values)
                if (ctx.of(g) case final items when items.isNotEmpty) ...[
                  Container(
                    color: AppColors.surfaceRaisedSolid,
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                    child: Text(
                      '${g.label.toUpperCase()}'
                      '${items.length > 1 ? ' · ${items.length}' : ''}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  for (final i in items) _ItemRow(item: i),
                ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Carregado: o agente confirmou. Previsto: o que o app configurou. '
          'Só hashes e metadados; o texto antigo vem do git pelo blob.',
          style: TextStyle(fontSize: 11, color: AppColors.textMuted),
        ),
      ],
    );
  }
}

String? _modelOf(RunContext c) =>
    c.exec(RunExecKeys.effectiveModel) ?? c.exec(RunExecKeys.model);

/// "hoje 09:14" / "ontem 16:20" / "03/12 10:05".
String runContextWhen(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final t = at.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'hoje $hm';
  if (diff == 1) return 'ontem $hm';
  return '${two(t.day)}/${two(t.month)} $hm';
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item});

  final RunContextItem item;

  @override
  Widget build(BuildContext context) {
    final file = item.path != null;
    return Container(
      key: ValueKey('run-context-item-${item.group.key}-${item.key}'),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: file
                  ? _mono.copyWith(color: AppColors.text)
                  : const TextStyle(fontSize: 12, color: AppColors.text),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              runContextItemMeta(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
            ),
          ),
          if (item.shortHash case final h?) ...[
            const SizedBox(width: 6),
            Text(h, style: _mono.copyWith(color: AppColors.textSecondary)),
          ],
          const SizedBox(width: 6),
          RunContextEvidenceBadge(item.evidence),
        ],
      ),
    );
  }
}

/// The records of [sessionId], oldest first.
final sessionRunContextsProvider = StreamProvider.autoDispose
    .family<List<SavedRunContext>, String>(
      (ref, id) => ref.watch(runContextsRepoProvider).watchSession(id),
    );

/// [RunContextCard] of a session (Replay, painel Contexto).
class SessionRunContextCard extends ConsumerWidget {
  const SessionRunContextCard({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final records = ref.watch(sessionRunContextsProvider(sessionId));
    return switch (records) {
      AsyncData(:final value) => RunContextCard(records: value),
      AsyncError() => const RunContextCard(records: []),
      _ => const Padding(
        padding: EdgeInsets.all(12),
        child: Text(
          'Lendo o registro…',
          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
        ),
      ),
    };
  }
}

// ---- Comparar (R12) ----

/// One side of a comparison: the record and how it is called.
class RunContextSide {
  const RunContextSide({
    required this.context,
    required this.title,
    this.subtitle,
    this.hash,
    this.model,
    this.outcome,
  });

  final RunContext context;

  /// "Ontem 16:20 · tentativa 0".
  final String title;

  /// "opus · passou".
  final String? subtitle;

  /// The model of the run, as a chip ("opus"); null = the record's.
  final String? model;

  /// How the run ended ("passou", "reprovou", "igual"), colored.
  final String? outcome;

  /// Hash of the saved record (null = not saved: "agora").
  final String? hash;
}

/// The plain text of a diff ("Copiar resumo").
String runContextDiffText(
  RunContextSide before,
  RunContextSide after,
  RunContextDiff diff,
) {
  final b = StringBuffer()
    ..writeln('Antes: ${before.title}')
    ..writeln('Depois: ${after.title}');
  if (diff.isEmpty) {
    b.writeln('Nada mudou no contexto.');
  } else {
    for (final c in diff.changes) {
      b.writeln('- ${c.group.label}: ${c.text}');
    }
  }
  final same = diff.unchangedGroups;
  if (same.isNotEmpty) {
    b.writeln('Sem mudança: ${same.map((g) => g.label).join(', ')}');
  }
  return b.toString();
}

/// Opens "Comparar contexto" (R12): only what changed, by group, with the
/// before and after of each change.
Future<void> showRunContextCompare(
  BuildContext context, {
  required RunContextSide before,
  required RunContextSide after,
  String title = 'Comparar contexto',
  GitService? git,
  RunContextOpenFile? openFile,
}) => showAppDialog<void>(
  context: context,
  builder: (_) => RunContextCompareDialog(
    before: before,
    after: after,
    title: title,
    git: git,
    openFile: openFile,
  ),
);

/// Opens a file of a record (its path, relative to the checkout) in the
/// project's editor ("Abrir no editor" of Ver diff).
typedef RunContextOpenFile = Future<void> Function(String path);

class RunContextCompareDialog extends StatefulWidget {
  const RunContextCompareDialog({
    super.key,
    required this.before,
    required this.after,
    this.title = 'Comparar contexto',
    this.git,
    this.openFile,
  });

  final RunContextSide before;
  final RunContextSide after;
  final String title;

  /// For "Ver diff" (null = no button).
  final GitService? git;

  /// "Abrir no editor" of Ver diff (null = no button).
  final RunContextOpenFile? openFile;

  @override
  State<RunContextCompareDialog> createState() =>
      _RunContextCompareDialogState();
}

class _RunContextCompareDialogState extends State<RunContextCompareDialog> {
  bool _swapped = false;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final before = _swapped ? widget.after : widget.before;
    final after = _swapped ? widget.before : widget.after;
    final diff = diffRunContexts(before.context, after.context);
    final n = diff.changes.length;
    return AlertDialog(
      key: const ValueKey('run-context-compare'),
      backgroundColor: AppColors.panelSolid,
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
      title: Row(
        children: [
          Expanded(
            child: Text(widget.title, style: const TextStyle(fontSize: 16)),
          ),
          Text(
            n == 0
                ? 'nada mudou'
                : n == 1
                ? '1 diferença'
                : '$n diferenças',
            key: const ValueKey('run-context-compare-count'),
            style: const TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 860,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: _SideCard('ANTES', before)),
                  const SizedBox(width: 12),
                  Expanded(child: _SideCard('DEPOIS', after)),
                ],
              ),
              const SizedBox(height: 12),
              if (diff.isEmpty)
                const Padding(
                  key: ValueKey('run-context-compare-same'),
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'O contexto das duas execuções é igual.',
                    style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                )
              else
                _ChangesTable(
                  changes: diff.changes,
                  onDiff: widget.git == null
                      ? null
                      : (c) => showRunContextFileDiff(
                          context,
                          git: widget.git!,
                          change: c,
                          before: before,
                          after: after,
                          openFile: widget.openFile,
                        ),
                ),
              if (diff.unchangedGroups.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(
                              text: 'Sem mudança:  ',
                              style: TextStyle(color: AppColors.textMuted),
                            ),
                            TextSpan(
                              text: diff.unchangedGroups
                                  .map((g) => g.label)
                                  .join(' · '),
                            ),
                          ],
                        ),
                        key: const ValueKey('run-context-compare-unchanged'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('run-context-compare-all'),
                      onPressed: () => setState(() => _all = !_all),
                      child: Text(
                        _all ? 'Esconder iguais' : 'Mostrar tudo',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                if (_all)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      key: const ValueKey('run-context-compare-all-list'),
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.border),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final i in diff.unchanged) _ItemRow(item: i),
                        ],
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: runContextBlue.withValues(alpha: 0.07),
                  border: Border.all(
                    color: runContextBlue.withValues(alpha: 0.4),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'Cada linha diz o antes e o depois. Só hashes e metadados '
                  'foram guardados; o texto de um arquivo versionado vem do '
                  'git pelo blob.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton(
              key: const ValueKey('run-context-compare-swap'),
              onPressed: () => setState(() => _swapped = !_swapped),
              child: const Text(
                'Trocar os lados',
                style: TextStyle(fontSize: 12),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: const ValueKey('run-context-compare-copy'),
              onPressed: () => Clipboard.setData(
                ClipboardData(text: runContextDiffText(before, after, diff)),
              ),
              child: const Text(
                'Copiar resumo',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        FilledButton(
          key: const ValueKey('run-context-compare-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Fechar'),
        ),
      ],
    );
  }
}

class _SideCard extends StatelessWidget {
  const _SideCard(this.head, this.side);

  final String head;
  final RunContextSide side;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      border: Border.all(color: AppColors.border),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          head,
          style: const TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
            color: AppColors.textMuted,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              [side.title, ?side.subtitle].join(' · '),
              style: const TextStyle(fontSize: 13),
            ),
            if (side.model ?? side.context.exec(RunExecKeys.model)
                case final model?) ...[
              const Text(' · ', style: TextStyle(fontSize: 13)),
              Container(
                key: ValueKey('run-context-side-model-$head'),
                padding: const EdgeInsets.symmetric(horizontal: 7),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.amber),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  model,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.amber,
                  ),
                ),
              ),
            ],
            if (side.outcome case final o?) ...[
              const Text(' · ', style: TextStyle(fontSize: 13)),
              Text(
                o,
                key: ValueKey('run-context-side-outcome-$head'),
                style: TextStyle(
                  fontSize: 13,
                  color: switch (o) {
                    'passou' => AppColors.teal,
                    'seguiu' || 'rodando' || 'aguardando' => AppColors.amber,
                    _ => AppColors.red,
                  },
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(
          side.hash == null
              ? 'agora (não gravado)'
              : 'registro ${side.hash!.length > 7 ? side.hash!.substring(0, 7) : side.hash}',
          style: _mono.copyWith(color: AppColors.textSecondary),
        ),
      ],
    ),
  );
}

class _ChangesTable extends StatelessWidget {
  const _ChangesTable({required this.changes, this.onDiff});

  final List<RunContextChange> changes;
  final void Function(RunContextChange change)? onDiff;

  String _side(RunContextItem? i, {required bool before}) {
    if (i == null) return before ? '—' : 'saiu';
    final parts = <String>[
      if (i.group == RunContextGroup.execution && i.summary != null)
        i.summary!
      else ...[
        ?i.shortHash,
        if (i.lines != null) '${i.lines} linhas',
        ?i.attrs[RunContextAttrs.origin],
        if (i.attrs[RunContextAttrs.enabled] == 'nao') 'desligada',
        if (i.lines == null && i.shortHash == null && i.summary != null)
          i.summary!,
      ],
    ];
    return parts.isEmpty ? i.evidence.key : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    const head = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.6,
      color: AppColors.textMuted,
    );
    return Container(
      key: const ValueKey('run-context-compare-changes'),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                Expanded(flex: 3, child: Text('GRUPO', style: head)),
                Expanded(flex: 5, child: Text('ANTES', style: head)),
                SizedBox(width: 24),
                Expanded(flex: 6, child: Text('DEPOIS', style: head)),
                SizedBox(width: 90),
              ],
            ),
          ),
          for (final c in changes)
            Container(
              key: ValueKey('run-context-change-${c.group.key}-${c.key}'),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.group.label,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          c.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _mono.copyWith(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    flex: 5,
                    child: Text(
                      _side(c.before, before: true),
                      style: _mono.copyWith(color: AppColors.amberLight),
                    ),
                  ),
                  const SizedBox(
                    width: 24,
                    child: Text(
                      '→',
                      style: TextStyle(color: AppColors.textMuted),
                    ),
                  ),
                  Expanded(
                    flex: 6,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _side(c.after, before: false),
                          style: _mono.copyWith(color: AppColors.teal),
                        ),
                        Text(
                          c.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 90,
                    child: onDiff != null && c.canShowFileDiff
                        ? Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton(
                              key: ValueKey('run-context-view-diff-${c.key}'),
                              onPressed: () => onDiff!(c),
                              child: const Text(
                                'Ver diff',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          )
                        : null,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---- Ver diff (R13) ----

/// Opens the `git diff` of the file of [change] between the two records
/// (R13), or why only the hash was recorded.
Future<void> showRunContextFileDiff(
  BuildContext context, {
  required GitService git,
  required RunContextChange change,
  RunContextSide? before,
  RunContextSide? after,
  RunContextOpenFile? openFile,
}) {
  final path = (change.after ?? change.before)?.path;
  return showAppDialog<void>(
    context: context,
    builder: (_) => RunContextFileDiffDialog(
      load: runContextFileDiff(git, before: change.before, after: change.after),
      change: change,
      when: before == null || after == null
          ? null
          : '${before.title} → ${after.title}',
      commit: runContextBlobCommit(
        git,
        change.after?.blob ?? change.before?.blob,
      ),
      onOpenEditor: openFile == null || path == null
          ? null
          : () => openFile(path),
    ),
  );
}

class RunContextFileDiffDialog extends StatelessWidget {
  const RunContextFileDiffDialog({
    super.key,
    required this.load,
    required this.change,
    this.when,
    this.commit,
    this.onOpenEditor,
  });

  final Future<RunContextFileDiff> load;
  final RunContextChange change;
  final String? when;

  /// The commit that brought the version shown (null = none found).
  final Future<RunContextBlobCommit?>? commit;

  /// "Abrir no editor" (null = no button).
  final VoidCallback? onOpenEditor;

  /// The git command that shows the same text ("Copiar comando"): the
  /// diff of the two blobs, or the one blob of a file that came or went.
  String? get command {
    final b = change.before?.blob;
    final a = change.after?.blob;
    if (b != null && a != null) return 'git diff $b $a';
    if ((a ?? b) case final one?) return 'git show $one';
    return null;
  }

  String get shortCommand {
    String short(String? h) =>
        h == null || h.length <= 7 ? '$h' : h.substring(0, 7);
    final b = change.before?.blob;
    final a = change.after?.blob;
    if (b != null && a != null) return 'git diff ${short(b)} ${short(a)}';
    return 'git show ${short(a ?? b)}';
  }

  @override
  Widget build(BuildContext context) {
    final b = change.before?.shortHash ?? '—';
    final a = change.after?.shortHash ?? '—';
    return AlertDialog(
      key: const ValueKey('run-context-file-diff'),
      backgroundColor: AppColors.panelSolid,
      title: Row(
        children: [
          Flexible(
            child: Text(
              change.label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('$b → $a', style: _mono.copyWith(color: AppColors.teal)),
          const Spacer(),
          if (when != null)
            Text(
              when!,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 760,
        height: 440,
        child: FutureBuilder<RunContextFileDiff>(
          future: load,
          builder: (context, snap) {
            final r = snap.data;
            if (r == null) {
              return const Center(
                child: Text(
                  'Lendo do repositório…',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              );
            }
            return switch (r) {
              RunContextFileDiffHashOnly(:final reason) => Align(
                alignment: Alignment.topLeft,
                child: Container(
                  key: const ValueKey('run-context-file-diff-hash-only'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.amberTint,
                    border: Border.all(
                      color: AppColors.amber.withValues(alpha: 0.5),
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    reason,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.amberLight,
                    ),
                  ),
                ),
              ),
              RunContextFileDiffText(:final text) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _CommitLine(commit: commit, text: text),
                  Expanded(child: _DiffText(text)),
                  if (command != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '$shortCommand, lido do repositório pelos blobs '
                        'guardados no registro. Nada do texto foi copiado '
                        'para o banco do app.',
                        key: const ValueKey('run-context-file-diff-footer'),
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
            };
          },
        ),
      ),
      actions: [
        if (onOpenEditor != null)
          OutlinedButton(
            key: const ValueKey('run-context-file-diff-editor'),
            onPressed: onOpenEditor,
            child: const Text(
              'Abrir no editor',
              style: TextStyle(fontSize: 12),
            ),
          ),
        if (command != null)
          OutlinedButton(
            key: const ValueKey('run-context-file-diff-copy'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.maybeOf(context);
              await Clipboard.setData(ClipboardData(text: command!));
              messenger?.showSnackBar(
                const SnackBar(content: Text('Comando copiado.')),
              );
            },
            child: const Text('Copiar comando', style: TextStyle(fontSize: 12)),
          ),
        FilledButton(
          key: const ValueKey('run-context-file-diff-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Fechar'),
        ),
      ],
    );
  }
}

/// The commit that brought a blob: "commit 4e1d0b2" and its subject.
@immutable
class RunContextBlobCommit {
  const RunContextBlobCommit(this.sha, this.subject);
  final String sha;
  final String subject;
}

/// The newest commit of the repository (any branch: the worktree's too)
/// that added or removed [blob] (`git log --find-object`); null = none,
/// or no blob.
Future<RunContextBlobCommit?> runContextBlobCommit(
  GitService git,
  String? blob,
) async {
  if (blob == null || blob.isEmpty) return null;
  try {
    final out = (await git.git([
      'log',
      '--all',
      '-1',
      '--format=%h%x1f%s',
      '--find-object=$blob',
    ])).trim();
    final parts = out.split('\x1f');
    if (parts.length < 2 || parts[0].isEmpty) return null;
    return RunContextBlobCommit(parts[0], parts[1]);
  } on GitException {
    return null;
  }
}

/// "commit 4e1d0b2 "enxuga instruções"" and "−32 +0" above the diff.
class _CommitLine extends StatelessWidget {
  const _CommitLine({required this.commit, required this.text});

  final Future<RunContextBlobCommit?>? commit;
  final String text;

  @override
  Widget build(BuildContext context) {
    var added = 0, removed = 0;
    for (final l in text.split('\n')) {
      if (l.startsWith('+++') || l.startsWith('---')) continue;
      if (l.startsWith('+')) added++;
      if (l.startsWith('-')) removed++;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: FutureBuilder<RunContextBlobCommit?>(
              future: commit,
              builder: (context, snap) {
                final c = snap.data;
                if (c == null) return const SizedBox.shrink();
                return Row(
                  key: const ValueKey('run-context-file-diff-commit'),
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: AppColors.borderHover),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        'commit ${c.sha}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '"${c.subject}"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          if (added + removed > 0)
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '−$removed',
                    style: const TextStyle(color: AppColors.red),
                  ),
                  const TextSpan(text: ' '),
                  TextSpan(
                    text: '+$added',
                    style: const TextStyle(color: AppColors.teal),
                  ),
                ],
              ),
              key: const ValueKey('run-context-file-diff-counts'),
              style: _mono,
            ),
        ],
      ),
    );
  }
}

class _DiffText extends StatelessWidget {
  const _DiffText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) {
      return const Text(
        'O conteúdo é o mesmo nas duas execuções.',
        style: TextStyle(fontSize: 12, color: AppColors.textMuted),
      );
    }
    final lines = text.split('\n').where((l) {
      return !(l.startsWith('diff --git') ||
          l.startsWith('index ') ||
          l.startsWith('--- ') ||
          l.startsWith('+++ '));
    });
    return Container(
      key: const ValueKey('run-context-file-diff-text'),
      decoration: BoxDecoration(
        color: SessionColors.terminalPanel,
        border: Border.all(color: AppColors.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: ListView(
        padding: const EdgeInsets.all(6),
        children: [
          for (final l in lines)
            Container(
              color: l.startsWith('@@')
                  ? AppColors.lilac.withValues(alpha: 0.08)
                  : l.startsWith('+')
                  ? SessionColors.addBg
                  : l.startsWith('-')
                  ? SessionColors.delBg
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              child: Text(
                l,
                style: _mono.copyWith(
                  color: l.startsWith('@@')
                      ? AppColors.lilac
                      : l.startsWith('+')
                      ? AppColors.teal
                      : l.startsWith('-')
                      ? AppColors.red
                      : AppColors.text,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---- Antes de rodar (R14) ----

/// Items of [last] the context of now cannot know before the process runs
/// (the agent's proof, what the app adds at start, the step kind), carried
/// over so the line says only what really changed.
RunContext projectRunContext(RunContext now, RunContext last) {
  const runOnly = {
    RunExecKeys.effectiveModel,
    RunExecKeys.cliVersion,
    RunExecKeys.stepKind,
    RunExecKeys.quotaDivert,
  };
  final carried = [
    for (final i in last.items)
      if (i.group == RunContextGroup.additions ||
          (i.group == RunContextGroup.execution && runOnly.contains(i.key)) ||
          (now.item(i.group, i.key) == null && onlyKnownByRunning(i)))
        i,
  ];
  // The proof is not a change (T3 ignores it); align it anyway, and keep
  // what only the agent reports about an item both sides have (the state
  // of an MCP server, a Codex skill turned off).
  RunContextItem aligned(RunContextItem i) {
    final before = last.item(i.group, i.key);
    if (before == null) return i;
    final runtime = {
      for (final k in const [
        RunContextAttrs.state,
        RunContextAttrs.enabled,
        RunContextAttrs.tools,
      ])
        if (i.group != RunContextGroup.instructions && before.attrs[k] != null)
          k: before.attrs[k]!,
    };
    return i.copyWith(
      evidence: before.loaded ? RunContextEvidence.loaded : i.evidence,
      attrs: runtime.isEmpty ? null : {...i.attrs, ...runtime},
    );
  }

  final now2 = RunContext(
    at: now.at,
    items: [
      for (final i in now.items)
        if (i.group != RunContextGroup.additions &&
            !(i.group == RunContextGroup.execution && runOnly.contains(i.key)))
          aligned(i),
    ],
  );
  return now2.merge(carried);
}

/// An item the collector cannot see before the agent runs: what only the
/// agent's proof brought (D2) — a plugin or Codex skill, an MCP server the
/// configuration does not list (it has no transport). Item by item, so a
/// folder skill or a configured server that went away still shows.
bool onlyKnownByRunning(RunContextItem i) => switch (i.group) {
  RunContextGroup.skills => switch (i.attrs[RunContextAttrs.origin]) {
    'plugin' || 'codex' => true,
    _ => false,
  },
  RunContextGroup.mcp => i.loaded && i.attrs[RunContextAttrs.transport] == null,
  _ => false,
};

/// What changed since the last attempt of a step, for the redo dialog: the
/// context the redo would run with (the files at the start of the step,
/// the model of the last attempt) against the last attempt's record.
final runContextSinceLastProvider = FutureProvider.autoDispose
    .family<RunContextSinceLast?, (int, String)>((ref, key) async {
      final manager = ref.read(sessionManagerProvider.notifier);
      RunContext? last;
      return runContextSinceLast(
        repo: ref.read(runContextsRepoProvider),
        specId: key.$1,
        step: key.$2,
        inputFor: (specId, step) async {
          final records = await ref
              .read(runContextsRepoProvider)
              .byStep(specId, step);
          if (records.isNotEmpty) {
            last =
                records[records.keys.reduce((a, b) => a > b ? a : b)]!.context;
          }
          return manager.runContextInputFor(specId, step);
        },
        // E2E B4: the redo discards what the attempts committed: the
        // files count as they were when the step started.
        collect: (input) async {
          final row = await ref
              .read(specStepsRepoProvider)
              .byStep(key.$1, key.$2);
          final start = row?.startStash ?? row?.startSha;
          final now = start == null
              ? await collectRunContext(input)
              : await collectRunContextAt(input, start);
          return last == null ? now : projectRunContext(now, last!);
        },
      );
    });

/// "desde a última tentativa mudou: AGENTS.md, modelo (sonnet → opus)"
/// (R14): a line of the redo dialog, with "Comparar". Nothing while it
/// loads, when the step has no record, or when nothing changed.
class RunContextSinceLastLine extends ConsumerWidget {
  const RunContextSinceLastLine({
    super.key,
    required this.specId,
    required this.step,
  });

  final int specId;
  final String step;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final since = ref.watch(runContextSinceLastProvider((specId, step))).value;
    final line = since?.line;
    if (since == null || line == null) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('run-context-since-last'),
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.only(top: 10),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: Row(
          children: [
            const RunContextChangedBadge(
              label: 'desde a última tentativa mudou',
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                line,
                key: const ValueKey('run-context-since-last-text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: const ValueKey('run-context-since-last-compare'),
              onPressed: () => showRunContextCompare(
                context,
                title: 'Comparar contexto · $step',
                git: runContextGit(ref),
                before: RunContextSide(
                  context: since.last.context,
                  title:
                      'Última tentativa · '
                      '${runContextWhen(since.last.context.at)}',
                  hash: since.last.hash,
                ),
                after: RunContextSide(context: since.now, title: 'Agora'),
              ),
              child: const Text('Comparar', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Abrir no editor" of Ver diff: the file under the active workspace, in
/// the project's editor (`editor` of the project config; `code` or the
/// system's program). Null when no workspace is open.
RunContextOpenFile? runContextOpenFile(WidgetRef ref) {
  final ws = ref.read(activeWorkspaceProvider);
  if (ws == null) return null;
  final launcher = ref.read(worktreeLauncherProvider);
  return (path) async {
    final abs = path.startsWith('/') ? path : '${ws.path}/$path';
    try {
      await launcher.editor(
        abs,
        editor: ProjectConfig.loadSync(ws.path).editorCommand,
        cwd: ws.path,
      );
    } catch (e) {
      debugPrint('abrir $abs no editor: $e');
    }
  };
}

/// The git of the active workspace, for "Ver diff" (null = none open). The
/// blobs live in the object store every worktree shares.
GitService? runContextGit(WidgetRef ref) {
  final path = ref.read(activeWorkspaceProvider)?.path;
  return path == null ? null : ref.read(gitServiceFactoryProvider)(path);
}
