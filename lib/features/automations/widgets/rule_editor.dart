// SPEC-120 T5 · O editor de regra (R14): uma frase em blocos, "Quando
// [evento] · se [condições] · faça [ação] · [modo] · até [teto]", com a
// prévia dos últimos 7 dias ao lado.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/theme/tokens.dart';
import '../../../ui/widgets/app_dialog.dart';
import '../../bugs/bug_contract.dart' show BugFocus, BugScanDepth;
import '../../bugs/widgets/bug_style.dart'
    show BugSegmented, BugToggleChip, bugFocusShort;
import '../../sessions/widgets/session_style.dart'
    show AmberButton, SmallButton;
import '../automation_rule.dart';
import '../automations_backend.dart';
import 'automation_request_card.dart' show automationActionEffect;
import 'automation_style.dart';
import 'rule_preview.dart';

/// Why an action is not offered for an event (R4): "pede spec".
String? automationActionBlock(AutomationAction a, AutomationEvent e) {
  if (a.allows(e)) return null;
  return switch (a) {
    AutomationAction.critique => 'pede spec criada',
    AutomationAction.review => 'pede spec',
    AutomationAction.fixCi || AutomationAction.rerunCi => 'pede CI falhou',
    _ => 'não vale aqui',
  };
}

/// The tag of an allowed action: `só lê`, `sem tokens`, `mexe no PR`.
String automationActionKindTag(AutomationAction a) => !a.usesTokens
    ? 'sem tokens'
    : a.touchesPr
    ? 'mexe no PR'
    : 'só lê';

/// Where the bug finder looks, by event (R4: the scope comes from the event).
String automationScopeOf(AutomationEvent e) => switch (e) {
  AutomationEvent.merge => 'as mudanças do merge (vem do evento)',
  AutomationEvent.newTag => 'as mudanças desde a tag anterior',
  AutomationEvent.schedule => 'as mudanças da semana',
  AutomationEvent.issueClosed ||
  AutomationEvent.specCreated => 'os arquivos da spec',
  _ => 'o que o evento traz',
};

class RuleEditor extends ConsumerStatefulWidget {
  const RuleEditor({
    super.key,
    required this.workspace,
    required this.takenIds,
    required this.onClose,
    this.initial,
    this.isNew = false,
  });

  final Workspace workspace;

  /// The rule edited, or the template a new one starts from.
  final AutomationRule? initial;

  /// The rule is not in the file yet (a template or "Começar em branco").
  final bool isNew;

  /// The ids in the file (a new rule gets one not among them).
  final Iterable<String> takenIds;

  /// Called after "Cancelar" and after saving.
  final VoidCallback onClose;

  @override
  ConsumerState<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends ConsumerState<RuleEditor> {
  late final TextEditingController _name;
  late final TextEditingController _cap;
  late final TextEditingController _daily;
  late AutomationEvent _event;
  late AutomationAction _action;
  late AutomationConditions _conds;
  late AutomationParams _params;
  late AutomationMode _mode;
  var _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final r = widget.initial;
    _name = TextEditingController(text: r?.name ?? '');
    _event = r?.event ?? AutomationEvent.merge;
    _action = r?.action ?? AutomationAction.bugFinder;
    _conds = r?.conditions ?? const AutomationConditions();
    _params = r?.params ?? const AutomationParams();
    _mode = r?.mode ?? _action.defaultMode;
    _cap = TextEditingController(
      text: '${(r?.tokenCap ?? AutomationRule.defaultTokenCap) ~/ 1000}',
    );
    _daily = TextEditingController(
      text: '${(r?.dailyCap ?? AutomationRule.defaultDailyCap) ~/ 1000}',
    );
    _name.addListener(_changed);
    _cap.addListener(_changed);
    _daily.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    _name.dispose();
    _cap.dispose();
    _daily.dispose();
    super.dispose();
  }

  bool get _editing => widget.initial != null && !widget.isNew;

  String get _id {
    if (_editing) return widget.initial!.id;
    final name = _name.text.trim();
    // A template keeps its id while its name is kept (the box "Depois do
    // merge" of the Bugs tab finds `bugs-apos-merge`, not one named after
    // "Bugs depois do merge").
    if (widget.initial case final t?
        when name == t.name.trim() && !widget.takenIds.contains(t.id)) {
      return t.id;
    }
    return AutomationRule.idFor(
      name.isEmpty ? (widget.initial?.id ?? 'regra') : name,
      widget.takenIds,
    );
  }

  int _thousands(TextEditingController c, int fallback) {
    final n = int.tryParse(c.text.trim());
    return n == null ? fallback : n * 1000;
  }

  AutomationRule get _rule => AutomationRule(
    id: _id,
    name: _name.text.trim().isEmpty ? _id : _name.text.trim(),
    event: _event,
    action: _action,
    // Only the keys of the event are kept (R3).
    conditions: _conditionsFor(_event, _conds),
    params: _action == AutomationAction.bugFinder
        ? _params
        : const AutomationParams(),
    mode: _mode,
    tokenCap: _thousands(_cap, AutomationRule.defaultTokenCap),
    dailyCap: _thousands(_daily, AutomationRule.defaultDailyCap),
  );

  static AutomationConditions _conditionsFor(
    AutomationEvent e,
    AutomationConditions c,
  ) => switch (e) {
    AutomationEvent.merge => AutomationConditions(paths: c.paths),
    AutomationEvent.newTag => AutomationConditions(
      paths: c.paths,
      tagPattern: c.tagPattern,
    ),
    AutomationEvent.issueClosed => AutomationConditions(
      labels: c.labels,
      closeReason: c.closeReason,
    ),
    AutomationEvent.ciFailed => AutomationConditions(jobs: c.jobs),
    AutomationEvent.prComment => AutomationConditions(
      author: c.author,
      changesRequested: c.changesRequested,
    ),
    AutomationEvent.specCreated => AutomationConditions(specTypes: c.specTypes),
    AutomationEvent.schedule => AutomationConditions(
      cadence: c.cadence ?? AutomationCadence.weekly,
      weekday: c.effectiveCadence == AutomationCadence.daily
          ? null
          : c.effectiveWeekday,
      hour: c.effectiveHour,
      minute: c.minute,
    ),
  };

  void _setEvent(AutomationEvent e) => setState(() {
    _event = e;
    if (!_action.allows(e)) {
      _action = AutomationAction.bugFinder.allows(e)
          ? AutomationAction.bugFinder
          : AutomationAction.values.firstWhere((a) => a.allows(e));
      _mode = _action.defaultMode;
    }
  });

  void _setAction(AutomationAction a) => setState(() {
    if (a.touchesPr != _action.touchesPr) _mode = a.defaultMode;
    _action = a;
  });

  Future<void> _save() async {
    final cap = int.tryParse(_cap.text.trim());
    final daily = int.tryParse(_daily.text.trim());
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Dê um nome à regra.');
      return;
    }
    // D3: no rule without a cap.
    if (cap == null || daily == null || cap < 1 || daily < 1) {
      setState(() => _error = 'Os tetos precisam ser de 1 mil tokens ou mais.');
      return;
    }
    if (!await _confirmEventChange()) return;
    if (!mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(automationsBackendProvider)
          .save(widget.workspace, _rule, enabledHere: true);
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
      return;
    }
    if (!mounted) return;
    ref.invalidate(automationsViewProvider(widget.workspace));
    widget.onClose();
  }

  /// M3: a rule on here that changes its event starts over: the point it
  /// would continue from and its events waiting are of the old event. Says
  /// so before saving (another cap, a rename or new conditions keep them).
  Future<bool> _confirmEventChange() async {
    final before = widget.initial;
    if (!_editing || before == null || before.event == _event) return true;
    final view = ref.read(automationsViewProvider(widget.workspace)).value;
    final on =
        view?.statuses.any((s) => s.entry.id == before.id && s.enabledHere) ??
        false;
    if (!on) return true;
    final waiting =
        view?.waiting
            .where((w) => w.ruleId == before.id)
            .fold<int>(0, (n, w) => n + w.events) ??
        0;
    return await showAppDialog<bool>(
          context: context,
          barrierColor: AppColors.scrim,
          builder: (context) => AlertDialog(
            key: const ValueKey('automation-editor-event-change'),
            backgroundColor: AppColors.panel,
            title: const Text(
              'Trocar o evento da regra?',
              style: TextStyle(fontSize: 15),
            ),
            content: Text(
              [
                'A regra passa de “${before.event.label}” para '
                    '“${_event.label}” e recomeça: o ponto de onde ela '
                    'continuaria é descartado',
                if (waiting > 0)
                  ', com ${waiting == 1 ? '1 evento esperando' : '$waiting eventos esperando'}',
                '. Ela só olha o que acontecer daqui em diante.',
              ].join(),
              style: const TextStyle(
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                key: const ValueKey('automation-editor-event-change-go'),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Trocar e salvar'),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final rule = _rule;
    final main = _main(rule);
    return LayoutBuilder(
      builder: (context, box) {
        final side = RulePreviewPanel(workspace: widget.workspace, rule: rule);
        if (box.maxWidth < 1000) {
          return SingleChildScrollView(
            key: const ValueKey('automation-editor'),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [main, const SizedBox(height: 24), side],
            ),
          );
        }
        return Row(
          key: const ValueKey('automation-editor'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                child: main,
              ),
            ),
            Container(
              width: 400,
              decoration: const BoxDecoration(
                border: Border(left: BorderSide(color: AppColors.border)),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: side,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _main(AutomationRule rule) {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            InkWell(
              onTap: widget.onClose,
              child: const Text('Automações ›', style: muted),
            ),
            const SizedBox(width: 6),
            Text(
              _editing ? 'Editar regra' : 'Nova regra',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            SmallButton(
              key: const ValueKey('automation-editor-cancel'),
              label: 'Cancelar',
              onTap: widget.onClose,
            ),
            const SizedBox(width: 8),
            AmberButton(
              key: const ValueKey('automation-editor-save'),
              label: 'Salvar regra',
              busy: _saving,
              onTap: _save,
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            _error!,
            key: const ValueKey('automation-editor-error'),
            style: const TextStyle(fontSize: 12, color: AppColors.red),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            const SizedBox(width: 54, child: Text('Nome', style: muted)),
            SizedBox(
              width: 360,
              child: TextField(
                key: const ValueKey('automation-editor-name'),
                controller: _name,
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Bugs depois do merge',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              'id ${rule.id}',
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _sentence(rule),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 250, child: _actions()),
              const SizedBox(width: 12),
              Expanded(child: _actionParams()),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _conditions()),
              const SizedBox(width: 12),
              Expanded(child: _modeBox()),
              const SizedBox(width: 12),
              Expanded(child: _caps()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sentence(AutomationRule rule) {
    const word = TextStyle(fontSize: 15, color: AppColors.textSecondary);
    final conds = automationConditionLabels(rule);
    return AutomationBox(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Quando', style: word),
          PopupMenuButton<AutomationEvent>(
            key: const ValueKey('automation-editor-event'),
            tooltip: 'Evento',
            color: AppColors.panelSolid,
            onSelected: _setEvent,
            itemBuilder: (_) => [
              for (final e in AutomationEvent.values)
                PopupMenuItem(
                  key: ValueKey('automation-event-${e.key}'),
                  value: e,
                  child: Text(e.label),
                ),
            ],
            child: AutomationBlock(
              automationEventLabel(rule),
              kind: AutomationBlockKind.event,
              big: true,
            ),
          ),
          if (conds.isNotEmpty) ...[
            const Text('se', style: word),
            for (final c in conds)
              AutomationBlock(
                c,
                kind: AutomationBlockKind.condition,
                big: true,
              ),
          ],
          const Text('faça', style: word),
          AutomationBlock(
            automationActionLabel(rule),
            kind: AutomationBlockKind.action,
            big: true,
            selected: true,
          ),
          const Text('·', style: word),
          AutomationBlock(
            rule.mode.label,
            big: true,
            onTap: () => setState(
              () => _mode = _mode == AutomationMode.automatic
                  ? AutomationMode.ask
                  : AutomationMode.automatic,
            ),
          ),
          if (rule.action.usesTokens) ...[
            const Text('até', style: word),
            AutomationBlock(
              '${automationTokens(rule.tokenCap)} tokens',
              big: true,
            ),
          ] else
            const Text('sem tokens', style: word),
        ],
      ),
    );
  }

  Widget _actions() => AutomationBox(
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: AutomationLabel('Faça · para ${_event.label}'),
        ),
        // The ones that fit the event first (R4).
        for (final a in [
          for (final a in AutomationAction.values)
            if (a.allows(_event)) a,
          for (final a in AutomationAction.values)
            if (!a.allows(_event)) a,
        ])
          _ActionRow(
            action: a,
            selected: a == _action,
            blocked: automationActionBlock(a, _event),
            onTap: () => _setAction(a),
          ),
      ],
    ),
  );

  Widget _actionParams() {
    const muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    Widget line(String label, Widget child) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          SizedBox(width: 100, child: Text(label, style: muted)),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: child),
          ),
        ],
      ),
    );
    return AutomationBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AutomationLabel(_action.label),
          const SizedBox(height: 12),
          if (_action == AutomationAction.bugFinder) ...[
            line(
              'Profundidade',
              BugSegmented<BugScanDepth>(
                keyPrefix: 'automation-depth',
                keyOf: (d) => d.key,
                values: const [BugScanDepth.quick, BugScanDepth.standard],
                selected: _params.effectiveDepth,
                label: (d) => d == BugScanDepth.quick ? 'Rápida' : 'Padrão',
                onChanged: (d) => setState(
                  () => _params = AutomationParams(
                    depth: d,
                    focuses: _params.focuses,
                  ),
                ),
              ),
            ),
            line(
              'Focos',
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final f in BugFocus.values)
                    BugToggleChip(
                      label: bugFocusShort(f),
                      on: _params.focuses.contains(f),
                      check: false,
                      onTap: () => setState(() {
                        final list = [..._params.focuses];
                        list.contains(f) ? list.remove(f) : list.add(f);
                        _params = AutomationParams(
                          depth: _params.depth,
                          focuses: list,
                        );
                      }),
                    ),
                ],
              ),
            ),
            line(
              'Escopo',
              Text(
                automationScopeOf(_event),
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            const Text(
              'Nunca prova com teste e nunca descarta achado. O que achar '
              'aparece na aba Bugs. Sem foco marcado, valem os focos do '
              'projeto.',
              style: muted,
            ),
          ] else
            Text(automationActionEffect(_action), style: muted),
        ],
      ),
    );
  }

  Widget _conditions() {
    const muted = TextStyle(fontSize: 11.5, color: AppColors.textMuted);
    final c = _conds;
    void set(AutomationConditions n) => setState(() => _conds = n);
    final children = <Widget>[
      const AutomationLabel('Se · condições'),
      const SizedBox(height: 10),
    ];
    switch (_event) {
      case AutomationEvent.merge:
      case AutomationEvent.newTag:
        if (_event == AutomationEvent.newTag) {
          children.add(
            _TextCondition(
              key: const ValueKey('automation-cond-tag'),
              label: 'Tag',
              hint: 'v*',
              value: c.tagPattern ?? '',
              onChanged: (v) => set(
                c.copyWith(tagPattern: () => v.trim().isEmpty ? null : v),
              ),
            ),
          );
          children.add(const SizedBox(height: 8));
        }
        children
          ..add(
            _ListCondition(
              key: const ValueKey('automation-cond-paths'),
              values: c.paths,
              add: '+ caminho',
              onChanged: (v) => set(c.copyWith(paths: v)),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            const Text(
              'Opcional. Sem caminho, toda mudança conta.',
              style: muted,
            ),
          );
      case AutomationEvent.issueClosed:
        children
          ..add(
            _ListCondition(
              key: const ValueKey('automation-cond-labels'),
              values: c.labels,
              add: '+ label',
              onChanged: (v) => set(c.copyWith(labels: v)),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            BugSegmented<AutomationCloseReason?>(
              keyPrefix: 'automation-cond-reason',
              keyOf: (r) => r?.key ?? 'qualquer',
              values: const [
                null,
                AutomationCloseReason.done,
                AutomationCloseReason.cancelled,
              ],
              selected: c.closeReason,
              label: (r) => switch (r) {
                null => 'Qualquer',
                AutomationCloseReason.done => 'Concluída',
                AutomationCloseReason.cancelled => 'Cancelada',
              },
              onChanged: (r) => set(c.copyWith(closeReason: () => r)),
            ),
          );
      case AutomationEvent.ciFailed:
        children
          ..add(
            _ListCondition(
              key: const ValueKey('automation-cond-jobs'),
              values: c.jobs,
              add: '+ job',
              onChanged: (v) => set(c.copyWith(jobs: v)),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            const Text(
              'Opcional. Sem job, qualquer falha conta.',
              style: muted,
            ),
          );
      case AutomationEvent.prComment:
        children
          ..add(
            BugSegmented<String>(
              keyPrefix: 'automation-cond-author',
              values: const [
                AutomationConditions.authorNotMe,
                AutomationConditions.authorAnyone,
              ],
              selected: c.author == AutomationConditions.authorAnyone
                  ? AutomationConditions.authorAnyone
                  : AutomationConditions.authorNotMe,
              label: (a) =>
                  a == AutomationConditions.authorNotMe ? 'Não eu' : 'Qualquer',
              onChanged: (a) => set(c.copyWith(author: a)),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            BugToggleChip(
              key: const ValueKey('automation-cond-changes'),
              label: 'Só review pedindo mudança',
              on: c.changesRequested == true,
              onTap: () => set(
                c.copyWith(
                  changesRequested: () =>
                      c.changesRequested == true ? null : true,
                ),
              ),
            ),
          );
      case AutomationEvent.specCreated:
        children
          ..add(
            _ListCondition(
              key: const ValueKey('automation-cond-types'),
              values: c.specTypes,
              add: '+ tipo',
              onChanged: (v) => set(c.copyWith(specTypes: v)),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            const Text(
              'recurso, correcao… Sem tipo, toda spec conta.',
              style: muted,
            ),
          );
      case AutomationEvent.schedule:
        final weekly = c.effectiveCadence == AutomationCadence.weekly;
        children
          ..add(
            BugSegmented<AutomationCadence>(
              keyPrefix: 'automation-cond-cadence',
              keyOf: (k) => k.key,
              values: AutomationCadence.values,
              selected: c.effectiveCadence,
              label: (k) =>
                  k == AutomationCadence.weekly ? 'Toda semana' : 'Todo dia',
              onChanged: (k) => set(
                c.copyWith(
                  cadence: () => k,
                  weekday: () =>
                      k == AutomationCadence.daily ? null : c.effectiveWeekday,
                ),
              ),
            ),
          )
          ..add(const SizedBox(height: 8))
          ..add(
            Row(
              children: [
                if (weekly) ...[
                  PopupMenuButton<int>(
                    key: const ValueKey('automation-cond-day'),
                    tooltip: 'Dia',
                    color: AppColors.panelSolid,
                    onSelected: (d) => set(c.copyWith(weekday: () => d)),
                    itemBuilder: (_) => [
                      for (var d = 1; d <= 7; d++)
                        PopupMenuItem(
                          value: d,
                          child: Text(automationWeekdayNames[d - 1]),
                        ),
                    ],
                    child: AutomationBlock(
                      automationWeekdayNames[c.effectiveWeekday - 1],
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                SizedBox(
                  width: 80,
                  child: _TextCondition(
                    key: const ValueKey('automation-cond-hour'),
                    label: null,
                    hint: '09:00',
                    value:
                        '${c.effectiveHour.toString().padLeft(2, '0')}:'
                        '${c.minute.toString().padLeft(2, '0')}',
                    onChanged: (v) {
                      final m = RegExp(r'^(\d{1,2}):(\d{2})$')
                          .firstMatch(v.trim());
                      if (m == null) return;
                      final h = int.parse(m.group(1)!);
                      final mm = int.parse(m.group(2)!);
                      if (h > 23 || mm > 59) return;
                      set(c.copyWith(hour: () => h, minute: mm));
                    },
                  ),
                ),
              ],
            ),
          );
    }
    return AutomationBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _modeBox() => AutomationBox(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AutomationLabel('Modo'),
        const SizedBox(height: 10),
        BugSegmented<AutomationMode>(
          keyPrefix: 'automation-mode',
          keyOf: (m) => m.key,
          values: AutomationMode.values,
          selected: _mode,
          label: (m) => m.label,
          expand: true,
          onChanged: (m) => setState(() => _mode = m),
        ),
        const SizedBox(height: 8),
        Text(
          _action.touchesPr
              ? 'Esta ação mexe no PR: começa em Perguntar. Perguntar deixa um '
                    'pedido no sino, que expira em 24 h.'
              : 'Perguntar deixa um pedido no sino, que expira em 24 h.',
          style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
        ),
      ],
    ),
  );

  Widget _caps() {
    Widget field(String label, TextEditingController c, String key) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          SizedBox(
            width: 110,
            child: TextField(
              key: ValueKey(key),
              controller: c,
              enabled: _action.usesTokens,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                isDense: true,
                suffixText: 'mil',
              ),
            ),
          ),
        ],
      ),
    );
    return AutomationBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AutomationLabel('Teto de tokens'),
          const SizedBox(height: 10),
          field('Por execução', _cap, 'automation-editor-cap'),
          field('Por dia', _daily, 'automation-editor-daily'),
          if (!_action.usesTokens)
            const Text(
              'Só avisar não gasta tokens.',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
            ),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.action,
    required this.selected,
    required this.blocked,
    required this.onTap,
  });

  final AutomationAction action;
  final bool selected;
  final String? blocked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final off = blocked != null;
    return InkWell(
      key: ValueKey('automation-action-${action.key}'),
      onTap: off ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        color: selected ? AppColors.surfaceRaised : null,
        child: Row(
          children: [
            Expanded(
              child: Text(
                automationCapitalize(action.label),
                style: TextStyle(
                  fontSize: 13,
                  color: off ? AppColors.textMuted : AppColors.text,
                ),
              ),
            ),
            if (off)
              Text(
                blocked!,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSecondary,
                ),
              )
            else if (selected || !action.usesTokens)
              AutomationTag(
                automationActionKindTag(action),
                color: selected ? AppColors.teal : AppColors.textSecondary,
              ),
          ],
        ),
      ),
    );
  }
}

/// A list of values (paths, labels, jobs, types) with "×" and "+ caminho".
class _ListCondition extends StatefulWidget {
  const _ListCondition({
    super.key,
    required this.values,
    required this.add,
    required this.onChanged,
  });

  final List<String> values;
  final String add;
  final ValueChanged<List<String>> onChanged;

  @override
  State<_ListCondition> createState() => _ListConditionState();
}

class _ListConditionState extends State<_ListCondition> {
  final _c = TextEditingController();
  var _adding = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _commit() {
    final v = _c.text.trim();
    if (v.isNotEmpty && !widget.values.contains(v)) {
      widget.onChanged([...widget.values, v]);
    }
    _c.clear();
    setState(() => _adding = false);
  }

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    runSpacing: 6,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final v in widget.values)
        InputChip(
          label: Text(
            v,
            style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
          ),
          visualDensity: VisualDensity.compact,
          onDeleted: () => widget.onChanged([...widget.values]..remove(v)),
        ),
      if (_adding)
        SizedBox(
          width: 140,
          child: TextField(
            key: const ValueKey('automation-cond-new'),
            controller: _c,
            autofocus: true,
            style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
            decoration: const InputDecoration(isDense: true),
            onSubmitted: (_) => _commit(),
            onTapOutside: (_) => _commit(),
          ),
        )
      else
        AutomationBlock(
          widget.add,
          key: const ValueKey('automation-cond-add'),
          onTap: () => setState(() => _adding = true),
        ),
    ],
  );
}

class _TextCondition extends StatefulWidget {
  const _TextCondition({
    super.key,
    required this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
  });

  final String? label;
  final String hint;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<_TextCondition> createState() => _TextConditionState();
}

class _TextConditionState extends State<_TextCondition> {
  late final _c = TextEditingController(text: widget.value);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _c,
    style: const TextStyle(fontFamily: AppFonts.mono, fontSize: 12),
    decoration: InputDecoration(
      isDense: true,
      hintText: widget.hint,
      labelText: widget.label,
    ),
    onChanged: widget.onChanged,
  );
}
