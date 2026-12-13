// The data of the SPEC-120 mockups, for the widget tests and the prints.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/features/automations/automation_engine.dart';
import 'package:promptorium/features/automations/automation_migration.dart';
import 'package:promptorium/features/automations/automation_occurrence.dart';
import 'package:promptorium/features/automations/automation_preview.dart';
import 'package:promptorium/features/automations/automation_rule.dart';
import 'package:promptorium/features/automations/automation_store.dart';
import 'package:promptorium/features/automations/automation_switches.dart';
import 'package:promptorium/features/automations/automations_backend.dart';
import 'package:promptorium/ui/theme/app_theme.dart';
import 'package:promptorium/ui/theme/tokens.dart';

final fixtureNow = DateTime(2026, 12, 14, 11, 20);

final fixtureWs = Workspace(
  id: 1,
  path: '/home/ana/vitrine',
  name: 'vitrine',
  createdAt: DateTime(2026),
);

const fixtureYaml = '''
automacoes:
  - id: bugs-apos-merge
    nome: Bugs depois do merge
    quando: merge-na-main
    se: { caminhos: ["lib/**"] }
    faca: bug-finder
    com: { profundidade: rapida }
    modo: automatico
  - id: bugs-toda-semana
    nome: Bugs toda semana
    quando: horario
    se: { frequencia: semanal, dia: segunda, hora: "09:00" }
    faca: bug-finder
    com: { profundidade: padrao }
    modo: automatico
    teto-tokens: 120000
  - id: ci-falhou-corrigir
    nome: CI falhou → corrigir
    quando: ci-falhou
    faca: corrigir-ci
    modo: perguntar
    teto-tokens: 80000
  - id: critica-ao-criar-spec
    nome: Crítica ao criar spec
    quando: spec-criada
    se: { tipo: recurso }
    faca: critica
    modo: automatico
    teto-tokens: 40000
    teto-dia: 40000
  - id: revisar-apos-comentario
    nome: Revisar quando o PR recebe comentário
    quando: pr-comentario
    se: { autor: nao-eu, pede-mudanca: true }
    faca: revisar
    modo: automatico
    teto-tokens: 50000
  - id: deploy-noturno
    nome: Deploy noturno
    quando: horario
    faca: deploy
''';

/// The statuses of [fixtureYaml]: the review rule [reviewState] (new from
/// the project by default), the others on.
List<AutomationRuleStatus> fixtureStatuses({
  String yaml = fixtureYaml,
  AutomationLocalState reviewState = AutomationLocalState.unseen,
}) => [
  for (final e in AutomationsConfig.parse(yaml).entries)
    if (e.id == 'revisar-apos-comentario')
      AutomationRuleStatus(
        e,
        reviewState,
        changes: reviewState == AutomationLocalState.changed
            ? const [AutomationRuleChange.action, AutomationRuleChange.mode]
            : const [],
      )
    else
      AutomationRuleStatus(e, AutomationLocalState.on),
];

AutomationRunRecord fixtureRun(
  String id,
  String rule,
  String name,
  AutomationEvent event,
  AutomationAction action,
  DateTime at, {
  AutomationRunOrigin origin = AutomationRunOrigin.live,
  AutomationMode mode = AutomationMode.automatic,
  AutomationRunResult result = AutomationRunResult.ran,
  int tokens = 0,
  int events = 1,
  String summary = '',
  String? link,
  String? detail,
  AutomationTarget? target,
}) => AutomationRunRecord(
  id: id,
  workspaceId: fixtureWs.id,
  ruleId: rule,
  ruleName: name,
  event: event,
  action: action,
  origin: origin,
  mode: mode,
  result: result,
  startedAt: at,
  tokens: tokens,
  events: events,
  summary: summary,
  link: link,
  detail: detail,
  target: target,
);

DateTime _at(int day, int h, int m) => DateTime(2026, 12, day, h, m);

final fixtureRuns = [
  fixtureRun(
    'r1',
    'critica-ao-criar-spec',
    'Crítica ao criar spec',
    AutomationEvent.specCreated,
    AutomationAction.critique,
    _at(14, 11, 5),
    result: AutomationRunResult.held,
    summary: 'SPEC-047 criada',
    detail: 'teto do dia',
  ),
  fixtureRun(
    'r2',
    'critica-ao-criar-spec',
    'Crítica ao criar spec',
    AutomationEvent.specCreated,
    AutomationAction.critique,
    _at(14, 10, 48),
    tokens: 40000,
    summary: 'SPEC-046 criada',
    detail: 'parou no teto',
    link: 'critica:46',
    target: const AutomationTarget(
      kind: AutomationTargetKind.spec,
      specId: 46,
      specCode: 'SPEC-046',
    ),
  ),
  fixtureRun(
    'r3',
    'bugs-apos-merge',
    'Bugs depois do merge',
    AutomationEvent.merge,
    AutomationAction.bugFinder,
    _at(14, 9, 12),
    origin: AutomationRunOrigin.recovered,
    tokens: 41000,
    events: 2,
    summary: '#214 e #215 (sábado)',
    detail: '1 alto',
    link: 'bugs:varredura:12',
  ),
  fixtureRun(
    'r4',
    'ci-falhou-corrigir',
    'CI falhou → corrigir',
    AutomationEvent.ciFailed,
    AutomationAction.fixCi,
    _at(11, 14, 20),
    origin: AutomationRunOrigin.requested,
    mode: AutomationMode.ask,
    tokens: 22000,
    summary: 'CI vermelho · SPEC-029 · b77d2e0',
    detail: 'CI verde',
    link: 'ci:s29',
  ),
  fixtureRun(
    'r5',
    'ci-falhou-corrigir',
    'CI falhou → corrigir',
    AutomationEvent.ciFailed,
    AutomationAction.fixCi,
    _at(10, 16, 5),
    mode: AutomationMode.ask,
    result: AutomationRunResult.ignored,
    summary: 'CI vermelho · SPEC-044 · 0c3a5f1',
    detail: 'ignorado',
  ),
  fixtureRun(
    'r6',
    'bugs-apos-merge',
    'Bugs depois do merge',
    AutomationEvent.merge,
    AutomationAction.bugFinder,
    _at(10, 11, 2),
    result: AutomationRunResult.alreadyRunning,
    summary: 'merge #210 · lib/board',
    detail: 'à mão',
  ),
  fixtureRun(
    'r7',
    'bugs-apos-merge',
    'Bugs depois do merge',
    AutomationEvent.merge,
    AutomationAction.bugFinder,
    _at(8, 9, 15),
    result: AutomationRunResult.failed,
    tokens: 2000,
    summary: 'merge #205 · lib/core',
    detail: 'git fetch sem rede',
  ),
  fixtureRun(
    'r8',
    'bugs-toda-semana',
    'Bugs toda semana',
    AutomationEvent.schedule,
    AutomationAction.bugFinder,
    _at(7, 9, 0),
    origin: AutomationRunOrigin.recovered,
    tokens: 56000,
    summary: 'segunda, 09:00',
    detail: '0 achados altos',
    link: 'bugs:varredura:9',
  ),
  fixtureRun(
    'r9',
    'bugs-apos-merge',
    'Bugs depois do merge',
    AutomationEvent.merge,
    AutomationAction.bugFinder,
    _at(7, 9, 0),
    origin: AutomationRunOrigin.recovered,
    result: AutomationRunResult.lost,
    events: 3,
    summary: '#188, #190, #191',
    detail: 'mais de 7 dias',
  ),
];

final fixtureRequest = AutomationRequest(
  id: 'pedido-1',
  workspaceId: fixtureWs.id,
  ruleId: 'ci-falhou-corrigir',
  ruleName: 'CI falhou → corrigir',
  action: AutomationAction.fixCi,
  groupKey: 'pr:219',
  target: const AutomationTarget(
    kind: AutomationTargetKind.pullRequest,
    prNumber: 219,
    specCode: 'SPEC-031',
    sessionId: 's31',
  ),
  createdAt: _at(14, 10, 31),
  expiresAt: _at(15, 10, 31),
  summaries: const ['CI falhou na SPEC-031'],
  estimate: 18000,
);

AutomationsView fixtureView({
  List<AutomationRuleStatus>? statuses,
  bool requests = true,
  List<AutomationWaiting> waiting = const [],
  List<LegacyAutomation> legacy = const [],
}) {
  final runs = fixtureRuns;
  final last = <String, AutomationRunRecord>{};
  for (final r in runs) {
    last.putIfAbsent(r.ruleId, () => r);
  }
  return AutomationsView(
    statuses: statuses ?? fixtureStatuses(),
    lastRuns: last,
    spentToday: const {
      'bugs-apos-merge': 41000,
      'critica-ao-criar-spec': 40000,
    },
    requests: requests ? [fixtureRequest] : const [],
    waiting: waiting,
    legacy: legacy,
    quotaUsed: .34,
    origins: {for (final r in runs.reversed) ?r.link: r.ruleName},
  );
}

final fixturePreview = AutomationPreview([
  AutomationPreviewItem(
    at: _at(11, 18, 2),
    summary: 'merge #212 · lib/payments',
  ),
  AutomationPreviewItem(
    at: _at(10, 16, 0),
    summary: 'merge #209 · só docs/',
    mismatch: 'não toca lib/**',
  ),
  AutomationPreviewItem(at: _at(9, 12, 0), summary: 'merge #207 · lib/board'),
  AutomationPreviewItem(at: _at(8, 9, 0), summary: 'merge #205 · lib/core'),
]);

/// Records what the screens asked.
class FakeAutomationsBackend implements AutomationsBackend {
  FakeAutomationsBackend(this.view, {this.previewResult});

  AutomationsView view;
  final AutomationPreview? previewResult;
  final calls = <String>[];
  final saved = <AutomationRule>[];
  final changed = StreamController<int>.broadcast();
  var loads = 0;

  @override
  Stream<int> get changes => changed.stream;

  @override
  Future<AutomationsView> load(Workspace ws) async {
    loads++;
    return view;
  }

  @override
  Future<void> save(
    Workspace ws,
    AutomationRule rule, {
    bool enabledHere = true,
  }) async {
    calls.add('save:${rule.id}');
    saved.add(rule);
  }

  @override
  Future<void> remove(Workspace ws, String ruleId) async =>
      calls.add('remove:$ruleId');

  @override
  Future<void> setEnabled(Workspace ws, AutomationRule rule, bool on) async =>
      calls.add('${on ? 'on' : 'off'}:${rule.id}');

  @override
  Future<List<AutomationRunRecord>> runs(Workspace ws) async => fixtureRuns;

  @override
  Future<String?> approve(Workspace ws, String requestId) async {
    calls.add('approve:$requestId');
    return null;
  }

  @override
  Future<void> ignore(Workspace ws, String requestId) async =>
      calls.add('ignore:$requestId');

  @override
  Future<void> runWaiting(Workspace ws, String ruleId) async =>
      calls.add('run-waiting:$ruleId');

  @override
  Future<void> discardWaiting(Workspace ws, String ruleId) async =>
      calls.add('discard-waiting:$ruleId');

  @override
  Future<AutomationPreview> preview(Workspace ws, AutomationRule rule) async =>
      previewResult ?? fixturePreview;

  @override
  Future<Map<String, String>> origins(int workspaceId) async => view.origins;

  @override
  Future<void> convertLegacy(
    Workspace ws, {
    required AutomationMode fixCiMode,
  }) async => calls.add('convert:${fixCiMode.key}');
}

/// The app around [child], with [backend].
Widget automationsHarness(
  FakeAutomationsBackend backend,
  Widget child, {
  bool paused = false,
  List<Override> overrides = const [],
}) => ProviderScope(
  overrides: [
    automationsBackendProvider.overrideWithValue(backend),
    automationsPausedViewProvider.overrideWithValue(paused),
    workspacesProvider.overrideWith((ref) => Stream.value([fixtureWs])),
    ...overrides,
  ],
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.dark(),
    // The dialogs go into the print too.
    builder: (context, app) => RepaintBoundary(
      key: const ValueKey('shot'),
      child: ColoredBox(color: AppColors.panelSolid, child: app),
    ),
    home: Scaffold(backgroundColor: AppColors.panelSolid, body: child),
  ),
);
