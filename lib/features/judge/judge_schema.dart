// SPEC-124 R8, R9 · Schema da resposta do juiz da comparação.
//
// Segue o subconjunto estrito de SPEC-100 R3 (todos os campos em
// `required`, `additionalProperties: false`): roda igual no Claude Code e
// no Codex sem variante. O juiz responde com "1" e "2" (R4); o app traduz
// para A e B.

const _string = {'type': 'string'};
const _mark = {
  'type': 'string',
  'enum': ['atende', 'nao_atende', 'nao_sei'],
};

/// Schema da resposta de `JudgeService` (`runStructured`).
const judgeSchema = <String, Object?>{
  'type': 'object',
  'additionalProperties': false,
  'required': ['criteria', 'call', 'confidence', 'reason'],
  'properties': {
    'criteria': {
      'type': 'array',
      'description': 'Uma entrada por critério pedido, com a mesma key.',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['key', 'one', 'two', 'reason'],
        'properties': {
          'key': {
            'type': 'string',
            'description': 'A key do critério, igual à da entrada.',
          },
          'one': {..._mark, 'description': 'Veredito do lado 1.'},
          'two': {..._mark, 'description': 'Veredito do lado 2.'},
          'reason': {
            ..._string,
            'description':
                'Uma frase de motivo, com arquivo e linha quando houver.',
          },
        },
      },
    },
    'call': {
      'type': 'string',
      'enum': ['1', '2', 'empate'],
      'description': 'O lado recomendado, ou empate.',
    },
    'confidence': {
      'type': 'string',
      'enum': ['baixa', 'media', 'alta'],
    },
    'reason': {
      ..._string,
      'description': 'O motivo da recomendação, em até três frases.',
    },
  },
};
