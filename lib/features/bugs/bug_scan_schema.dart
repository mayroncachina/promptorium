// SPEC-117 R6, R10 · Schemas das respostas do bug finder.
//
// Seguem o subconjunto estrito de SPEC-100 R3 (todos os campos em
// `required`, `additionalProperties: false`): rodam iguais no Claude Code e
// no Codex sem variante. O que é opcional aceita string vazia.
import 'bug_contract.dart';

const _string = {'type': 'string'};
const _strings = {'type': 'array', 'items': _string};

/// Uma suspeita do passe de caça (R10): todos os campos do achado.
final Map<String, Object?> bugSuspicionItemSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': [
    'title',
    'focus',
    'file',
    'symbol',
    'startLine',
    'endLine',
    'whatHappens',
    'howToReproduce',
    'severity',
    'confidence',
    'suggestedFix',
  ],
  'properties': {
    'title': {
      'type': 'string',
      'description':
          'O bug em uma linha, concreto ("Dois cliques criam duas '
          'issues").',
    },
    'focus': {
      'type': 'string',
      'enum': [for (final f in BugFocus.values) f.key],
    },
    'file': {
      'type': 'string',
      'description': 'Caminho relativo à raiz do repositório.',
    },
    'symbol': {
      'type': 'string',
      'description': 'Função, método ou classe que contém o bug, ou vazio.',
    },
    'startLine': {
      'type': 'integer',
      'description': 'Primeira linha (1-based).',
    },
    'endLine': {'type': 'integer', 'description': 'Última linha (inclusive).'},
    'whatHappens': {
      'type': 'string',
      'description': 'O que acontece, com o cenário de falha concreto.',
    },
    'howToReproduce': {
      ..._strings,
      'description': 'Passos concretos para reproduzir.',
    },
    'severity': {
      'type': 'string',
      'enum': [for (final s in BugSeverity.values) s.key],
    },
    'confidence': {
      'type': 'string',
      'enum': [for (final c in BugConfidence.values) c.key],
    },
    'suggestedFix': {
      'type': 'string',
      'description': 'A correção como diff unificado, ou vazio.',
    },
  },
};

/// Resposta de um passe de caça (R3, R4).
final Map<String, Object?> bugHuntSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['suspicions', 'filesRead'],
  'properties': {
    'suspicions': {'type': 'array', 'items': bugSuspicionItemSchema},
    'filesRead': {
      ..._strings,
      'description': 'Caminhos relativos dos arquivos que você leu.',
    },
  },
};

/// Resposta do passe de conferência (R6): um veredito por suspeita, pela
/// posição (`index`) na lista da entrada.
const bugRefuteSchema = <String, Object?>{
  'type': 'object',
  'additionalProperties': false,
  'required': ['verdicts'],
  'properties': {
    'verdicts': {
      'type': 'array',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['index', 'kept', 'reason'],
        'properties': {
          'index': {
            'type': 'integer',
            'description': 'O número da suspeita na entrada.',
          },
          'kept': {
            'type': 'boolean',
            'description':
                'true quando a suspeita resistiu à tentativa de '
                'derrubá-la.',
          },
          'reason': {
            'type': 'string',
            'description':
                'Derrubada: o motivo (o chamador, a condição ou o '
                'teste que já trata o caso). Mantida: o que você tentou e '
                'por que o bug continua.',
          },
        },
      },
    },
  },
};
