import 'package:flutter/material.dart';

import '../../../core/permissions/action_category.dart';
import '../../../core/permissions/command_checker.dart' show CheckVerdict;
import '../../../core/permissions/permission_level.dart';
import '../../../core/permissions/permission_log.dart';
import '../../../core/permissions/shell_parse.dart';
import '../../../ui/theme/tokens.dart';
import '../../settings/permissions_view.dart' show LevelBadge;
import '../timeline.dart';
import 'session_style.dart' show formatClock;
import 'package:path/path.dart' as pathlib;

/// The timeline of a run in "Por níveis" (SPEC-126 R10, canvas 6): the
/// AUTO actions grouped in one folded line, the "conferido" seal and the
/// HUMAN ONLY refusal as a grey card. Nothing here shows a secret: the
/// record keeps the commands masked and the refusal text is masked too.

/// What the timeline knows about the decisions of its run.
@immutable
class TimelinePermissions {
  const TimelinePermissions({
    this.byTool = const {},
    this.conferredLive = const {},
  });

  /// From the record, by tool call id.
  final Map<String, PermissionLogEntry> byTool;

  /// The tool calls the conferente released in the live process (before
  /// the record row lands).
  final Set<String> conferredLive;

  /// Builds it from the record of the run and its live map.
  factory TimelinePermissions.of(
    Iterable<PermissionLogEntry> log, {
    Iterable<String> conferred = const [],
  }) => TimelinePermissions(
    byTool: {for (final e in log) ?e.toolUseId: e},
    conferredLive: conferred.toSet(),
  );

  bool conferred(String toolId) =>
      conferredLive.contains(toolId) || (byTool[toolId]?.conferred ?? false);

  /// The person answered its card: it stays out of the AUTO group.
  bool byPerson(String toolId) => byTool[toolId]?.decidedBy == DecidedBy.person;
}

/// Gives the [TimelinePermissions] to the tool cards below (the seal).
class TimelinePermissionScope extends InheritedWidget {
  const TimelinePermissionScope({
    super.key,
    required this.permissions,
    required super.child,
  });

  final TimelinePermissions permissions;

  static TimelinePermissions? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<TimelinePermissionScope>()
      ?.permissions;

  @override
  bool updateShouldNotify(TimelinePermissionScope old) =>
      !identical(old.permissions, permissions);
}

/// Fewest released actions in a row that fold into one line.
const autoGroupMin = 2;

/// Whether [item] is an action that ran with no card: a finished top-level
/// tool call, not denied, not waiting and not answered by the person.
bool releasedAction(
  TimelineItem item,
  TimelinePermissions perms,
  Set<String> waiting,
) =>
    item is ToolItem &&
    item.parentToolUseId == null &&
    item.reverted == null &&
    !item.isSubagent &&
    item.done &&
    !item.denied &&
    !waiting.contains(item.id) &&
    !perms.byPerson(item.id);

/// The runs of released actions of [items] (start and end positions,
/// inclusive), at least [autoGroupMin] long.
List<(int, int)> autoGroups(
  List<TimelineItem> items,
  TimelinePermissions perms,
  Set<String> waiting,
) {
  final groups = <(int, int)>[];
  int? start;
  void close(int end) {
    if (start != null && end - start! + 1 >= autoGroupMin) {
      groups.add((start!, end));
    }
    start = null;
  }

  for (var i = 0; i < items.length; i++) {
    if (releasedAction(items[i], perms, waiting)) {
      start ??= i;
    } else {
      close(i - 1);
    }
  }
  close(items.length - 1);
  return groups;
}

/// "flutter pub get · flutter test · dart format · 6 arquivos · git commit":
/// the first words of each command (once), the files edited, the other
/// tools by name.
String autoGroupSummary(Iterable<ToolItem> tools) {
  final parts = <String>[];
  final files = <String>{};
  for (final t in tools) {
    if (t.isFileChange) {
      for (final f in t.fileChanges) {
        files.add(f.path);
      }
      continue;
    }
    final c = t.command;
    final String label;
    if (c != null) {
      final (w, _) = normalizeWords(shellWords(c.displayCommand));
      label = w.takeWhile((x) => !x.startsWith('-')).take(3).join(' ');
    } else {
      final target = t.filePath == null
          ? null
          : pathlib.basename(t.filePath!);
      label = target == null ? t.name : '${t.name} $target';
    }
    if (label.isNotEmpty && !parts.contains(label)) parts.add(label);
  }
  if (files.isNotEmpty) {
    parts.add(files.length == 1 ? '1 arquivo' : '${files.length} arquivos');
  }
  return maskedLogCommand(parts.join(' · '));
}

/// The state of a denied tool call (canvas 6): "Você negou · parecer:
/// perigoso" when the person denied what the conferente found dangerous,
/// "Você negou" for another card, "Negada, não aplicada" with no record.
String deniedToolText(PermissionLogEntry? e) {
  if (e == null || e.outcome != DecisionOutcome.denied) {
    return 'Negada, não aplicada';
  }
  final verdict = switch (e.verdict) {
    CheckVerdict.dangerous => ' · parecer: perigoso',
    CheckVerdict.unavailable => ' · conferente indisponível',
    _ => '',
  };
  return 'Você negou$verdict';
}

/// "10:01–10:05" (one time when equal).
String autoGroupTimes(DateTime? from, DateTime? to) {
  final a = formatClock(from), b = formatClock(to);
  return a == b || b.isEmpty ? a : '$a–$b';
}

/// The folded line of the AUTO actions: "14 ações liberadas [1 conferida]
/// flutter pub get · … 10:01–10:05", click to open.
class AutoGroupLine extends StatelessWidget {
  const AutoGroupLine({
    super.key,
    required this.tools,
    required this.conferred,
    required this.open,
    required this.onToggle,
  });

  final List<ToolItem> tools;
  final int conferred;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final n = tools.length;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: open ? AppColors.panel : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: open ? AppColors.borderHover : AppColors.border,
            ),
          ),
          child: Row(
            children: [
              Icon(
                open ? Icons.expand_more : Icons.chevron_right,
                size: 16,
                color: AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              const _CheckDot(),
              const SizedBox(width: 8),
              Text(
                n == 1 ? '1 ação liberada' : '$n ações liberadas',
                style: const TextStyle(fontSize: 12.5, color: AppColors.text),
              ),
              if (conferred > 0) ...[
                const SizedBox(width: 8),
                _Chip(
                  conferred == 1 ? '1 conferida' : '$conferred conferidas',
                  key: const ValueKey('auto-group-conferred'),
                ),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  open ? 'recolher' : autoGroupSummary(tools),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                autoGroupTimes(
                  tools.first.at,
                  tools.last.doneAt ?? tools.last.at,
                ),
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One action of an open group, indented under the line.
class AutoGroupMember extends StatelessWidget {
  const AutoGroupMember({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(left: 10),
    padding: const EdgeInsets.only(left: 14),
    decoration: const BoxDecoration(
      border: Border(left: BorderSide(color: AppColors.border)),
    ),
    child: child,
  );
}

/// "✓ conferido": the conferente read it and said safe.
class ConferredSeal extends StatelessWidget {
  const ConferredSeal({super.key});

  @override
  Widget build(BuildContext context) => const _Chip('✓ conferido');
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: AppColors.lilac.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: AppColors.lilac.withValues(alpha: 0.5)),
    ),
    child: Text(
      text,
      style: const TextStyle(fontSize: 11, color: AppColors.lilac),
    ),
  );
}

class _CheckDot extends StatelessWidget {
  const _CheckDot();

  @override
  Widget build(BuildContext context) => Container(
    width: 16,
    height: 16,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: AppColors.teal.withValues(alpha: 0.7)),
    ),
    child: const Icon(Icons.check, size: 10, color: AppColors.teal),
  );
}

/// A HUMAN ONLY refused by the levels, as a grey card with the rule
/// (canvas 6): "Recusado pela regra [HUMAN ONLY]", the command (masked) and
/// "Só a pessoa · regra push para a branch principal. O agente parou e
/// avisou."
class HumanOnlyRefusalCard extends StatelessWidget {
  const HumanOnlyRefusalCard({super.key, required this.refusal, this.at});

  final HumanOnlyRefusal refusal;
  final DateTime? at;

  @override
  Widget build(BuildContext context) {
    final category =
        ActionCategory.values
            .where((c) => c.label == refusal.category)
            .firstOrNull
            ?.label ??
        refusal.category;
    return Container(
      key: const ValueKey('human-only-refusal'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.borderHover),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 18,
                height: 18,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.border,
                ),
                child: const Icon(
                  Icons.close,
                  size: 12,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                'Recusado pela regra',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(width: 8),
              const LevelBadge(PermissionLevel.humanOnly),
              const Spacer(),
              if (at != null)
                Text(
                  formatClock(at),
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            maskedLogCommand(refusal.command),
            style: const TextStyle(
              fontFamily: AppFonts.mono,
              fontSize: 12.5,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: '$category · regra '),
                TextSpan(
                  text: refusal.rule,
                  style: const TextStyle(fontFamily: AppFonts.mono),
                ),
                const TextSpan(text: '. O agente parou e avisou.'),
              ],
            ),
            style: const TextStyle(
              fontSize: 11.5,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
