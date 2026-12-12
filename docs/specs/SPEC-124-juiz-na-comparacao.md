---
id: SPEC-124
status: rascunho
versao: 0.32.0
tipo: recurso
issue: 497
depende-de: [SPEC-079, SPEC-100, SPEC-108]
---

# Juiz na comparação

[Issue #497](https://github.com/mayroncachina/promptorium/issues/497)

## Objetivo

O Promptorium já compara. O **Comparar** da tela Prompt (SPEC-079) roda o mesmo prompt em dois lados. A SPEC-108 deixou cada lado escolher o provedor (Claude × Codex). O **Comparar A/B** do Quadro roda duas tentativas de uma etapa, cada uma na sua worktree. Nos dois casos, quem compara é a pessoa, lendo duas respostas ou dois diffs lado a lado. Quando os dois lados passam no gate e os diffs têm tamanho parecido, ela precisa ler tudo para decidir. A SPEC-108 deixou de fora "um juiz que escolhe sozinho".

Esta spec cria o **juiz**: um agente avaliador opcional. Ele lê os dois lados **sem saber quem é quem** e dá um **parecer por critério**, com uma **recomendação** e uma **confiança**. O juiz **recomenda, não aplica**. "Continuar com esta" e "Escolher esta tentativa" continuam sendo cliques da pessoa, e nada vem pré-selecionado.

O que o app consegue medir sozinho, ele mede: gate, tamanho do diff, segredos, tempo e tokens. O juiz recebe esses números como fatos e opina só no que pede leitura: critérios de aceite, qualidade, risco e aderência ao pedido.

### Exemplo

> No Quadro, a etapa R3 da spec "Cupons expirados" rodou em Comparar A/B: A no Claude Opus, B no Codex. As duas tentativas passaram no gate. A mexeu em 4 arquivos (+82 −20) e B em 6 (+141 −35). A faixa do duelo sugere: "Tentativas parecidas: o juiz pode ajudar · ~38 mil tokens".
>
> A pessoa clica em "Pedir parecer". O juiz roda no Claude (Sonnet, a linha "Juiz" em Provedores) e recebe as tentativas como "1" e "2", em ordem sorteada e sem nome de provedor nem de modelo. Em 50 segundos chega o parecer:
>
> - Critério 2 ("cupom de primeira compra recusa cliente com pedido anterior"): as duas atendem.
> - Critério 3 ("mensagem de erro em português"): só a A atende. B devolve a chave `coupon.not_eligible` sem tradução.
> - Diff: A é menor e não toca na migração. B cria um índice que a spec não pediu.
> - Segurança: nada nos dois lados.
>
> Recomendação: **A**, confiança **média**. Motivo: "atende ao critério 3; B resolve com mais código e um índice fora do pedido". O selo "Juiz recomenda A · média" aparece sobre a coluna A. A pessoa abre o diff do critério 3, confere e clica em "Escolher esta tentativa" na A.

## Requisitos

### Quando chamar

- R1 · **Pedir parecer.** Quando os dois lados terminam, um botão "Pedir parecer" aparece na barra de escolha do Comparar do Prompt e no diálogo do Comparar A/B do Quadro. Lados com erro ou interrompidos não entram. Se só um lado terminou, o botão fica desabilitado com o motivo.
- R2 · **Sugestão, não insistência.** O app sugere o juiz quando a escolha não é óbvia. No Quadro, isso vale quando os dois gates estão verdes e o diff de um lado não passa do dobro do outro. No Prompt, vale quando as duas respostas estão prontas e cada uma passa de 400 palavras. Quando um gate está vermelho e o outro verde, a faixa diz "Uma tentativa não passou no gate: o parecer provavelmente não muda a escolha", e o botão continua disponível.
- R3 · **Automático, opcional.** Em Configurações › Provedores, junto da linha "Juiz da comparação" (R13, D10), a opção "Pedir parecer sozinho" tem três valores: desligado (padrão), "só no Comparar A/B do Quadro" e "sempre que sugerido". A opção fica salva por workspace. O parecer automático respeita o teto (R12) e nunca escolhe um lado.

### O que o juiz recebe

- R4 · **Cegar os lados.** O juiz recebe os lados como "1" e "2", numa ordem sorteada e guardada com o parecer. O app tira do material:
  - o nome do provedor, do modelo e do esforço;
  - assinaturas e rodapés conhecidos (`Co-Authored-By`, "Generated with …", cabeçalhos de ferramentas);
  - os nomes das branches e das worktrees das tentativas (`branchA`/`branchB`);
  - os segredos, com o mesmo mascaramento do pacote de partida (`maskHandoffSecrets`).

  O parecer volta com 1 e 2, e o app traduz para A e B só na tela.
- R5 · **Material do Prompt.** Vão o prompt da pessoa, o contexto de partida quando houve (SPEC-108 R4), o texto final de cada lado, o plano quando o lado está em Planejar e a lista de arquivos lidos por cada lado. Tempo e tokens vão como fatos.
- R6 · **Material do Quadro.** Vão os critérios de aceite da spec (`parseCriteria`), o texto das etapas, o diff de cada tentativa contra `baseSha`, o resultado do gate de cada uma (`GateReport`: comandos, verde/vermelho e as últimas linhas da falha), as contagens de arquivos e de "+/−", os achados do vigia de segredos (`secret_scanner`), o tempo e os tokens. O juiz roda **somente leitura** na worktree da spec, na base do duelo, e pode ler o código em volta.
- R7 · **Diff grande.** Quando o material passa do teto de entrada (R12), o app corta por arquivo e mantém primeiro os arquivos que os critérios citam, depois os de código e por fim testes e gerados. O parecer sai marcado como **parcial**, com a lista do que ficou de fora.

### O parecer

- R8 · **Por critério.** O parecer traz uma linha por critério, cada uma com o veredito de cada lado ("atende", "não atende", "não dá para saber") e uma frase de motivo com arquivo e linha quando houver:
  - no Quadro: cada critério de aceite da spec, o gate, o diff, a segurança e o custo (tempo e tokens);
  - no Prompt: aderência ao pedido, correção (os arquivos e símbolos citados existem), completude do plano quando há plano, clareza e custo.

  Gate, tamanho do diff e custo saem das medidas do app (R6) e o juiz só comenta. Se o juiz contradisser uma medida, a linha mostra a medida e o aviso "o juiz divergiu da medida".
- R9 · **Recomendação e confiança.** O parecer termina com "recomenda A", "recomenda B" ou "empate", a confiança (baixa, média ou alta) e um motivo de até três frases. Confiança alta exige pelo menos um critério em que só um lado atende. Sem isso, o app rebaixa a confiança para média.
- R10 · **Na tela.** O selo "Juiz recomenda A · média" aparece sobre a coluna ou tentativa recomendada, com texto e ícone, sem depender só da cor. "Ver parecer" abre o painel com a tabela por critério, o motivo, a ordem sorteada, o provedor e o modelo do juiz, os tokens gastos e, quando houver, a marca de parcial. Os botões de escolha não mudam de lugar nem de destaque. No empate, não há selo nas colunas, só a faixa do juiz (D9).
- R11 · **Guardar.** O parecer fica salvo com a comparação. No Prompt, ele entra no JSON do evento `compare` (campo `verdict`). No Quadro, entra na coluna nova `spec_duels.verdict`. Ao escolher um lado, o app grava se a escolha seguiu o parecer (`followed`). Ao reabrir, o parecer volta igual. "Pedir de novo" troca o parecer guardado e sorteia a ordem outra vez.

### Custo e provedor

- R12 · **Estimativa e teto.** Antes de rodar, o botão mostra a estimativa ("~38 mil tokens · ~1 min"). O teto padrão é de 150 mil tokens por parecer (`comparar.juiz.teto-tokens`). Acima do teto, o app corta o material (R7) em vez de recusar. No Claude, o teto também vai como orçamento da execução estruturada. O parecer entra no registro de uso (SPEC-081) com `usageStep: 'juiz'`. A linha de peso mostra a cota que o juiz vai gastar, no formato da SPEC-108 R5, sem US$.
- R13 · **Linha "Juiz" em Provedores.** A linha nova "Juiz da comparação" fica em Configurações › Provedores (`ProviderKind.judge`, `AppFlow.judge`). O padrão é **"o provedor que não está nos lados"**:
  - nos dois lados com o mesmo provedor, o juiz usa o outro provedor, se ele estiver disponível;
  - em Claude × Codex, não existe provedor neutro, e o juiz usa o provedor da linha (padrão: Claude Code com Sonnet e esforço médio).

  A linha também guarda as opções do juiz: "Pedir parecer sozinho" (R3), o teto (R12) e a "Leitura dupla" (D5). Quando o juiz é do mesmo provedor de um dos lados, o painel avisa: "O juiz é do mesmo provedor do lado A. Ele não sabe qual é qual, mas pode preferir o estilo da própria família."
- R14 · **Execução.** O juiz é uma execução estruturada somente leitura (`runStructured`, SPEC-100) com schema próprio e sem escrita nem shell que altere arquivos. Cancelar é possível a qualquer momento e não deixa parecer pela metade.

### Acessibilidade

- R15 · O selo é lido como "Juiz recomenda a resposta A, confiança média". A tabela do parecer tem cabeçalhos de linha e de coluna. O aviso de parcial e o de divergência têm texto. "Pedir parecer" e "Ver parecer" entram na ordem do Tab logo antes dos botões de escolha.

## Decisões

- D1 · **Recomenda, não aplica.** Nenhum lado é escolhido, pré-selecionado ou destacado no botão por causa do parecer. É o limite que a SPEC-108 deixou de fora, e ele continua.
- D2 · **Medir antes de julgar.** Gate, diff, segredos, tempo e tokens são calculados pelo app. O juiz não reconta o que o app já sabe medir.
- D3 · **Sempre cego.** O cegamento (R4) vale para qualquer provedor do juiz, inclusive o neutro. Isso custa pouco e diminui o viés de marca.
- D4 · **Sem migração no Prompt.** O parecer do Prompt vai no JSON do evento `compare`, como o provedor e o esforço da SPEC-108. Só o Quadro ganha a coluna `spec_duels.verdict`.
- D5 · **Viés de posição: ordem sorteada, com "Leitura dupla" opcional** (P1c). A leitura dupla troca a ordem; se as duas discordarem, o parecer vira empate com confiança baixa.
- D6 · **Claude × Codex usa a linha "Juiz"** (P2a), cego, com o aviso do R13.
- D7 · **Juiz padrão no Claude: Sonnet, esforço médio** (P3a); a pessoa troca na linha.
- D8 · **Autopilot chama o juiz e continua parado** (P4b), só com "Pedir parecer sozinho" ligado; a escolha continua sendo da pessoa (D1).
- D9 · **Empate só na faixa.** Empate aparece só na faixa do juiz ("Juiz: empate · baixa"), sem selo nas colunas.
- D10 · **Sem seção "Comparar".** Não há seção "Configurações › Comparar": "Pedir parecer sozinho", o teto e a Leitura dupla ficam junto da linha "Juiz da comparação" em Configurações › Provedores.
- D11 · **Autopilot do canvas é ilustrativo.** A tela do Autopilot do canvas é ilustrativa; a implementação encaixa o comportamento (parado com o parecer pronto e a notificação) na tela real.

## Perguntas em aberto

Nenhuma. Respondidas no grill de 12/12/2026 (veja as Decisões).

## Fora do escopo

- Escolher sozinho, inclusive no Autopilot.
- Mais de dois lados e torneios entre tentativas.
- Estatística de "quem ganha mais" por provedor ou modelo e ranking de modelos. O `followed` fica guardado para uma spec futura.
- Rodar testes novos ou escrever código para provar um critério. Isso é o "Provar com teste" do bug finder (SPEC-117), que pode ser ligado aqui depois.
- Juiz nas Sessões, na VIBE e no Review automático.
- Mostrar US$.

## Design

### O que já existe

- `lib/features/prompt/compare/compare_run.dart`: `CompareSide` (provedor, modelo, esforço, métricas, peso) e `CompareRun`, que é gravado como JSON no evento `compare`.
- `lib/features/prompt/compare/compare_controller.dart`: `choose` (l. 853) e o início dos lados (`_startSide`, l. 268). `compare_handoff.dart`: o pacote de partida e o `maskHandoffSecrets`.
- `lib/features/prompt/compare/widgets/compare_view.dart`: `_ChooseBar` (l. 576), `_Header` e `_SideColumn`. `compare_metrics.dart`: tempo, tokens e peso por cota.
- `lib/features/board/spec_runner.dart`: `_startDuel` (l. 1558), com os relatórios de gate em `reportA`/`reportB`. `lib/features/board/step_gate.dart`: `GateReport`. `widgets/duel_dialog.dart`: o gate, os arquivos e o diff de cada tentativa. `widgets/duel_start_dialog.dart`.
- `lib/data/db/app_database.dart`: tabela `SpecDuels` (l. 473), `appSchemaVersion = 41`.
- `lib/core/providers/structured_run.dart`: `runStructured` (l. 487), `ProviderKind` (l. 83) e `ClaudeStructuredExtras.maxBudgetUsd`. `lib/core/providers/capabilities.dart`: `AppFlow` e `ProviderFlows`.
- `lib/features/critique/`: o modelo mais próximo (serviço, schema, estado e uso no ledger com um `step` próprio, `critique_usage.dart`).
- `lib/features/specs/spec_file.dart` (`parseCriteria`), `lib/core/secrets/secret_scanner.dart`, `lib/features/cost/usage_ledger.dart` e `lib/features/settings/provider_kind_card.dart`.

### Componentes

- **Núcleo** em `lib/features/judge/`:
  - `judge_models.dart`: `JudgeVerdict`, `JudgeCriterion`, `JudgeCall` (A, B ou empate), `JudgeConfidence`, a ordem sorteada, `partial`, `followed`;
  - `judge_schema.dart`;
  - `judge_material.dart`: monta o material cego dos dois contextos (R4–R7), corta pelo teto e aplica a ordem;
  - `judge_service.dart`: estimativa, `runStructured` em `AppFlow.judge`, validação (rebaixar a confiança, marcar divergência da medida), cancelamento;
  - `judge_suggest.dart`: a regra do R2.
- **Prompt:** `CompareRun` ganha `verdict` (JSON opcional; eventos antigos abrem sem parecer). `CompareController` ganha `requestVerdict(id)` e grava `followed` em `choose`. Os widgets novos são `widgets/judge_badge.dart` e `widgets/judge_panel.dart`, ligados ao `_ChooseBar` e ao `_Header`.
- **Quadro:** `spec_runner.dart` monta o material a partir de `baseSha`, dos diffs e dos `GateReport`. `duel_dialog.dart` mostra a sugestão, o botão, o selo e o painel, reaproveitando `judge_panel.dart`.
- **Provedor:** `AppFlow.judge('Juiz da comparação')`, `ProviderKind.judge`, liberado para o Claude e o Codex em `ProviderFlows.defaults`. A regra "o provedor que não está nos lados" fica em `judge_service.dart` e usa `providerForKind` como reserva.
- **Config:** `comparar.juiz.teto-tokens`, `comparar.juiz.automatico` e `comparar.juiz.leitura-dupla` em `app_settings`, por workspace, editadas na linha "Juiz da comparação" de Provedores (D10).

### Migração

A próxima versão livre de migração: coluna `verdict` (texto, JSON, nula) em `spec_duels`. O Prompt não migra (D4).

### Arquivos tocados

- `lib/features/judge/` (novo), `lib/features/prompt/compare/` e `widgets/`
- `lib/features/board/spec_runner.dart`, `widgets/duel_dialog.dart`
- `lib/core/providers/capabilities.dart`, `structured_run.dart`, `lib/features/settings/provider_kind_card.dart`
- `lib/data/db/app_database.dart`, `lib/data/repos/spec_duels_repo.dart`
- `test/features/judge/`, `test/features/prompt/compare/`, `test/features/board/duel_*`

## Telas

Canvas validado pelo usuário em 12/12/2026: <https://claude.ai/artifact/5x5tSJ7AskoZVV8cetAHTd> (cópia e PNGs em `docs/mockups/spec-124/`).

1. Prompt › Comparar: dois lados prontos, "Pedir parecer" com a estimativa e a linha de peso do juiz (R1, R2, R12).
2. Parecer chegou: o selo "Juiz recomenda B · alta" sobre a coluna, com os botões de escolha sem mudança (R9, R10).
3. Painel "Ver parecer" do Prompt: tabela por critério, motivo, ordem sorteada, provedor do juiz e aviso de mesmo provedor (R8, R10, R13).
4. Comparar A/B do Quadro com a sugestão "Tentativas parecidas" (R2, R12).
5. Parecer do duelo por critério de aceite, gate, diff, segurança e custo (R6, R8, R10).
6. Parecer parcial com a lista do que ficou de fora e uma linha com "o juiz divergiu da medida" (R7, R8).
7. Leitura dupla discordante: empate com confiança baixa, só na faixa (D5, D9).
8. Configurações › Provedores: a linha "Juiz da comparação" com "Pedir parecer sozinho", teto e Leitura dupla (R3, R12, R13, D10).
9. Autopilot parado com o parecer pronto (D8; ilustrativo, D11).
10. Estados: lado interrompido, juiz lendo, gate vermelho × verde, respostas curtas, reaberto e leitor de tela (R1, R2, R11, R14, R15).

## Tarefas

- T1 · **Núcleo** (R4–R9, R12, R14): modelos, schema, material cego, corte pelo teto, serviço, `AppFlow`/`ProviderKind` e ledger. Verificar: testes com um provedor falso (cegamento sem nomes nem segredos, ordem sorteada, corte por prioridade, rebaixamento da confiança, divergência da medida, cancelamento).
- T2 · **Prompt** (R1, R2, R10, R11, R15): `requestVerdict`, `verdict` no evento `compare`, `followed`, selo e painel. Verificar: testes do controller e de widget, incluindo um evento antigo sem parecer.
- T3 · **Quadro** (R1, R2, R6, R10, R11): material do duelo, migração da coluna `verdict`, sugestão e painel no diálogo. Verificar: testes da migração, da sugestão (gate vermelho × verde, diffs parecidos) e do diálogo.
- T4 · **Provedor e config** (R3, R12, R13): linha em Provedores, regra do provedor neutro, aviso de mesmo provedor e opções. Verificar: testes da escolha do provedor nos três casos (Claude × Claude, Codex × Codex, Claude × Codex).
- T5 · **Ponta a ponta** no app compilado, com dados isolados (`XDG_DATA_HOME`, xdotool) e provedores falsos: um parecer no Prompt e outro no Quadro, com prints em `docs/mockups/spec-124/app/`.

## Critérios de aceite

- [ ] "Pedir parecer" aparece só com os dois lados prontos, mostra a estimativa e roda somente leitura.
- [ ] O material do juiz não contém nome de provedor, de modelo, de branch das tentativas nem segredos, e a ordem dos lados é sorteada e guardada.
- [ ] O parecer traz uma linha por critério de aceite da spec no Quadro, e as linhas de gate, diff e custo usam as medidas do app.
- [ ] Confiança alta sem um critério que só um lado atende é rebaixada para média.
- [ ] O selo e o painel aparecem, e nenhum lado é escolhido nem pré-selecionado pelo parecer.
- [ ] Acima do teto, o material é cortado na ordem do R7 e o parecer sai marcado como parcial.
- [ ] Com os dois lados no mesmo provedor, o juiz usa o outro quando disponível; em Claude × Codex, usa a linha "Juiz" e mostra o aviso.
- [ ] O parecer volta ao reabrir o app, no Prompt e no Quadro, e a escolha grava `followed`.
- [ ] O gasto do juiz aparece no registro de uso como `juiz`, sem US$.
- [ ] O leitor de tela anuncia a recomendação e a confiança, e a tabela do parecer tem cabeçalhos.
- [ ] O projeto compila e a análise estática passa.
