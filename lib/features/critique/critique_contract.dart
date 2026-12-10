// SPEC-115 · Contrato compartilhado pelas tarefas da crítica de abordagem.
//
// T1 (núcleo) consome [KnowledgeContext] e [CritiqueGate]/[CritiqueGateMode];
// T2 (base de conhecimento) produz [KnowledgeContext]. As telas dos gates
// (T3, T4) e a configuração (T5) usam [CritiqueGate] e [CritiqueGateMode].
// Mudar este arquivo exige combinar com as outras tarefas.
import 'package:flutter/foundation.dart';

/// Os quatro gates de decisão (P1).
enum CritiqueGate {
  stepDecision('stepDecision', 'Modal de decisão da etapa'),
  specDecisions('specDecisions', 'Decisões da spec'),
  miniPlanning('miniPlanning', 'Mini planejamento'),
  plan('plan', 'Plano antes de executar');

  const CritiqueGate(this.key, this.label);

  /// Valor persistido (banco e app_settings). Não renomear.
  final String key;
  final String label;

  /// Modo de fábrica (R11): automático no modal e nas Decisões, botão nos outros.
  CritiqueGateMode get defaultMode => switch (this) {
        CritiqueGate.stepDecision || CritiqueGate.specDecisions =>
          CritiqueGateMode.automatic,
        _ => CritiqueGateMode.button,
      };

  static CritiqueGate? fromKey(String? key) {
    for (final g in values) {
      if (g.key == key) return g;
    }
    return null;
  }
}

/// Como a crítica dispara num gate (R11).
enum CritiqueGateMode {
  automatic('automatic', 'Automático'),
  button('button', 'Botão'),
  off('off', 'Desligado');

  const CritiqueGateMode(this.key, this.label);

  final String key;
  final String label;

  static CritiqueGateMode? fromKey(String? key) {
    for (final m in values) {
      if (m.key == key) return m;
    }
    return null;
  }
}

/// O que a base de conhecimento entrega à execução de crítica (R7–R9).
@immutable
class KnowledgeContext {
  const KnowledgeContext({
    required this.appBase,
    required this.projectIndex,
    required this.hasProjectBase,
    this.themeIds = const [],
  });

  static const empty =
      KnowledgeContext(appBase: '', projectIndex: '', hasProjectBase: false);

  /// Markdown dos temas do app ligados, concatenado, no máximo 40 KB (R9).
  final String appBase;

  /// Índice da base do projeto (arquivo, títulos e IDs) de
  /// `docs/arquitetura/*.md` e `AGENTS.md`; vazio quando não há (R8, R9).
  final String projectIndex;

  /// Falso quando o projeto não tem `docs/arquitetura/` nem princípios no
  /// `AGENTS.md`: o gate mostra "Só a base do app" (R16).
  final bool hasProjectBase;

  /// IDs dos temas do app que entraram (ex.: `clean-architecture`).
  final List<String> themeIds;

  /// Entra no hash da entrada (R5): mudar a base invalida a crítica guardada.
  String get fingerprint => '$appBase\u0000$projectIndex';
}
