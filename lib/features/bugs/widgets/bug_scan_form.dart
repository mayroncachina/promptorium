// SPEC-117 T3 · Screen 1: Projeto › Bugs · nova varredura (R2–R8, R21).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../../ui/providers/provider_logos.dart';
import '../../../ui/shell/navigation.dart';
import '../../../ui/theme/tokens.dart';
import '../../sessions/widgets/session_style.dart';
import '../../settings/settings_sections.dart';
import '../bug_contract.dart';
import 'bug_screen_providers.dart';
import 'bug_style.dart';

/// `app_settings` key of the "Bug finder" row in Provedores (R5); the same
/// as `ProviderKind.bugFinder.settingKey` once T1 adds the row.
const bugFinderProviderKey = 'agent.provider.kind.bugFinder';

/// The scope picker's labels (R2).
String _scopeLabel(BugScopeKind k) => switch (k) {
  BugScopeKind.repository => 'Repositório inteiro',
  BugScopeKind.folder => 'Pasta',
  BugScopeKind.since => 'Mudanças desde…',
  BugScopeKind.spec => 'Arquivos de uma spec',
};

/// The form of a new scan. [onStarted] gets the id of the scan that
/// started.
class BugScanForm extends ConsumerStatefulWidget {
  const BugScanForm({
    super.key,
    required this.workspace,
    required this.onStarted,
  });

  final Workspace workspace;
  final ValueChanged<int> onStarted;

  @override
  ConsumerState<BugScanForm> createState() => _BugScanFormState();
}

class _BugScanFormState extends ConsumerState<BugScanForm> {
  var _kind = BugScopeKind.repository;
  final _folder = TextEditingController();
  final _since = TextEditingController();
  final _cap = TextEditingController(text: '${defaultBugTokenCap ~/ 1000}');
  String? _spec;
  late Set<BugFocus> _focuses;
  var _depth = BugScanDepth.standard;
  var _prove = true;
  var _starting = false;
  Timer? _debounce;

  /// The scope value the estimate uses (debounced while typing).
  String _committedFolder = '';
  String _committedSince = '';

  @override
  void initState() {
    super.initState();
    _focuses = {...ref.read(bugDefaultFocusesProvider(widget.workspace.path))};
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _folder.dispose();
    _since.dispose();
    _cap.dispose();
    super.dispose();
  }

  void _typed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      setState(() {
        _committedFolder = _folder.text.trim();
        _committedSince = _since.text.trim();
      });
    });
  }

  BugScope? get _scope => switch (_kind) {
    BugScopeKind.repository => const BugScope.repository(),
    BugScopeKind.folder when _committedFolder.isNotEmpty => BugScope.folder(
      _committedFolder,
    ),
    BugScopeKind.since when _committedSince.isNotEmpty => BugScope.since(
      _committedSince,
    ),
    BugScopeKind.spec when _spec != null => BugScope.spec(_spec!),
    _ => null,
  };

  int? get _tokenCap {
    final n = int.tryParse(_cap.text.trim());
    if (n == null || n <= 0) return null;
    return n * 1000;
  }

  BugScanRequest? _request({required bool proveAvailable}) {
    final scope = _scope;
    if (scope == null || _focuses.isEmpty) return null;
    return BugScanRequest(
      scope: scope,
      focuses: [
        for (final f in BugFocus.values)
          if (_focuses.contains(f)) f,
      ],
      depth: _depth,
      prove: _prove && proveAvailable,
      tokenCap: _tokenCap ?? defaultBugTokenCap,
    );
  }

  Future<void> _start(BugScanRequest request) async {
    if (_tokenCap == null) {
      bugToast(context, 'O teto de tokens precisa ser um número.');
      return;
    }
    setState(() => _starting = true);
    final id = await runBugAction(
      context,
      () => ref.read(bugScanApiProvider).start(widget.workspace, request),
      failure: 'Não deu para começar a varredura',
    );
    if (!mounted) return;
    setState(() => _starting = false);
    if (id != null) widget.onStarted(id);
  }

  /// The "Bug finder" row (provider, model and effort) lives in Modelo e
  /// consumo, next to the other kinds of run (SPEC-100 R9), not in
  /// Provedores (E2E da T6).
  void _openProviders() {
    ref
        .read(selectedSettingsSectionProvider.notifier)
        .select(SettingsSection.consumption);
    ref.read(navigationProvider.notifier).go(AppSection.settings);
  }

  @override
  Widget build(BuildContext context) {
    final ws = widget.workspace;
    final proveAsync = ref.watch(bugProverAvailableProvider(ws));
    final proveAvailable = proveAsync.value ?? false;
    final request = _request(proveAvailable: proveAvailable);
    final estimate = request == null
        ? null
        : ref.watch(bugEstimateProvider(BugEstimateKey(ws, request)));

    const labelWidth = 104.0;
    Widget row(String label, Widget child, {bool top = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: top
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: labelWidth,
            child: Padding(
              padding: EdgeInsets.only(top: top ? 6 : 0),
              child: BugLabel(label),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );

    final size = estimate?.value;
    final sizeText = size == null
        ? (estimate?.isLoading ?? false ? 'contando…' : '')
        : '${bugNumber(size.files)} arquivos · ${bugNumber(size.lines)} linhas';

    return Column(
      key: const ValueKey('bug-scan-form'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Title(
          title: 'Procurar bugs',
          subtitle:
              'um code review do código que já está na main, foco em defeitos',
        ),
        const SizedBox(height: 12),
        BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row(
                'Onde',
                Align(
                  alignment: Alignment.centerLeft,
                  child: BugSegmented<BugScopeKind>(
                    keyPrefix: 'bug-scope',
                    keyOf: (k) => k.key,
                    values: BugScopeKind.values,
                    selected: _kind,
                    label: _scopeLabel,
                    onChanged: (k) => setState(() => _kind = k),
                  ),
                ),
              ),
              if (_kind != BugScopeKind.repository)
                row('', _scopeValue(ws, sizeText))
              else if (sizeText.isNotEmpty)
                row(
                  '',
                  Text(
                    sizeText,
                    key: const ValueKey('bug-scope-size'),
                    style: _muted,
                  ),
                ),
              row(
                'Procurar',
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final f in BugFocus.values)
                      BugToggleChip(
                        key: ValueKey('bug-focus-${f.key}'),
                        label: f.label,
                        on: _focuses.contains(f),
                        onTap: () => setState(
                          () => _focuses.contains(f)
                              ? _focuses.remove(f)
                              : _focuses.add(f),
                        ),
                      ),
                  ],
                ),
                top: true,
              ),
              row(
                'Profundidade',
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    BugSegmented<BugScanDepth>(
                      keyPrefix: 'bug-depth',
                      keyOf: (d) => d.key,
                      values: BugScanDepth.values,
                      selected: _depth,
                      label: (d) => d.label,
                      onChanged: (d) => setState(() => _depth = d),
                    ),
                    Text(
                      bugDepthHint(_depth),
                      key: const ValueKey('bug-depth-hint'),
                      style: _muted,
                    ),
                  ],
                ),
              ),
              row('Provar', _proveRow(proveAsync), top: true),
              row('Agente', _agentRow()),
              row(
                'Teto',
                Row(
                  children: [
                    SizedBox(
                      width: 90,
                      height: 30,
                      child: TextField(
                        key: const ValueKey('bug-token-cap'),
                        controller: _cap,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        onChanged: (_) => setState(() {}),
                        style: bugMono.copyWith(fontSize: 12),
                        decoration: _fieldDecoration(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Flexible(
                      child: Text(
                        'mil tokens; ao bater o teto, a varredura para e '
                        'guarda o que já foi conferido',
                        style: _muted,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 20, color: AppColors.border),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _estimateText(estimate),
                      key: const ValueKey('bug-estimate'),
                      style: _muted,
                    ),
                  ),
                  const SizedBox(width: 12),
                  AmberButton(
                    key: const ValueKey('bug-scan-start'),
                    label: 'Procurar bugs',
                    height: 34,
                    fontSize: 13,
                    busy: _starting,
                    onTap: request == null ? null : () => _start(request),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _estimateText(AsyncValue<BugEstimate>? e) {
    if (_focuses.isEmpty) return 'Marque ao menos um foco.';
    if (e == null) {
      return switch (_kind) {
        BugScopeKind.folder => 'Escolha a pasta.',
        BugScopeKind.since => 'Diga a tag ou o commit.',
        BugScopeKind.spec => 'Escolha a spec.',
        BugScopeKind.repository => '',
      };
    }
    return switch (e) {
      AsyncData(:final value) => [
        'estimativa: ~${bugDuration(value.duration)}',
        '~${bugTokens(value.tokens)}',
        if (value.usageAfter case final u?)
          'Uso 5h vai para ~${(u * 100).round()}%',
      ].join(' · '),
      AsyncError() => 'Sem estimativa agora.',
      _ => 'estimando…',
    };
  }

  Widget _scopeValue(Workspace ws, String sizeText) {
    final field = switch (_kind) {
      BugScopeKind.folder => TextField(
        key: const ValueKey('bug-scope-folder'),
        controller: _folder,
        onChanged: (_) => _typed(),
        style: const TextStyle(fontSize: 13),
        decoration: _fieldDecoration(hint: 'lib/features/issues/'),
      ),
      BugScopeKind.since => TextField(
        key: const ValueKey('bug-scope-since'),
        controller: _since,
        onChanged: (_) => _typed(),
        style: bugMono.copyWith(fontSize: 12.5),
        decoration: _fieldDecoration(hint: 'v0.26.0 ou um commit'),
      ),
      BugScopeKind.spec => _specPicker(ws),
      BugScopeKind.repository => const SizedBox.shrink(),
    };
    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340, minWidth: 200),
          child: SizedBox(height: 34, child: field),
        ),
        if (sizeText.isNotEmpty)
          Text(sizeText, key: const ValueKey('bug-scope-size'), style: _muted),
      ],
    );
  }

  Widget _specPicker(Workspace ws) {
    final specs = ref.watch(specsProvider(ws.id)).value ?? const [];
    return DropdownButtonFormField<String>(
      key: const ValueKey('bug-scope-spec'),
      initialValue: _spec,
      isExpanded: true,
      isDense: true,
      dropdownColor: AppColors.panelSolid,
      decoration: _fieldDecoration(hint: 'Escolha a spec'),
      style: const TextStyle(fontSize: 12.5, color: AppColors.text),
      items: [
        for (final s in specs)
          DropdownMenuItem(
            value: s.code,
            child: Text(
              '${s.code} · ${s.title}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (v) => setState(() => _spec = v),
    );
  }

  Widget _proveRow(AsyncValue<bool> available) {
    final ok = available.value ?? false;
    final on = ok && _prove;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 22,
          height: 22,
          child: Checkbox(
            key: const ValueKey('bug-prove'),
            value: on,
            activeColor: AppColors.amber,
            checkColor: AppColors.onAmber,
            onChanged: ok ? (v) => setState(() => _prove = v ?? false) : null,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text:
                        'Escrever um teste que falha para cada achado alto ou '
                        'crítico ',
                    style: TextStyle(
                      color: ok ? AppColors.text : AppColors.textDisabled,
                    ),
                  ),
                  TextSpan(
                    text: available.isLoading
                        ? '(conferindo o comando de teste…)'
                        : ok
                        ? '(numa worktree descartável; nada vai para a sua '
                              'branch)'
                        : '(sem comando de teste no config.yml: configure '
                              '"testes" em Projeto › Configuração para provar)',
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
              key: const ValueKey('bug-prove-text'),
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        ),
      ],
    );
  }

  Widget _agentRow() {
    final settings = ref.watch(appSettingsProvider);
    final chosen = settings[bugFinderProviderKey];
    final provider = chosen == null || chosen.isEmpty || chosen == 'follow'
        ? 'claude'
        : chosen;
    final model = provider == 'claude'
        ? 'opus · esforço alto'
        : 'modelo padrão · esforço alto';
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ProviderChip(provider, dense: true),
        Text(
          model,
          key: const ValueKey('bug-agent-model'),
          style: bugMono.copyWith(fontSize: 12),
        ),
        BugLink(
          'trocar em Configurações › Modelo e consumo',
          key: const ValueKey('bug-agent-providers'),
          onTap: _openProviders,
        ),
      ],
    );
  }
}

const _muted = TextStyle(fontSize: 12, color: AppColors.textSecondary);

InputDecoration _fieldDecoration({String? hint}) => InputDecoration(
  isDense: true,
  hintText: hint,
  hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 12.5),
  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  filled: true,
  fillColor: AppColors.background,
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(7),
    borderSide: const BorderSide(color: AppColors.inputBorder),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(7),
    borderSide: const BorderSide(color: AppColors.amber),
  ),
);

/// The bug icon + title + subtitle of a screen.
class _Title extends StatelessWidget {
  const _Title({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      const Icon(Icons.bug_report_outlined, size: 18, color: AppColors.amber),
      Text(
        title,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
      Text(subtitle, style: _muted),
    ],
  );
}

/// The side panel of the form: how it works, the reviewer, the schedule.
class BugFormSide extends ConsumerStatefulWidget {
  const BugFormSide({super.key, required this.workspace});

  final Workspace workspace;

  @override
  ConsumerState<BugFormSide> createState() => _BugFormSideState();
}

class _BugFormSideState extends ConsumerState<BugFormSide> {
  late BugSchedule _schedule;

  @override
  void initState() {
    super.initState();
    _schedule = ref
        .read(bugScheduleSettingProvider)
        .read(widget.workspace.path);
  }

  Future<void> _setSchedule(BugSchedule s) async {
    final before = _schedule;
    setState(() => _schedule = s);
    final ok = await runBugAction(context, () async {
      await ref
          .read(bugScheduleSettingProvider)
          .write(widget.workspace.path, s);
      return true;
    }, failure: 'Não deu para gravar o agendamento');
    if (ok == null && mounted) setState(() => _schedule = before);
  }

  @override
  Widget build(BuildContext context) {
    const steps = [
      (
        'Mapeia',
        'Lê o código em somente leitura: chamadas, estados, onde cada '
            'recurso abre e fecha.',
      ),
      (
        'Caça',
        'Um passe por foco. Cada suspeita precisa de arquivo, linha e um '
            'cenário de falha concreto.',
      ),
      (
        'Confere',
        'Um segundo passe tenta derrubar cada suspeita. Só sobra o que '
            'resiste, com a confiança dita.',
      ),
      (
        'Você decide',
        'Nada vira issue, spec ou débito sem você. Descartar ensina: o '
            'achado não volta.',
      ),
    ];
    return Column(
      key: const ValueKey('bug-form-side'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const BugLabel('Como ele trabalha'),
        const SizedBox(height: 12),
        for (final (i, s) in steps.indexed) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: SessionColors.approvalBorder),
                ),
                child: Text(
                  '${i + 1}',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.amber,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.$1,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(s.$2, style: _muted),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        const BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'E o revisor do Review?',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              SizedBox(height: 6),
              Text(
                'O revisor olha o diff de um PR, contra a spec. O bug finder '
                'olha o código que já existe, atrás de defeitos, sem spec '
                'nenhuma.',
                style: _muted,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        BugBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Rodar sozinho',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              BugSegmented<BugSchedule>(
                keyPrefix: 'bug-schedule',
                keyOf: (s) => s.key,
                values: BugSchedule.values,
                selected: _schedule,
                label: (s) => s.label,
                expand: true,
                onChanged: _setSchedule,
              ),
              const SizedBox(height: 8),
              const Text(
                'Agendado roda na pasta das mudanças, em profundidade rápida, '
                'e só avisa se achar alto ou crítico.',
                style: _muted,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
