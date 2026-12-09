---
id: SPEC-119
status: rascunho
versao: 0.31.0
tipo: recurso
issue: 492
depende-de: [SPEC-035, SPEC-043, SPEC-064, SPEC-109]
---

# Política quando o gate falha

[Issue #492](https://github.com/mayroncachina/promptorium/issues/492)

## Objetivo

Cada projeto passa a dizer **o que o app faz quando uma verificação da etapa falha**, verificação por verificação: pedir correção ao agente, rodar o comando de novo, refazer a etapa do início, escalar o modelo, parar e chamar a pessoa ou seguir com aviso. A regra fica no `.promptorium/config.yml` e numa seção da Configuração do projeto. Com ela, o "Executar tudo" (SPEC-064) e o Automático (SPEC-035/109) resolvem sozinhos as falhas que a pessoa resolveria do mesmo jeito, sem passar do teto de tokens nem da cota, e cada tentativa fica na linha do tempo.

"Gate" aqui é a **verificação da etapa** (`StepGate`: commit, árvore limpa, testes, contagem, lint, build, `verificar:` dos critérios) e a verificação da resolução de conflito (SPEC-043). Os gates de decisão da SPEC-115 não entram.

**Hoje** a reação é uma só, igual para qualquer falha: `verificacao.tentativas` (padrão 1) reenvia a falha para a mesma sessão; acabados os reenvios, no Automático a etapa sobe a escada de modelos (SPEC-035 R9, SPEC-109 R3–R4); depois ela fica em "aguardando você". Um lint com um espaço sobrando e um teste quebrado recebem o mesmo tratamento. Não há como pedir "refaça do zero", nem "rode o teste de novo antes de culpar o agente", nem "siga e me avise". E os reenvios não olham tokens nem cota.

### Exemplo

> O projeto usa o preset **Autônomo**: testes com `[rerodar 1, corrigir 2, refazer 1, escalar, parar]`, lint com `[corrigir 1, seguir]`. A pessoa clica em "Executar tudo" às 22h e vai dormir. A prévia diz "Se a verificação falhar: Autônomo · até 400 mil tokens por etapa · para com a janela de 5 h em 90%".
>
> Na SPEC-140, a R3 reprova em `testes`. O app roda o comando de novo (0 tokens) e reprova igual. Manda a falha para a sessão (corrigir 1 de 2): reprova com a mesma saída. Como a falha se repetiu, pula o segundo "corrigir" e **refaz a etapa do início**, numa sessão nova, com a resposta, o relatório e o diff da tentativa anterior no prompt. Passa. Na R5, o lint reprova duas vezes; a etapa **segue com aviso** e o card ganha o selo âmbar "seguiu com falha · lint".
>
> Na SPEC-141, às 03h, a janela de 5 h chega a 91%. A R2 reprova e o app **não tenta de novo**: a etapa para com "aguardando você: janela de 5 h em 91% (limite 90%)". De manhã, a linha do tempo de cada etapa mostra as tentativas, a reação, o motivo e os tokens de cada uma.

## Requisitos

### A política

- R1 · **Escada por verificação.** Cada verificação tem uma **escada de reações**, aplicadas em ordem a cada nova falha. As chaves são `testes`, `contagem`, `lint`, `build`, `verificar`, `commit`, `arvore` e `conflito`, mais `padrao` para as que não têm escada própria. A verificação que decide é a primeira que falhou no relatório (`GateReport.failures`).
- R2 · **Reações.**
  - `rerodar N`: roda só o comando que falhou, sem o agente, até N vezes (teste instável). Não gasta tokens. Só em `testes`, `lint` e `build`.
  - `corrigir N`: manda a falha para a mesma sessão (o `gateRetryMessage` de hoje), até N vezes.
  - `refazer N`: volta ao início da etapa (`rewind`) e abre uma sessão nova com a tentativa anterior no prompt, como o "Refazer etapa" de hoje (`SpecRunner.redo`), até N vezes.
  - `escalar`: sobe a escada de modelos da SPEC-035/109, com os limites do Orquestrador (escaladas, "Perguntar antes de escalar para Opus", segunda opinião). Em Manual, é pulada.
  - `parar`: a etapa fica em "aguardando você", com o resumo do que foi tentado.
  - `seguir`: a etapa fica feita, com o selo "seguiu com falha" (R9).
- R3 · **Terminar sempre.** Toda escada termina em `parar` ou `seguir`. Uma escada sem um dos dois ganha `parar` no fim, com aviso na Configuração. `seguir` só vale em `lint`, `build`, `contagem` e `verificar` (D5); teste quebrado, commit, árvore e conflito nunca seguem sozinhos.
- R4 · **Padrão igual a hoje.** Sem a chave nova, a escada de todas é `[corrigir <tentativas>, escalar, parar]`, com o `verificacao.tentativas` de hoje. Um projeto que não mexe em nada não percebe diferença. `tentativas` continua aceito e vira o N do `corrigir` de `padrao`.
- R5 · **Mesma falha, próximo degrau.** Se uma falha tem a mesma impressão da anterior (a verificação e o hash das últimas 40 linhas da saída, sem horários e caminhos temporários), os `corrigir` que restam são pulados e a escada vai para o degrau seguinte. Um agente que não sai do lugar não queima as tentativas todas.
- R6 · **Conflito.** A escada `conflito` vale para a verificação da resolução (SPEC-043 R1) e aceita só `corrigir`, `refazer` (uma resolução nova, do zero) e `parar`. `review: resolver-conflitos: automatico` continua ligando o automático; a escada diz o que ele faz quando a verificação reprova (hoje, um "Corrigir e verificar" e para).

- R6a · **Fora do Automático.** Numa etapa rodada no Manual (a pessoa clicou e acompanha), a escada vale só com `rerodar` e `corrigir`: `refazer`, `seguir` e `escalar` são pulados, e a etapa vai para `parar`. `refazer` e `seguir` só agem no Automático (SPEC-035/109) e no "Executar tudo" (SPEC-064) (D9).

### Teto e cota

- R7 · **Teto por etapa.** As tentativas automáticas de uma etapa (corrigir, refazer, escalar) somam os tokens das sessões e turnos que gastaram. Antes de cada tentativa nova, se a soma passou de `teto-tokens-etapa` (padrão 400 mil), a etapa para com "aguardando você: teto de 400 mil tokens da etapa (412 mil gastos)". A primeira execução da etapa não conta para o teto; só as tentativas.
- R8 · **Cota.** Antes de cada tentativa que chama o agente, o app lê a cota do provedor que vai rodar (o mesmo leitor da SPEC-109 R6). Acima de `cota-maxima` (padrão 90% da janela de 5 h), a etapa para com o motivo e o horário de renovação. Se o desvio por cota da SPEC-109 R5 estiver ligado e houver reserva, a tentativa vai para o outro provedor, como hoje. Sem leitura de cota, só o teto vale.

### Seguir com aviso

- R9 · **Selo.** Uma etapa que seguiu mostra, no card, na etapa e no Grafo, o selo âmbar "seguiu com falha · lint", com o relatório ao passar o mouse. O "Pronto para merge?" (SPEC-011) ganha o item **Etapas que seguiram com falha**, pendente até a pessoa abrir cada uma e marcar "Aceito" ou "Corrigir agora" (que faz o "Corrigir e verificar" de hoje).
- R10 · **Contagem e critérios.** Uma etapa que seguiu não vira base da contagem de testes (SPEC-023 R2) e não marca critérios pelo gate (`_checkCriteria`).

### Registro

- R11 · **Linha do tempo.** Cada degrau vira uma linha da sessão: "Verificação: ✗ testes · rerodar 1 de 1 · mesma falha", "Corrigir 1 de 2 · 38 mil tokens", "Mesma falha: pula para refazer", "Refazer 1 de 1 · sessão nova", "Parou: teto da etapa". O painel da etapa (`step_trace_panel.dart`) ganha a lista **Tentativas**: número, reação, verificação que falhou, provedor e modelo, tokens, duração e resultado.
- R12 · **Histórico.** Cada tentativa vira uma linha em `step_runs`, com a reação e a verificação. O Histórico do Orquestrador (SPEC-035 R17, SPEC-109 R13) passa a mostrar, por tipo de etapa, quantas passaram de primeira, depois de corrigir, depois de refazer, depois de escalar, quantas seguiram e quantas pararam.
- R13 · **Parada explicada.** Quando a escada chega a `parar`, o balão e o modal da etapa (SPEC-033) mostram o resumo ("rerodou 1×, corrigiu 2×, refez 1×; a falha de `testes` não mudou") e as ações de sempre: "Corrigir e verificar", "Verificar de novo", "Refazer etapa", "Escalar". O sino avisa, como hoje.

### Telas

- R14 · **Configuração.** Projeto › Configuração troca o campo "tentativas · reenvios ao agente" pela seção **Quando a verificação falha**:
  - três presets: **Cuidadoso** (`testes: [rerodar 1, parar]` e `[parar]` no resto: nada que gaste tokens sem a pessoa ver), **Padrão** (o de hoje, R4) e **Autônomo** (R16);
  - uma tabela com uma linha por verificação que o projeto tem (só aparecem `testes`, `lint` e `build` quando há comando), com a escada em chips editáveis;
  - os campos "Teto por etapa" e "Parar com a janela de 5 h em", e a frase "Hoje: mais de N falhas iguais seguidas pulam para o próximo degrau".

  Mudar qualquer linha marca o preset como "Personalizado". Gravar escreve o `config.yml`.
- R15 · **Prévia do Executar tudo.** A prévia da SPEC-064 e o diálogo Executar em Automático (SPEC-035) mostram uma linha com o preset, o teto e a cota, e o link "ajustar".
- R16 · **Preset Autônomo.** `testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]`, `lint` e `build: [corrigir 1, seguir]`, `contagem` e `verificar: [corrigir 1, parar]`, `commit` e `arvore: [corrigir 1, parar]`, `conflito: [corrigir 1, refazer 1, parar]`.

### Config

```yaml
verificacao:
  tentativas: 1              # continua valendo: N do corrigir de `padrao`
  quando-falhar:
    padrao: [corrigir 2, escalar, parar]
    testes: [rerodar 1, corrigir 2, refazer 1, escalar, parar]
    lint: [corrigir 1, seguir]
    conflito: [corrigir 1, parar]
  teto-tokens-etapa: 400000
  cota-maxima: 90            # % da janela de 5 h; 0 = não olhar
```

- R17 · **Leitura tolerante.** Reação desconhecida, N fora de 1–5 ou `seguir` onde não vale: a chave inteira cai no padrão, e a Configuração mostra o erro na linha. O app nunca deixa de verificar por causa de uma política mal escrita.

## Decisões

- D1 · **Uma escada, não um modo.** A política é uma lista de degraus por verificação, porque o comportamento de hoje (corrigir N, escalar, parar) já é uma escada. O padrão reproduz exatamente o de hoje.
- D2 · **Tokens e cota, não US$.** O teto é em tokens e a cota é a janela de 5 h do plano. O `autopilot.orcamento-dia` em US$ continua como está.
- D3 · **Só o "seguir" passa uma etapa reprovada**, e ele sempre deixa rastro no card e no "Pronto para merge?". Nenhuma etapa reprovada chega ao merge sem a pessoa ver.
- D4 · **`rerodar` não chama o agente.** Teste instável se resolve sem gastar cota; se a falha continua, o próximo degrau recebe a saída da última rodada.
- D5 · **Onde o `seguir` vale:** só em `lint`, `build`, `contagem` e `verificar`. Teste quebrado nunca segue sozinho (grill de 09/12, P1 b).
- D6 · **Teto por etapa**, não por spec: é onde a tentativa acontece, e uma etapa ruim não come o orçamento das seguintes (P2 a). Padrões: 400 mil tokens e cota em 90% da janela de 5 h.
- D7 · **Quando a escada para no "Executar tudo"**, só aquela spec espera; as outras seguem, como hoje. Nenhuma reação desliga o piloto (P3 a).
- D8 · **Só no `config.yml`**, igual para o time; sem sobreposição por máquina (P4 a).
- D9 · **`refazer` usa o modelo da última tentativa**, como o "Refazer etapa" de hoje; subir de modelo é só do `escalar` (P5 a). No Manual só valem `rerodar` e `corrigir` (R6a).
- D10 · **Preset Cuidadoso** = `testes: [rerodar 1, parar]`, resto `[parar]`.
- D11 · **Uma lista de Tentativas só**, no `step_trace_panel.dart`, criada aqui. A SPEC-121 acrescenta nela o selo "contexto mudou" e o Comparar.

## Perguntas em aberto

Nenhuma. Decididas no grill de 09/12/2026 (D5–D11).

## Fora do escopo

- Gates novos (typecheck separado, testes de integração com outro comando). O `lint:`, o `build:` e o `verificar:` já cobrem; esta spec só decide a reação.
- Os gates de decisão da SPEC-115 e o babysitter de CI da SPEC-073 (que tem a sua própria regra de parada).
- Mudar a escada de modelos, os limites de escalada ou o desvio por cota da SPEC-109; a política só os usa.
- Política diferente por spec ou por etapa.

## Design

- **O que já existe:**
  - `lib/features/board/step_gate.dart`: `StepGate.run` (commit, árvore, testes, contagem, lint, build, verificar), `runResolution` (SPEC-043), `GateReport` e `GateCheck`.
  - `lib/features/board/spec_runner.dart`: `_verify` (reenvio por `config.gate.attempts`, `gateRetryMessage`, `countGateResend`), `_afterFailure` (escada da SPEC-035/109, `nextRung`), `redo`/`rewind`/`_previousAttempt` ("Refazer etapa"), `fixGate` ("Corrigir e verificar"), `recheck` ("Verificar de novo"), `_quotaStop`/`_divert` (SPEC-109 R5) e `_recordRuns`.
  - `lib/features/project/project_config.dart`: `VerificationConfig` (`tentativas`, `timeout`, `exigir-commit`, `exigir-arvore-limpa`, `contar-testes`).
  - `lib/features/project/widgets/project_config_view.dart`: a seção "Verificação das etapas" com o campo de tentativas.
  - `lib/features/board/autopilot.dart`: `tick`, `checkBudget` (US$) e a prévia (`autopilotPlan`).
  - `lib/features/board/widgets/gate_fix_badge.dart`, `lib/features/board/step_decision.dart` (modal da SPEC-033) e `lib/features/specs/widgets/step_trace_panel.dart`.
- **Núcleo novo:** `lib/features/board/gate_policy.dart`: `GateReaction` (`rerun`, `fix`, `redo`, `escalate`, `stop`, `proceed`), `GatePolicy` (escada por verificação, teto, cota, presets), o parser tolerante e `nextReaction(policy, report, history)`, função pura que decide o degrau a partir do relatório e das tentativas já feitas (com a regra da mesma falha, R5). `failureFingerprint(GateCheck)` no mesmo arquivo.
- **Runner:** `_verify` deixa de decidir sozinho e chama `nextReaction`. `rerun` roda o comando no `StepGate` (um método novo `rerunCheck`). `fix` é o envio de hoje. `redo` usa `redo`. `escalate` usa `_afterFailure`. `stop` é o `needsInput` de hoje com o resumo. `proceed` marca feita com `waived`. O teto (R7) e a cota (R8) são conferidos antes de `fix`, `redo` e `escalate`. A resolução de conflito usa o mesmo `nextReaction` com a escada `conflito`.
- **Config:** `VerificationConfig` ganha `onFailure` (`GatePolicy`), `stepTokenCap` e `quotaMax`; leitura e escrita em `project_config.dart`, com `tentativas` mapeado para o padrão (R4).
- **Banco:** `step_runs` ganha `reaction`, `check` e `fingerprint`; `StepRunResult` ganha `retried`, `redone`, `rerun` e `waived`; `spec_steps` ganha `waived` (o relatório da falha aceita) e `waivedAck`. Migração **v42** (ordem da 0.31.0: 119 = v42, 121 = v43, 118 = v44).
- **Telas:** `lib/features/project/widgets/gate_policy_section.dart` (presets, tabela, chips), uma linha na prévia da SPEC-064 e no diálogo do Automático, o selo `GateWaivedBadge` ao lado do `GateFixBadge`, a lista Tentativas no `step_trace_panel.dart` e o item novo em `lib/features/review/widgets/merge_status_view.dart`.

## Telas

A desenhar no canvas:

1. Projeto › Configuração › Quando a verificação falha (presets e tabela)
2. Editar a escada de uma verificação (chips, aviso de escada sem fim, erro de `seguir` onde não vale)
3. Prévia do "Executar tudo" com a linha da política
4. Linha do tempo da etapa com as tentativas (rerodar, corrigir, mesma falha, refazer)
5. Etapa parada: balão e modal com o resumo do que foi tentado
6. Parada por teto de tokens e por cota
7. Card com "seguiu com falha" e o item no "Pronto para merge?"
8. Histórico do Orquestrador com as colunas novas

## Tarefas

- T1 · **Política e config** (R1–R5, R17): `gate_policy.dart`, presets, parser tolerante, `VerificationConfig` e o mapeamento de `tentativas`. Verificar: testes puros de `nextReaction` (cada reação, mesma falha, escada sem fim, padrão igual a hoje) e do round-trip do `config.yml`.
- T2 · **Runner** (R2, R6–R8, R6a, R10): `_verify` e a resolução de conflito pela política, `rerunCheck`, teto e cota antes de cada tentativa, `proceed` sem contagem nem critérios. Verificar: testes do runner com provedor e shell falsos (rerodar que passa, corrigir, mesma falha pulando, refazer, escalar, teto, cota a 91%, conflito).
- T3 · **Registro** (R11–R13): notas da linha do tempo, `step_runs` com reação, migração, lista Tentativas, resumo no modal, Histórico. Verificar: testes da migração, do repositório e de widget do painel e do modal.
- T4 · **Telas** (R9, R14–R16): seção da Configuração, linha na prévia e no Automático, selo, item do "Pronto para merge?". Verificar: testes de widget de cada estado e da gravação do `config.yml`.
- T5 · **Ponta a ponta** no app compilado, com dados isolados, num projeto de teste com um teste instável, um teste quebrado de verdade e um lint sujo, rodando "Executar tudo" com o preset Autônomo. Verificar: prints, linha do tempo e relatório com os tokens de cada tentativa.

## Critérios de aceite

- [ ] Sem `quando-falhar` no `config.yml`, uma etapa que reprova faz exatamente o que faz hoje: corrigir `tentativas` vezes, escalar no Automático e parar.
- [ ] Com `testes: [rerodar 1, …]`, um teste instável passa na segunda rodada sem chamar o agente, e a linha do tempo mostra "0 tokens".
- [ ] Duas falhas iguais seguidas pulam os `corrigir` que restam e vão para o degrau seguinte.
- [ ] `refazer` volta o worktree ao início da etapa e abre uma sessão nova com a tentativa anterior no prompt.
- [ ] Uma etapa para, com o motivo, ao passar do teto de tokens ou da cota máxima, e nenhuma tentativa nova começa.
- [ ] `seguir` deixa a etapa feita com o selo, não marca critérios, não vira base da contagem, e o "Pronto para merge?" fica pendente até a pessoa aceitar.
- [ ] A verificação da resolução de conflito segue a escada `conflito`.
- [ ] No Manual, uma etapa que reprova só faz `rerodar` e `corrigir` e para; `refazer` e `seguir` não agem.
- [ ] Cada tentativa aparece na linha do tempo e na lista Tentativas, com reação, verificação, modelo, tokens e resultado, e o Histórico do Orquestrador conta cada desfecho.
- [ ] Uma política mal escrita cai no padrão, mostra o erro na Configuração e nunca desliga a verificação.
- [ ] A prévia do "Executar tudo" mostra o preset, o teto e a cota em vigor.
