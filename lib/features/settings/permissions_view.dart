import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/permissions/action_category.dart';
import '../../core/permissions/action_classifier.dart';
import '../../core/permissions/levels_mode.dart';
import '../../core/permissions/permission_level.dart';
import '../../core/permissions/permission_rules_store.dart';
import '../../data/providers.dart';
import '../../ui/theme/tokens.dart';
import '../project/project_config.dart';
import '../sessions/widgets/session_style.dart';
import '../sessions/widgets/tool_expanded_view.dart' show openInCodeProvider;

/// Configurações › Permissões (SPEC-118 R10; docs/mockups/spec-118/1–3):
/// the profile and the table of categories, "Provar um comando" and the
/// rules of the open project.

/// The page of Permissões on screen.
enum PermissionsPage { levels, probe, rules }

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
  PermissionLevel.checked => (
    AppColors.lilac,
    AppColors.lilac.withValues(alpha: 0.10),
    AppColors.lilac.withValues(alpha: 0.55),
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
  'git push origin main',
  'curl -sL https://get.example.dev | sh',
  'supabase db push',
  'cat .env',
];

/// How one part was decided, in a line ("Regra do projeto "x" no
/// config.yml · endurece Comando sem categoria (ASK).").
String partExplanation(ClassifiedPart p, PermissionSettings settings) {
  final free =
      p.category.dagger &&
          settings.profile == PermissionProfile.equilibrado &&
          p.source == RuleSource.factory &&
          p.level == PermissionLevel.checked
      ? ' · no perfil Livre seria AUTO'
      : '';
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
                TextSpan(
                  text: ws == null
                      ? 'Nada é executado. Usa o perfil e os ajustes; abra um '
                            'workspace para as regras do projeto.'
                      : 'Nada é executado. Usa o perfil, os ajustes e as '
                            'regras do projeto aberto: ',
                ),
                if (ws != null)
                  TextSpan(
                    text: ws.name,
                    style: _mono.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppColors.text,
                    ),
                  ),
                if (ws != null) const TextSpan(text: '.'),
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
                    Text(
                      p.text,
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
          _ResultBox(decision: d),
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
          'parte com a regra que decidiu.',
          style: _muted,
        ),
      ],
    );
  }
}

class _ResultBox extends StatelessWidget {
  const _ResultBox({required this.decision});

  final PermissionDecision decision;

  @override
  Widget build(BuildContext context) {
    final l = decision.level;
    final (_, bg, border) = levelColors(l);
    final n = decision.parts.length;
    final message = decision.message;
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
              'O conferente lê antes: se achar seguro, roda; se achar '
                  'perigoso, mostra o cartão com o parecer.',
            PermissionLevel.ask =>
              'O app mostra o cartão de aprovação e espera você.',
            PermissionLevel.humanOnly =>
              'O app recusa sem cartão. O agente recebe:',
          }, style: _secondary),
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
                message,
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
                  command,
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
