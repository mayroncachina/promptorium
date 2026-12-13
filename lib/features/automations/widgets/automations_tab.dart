// SPEC-120 T5 · Projeto › Automações (R13, R17, R18, R18b): as regras do
// projeto com o interruptor desta máquina, o gasto do dia e a última
// execução; ao lado, o gasto por regras, os pedidos, a pausa e os modelos.
// A regra nova ou alterada no projeto abre o painel "Ligar nesta máquina?".
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../activities/automation_pause.dart';
import '../../sessions/widgets/session_style.dart'
    show AmberButton, SmallButton;
import '../automation_engine.dart' show AutomationWaiting;
import '../automation_rule.dart';
import '../automation_store.dart';
import '../automation_switches.dart';
import '../automation_templates.dart';
import '../automations_backend.dart';
import 'automation_dialogs.dart';
import 'automation_history.dart';
import 'automation_request_card.dart';
import 'automation_style.dart';
import 'rule_editor.dart';
import 'rule_preview.dart';

/// The side panel goes under the main column below this width.
const automationsSplitBreakpoint = 1000.0;

sealed class _Page {
  const _Page();
}

class _List extends _Page {
  const _List();
}

class _Editor extends _Page {
  const _Editor(this.rule, {this.isNew = false});
  final AutomationRule? rule;
  final bool isNew;
}

class _History extends _Page {
  const _History();
}

/// The side shows "Ligar nesta máquina?" for this rule.
class _Review extends _Page {
  const _Review(this.ruleId);
  final String ruleId;
}

class AutomationsTab extends ConsumerStatefulWidget {
  const AutomationsTab({super.key, required this.workspace, this.now});

  final Workspace workspace;

  /// Fixed in tests and prints.
  final DateTime? now;

  @override
  ConsumerState<AutomationsTab> createState() => _AutomationsTabState();
}

class _AutomationsTabState extends ConsumerState<AutomationsTab> {
  _Page _page = const _List();

  Workspace get _ws => widget.workspace;

  /// M1: the tab follows config.yml (a rule by hand, a teammate's commit).
  late AutomationsFileWatch _watch;

  @override
  void initState() {
    super.initState();
    _watch = AutomationsFileWatch(_ws.path, _onFileChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumeRequest());
  }

  @override
  void didUpdateWidget(AutomationsTab old) {
    super.didUpdateWidget(old);
    if (old.workspace.path != _ws.path) {
      _watch.dispose();
      _watch = AutomationsFileWatch(_ws.path, _onFileChanged);
    }
  }

  @override
  void dispose() {
    _watch.dispose();
    super.dispose();
  }

  void _onFileChanged() {
    if (mounted) _reload();
  }

  void _consumeRequest() {
    if (!mounted) return;
    final p = ref.read(automationsRequestProvider.notifier).consume();
    if (p == AutomationsPage.history) setState(() => _page = const _History());
    if (p == AutomationsPage.rules) setState(() => _page = const _List());
  }

  void _reload() => ref
    ..invalidate(automationsViewProvider(_ws))
    ..invalidate(automationRunsProvider(_ws))
    ..invalidate(automationAllViewsProvider);

  Future<void> _newRule(AutomationsView view, {String? template}) async {
    final choice = await showAutomationTemplatesDialog(
      context,
      selected: template,
    );
    if (choice == null || !mounted) return;
    final t = choice.template;
    setState(
      () => _page = _Editor(
        t == null
            ? null
            : automationRuleFromTemplate(t, [
                for (final s in view.statuses) ?s.entry.id,
              ]),
        isNew: true,
      ),
    );
  }

  Future<void> _useTemplate(AutomationsView view, AutomationTemplate t) =>
      Future(
        () => setState(
          () => _page = _Editor(
            automationRuleFromTemplate(t, [
              for (final s in view.statuses) ?s.entry.id,
            ]),
            isNew: true,
          ),
        ),
      );

  Future<void> _convert(AutomationsView view) async {
    final mode = await showAutomationConvertDialog(context, view.legacy);
    if (mode == null || !mounted) return;
    await ref
        .read(automationsBackendProvider)
        .convertLegacy(_ws, fixCiMode: mode);
    _reload();
  }

  Future<void> _setEnabled(AutomationRule rule, bool on) async {
    await ref.read(automationsBackendProvider).setEnabled(_ws, rule, on);
    _reload();
    if (_page is _Review) setState(() => _page = const _List());
  }

  Future<void> _remove(String id) async {
    await ref.read(automationsBackendProvider).remove(_ws, id);
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(automationsRequestProvider, (_, p) {
      if (p != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _consumeRequest());
      }
    });
    final async = ref.watch(automationsViewProvider(_ws));
    final view = async.value;
    if (view == null) {
      return Center(
        key: const ValueKey('automations-tab'),
        child: async.hasError
            ? Text(
                'Não deu para ler as automações: ${async.error}',
                style: const TextStyle(color: AppColors.red),
              )
            : const CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final now = widget.now ?? DateTime.now();
    final page = _page;
    final Widget body = switch (page) {
      _Editor(:final rule, :final isNew) => RuleEditor(
        key: ValueKey('editor-${rule?.id}'),
        workspace: _ws,
        initial: rule,
        isNew: isNew,
        takenIds: [for (final s in view.statuses) ?s.entry.id],
        onClose: () {
          _reload();
          setState(() => _page = const _List());
        },
      ),
      _History() => AutomationHistoryView(
        workspace: _ws,
        now: now,
        onBack: () => setState(() => _page = const _List()),
      ),
      _List() || _Review() => _split(
        main: _main(view, now),
        side: _sideOf(view, now, page),
      ),
    };
    return KeyedSubtree(key: const ValueKey('automations-tab'), child: body);
  }

  Widget _sideOf(AutomationsView view, DateTime now, _Page page) {
    if (page is _Review) {
      final status = view.statuses
          .where((s) => s.entry.id == page.ruleId && s.entry.isValid)
          .firstOrNull;
      if (status != null) {
        return _ReviewPanel(
          workspace: _ws,
          status: status,
          onOff: () => _setEnabled(status.entry.rule!, false),
          onEdit: () => setState(() => _page = _Editor(status.entry.rule)),
          onOn: () => _setEnabled(status.entry.rule!, true),
        );
      }
    }
    return _Side(
      workspace: _ws,
      view: view,
      now: now,
      onTemplate: (t) => _useTemplate(view, t),
      onAllTemplates: () => _newRule(view),
      onChanged: _reload,
    );
  }

  Widget _split({required Widget main, required Widget side}) => LayoutBuilder(
    builder: (context, box) {
      const pad = EdgeInsets.fromLTRB(16, 16, 16, 24);
      if (box.maxWidth < automationsSplitBreakpoint) {
        return SingleChildScrollView(
          padding: pad,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [main, const SizedBox(height: 24), side],
          ),
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(padding: pad, child: main),
          ),
          Container(
            width: _page is _Review ? 456 : 340,
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: AppColors.border)),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: side,
            ),
          ),
        ],
      );
    },
  );

  Widget _main(AutomationsView view, DateTime now) {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final reviewing = _page is _Review ? (_page as _Review).ruleId : null;
    final banners = <Widget>[];
    for (final e in [
      for (final s in view.statuses)
        if (!s.entry.isValid) s.entry,
    ]) {
      banners.add(
        AutomationBanner(
          key: ValueKey('automation-error-${e.line}'),
          color: AppColors.red,
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: e.line > 0
                      ? 'Erro no config.yml, linha ${e.line}. '
                      : 'Erro no config.yml. ',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(
                  text:
                      'A regra ${e.id ?? 'sem id'} tem ${e.error}. Só ela '
                      'ficou desligada; as outras seguem.',
                ),
              ],
            ),
            style: const TextStyle(fontSize: 12, color: Color(0xFFFFB4AB)),
          ),
        ),
      );
    }
    for (final s in view.statuses) {
      final rule = s.entry.rule;
      if (rule == null || s.entry.id == reviewing) continue;
      if (s.isNewFromProject || s.isChangedInProject) {
        final changed = s.isChangedInProject;
        banners.add(
          AutomationBanner(
            key: ValueKey('automation-banner-${rule.id}'),
            color: changed ? AppColors.amber : AppColors.lilac,
            icon: Icons.upload_outlined,
            actions: [
              SmallButton(
                key: ValueKey('automation-banner-see-${rule.id}'),
                label: 'Ver regra',
                onTap: () => setState(() => _page = _Review(rule.id)),
              ),
              SmallButton(
                key: ValueKey('automation-banner-on-${rule.id}'),
                label: 'Ligar nesta máquina',
                color: AppColors.teal,
                border: const Color(0xFF2F6B5E),
                onTap: () => _setEnabled(rule, true),
              ),
            ],
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: changed
                        ? 'Regra alterada no projeto: revisar e ligar? '
                        : 'Regra nova do projeto: ligar? ',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(
                    text: changed
                        ? '“${rule.name}” mudou no repositório '
                              '(${s.changes.map((c) => c.label).join(', ')}). '
                              'Ficou desligada nesta máquina até você revisar.'
                        : '“${rule.name}” chegou pelo repositório. Fica '
                              'desligada nesta máquina até você ligar.',
                  ),
                ],
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        );
      }
    }
    if (view.legacy.isNotEmpty) {
      final n = view.legacy.length;
      banners.add(
        AutomationBanner(
          key: const ValueKey('automation-legacy'),
          color: AppColors.amber,
          actions: [
            SmallButton(
              key: const ValueKey('automation-legacy-convert'),
              label: 'Converter',
              onTap: () => _convert(view),
            ),
          ],
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: n == 1
                      ? '1 automático no formato antigo. '
                      : '$n automáticos no formato antigo. ',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.amber,
                  ),
                ),
                TextSpan(
                  text: [for (final i in view.legacy) automationLegacyKey(i)]
                      .join(' e '),
                  style: const TextStyle(fontFamily: AppFonts.mono),
                ),
                const TextSpan(
                  text: ' podem virar regras, com histórico, teto e pausa.',
                ),
              ],
            ),
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Text(
              'Automações',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'quando X acontecer, faça Y · rodam só com o app aberto',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ),
            SmallButton(
              key: const ValueKey('automations-history'),
              label: 'Histórico',
              onTap: () => setState(() => _page = const _History()),
            ),
            const SizedBox(width: 6),
            SmallButton(
              key: const ValueKey('automations-templates'),
              label: 'Modelos',
              onTap: () => _newRule(view),
            ),
            const SizedBox(width: 6),
            AmberButton(
              key: const ValueKey('automations-new'),
              label: 'Nova regra',
              onTap: () => _newRule(view),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final b in banners) ...[b, const SizedBox(height: 8)],
        if (view.statuses.isEmpty)
          _Empty(onTemplate: (t) => _useTemplate(view, t))
        else
          AutomationBox(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                const _RuleRow.header(),
                for (final s in view.statuses)
                  _RuleRow(
                    status: s,
                    lastRun: s.entry.id == null
                        ? null
                        : view.lastRuns[s.entry.id],
                    spent: view.spentToday[s.entry.id] ?? 0,
                    waiting: view.requests
                        .where((r) => r.ruleId == s.entry.id)
                        .firstOrNull,
                    highlighted: s.entry.id == reviewing,
                    now: now,
                    onToggle: (on) => s.entry.rule == null
                        ? null
                        : on && (s.isNewFromProject || s.isChangedInProject)
                        ? setState(() => _page = _Review(s.entry.id!))
                        : _setEnabled(s.entry.rule!, on),
                    onEdit: s.entry.rule == null
                        ? null
                        : () => setState(() => _page = _Editor(s.entry.rule)),
                    onHistory: () => setState(() => _page = const _History()),
                    onRemove: s.entry.id == null
                        ? null
                        : () => _remove(s.entry.id!),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text.rich(
          const TextSpan(
            children: [
              TextSpan(text: 'As regras ficam em '),
              TextSpan(
                text: '.promptorium/config.yml › automacoes:',
                style: TextStyle(fontFamily: AppFonts.mono),
              ),
              TextSpan(
                text:
                    ' e vão com o repositório. Ligada ou desligada vale só '
                    'nesta máquina.',
              ),
            ],
          ),
          style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
        ),
      ],
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onTemplate});

  final void Function(AutomationTemplate) onTemplate;

  @override
  Widget build(BuildContext context) => AutomationBox(
    key: const ValueKey('automations-empty'),
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Nenhuma regra neste projeto.',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        const Text(
          'Uma regra diz o que o app faz sozinho quando algo acontece: '
          'quando a main avançar, faça o bug finder; quando o CI falhar, '
          'pergunte se corrige. Comece por um modelo.',
          style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final t in automationSideTemplates)
              SmallButton(
                key: ValueKey('automations-empty-${t.id}'),
                label: t.rule.name,
                onTap: () => onTemplate(t),
              ),
          ],
        ),
      ],
    ),
  );
}

// --- the rows ---------------------------------------------------------------------------

class _RuleRow extends StatelessWidget {
  const _RuleRow({
    required AutomationRuleStatus this.status,
    required this.lastRun,
    required this.spent,
    required this.waiting,
    required this.highlighted,
    required DateTime this.now,
    required this.onToggle,
    required this.onEdit,
    required this.onHistory,
    required this.onRemove,
  }) : header = false;

  const _RuleRow.header()
    : status = null,
      lastRun = null,
      spent = 0,
      waiting = null,
      highlighted = false,
      now = null,
      onToggle = null,
      onEdit = null,
      onHistory = null,
      onRemove = null,
      header = true;

  final AutomationRuleStatus? status;
  final AutomationRunRecord? lastRun;
  final int spent;
  final AutomationRequest? waiting;
  final bool highlighted;
  final DateTime? now;
  final void Function(bool on)? onToggle;
  final VoidCallback? onEdit;
  final VoidCallback? onHistory;
  final VoidCallback? onRemove;
  final bool header;

  @override
  Widget build(BuildContext context) {
    const head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: .6,
      color: AppColors.textSecondary,
    );
    Widget cells(List<Widget> c) => Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(width: 50, child: c[0]),
        Expanded(flex: 5, child: c[1]),
        const SizedBox(width: 12),
        SizedBox(width: 110, child: c[2]),
        const SizedBox(width: 12),
        SizedBox(width: 150, child: c[3]),
        const SizedBox(width: 12),
        SizedBox(width: 160, child: c[4]),
        SizedBox(width: 32, child: c[5]),
      ],
    );
    if (header) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.border)),
        ),
        child: cells(const [
          SizedBox(),
          Text('REGRA', style: head),
          Text('MODO', style: head),
          Text('GASTO HOJE', style: head),
          Text('ÚLTIMA EXECUÇÃO', style: head),
          SizedBox(),
        ]),
      );
    }
    final s = status!;
    final rule = s.entry.rule;
    final id = s.entry.id ?? 'linha-${s.entry.line}';
    final on = s.enabledHere;
    final dim = !on;
    const small = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);

    final Widget name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              rule?.name ?? s.entry.name ?? s.entry.id ?? 'Regra sem id',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: dim && !s.isNewFromProject && !s.isChangedInProject
                    ? AppColors.textSecondary
                    : AppColors.text,
              ),
            ),
            if (s.isNewFromProject)
              const AutomationTag('nova do projeto', color: AppColors.lilac),
            if (s.isChangedInProject)
              const AutomationTag(
                'alterada no projeto',
                color: AppColors.amber,
              ),
          ],
        ),
        const SizedBox(height: 4),
        if (rule != null)
          AutomationSentence(rule)
        else
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: s.entry.error ?? 'inválida',
                  style: const TextStyle(color: AppColors.red),
                ),
                const TextSpan(text: ' · corrija no config.yml'),
              ],
            ),
            style: small,
          ),
      ],
    );

    final Widget mode = Align(
      alignment: Alignment.centerLeft,
      child: rule == null
          ? const AutomationModeTag.error()
          : AutomationModeTag(
              rule.mode,
              off: s.isNewFromProject || s.isChangedInProject,
            ),
    );

    final Widget spend;
    if (rule == null || !on) {
      spend = const Text('—', style: small);
    } else if (!rule.action.usesTokens) {
      spend = const Text('sem agente', style: small);
    } else {
      final full = spent >= rule.dailyCap;
      spend = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: automationTokens(spent),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                TextSpan(
                  text: ' de ${automationTokens(rule.dailyCap)}',
                  style: small,
                ),
              ],
            ),
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 5),
          AutomationBar(
            value: spent / rule.dailyCap,
            color: full ? AppColors.lilac : AppColors.teal,
          ),
        ],
      );
    }

    final Widget last;
    if (waiting != null) {
      last = _LastRun(
        when: automationWhen(waiting!.createdAt, now!),
        what:
            'esperando você · ${waiting!.target.specCode ?? waiting!.summary}',
        color: AppColors.amber,
      );
    } else if (lastRun case final r?) {
      last = _LastRun(
        when: automationWhen(r.startedAt, now!),
        what: [
          if (r.origin == AutomationRunOrigin.recovered) 'recuperada',
          if (r.result == AutomationRunResult.held)
            'em espera até amanhã'
          else if (r.origin != AutomationRunOrigin.recovered &&
              !(r.detail?.startsWith(r.result.label) ?? false))
            r.result.label,
          if (r.events > 1) '${r.events} eventos',
          if (r.detail != null && r.result != AutomationRunResult.held)
            r.detail!,
        ].join(' · '),
        color: switch (r.result) {
          AutomationRunResult.held => AppColors.lilac,
          AutomationRunResult.failed => AppColors.red,
          AutomationRunResult.capped => AppColors.amber,
          _ => AppColors.textSecondary,
        },
      );
    } else {
      last = _LastRun(
        when: 'nunca rodou',
        what: on ? '' : 'desligada nesta máquina',
        color: AppColors.textSecondary,
        dimWhen: true,
      );
    }

    final Widget menu = PopupMenuButton<String>(
      key: ValueKey('automation-menu-$id'),
      tooltip: 'Mais',
      color: AppColors.panelSolid,
      icon: const Icon(
        Icons.more_vert,
        size: 16,
        color: AppColors.textSecondary,
      ),
      onSelected: (v) => switch (v) {
        'editar' => onEdit?.call(),
        'historico' => onHistory?.call(),
        'remover' => onRemove?.call(),
        _ => null,
      },
      itemBuilder: (_) => [
        if (onEdit != null)
          const PopupMenuItem(value: 'editar', child: Text('Editar')),
        const PopupMenuItem(value: 'historico', child: Text('Histórico')),
        if (onRemove != null)
          const PopupMenuItem(
            value: 'remover',
            child: Text('Remover do projeto'),
          ),
      ],
    );

    return InkWell(
      key: ValueKey('automation-rule-$id'),
      onTap: onEdit,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: highlighted ? const Color(0x1AC79BF2) : null,
          border: Border(
            bottom: const BorderSide(color: Color(0xFF1E232C)),
            left: BorderSide(
              color: highlighted ? AppColors.lilac : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: cells([
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.scale(
              scale: .75,
              child: Switch(
                key: ValueKey('automation-switch-$id'),
                value: on,
                onChanged: rule == null || onToggle == null
                    ? null
                    : (v) => onToggle!(v),
              ),
            ),
          ),
          name,
          mode,
          spend,
          last,
          menu,
        ]),
      ),
    );
  }
}

class _LastRun extends StatelessWidget {
  const _LastRun({
    required this.when,
    required this.what,
    required this.color,
    this.dimWhen = false,
  });

  final String when;
  final String what;
  final Color color;
  final bool dimWhen;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        when,
        style: TextStyle(
          fontSize: 12,
          color: dimWhen ? AppColors.textSecondary : AppColors.text,
        ),
      ),
      if (what.isNotEmpty)
        Text(
          what,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11.5, color: color),
        ),
    ],
  );
}

// --- the side ---------------------------------------------------------------------------

class _Side extends ConsumerWidget {
  const _Side({
    required this.workspace,
    required this.view,
    required this.now,
    required this.onTemplate,
    required this.onAllTemplates,
    required this.onChanged,
  });

  final Workspace workspace;
  final AutomationsView view;
  final DateTime now;
  final void Function(AutomationTemplate) onTemplate;
  final VoidCallback onAllTemplates;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const muted = TextStyle(fontSize: 11.5, color: AppColors.textSecondary);
    final paused = ref.watch(automationsPausedViewProvider);
    final ran = view.spentToday.values.where((t) => t > 0).length;
    final quota = view.quotaUsed;
    final rules = view.rules;
    final caps = {for (final r in rules) r.id: r.tokenCap};
    final waiting = view.waiting.where((w) => w.events > 0).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AutomationBox(
          key: const ValueKey('automations-today'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AutomationLabel('Hoje, por regras'),
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: automationTokens(view.spentTotal),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    TextSpan(
                      text:
                          '  tokens · ${ran == 1 ? '1 regra rodou' : '$ran regras rodaram'}',
                      style: muted,
                    ),
                  ],
                ),
              ),
              if (quota != null) ...[
                const SizedBox(height: 10),
                AutomationBar(
                  value: quota,
                  color: quota > 0.8 ? AppColors.amber : AppColors.teal,
                ),
                const SizedBox(height: 8),
                Text(
                  'Janela de 5 h em ${(quota * 100).round()}%. Acima de 80%, '
                  'as execuções esperam a renovação.',
                  style: muted,
                ),
              ],
            ],
          ),
        ),
        if (view.requests.isNotEmpty) ...[
          const SizedBox(height: 12),
          AutomationBox(
            key: const ValueKey('automations-needs-you'),
            color: const Color(0xFF201A10),
            border: const Color(0xFF5C4520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: AutomationLabel(
                        'Precisa de você · ${view.requests.length}',
                      ),
                    ),
                    const AutomationTag('Perguntar', color: AppColors.amber),
                  ],
                ),
                for (final r in view.requests) ...[
                  const SizedBox(height: 10),
                  AutomationRequestCard(
                    workspace: workspace,
                    request: r,
                    compact: true,
                    tokenCap: caps[r.ruleId],
                    now: now,
                  ),
                ],
              ],
            ),
          ),
        ],
        if (waiting.isNotEmpty) ...[
          const SizedBox(height: 12),
          AutomationWaitingCard(
            workspace: workspace,
            waiting: waiting,
            rules: rules,
            paused: paused,
            onChanged: onChanged,
          ),
        ],
        const SizedBox(height: 12),
        AutomationBox(
          key: const ValueKey('automations-pause'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    paused ? Icons.pause : Icons.circle,
                    size: paused ? 12 : 8,
                    color: paused ? AppColors.amber : AppColors.teal,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      paused ? 'Automáticos pausados' : 'Automáticos ligados',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  SmallButton(
                    key: const ValueKey('automations-pause-toggle'),
                    label: paused
                        ? 'Retomar automáticos'
                        : 'Pausar automáticos',
                    onTap: () => ref
                        .read(automationPausedProvider.notifier)
                        .set(!paused),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Segura todas as regras, o Autopilot e o Corrigir CI. Os '
                'eventos continuam anotados. A pausa também fica em '
                'Atividades.',
                style: muted,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        AutomationBox(
          key: const ValueKey('automations-templates-side'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AutomationLabel('Modelos prontos'),
              const SizedBox(height: 8),
              for (final t in automationSideTemplates)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          t.rule.name,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                      // M8: the rule of the file that does it says whether
                      // it is in use (on here) or only in the file.
                      if (automationTemplateRule(
                            t,
                            view.statuses,
                            (s) => s.entry.rule,
                          )
                          case final s?)
                        Tooltip(
                          message: automationTemplateUseTip(t, s.entry.rule!),
                          child: s.enabledHere
                              ? AutomationTag(
                                  automationTemplateUseLabel(t, s.entry.rule!),
                                  color: AppColors.teal,
                                )
                              : const AutomationTag(
                                  'no arquivo · desligada',
                                  color: AppColors.textSecondary,
                                ),
                        )
                      else
                        SmallButton(
                          key: ValueKey('automations-use-${t.id}'),
                          label: 'usar',
                          height: 24,
                          onTap: () => onTemplate(t),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: SmallButton(
                  key: const ValueKey('automations-all-templates'),
                  label: 'Ver todos os modelos',
                  onTap: onAllTemplates,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// R11 · "N eventos esperando", with "Rodar agora" and "Descartar" (also in
/// Atividades, after "Retomar automáticos").
class AutomationWaitingCard extends ConsumerWidget {
  const AutomationWaitingCard({
    super.key,
    required this.workspace,
    required this.waiting,
    required this.rules,
    required this.paused,
    required this.onChanged,
  });

  final Workspace workspace;
  final List<AutomationWaiting> waiting;
  final List<AutomationRule> rules;
  final bool paused;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = waiting.fold(0, (a, w) => a + w.events);
    final byId = {for (final r in rules) r.id: r};
    final backend = ref.read(automationsBackendProvider);
    Future<void> each(Future<void> Function(String id) f) async {
      for (final w in waiting) {
        await f(w.ruleId);
      }
      onChanged();
    }

    return AutomationBox(
      key: const ValueKey('automations-waiting'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            n == 1 ? '1 evento esperando' : '$n eventos esperando',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          const Text(
            'Chegaram enquanto os automáticos estavam pausados.',
            style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 8),
          for (final w in waiting)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${byId[w.ruleId]?.name ?? w.ruleId} · '
                      '${w.events == 1 ? '1 evento' : '${w.events} eventos'}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  if (byId[w.ruleId] case final r?) AutomationModeTag(r.mode),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  paused
                      ? 'Retome os automáticos para rodar.'
                      : 'Cada regra roda uma vez pelo que esperou.',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
              SmallButton(
                key: const ValueKey('automations-waiting-discard'),
                label: 'Descartar',
                onTap: () =>
                    each((id) => backend.discardWaiting(workspace, id)),
              ),
              const SizedBox(width: 8),
              AmberButton(
                key: const ValueKey('automations-waiting-run'),
                label: 'Rodar agora',
                onTap: paused
                    ? null
                    : () => each((id) => backend.runWaiting(workspace, id)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// --- "Ligar nesta máquina?" (R18, R18b) -------------------------------------------------------

class _ReviewPanel extends StatelessWidget {
  const _ReviewPanel({
    required this.workspace,
    required this.status,
    required this.onOff,
    required this.onEdit,
    required this.onOn,
  });

  final Workspace workspace;
  final AutomationRuleStatus status;
  final VoidCallback onOff;
  final VoidCallback onEdit;
  final VoidCallback onOn;

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final rule = status.entry.rule!;
    final changed = status.isChangedInProject;
    final pr =
        rule.event == AutomationEvent.ciFailed ||
        rule.event == AutomationEvent.prComment;
    Widget kv(String k, String v) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(child: Text(k, style: muted)),
          Text(v, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
    return Column(
      key: const ValueKey('automation-review'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AutomationTag(
            changed ? 'Regra alterada no projeto' : 'Regra nova do projeto',
            color: changed ? AppColors.amber : AppColors.lilac,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          changed ? 'Revisar e ligar?' : 'Ligar nesta máquina?',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          changed
              ? '“${rule.name}” mudou em .promptorium/config.yml desde que você '
                    'a ligou. Ela ficou desligada aqui até você revisar.'
              : 'Alguém commitou “${rule.name}” em .promptorium/config.yml. '
                    'Ela fica desligada aqui até você ligar.',
          style: muted,
        ),
        if (changed) ...[
          const SizedBox(height: 10),
          AutomationBanner(
            key: const ValueKey('automation-review-changes'),
            color: AppColors.amber,
            child: Text(
              'O que mudou: ${status.changes.map((c) => c.label).join(', ')}.',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
        const SizedBox(height: 12),
        AutomationBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  AutomationSentence(rule, showCap: false),
                  AutomationModeTag(rule.mode),
                  Text(automationCapLabel(rule), style: muted),
                ],
              ),
              if (rule.action.usesTokens)
                kv('Teto por dia', automationTokens(rule.dailyCap)),
              if (pr) kv('Só PRs que o app conhece', 'de specs e sessões'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        RulePreviewPanel(workspace: workspace, rule: rule, showYaml: false),
        const SizedBox(height: 12),
        AutomationYamlBlock(status.entry.source.split('\n')),
        const SizedBox(height: 10),
        Text(automationActionEffect(rule.action), style: muted),
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          children: [
            SmallButton(
              key: const ValueKey('automation-review-off'),
              label: 'Deixar desligada',
              height: 34,
              onTap: onOff,
            ),
            SmallButton(
              key: const ValueKey('automation-review-edit'),
              label: 'Editar antes',
              height: 34,
              onTap: onEdit,
            ),
            AmberButton(
              key: const ValueKey('automation-review-on'),
              label: 'Ligar nesta máquina',
              height: 34,
              onTap: onOn,
            ),
          ],
        ),
      ],
    );
  }
}
