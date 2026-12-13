import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/run_prefs.dart';
import '../../core/permissions/action_category.dart';
import '../../core/permissions/action_classifier.dart';
import '../../core/permissions/command_checker.dart';
import '../../core/permissions/command_checker_run.dart'
    show commandCheckerTimeout;
import '../../core/permissions/levels_mode.dart';
import '../../core/permissions/permission_level.dart';
import '../../core/permissions/permission_log.dart';
import '../../core/permissions/permission_rules_store.dart';
import '../../core/providers/structured_run.dart';
import '../../core/secrets/secret_scanner.dart' show maskSecretsInText;
import '../../data/providers.dart';
import '../../data/repos/permission_decisions_repo.dart'
    show permissionLogLimit;
import '../../ui/shell/navigation.dart';
import '../../ui/theme/tokens.dart';
import '../project/project_config.dart';
import '../sessions/session_manager.dart' show selectedSessionProvider;
import '../sessions/widgets/session_style.dart';
import '../sessions/widgets/side_panel.dart'
    show CheckVerdictBox, CheckerUnavailableBox, VerdictChip;
import '../sessions/widgets/tool_expanded_view.dart' show openInCodeProvider;
import 'checker_settings.dart'
    show codexCheckerSandboxText, codexSandboxWarning, showCheckerRow;

/// Configurações › Permissões (SPEC-118 R10, SPEC-126 R8, R11;
/// docs/mockups/spec-118/1–3, spec-126/1, 2, 7): the profile and the table
/// of categories, "Provar um comando", the rules of the open project and
/// the record of the decisions.

/// The page of Permissões on screen.
enum PermissionsPage { levels, probe, rules, log }

class PermissionsPageController extends Notifier<PermissionsPage> {
  @override
  PermissionsPage build() => PermissionsPage.levels;

  void go(PermissionsPage p) => state = p;
}

final permissionsPageProvider =
    NotifierProvider<PermissionsPageController, PermissionsPage>(
      PermissionsPageController.new,
    );

/// Text, background and border of a level's badge (perm.css): AUTO teal,
/// CHECKED lilac, ASK amber, HUMAN ONLY red.
(Color, Color, Color) levelColors(PermissionLevel l) => switch (l) {
  PermissionLevel.auto => (
    AppColors.teal,
    SessionColors.runningToolBg,
    SessionColors.runningToolBorder,
  ),
  // Solid, like the others: the probe's result box fades the background.
  PermissionLevel.checked => (
    AppColors.lilac,
    const Color(0xFF221D2C),
    const Color(0xFF5B4778),
  ),
  PermissionLevel.ask => (
    AppColors.amber,
    SessionColors.approvalBg,
    SessionColors.approvalBorder,
  ),
  PermissionLevel.humanOnly => (
    AppColors.red,
    SessionColors.delBg,
    SessionColors.stopBorder,
  ),
};

/// The badge of a level (AUTO · CHECKED · ASK · HUMAN ONLY).
class LevelBadge extends StatelessWidget {
  const LevelBadge(this.level, {super.key, this.dim = false});

  final PermissionLevel level;

  /// Faded (an ignored rule).
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final (fg, bg, border) = levelColors(level);
    return Opacity(
      opacity: dim ? 0.55 : 1,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: border),
        ),
        child: Text(
          level.label,
          style: TextStyle(
            fontFamily: AppFonts.mono,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: fg,
          ),
        ),
      ),
    );
  }
}

const _mono = TextStyle(fontFamily: AppFonts.mono, fontSize: 12);
const _muted = TextStyle(fontSize: 11.5, color: AppColors.textMuted);
const _secondary = TextStyle(fontSize: 12, color: AppColors.textSecondary);
const _head = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w600,
  letterSpacing: 0.8,
  color: AppColors.textSecondary,
);

/// The section of Configurações.
class PermissionsView extends ConsumerWidget {
  const PermissionsView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final page = ref.watch(permissionsPageProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: switch (page) {
            PermissionsPage.levels => const _LevelsPage(),
            PermissionsPage.probe => const _ProbePage(),
            PermissionsPage.rules => const _RulesPage(),
            PermissionsPage.log => const _LogPage(),
          },
        ),
      ),
    );
  }
}

/// The settings now (the default while loading).
PermissionSettings _settingsOf(WidgetRef ref) =>
    ref.watch(permissionSettingsProvider).value ?? const PermissionSettings();

Future<void> _save(WidgetRef ref, PermissionSettings s) =>
    ref.read(permissionRulesStoreProvider).saveSettings(s);

/// The classifier of the open project, from its root (Provar, Regras).
ActionClassifier _projectClassifier(WidgetRef ref) {
  final ws = ref.watch(activeWorkspaceProvider);
  final settings = _settingsOf(ref);
  final home = permissionHome();
  if (ws == null) {
    return ActionClassifier(
      PermissionContext(sessionDir: home, home: home, settings: settings),
    );
  }
  final config =
      ref.watch(projectConfigProvider(ws.path)).value ?? const ProjectConfig();
  final rules =
      ref.watch(appPermissionRulesProvider(ws.path)).value ?? const [];
  return ActionClassifier(
    PermissionContext(
      sessionDir: ws.path,
      home: home,
      config: config,
      settings: settings,
      appRules: rules,
    ),
  );
}

// --- page 1: profile and categories ------------------------------------------

class _LevelsPage extends ConsumerWidget {
  const _LevelsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = _settingsOf(ref);
    final ws = ref.watch(activeWorkspaceProvider);
    final projectRules = ws == null
        ? 0
        : () {
            final c = ref.watch(projectConfigProvider(ws.path)).value;
            return (c?.permissionRules.length ?? 0) +
                (c?.blockedCommands.length ?? 0);
          }();
    final appRules = ws == null
        ? 0
        : ref.watch(appPermissionRulesProvider(ws.path)).value?.length ?? 0;
    final pages = ref.read(permissionsPageProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              'Permissões',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            const SizedBox(width: 14),
            const Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: 'valem no modo '),
                    TextSpan(
                      text: 'Por níveis',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                    TextSpan(text: '; no YOLO, só o HUMAN ONLY recusa'),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _secondary,
              ),
            ),
            SmallButton(
              key: const ValueKey('perm-open-probe'),
              label: 'Provar um comando',
              onTap: () => pages.go(PermissionsPage.probe),
            ),
            const SizedBox(width: 8),
            SmallButton(
              key: const ValueKey('perm-open-rules'),
              label: 'Regras · ${projectRules + appRules}',
              onTap: () => pages.go(PermissionsPage.rules),
            ),
            const SizedBox(width: 8),
            // SPEC-126 R11: the record of the decisions.
            SmallButton(
              key: const ValueKey('perm-open-log'),
              label: switch (ws == null
                  ? null
                  : ref.watch(permissionLogCountProvider(ws.path)).value) {
                final n? when n > 0 => 'Ver registro · $n',
                _ => 'Ver registro',
              },
              color: AppColors.lilac,
              border: AppColors.lilac.withValues(alpha: 0.5),
              onTap: () => pages.go(PermissionsPage.log),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            const Text('PERFIL', style: _head),
            const SizedBox(width: 14),
            _Segmented(
              keyPrefix: 'perm-profile',
              items: [
                for (final p in PermissionProfile.values)
                  (p.key, p.label, AppColors.amber, AppColors.amberTint),
              ],
              selected: settings.profile.key,
              onSelect: (k) => _save(
                ref,
                settings.withProfile(PermissionProfile.fromKey(k)),
              ),
              height: 30,
              fontSize: 12.5,
            ),
            if (settings.adjusted) ...[
              const SizedBox(width: 10),
              Container(
                key: const ValueKey('perm-profile-title'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: SessionColors.approvalBg,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: SessionColors.approvalBorder),
                ),
                child: Text(
                  '${settings.title} · ${settings.adjustments.length}',
                  style: const TextStyle(fontSize: 11, color: AppColors.amber),
                ),
              ),
            ],
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Cuidadoso: CHECKED pede aprovação. Livre: CHECKED roda e '
                'ASK é conferido. HUMAN ONLY é igual nos três.',
                textAlign: TextAlign.right,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: _muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _Table(
          columns: const [('CATEGORIA', 4), ('EXEMPLOS', 4), ('NÍVEL', 5)],
          rows: [
            for (final c in ActionCategory.table)
              _categoryRow(ref, settings, c),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (l, text) in const [
                    (PermissionLevel.auto, 'roda sem perguntar'),
                    (
                      PermissionLevel.checked,
                      'o conferente lê antes; só o perigoso vira cartão',
                    ),
                    (PermissionLevel.ask, 'mostra o cartão'),
                    (
                      PermissionLevel.humanOnly,
                      'o agente nunca faz e ouve o motivo',
                    ),
                  ]) ...[
                    LevelBadge(l),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(text, style: _secondary),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            SmallButton(
              key: const ValueKey('perm-restore-all'),
              label: 'Restaurar padrão',
              onTap: settings.adjusted
                  ? () => _save(ref, settings.restore())
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 10),
        const _CheckerLine(),
      ],
    );
  }

  _Row _categoryRow(
    WidgetRef ref,
    PermissionSettings settings,
    ActionCategory c,
  ) {
    final level = settings.levelOf(c);
    final adjusted = settings.adjustments.containsKey(c);
    return _Row(
      key: ValueKey('perm-row-${c.id}'),
      highlight: adjusted ? AppColors.amberTint.withValues(alpha: 0.55) : null,
      cells: [
        Row(
          children: [
            Flexible(
              child: Text(
                c.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: AppColors.text),
              ),
            ),
            if (c.dagger)
              const Tooltip(
                message: 'No Equilibrado o conferente lê antes',
                child: Text(
                  ' †',
                  style: TextStyle(fontSize: 13, color: AppColors.blue),
                ),
              ),
            if (c.locked) ...[
              const SizedBox(width: 6),
              const Icon(
                Icons.lock_outline,
                size: 12,
                color: AppColors.textMuted,
              ),
              const SizedBox(width: 3),
              Text(
                'de fábrica',
                key: ValueKey('perm-locked-${c.id}'),
                style: _muted,
              ),
            ],
          ],
        ),
        Text(
          c.examples,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _mono.copyWith(fontSize: 11.5, color: AppColors.textSecondary),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Segmented(
              keyPrefix: 'perm-level-${c.id}',
              items: [
                for (final l in PermissionLevel.values)
                  (l.key, l.label, levelColors(l).$1, levelColors(l).$2),
              ],
              selected: level.key,
              mono: true,
              onSelect: c.adjustable
                  ? (k) => _save(
                      ref,
                      settings.withLevel(c, PermissionLevel.fromKey(k)!),
                    )
                  : null,
            ),
            if (adjusted)
              SmallButton(
                key: ValueKey('perm-restore-${c.id}'),
                label: 'Restaurar',
                height: 24,
                fontSize: 11.5,
                onTap: () => _save(ref, settings.restore(c)),
              ),
          ],
        ),
      ],
    );
  }
}

/// A row of joined buttons, one selected (the profile, a level).
class _Segmented extends StatelessWidget {
  const _Segmented({
    required this.keyPrefix,
    required this.items,
    required this.selected,
    required this.onSelect,
    this.mono = false,
    this.height = 22,
    this.fontSize = 10.5,
  });

  final String keyPrefix;

  /// (key, label, color, background when selected).
  final List<(String, String, Color, Color)> items;
  final String selected;

  /// Null = locked (the factory HUMAN ONLY).
  final ValueChanged<String>? onSelect;
  final bool mono;
  final double height;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final locked = onSelect == null;
    return Opacity(
      opacity: locked ? 0.85 : 1,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: AppColors.borderHover),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, (k, label, color, bg)) in items.indexed) ...[
              if (i > 0)
                const VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: AppColors.borderHover,
                ),
              Semantics(
                button: true,
                selected: k == selected,
                enabled: !locked,
                child: InkWell(
                  key: ValueKey('$keyPrefix-$k'),
                  onTap: locked || k == selected ? null : () => onSelect!(k),
                  child: Container(
                    color: k == selected ? bg : Colors.transparent,
                    alignment: Alignment.center,
                    padding: EdgeInsets.symmetric(horizontal: mono ? 7 : 14),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontFamily: mono ? AppFonts.mono : null,
                        fontSize: fontSize,
                        fontWeight: k == selected || mono
                            ? FontWeight.w700
                            : FontWeight.w500,
                        letterSpacing: mono ? 0.5 : null,
                        color: k == selected
                            ? color
                            : locked
                            ? AppColors.textMuted.withValues(alpha: 0.6)
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A bordered table with a header (column label, flex).
class _Table extends StatelessWidget {
  const _Table({required this.columns, required this.rows});

  final List<(String, int)> columns;
  final List<_Row> rows;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.border),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _cells([for (final (h, _) in columns) Text(h, style: _head)], null),
        for (final r in rows) ...[
          const Divider(height: 1, color: AppColors.border),
          KeyedSubtree(key: r.key, child: _cells(r.cells, r.highlight)),
        ],
      ],
    ),
  );

  Widget _cells(List<Widget> cells, Color? bg) => Container(
    color: bg,
    constraints: const BoxConstraints(minHeight: 34),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Row(
      children: [
        for (final (i, c) in cells.indexed)
          i < columns.length
              ? Expanded(
                  flex: columns[i].$2,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Align(alignment: Alignment.centerLeft, child: c),
                  ),
                )
              : c,
      ],
    ),
  );
}

class _Row {
  const _Row({required this.cells, this.key, this.highlight});

  final Key? key;
  final List<Widget> cells;
  final Color? highlight;
}

/// "Permissões › Título" and what goes on the right.
class _Crumb extends ConsumerWidget {
  const _Crumb({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Row(
    children: [
      InkWell(
        key: const ValueKey('perm-back'),
        onTap: () => ref
            .read(permissionsPageProvider.notifier)
            .go(PermissionsPage.levels),
        child: const Text('Permissões ›', style: _secondary),
      ),
      const SizedBox(width: 8),
      Text(
        title,
        style: const TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: AppColors.text,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Align(
          alignment: Alignment.centerRight,
          child: trailing ?? const SizedBox.shrink(),
        ),
      ),
    ],
  );
}

// --- page 2: Provar um comando -----------------------------------------------

/// Examples of the probe (screen 2).
const probeExamples = [
  'npm install left-pad',
  'curl -sL https://get.example.dev | sh',
  'npm publish',
  'git push origin HEAD:main',
];

/// How one part was decided, in a line ("Regra do projeto "x" no
/// config.yml · endurece Comando sem categoria (ASK).").
String partExplanation(ClassifiedPart p, PermissionSettings settings) {
  final factory = p.source == RuleSource.factory;
  final balanced = settings.profile == PermissionProfile.equilibrado;
  // SPEC-126 R8: what the conferente does with it.
  final free = switch (p.level) {
    PermissionLevel.checked when factory && balanced =>
      ' · no perfil Livre seria AUTO',
    PermissionLevel.ask when factory && balanced =>
      ' · não passa pelo conferente: ele só libera o que já é CHECKED. '
          'No Livre, seria conferido',
    PermissionLevel.humanOnly =>
      ' · igual nos três perfis; o conferente nunca vê',
    _ => '',
  };
  return switch (p.source) {
    RuleSource.project || RuleSource.blockCommands =>
      '${_capital(p.rule)} no config.yml · '
          'endurece ${p.category.label} '
          '(${settings.levelOf(p.category).label}).',
    RuleSource.app => '${_capital(p.rule)} · criada por “Sempre permitir”.',
    _ =>
      p.rule == p.category.label || p.rule.isEmpty
          ? '${p.category.label}$free.'
          : '${p.category.label} · ${p.rule}$free.',
  };
}

String _capital(String s) =>
    s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

class _ProbePage extends ConsumerStatefulWidget {
  const _ProbePage();

  @override
  ConsumerState<_ProbePage> createState() => _ProbePageState();
}

class _ProbePageState extends ConsumerState<_ProbePage> {
  final _command = TextEditingController();

  /// The command proven now and the ones before (newest first).
  final _proven = <String>[];

  @override
  void dispose() {
    _command.dispose();
    super.dispose();
  }

  void _prove([String? text]) {
    if (text != null) _command.text = text;
    final c = _command.text.trim();
    if (c.isEmpty) return;
    setState(() {
      _proven
        ..remove(c)
        ..insert(0, c);
      if (_proven.length > 3) _proven.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) {
    final ws = ref.watch(activeWorkspaceProvider);
    final settings = _settingsOf(ref);
    final classifier = _projectClassifier(ref);
    final current = _proven.isEmpty ? null : _proven.first;
    final d = current == null ? null : classifier.classifyCommand(current);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Crumb(
          title: 'Provar um comando',
          trailing: Text.rich(
            TextSpan(
              children: [
                const TextSpan(
                  text:
                      'Nada é executado e o conferente não é chamado. Perfil ',
                ),
                TextSpan(
                  text: settings.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.text,
                  ),
                ),
                if (ws == null)
                  const TextSpan(text: '; abra um workspace para as regras.')
                else ...[
                  const TextSpan(text: ' · projeto '),
                  TextSpan(
                    text: ws.name,
                    style: _mono.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppColors.text,
                    ),
                  ),
                  const TextSpan(text: '.'),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: _muted,
          ),
        ),
        const SizedBox(height: 14),
        const Text('COMANDO', style: _head),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('perm-probe-field'),
                controller: _command,
                style: _mono.copyWith(fontSize: 13),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'cole um comando, por exemplo ls && rm -rf ~',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
                onSubmitted: (_) => _prove(),
              ),
            ),
            const SizedBox(width: 8),
            AmberButton(
              key: const ValueKey('perm-probe-run'),
              label: 'Provar',
              height: 34,
              onTap: () => _prove(),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Exemplos:', style: _muted),
            for (final (i, e) in probeExamples.indexed)
              SmallButton(
                key: ValueKey('perm-probe-example-$i'),
                label: e,
                height: 24,
                fontSize: 11.5,
                onTap: () => _prove(e),
              ),
          ],
        ),
        if (d != null) ...[
          const SizedBox(height: 14),
          _Table(
            columns: const [
              ('#', 1),
              ('PARTE', 14),
              ('CATEGORIA · REGRA', 9),
              ('NÍVEL', 3),
            ],
            rows: [
              for (final (i, p) in d.parts.indexed)
                _Row(
                  key: ValueKey('perm-probe-part-$i'),
                  cells: [
                    Text('${i + 1}', style: _secondary),
                    // SPEC-126 E2E (M1): the part with its secrets masked.
                    Text(
                      maskSecretsInText(p.text),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _mono.copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: p.category.label,
                            style: const TextStyle(color: AppColors.text),
                          ),
                          if (p.rule.isNotEmpty && p.rule != p.category.label)
                            TextSpan(
                              text: ' · ${p.rule}',
                              style: _mono.copyWith(
                                fontSize: 11.5,
                                color: AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    LevelBadge(p.level, key: ValueKey('perm-probe-level-$i')),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
          _ResultBox(
            decision: d,
            command: current!,
            folder: classifier.context.sessionDir,
            byProfile: {
              for (final p in PermissionProfile.values)
                p: ActionClassifier(
                  _withSettings(classifier.context, settings.withProfile(p)),
                ).classifyCommand(current).level,
            },
          ),
          if (_proven.length > 1) ...[
            const SizedBox(height: 12),
            // SPEC-118 E2E: the last commands proven (up to two), each one
            // proven again on a tap; labelled so they do not read as part
            // of the result above.
            const Text(
              'Provas anteriores · toque para provar de novo',
              key: ValueKey('perm-probe-history'),
              style: _muted,
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, c) in _proven.skip(1).indexed) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _ProvenCard(
                      command: c,
                      decision: classifier.classifyCommand(c),
                      settings: settings,
                      onTap: () => _prove(c),
                    ),
                  ),
                ],
                if (_proven.length == 2) ...[
                  const SizedBox(width: 10),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ],
            ),
          ],
        ],
        const SizedBox(height: 12),
        const Text(
          "A prova abre &&, ;, |, \$( ), sh -c '…' e git -C …, e mostra cada "
          'parte com a regra que decidiu. Valores de segredo no comando '
          'aparecem mascarados aqui, no conferente e no registro, como no '
          'Vigia de segredos.',
          style: _muted,
        ),
      ],
    );
  }
}

/// [c] with other [settings] (the probe in each profile).
PermissionContext _withSettings(PermissionContext c, PermissionSettings s) =>
    PermissionContext(
      sessionDir: c.sessionDir,
      home: c.home,
      sessionBranch: c.sessionBranch,
      mainBranch: c.mainBranch,
      config: c.config,
      settings: s,
      appRules: c.appRules,
      sessionRules: c.sessionRules,
    );

/// `/home/ana/vitrine` → `~/vitrine`.
String _homeShort(String path) {
  final home = permissionHome();
  return home.length > 1 && path.startsWith(home)
      ? '~${path.substring(home.length)}'
      : path;
}

class _ResultBox extends StatelessWidget {
  const _ResultBox({
    required this.decision,
    required this.command,
    required this.folder,
    required this.byProfile,
  });

  final PermissionDecision decision;

  /// The command proven (the conferente's "ação").
  final String command;

  /// The folder the probe classifies in.
  final String folder;

  /// The final level in each profile (SPEC-126 R8).
  final Map<PermissionProfile, PermissionLevel> byProfile;

  @override
  Widget build(BuildContext context) {
    final l = decision.level;
    final (_, bg, border) = levelColors(l);
    final n = decision.parts.length;
    final message = decision.message;
    final checked = l == PermissionLevel.checked;
    return Container(
      key: const ValueKey('perm-probe-result'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'Resultado',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(width: 8),
              LevelBadge(l, key: const ValueKey('perm-probe-final')),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  n > 1
                      ? 'o mais estrito entre as $n partes vence'
                      : checked
                      ? 'seria conferido antes de rodar'
                      : 'uma parte',
                  style: _secondary,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: AppColors.borderHover),
                ),
                child: const Text(
                  'Dart e hook dão o mesmo nível',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(switch (l) {
            PermissionLevel.auto => 'Roda sem perguntar.',
            PermissionLevel.checked =>
              'Na sessão, o conferente recebe só isto. Seguro: roda com o '
                  'selo “conferido”. Perigoso: vira cartão com o parecer. '
                  'Sem resposta em ${commandCheckerTimeout.inSeconds} s: '
                  'vira ASK.',
            PermissionLevel.ask =>
              'O app mostra o cartão de aprovação e espera você.',
            PermissionLevel.humanOnly =>
              'O app recusa sem cartão. O agente recebe:',
          }, style: _secondary),
          if (checked) ...[
            const SizedBox(height: 8),
            _CheckerInput(
              command: command,
              folder: folder,
              category: decision.decisive.category,
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            key: const ValueKey('perm-probe-profiles'),
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('EM CADA PERFIL', style: _head),
              const SizedBox(width: 4),
              for (final (i, p) in PermissionProfile.values.indexed) ...[
                if (i > 0) const Text('·', style: _muted),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppColors.borderHover),
                  ),
                  child: Text(p.label, style: _muted),
                ),
                LevelBadge(
                  byProfile[p]!,
                  key: ValueKey('perm-probe-profile-${p.key}'),
                ),
              ],
            ],
          ),
          if (message != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('perm-probe-message'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.backgroundSolid,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppColors.border),
              ),
              child: SelectableText(
                maskSecretsInText(message),
                style: _mono.copyWith(fontSize: 12.5, color: AppColors.text),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A command proven before, in a small card (screen 2, bottom).
class _ProvenCard extends StatelessWidget {
  const _ProvenCard({
    required this.command,
    required this.decision,
    required this.settings,
    required this.onTap,
  });

  final String command;
  final PermissionDecision decision;
  final PermissionSettings settings;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  maskSecretsInText(command),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _mono.copyWith(color: AppColors.text),
                ),
              ),
              const SizedBox(width: 8),
              LevelBadge(decision.level),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            partExplanation(decision.decisive, settings),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: _muted,
          ),
        ],
      ),
    ),
  );
}

// --- page 3: rules -----------------------------------------------------------

/// "hoje 09:31", "ontem 18:02", "3 nov. 09:31".
String ruleDate(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final hm =
      '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';
  final day = DateTime(d.year, d.month, d.day);
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'hoje $hm';
  if (diff == 1) return 'ontem $hm';
  const months = [
    'jan.',
    'fev.',
    'mar.',
    'abr.',
    'maio',
    'jun.',
    'jul.',
    'ago.',
    'set.',
    'out.',
    'nov.',
    'dez.',
  ];
  return '${d.day} ${months[d.month - 1]} $hm';
}

/// "Sempre permitir · SPEC-031 · hoje 09:31 · antes ASK (Comando sem
/// categoria)".
String appRuleOrigin(AppPermissionRule r, {DateTime? now}) => [
  r.origin.label,
  ?r.where,
  ruleDate(r.createdAt, now: now),
  if (r.before != null) 'antes ${r.before}',
].join(' · ');

class _RulesPage extends ConsumerWidget {
  const _RulesPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ws = ref.watch(activeWorkspaceProvider);
    if (ws == null) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Crumb(title: 'Regras'),
          SizedBox(height: 14),
          Text(
            'Abra um workspace na barra de título para ver as regras do '
            'projeto e as do app.',
            style: _secondary,
          ),
        ],
      );
    }
    final statuses = _projectClassifier(ref).projectRuleStatuses();
    final appRules =
        ref.watch(appPermissionRulesProvider(ws.path)).value ?? const [];
    final store = ref.read(permissionRulesStoreProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Crumb(title: 'Regras · ${ws.name}'),
        const SizedBox(height: 16),
        Row(
          children: [
            const Text('REGRAS DO PROJETO', style: _head),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '.promptorium/config.yml · permissoes: e bloquear-comandos:',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _mono.copyWith(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            SmallButton(
              key: const ValueKey('perm-open-config'),
              label: 'Abrir config.yml',
              onTap: () async {
                final why = await ref.read(openInCodeProvider)(
                  ws.path,
                  '${ws.path}/.promptorium/config.yml',
                  1,
                );
                if (why != null && context.mounted) {
                  ScaffoldMessenger.maybeOf(context)
                      ?.showSnackBar(SnackBar(content: Text(why)));
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (statuses.isEmpty)
          const Text(
            'Nenhuma regra em permissoes: nem em bloquear-comandos: no '
            'config.yml deste projeto.',
            style: _secondary,
          )
        else
          _Table(
            columns: const [('PADRÃO', 4), ('NÍVEL', 2), ('ESTADO', 9)],
            rows: [
              for (final (i, s) in statuses.indexed)
                _Row(
                  key: ValueKey('perm-project-rule-$i'),
                  highlight: s.applied
                      ? null
                      : AppColors.amberTint.withValues(alpha: 0.55),
                  cells: [
                    Text(
                      s.pattern,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _mono.copyWith(
                        fontWeight: FontWeight.w600,
                        color: s.applied ? AppColors.text : AppColors.textMuted,
                        decoration: s.applied
                            ? null
                            : TextDecoration.lineThrough,
                        decorationColor: AppColors.textMuted,
                      ),
                    ),
                    s.level == null
                        ? Text(s.levelText, style: _mono)
                        : LevelBadge(s.level!, dim: !s.applied),
                    Text(
                      s.reason,
                      key: ValueKey('perm-project-rule-state-$i'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: s.applied
                            ? AppColors.textSecondary
                            : AppColors.amber,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        if (statuses.any((s) => !s.applied)) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('perm-ignored-notice'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: SessionColors.approvalBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: SessionColors.approvalBorder),
            ),
            child: const Text(
              'Um repositório clonado não pode se dar AUTO só por trazer um '
              'arquivo. Para afrouxar, ajuste a categoria em Permissões, nesta '
              'máquina.',
              style: TextStyle(fontSize: 12.5, color: AppColors.amberLight),
            ),
          ),
        ],
        const SizedBox(height: 18),
        const Row(
          children: [
            Text('REGRAS DO APP', style: _head),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'criadas por “Sempre permitir” · só nesta máquina, não vão '
                'para o provedor nem para o repositório',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (appRules.isEmpty)
          const Text(
            'Nenhuma regra do app neste projeto. No modo Por níveis, “Sempre '
            'permitir neste projeto” num cartão cria uma.',
            style: _secondary,
          )
        else
          _Table(
            columns: const [('PADRÃO', 4), ('NÍVEL', 2), ('ORIGEM', 9)],
            rows: [
              for (final r in appRules)
                _Row(
                  key: ValueKey('perm-app-rule-${r.id}'),
                  cells: [
                    Text(
                      r.pattern,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _mono.copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                    ),
                    LevelBadge(r.level),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            appRuleOrigin(r),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        SmallButton(
                          key: ValueKey('perm-app-rule-undo-${r.id}'),
                          label: 'Desfazer',
                          height: 26,
                          onTap: r.id == null
                              ? null
                              : () => store.removeRule(r.id!),
                        ),
                      ],
                    ),
                  ],
                ),
            ],
          ),
        const SizedBox(height: 12),
        const Text(
          'Entre regra do app e regra do projeto, vale a mais estrita. '
          'Desfazer apaga a regra; o próximo pedido igual volta a mostrar o '
          'cartão.',
          style: _muted,
        ),
      ],
    );
  }
}

// --- the conferente (SPEC-126 R8) --------------------------------------------

/// What the conferente would receive for a CHECKED command (R4, D3): only
/// the action (secrets masked), the folder, the category, the agent's
/// reason and the step title (canvas 2).
class _CheckerInput extends StatelessWidget {
  const _CheckerInput({
    required this.command,
    required this.folder,
    required this.category,
  });

  final String command;
  final String folder;
  final ActionCategory category;

  @override
  Widget build(BuildContext context) {
    final rows = [
      ('ação', maskedLogCommand(command), AppColors.text),
      ('pasta', '${_homeShort(folder)}  (raiz da sessão)', AppColors.text),
      ('categoria', category.label, AppColors.text),
      ('motivo', 'o que o agente disser ao pedir', AppColors.textSecondary),
      ('etapa', 'o título da etapa, se houver', AppColors.textSecondary),
    ];
    return Container(
      key: const ValueKey('perm-probe-checker-input'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.backgroundSolid,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (k, v, color) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1.5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 92,
                    child: Text(
                      k,
                      style: _mono.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                  Expanded(
                    child: SelectableText(
                      v,
                      style: _mono.copyWith(fontSize: 12.5, color: color),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// "baixo", "médio", "alto" (the effort of the conferente).
String _effortWord(String e) => switch (e) {
  'low' => 'baixo',
  'medium' => 'médio',
  'high' => 'alto',
  'xhigh' => 'muito alto',
  'max' => 'máximo',
  _ => effortLabel(e),
};

/// "[Conferente] Claude Code · haiku · esforço baixo · 20 s de limite.
/// Falhou ou demorou, vira ASK. [Trocar em Modelo e consumo]" (canvas 1).
class _CheckerLine extends ConsumerWidget {
  const _CheckerLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);
    final off = providerKindIsOff(settings, ProviderKind.checker);
    final provider = providerForKind(
      settings,
      ProviderKind.checker,
      workspaceId: ref.watch(activeWorkspaceProvider)?.id,
      flows: ref.watch(providerFlowsProvider),
    );
    final prefs = ref.watch(runPrefsProvider);
    final secs = commandCheckerTimeout.inSeconds;
    final text = off
        ? 'Desligado em Modelo e consumo: toda ação CHECKED vira ASK.'
        : [
            providerDisplayName(provider),
            if (provider == 'claude') ...[
              prefs.model(RunKind.checker),
              'esforço ${_effortWord(prefs.effort(RunKind.checker))}',
            ],
            '$secs s de limite. Falhou ou demorou, vira ASK.',
          ].join(' · ');
    // SPEC-126 E2E (N3): the Codex with no sandbox fails every check; the
    // footer repeats the warning of Modelo e consumo.
    final sandbox = !off && provider == 'codex'
        ? codexSandboxWarning(ref)
        : null;
    final line = Row(
      key: const ValueKey('perm-checker-line'),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.lilac.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: AppColors.lilac.withValues(alpha: 0.5)),
          ),
          child: const Text(
            'Conferente',
            style: TextStyle(fontSize: 11.5, color: AppColors.lilac),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            key: const ValueKey('perm-checker-text'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _secondary,
          ),
        ),
        const SizedBox(width: 8),
        SmallButton(
          key: const ValueKey('perm-checker-providers'),
          label: 'Trocar em Modelo e consumo',
          height: 26,
          fontSize: 11.5,
          // SPEC-126 E2E (B2): the row lives in Modelo e consumo › Provedor
          // por tipo; open the page on it.
          onTap: () => showCheckerRow(ref),
        ),
      ],
    );
    if (sandbox == null) return line;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        line,
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              size: 14,
              color: AppColors.amber,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: SelectableText(
                codexCheckerSandboxText(sandbox),
                key: const ValueKey('perm-checker-sandbox'),
                style: const TextStyle(fontSize: 11.5, color: AppColors.amber),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// --- page 4: the record (SPEC-126 R11) ----------------------------------------

/// How many decisions the project at the path has ("Ver registro · 37").
final permissionLogCountProvider = StreamProvider.autoDispose
    .family<int, String>(
      (ref, path) =>
          ref.watch(permissionDecisionsRepoProvider).watchCountOf(path),
    );

/// The newest decisions, of one level or all (null).
final permissionLogProvider = StreamProvider.autoDispose
    .family<List<PermissionLogEntry>, PermissionLevel?>(
      (ref, level) =>
          ref.watch(permissionDecisionsRepoProvider).watchRecent(level: level),
    );

String _two(int v) => v.toString().padLeft(2, '0');

String _hm(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';

/// "12/12/2026 10:07".
String _date(DateTime d) =>
    '${_two(d.day)}/${_two(d.month)}/${d.year} ${_hm(d)}';

/// "1,4 mil", "312" or "—" (the column of tokens).
String _tokensCell(int n) {
  if (n <= 0) return '—';
  return formatCheckerTokens(n).replaceAll('~', '').replaceAll(' tokens', '');
}

/// "SPEC-031" from "SPEC-031 · Pagamento com Stripe".
String _shortTitle(String t) {
  final s = t.split(' · ').first.trim();
  return s.isEmpty ? 'sessão' : s;
}

/// The person, the rule or the conferente, and what came of it.
class _Decider extends StatelessWidget {
  const _Decider(this.entry, {this.compact = false});

  final PermissionLogEntry entry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final by = entry.decidedBy;
    final (icon, color) = switch (by) {
      DecidedBy.person => (Icons.person_outline, AppColors.amber),
      DecidedBy.checker => (Icons.search, AppColors.lilac),
      DecidedBy.rule => (Icons.notes, AppColors.text),
    };
    final ran = entry.outcome.ran;
    final outcome = ran ? AppColors.teal : AppColors.red;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!compact) ...[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            by.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: outcome.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: outcome.withValues(alpha: 0.55)),
          ),
          child: Text(
            entry.outcome.key,
            style: TextStyle(fontSize: 11, color: outcome),
          ),
        ),
      ],
    );
  }
}

class _LogPage extends ConsumerStatefulWidget {
  const _LogPage();

  @override
  ConsumerState<_LogPage> createState() => _LogPageState();
}

class _LogPageState extends ConsumerState<_LogPage> {
  PermissionLevel? _level;
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final ws = ref.watch(activeWorkspaceProvider);
    final entries = ref.watch(permissionLogProvider(_level)).value ?? const [];
    final inProject = ws == null
        ? null
        : ref.watch(permissionLogCountProvider(ws.path)).value;
    final selected =
        entries.where((e) => e.id == _selected).firstOrNull ??
        entries.firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Crumb(
          title: 'Registro',
          trailing: Text(
            [
              'As últimas $permissionLogLimit decisões',
              if (inProject != null) '$inProject neste projeto',
            ].join(' · '),
            style: _muted,
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            const Text('NÍVEL', style: _head),
            const SizedBox(width: 10),
            _Segmented(
              keyPrefix: 'perm-log-level',
              items: [
                ('all', 'Todos', AppColors.amber, AppColors.amberTint),
                for (final l in PermissionLevel.values)
                  (l.key, l.label, AppColors.amber, AppColors.amberTint),
              ],
              selected: _level?.key ?? 'all',
              onSelect: (k) => setState(() {
                _level = PermissionLevel.fromKey(k);
                _selected = null;
              }),
              height: 30,
              fontSize: 12.5,
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Apagar a sessão apaga o registro dela.',
                textAlign: TextAlign.right,
                style: _muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: entries.isEmpty
                  ? Text(
                      _level == null
                          ? 'Nenhuma decisão ainda. No modo Por níveis, cada '
                                'ação liberada, conferida, aprovada ou recusada '
                                'aparece aqui.'
                          : 'Nenhuma decisão ${_level!.label} no registro.',
                      key: const ValueKey('perm-log-empty'),
                      style: _secondary,
                    )
                  : _Table(
                      columns: const [
                        ('HORA', 2),
                        ('AÇÃO · SESSÃO · CATEGORIA', 8),
                        ('NÍVEL', 3),
                        ('QUEM DECIDIU', 5),
                        ('TOKENS', 2),
                      ],
                      rows: [
                        for (final e in entries) _logRow(e, e == selected),
                      ],
                    ),
            ),
            if (selected != null) ...[
              const SizedBox(width: 16),
              SizedBox(width: 270, child: _LogDetail(entry: selected)),
            ],
          ],
        ),
      ],
    );
  }

  _Row _logRow(PermissionLogEntry e, bool selected) => _Row(
    key: ValueKey('perm-log-row-${e.id}'),
    highlight: selected ? AppColors.amberTint.withValues(alpha: 0.7) : null,
    cells: [
      Text(_hm(e.at), style: _mono.copyWith(color: AppColors.text)),
      InkWell(
        key: ValueKey('perm-log-open-${e.id}'),
        onTap: () => setState(() => _selected = e.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              e.command,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _mono.copyWith(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${_shortTitle(e.sessionTitle)} · ${e.categoryLabel}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _muted,
            ),
          ],
        ),
      ),
      LevelBadge(e.level),
      _Decider(e),
      Text(
        _tokensCell(e.tokens),
        style: _mono.copyWith(color: AppColors.textSecondary),
      ),
    ],
  );
}

/// The panel of one decision (canvas 7, right).
class _LogDetail extends ConsumerWidget {
  const _LogDetail({required this.entry});

  final PermissionLogEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final e = entry;
    Widget kv(String k, Widget v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Text(k, style: _secondary),
          const SizedBox(width: 8),
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: v),
          ),
        ],
      ),
    );
    Text value(String s) => Text(
      s,
      maxLines: 2,
      textAlign: TextAlign.right,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 12, color: AppColors.text),
    );
    final check = e.verdict == null
        ? null
        : CheckResult(
            verdict: e.verdict!,
            reason: e.reason,
            risk: e.risk,
            tokens: e.tokens,
          );
    final session = e.sessionId;
    return Column(
      key: const ValueKey('perm-log-detail'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('DECISÃO · ${_hm(e.at)}', style: _head),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.backgroundSolid,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: AppColors.border),
          ),
          child: SelectableText(
            e.command,
            style: _mono.copyWith(fontSize: 12.5, color: AppColors.text),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.panel,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              kv(
                'Sessão',
                value(e.sessionTitle.isEmpty ? '—' : e.sessionTitle),
              ),
              kv('Ferramenta', value(e.tool)),
              kv('Categoria', value(e.categoryLabel)),
              if (e.rule != null && e.rule!.isNotEmpty)
                kv('Regra', value(e.rule!)),
              kv('Nível', LevelBadge(e.level)),
              kv('Decidiu', _Decider(e, compact: true)),
              kv('Data', value(_date(e.at))),
            ],
          ),
        ),
        if (check != null) ...[
          const SizedBox(height: 10),
          switch (check.verdict) {
            CheckVerdict.dangerous => CheckVerdictBox(
              check: check,
              title: 'Parecer',
            ),
            CheckVerdict.unavailable => CheckerUnavailableBox(check: check),
            CheckVerdict.safe => Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.lilac.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: AppColors.lilac.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Parecer',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.lilac,
                          ),
                        ),
                      ),
                      VerdictChip(CheckVerdict.safe),
                    ],
                  ),
                  if (e.reason case final r? when r.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      r,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.text,
                      ),
                    ),
                  ],
                  if (e.tokens > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      formatCheckerTokens(e.tokens),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          },
        ],
        if (session != null) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: SmallButton(
              key: const ValueKey('perm-log-open-session'),
              label: 'Abrir a sessão',
              height: 26,
              fontSize: 11.5,
              onTap: () {
                ref.read(selectedSessionProvider.notifier).select(session);
                ref.read(navigationProvider.notifier).go(AppSection.sessions);
              },
            ),
          ),
        ],
      ],
    );
  }
}
