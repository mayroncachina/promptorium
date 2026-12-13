---
id: SPEC-123
status: rascunho
versao: 0.32.0
tipo: recurso
issue: 496
depende-de: [SPEC-076, SPEC-086, SPEC-112, SPEC-115, SPEC-116, SPEC-117]
---

# Caixa "O que precisa de mim"

[Issue #496](https://github.com/mayroncachina/promptorium/issues/496)

Na interface, a caixa se chama **"Para você"** (D9). "O que precisa de mim" é o nome desta spec e um termo de busca na paleta.

## Objetivo

O Promptorium ganha uma **caixa única** com tudo o que espera uma decisão da pessoa, em todos os workspaces, em ordem de prioridade. Ela inclui as perguntas e aprovações dos agentes, os gates parados, os conflitos, as perguntas em aberto das specs, os achados novos do bug finder, as issues canceladas com spec em andamento e as sugestões de débito. Cada item tem um motivo, um destino e as ações que cabem nele. A pessoa pode adiar ou dispensar o que não é urgente.

Hoje "precisa de você" é calculado em quatro lugares, cada um de um jeito:

- **Início › Para você** (`buildInbox`, em `lib/features/home/home_inbox.dart`) mostra só o workspace ativo.
- **Atividades › Precisa de você** (SPEC-076 R2, `Activity.needsYou`) cobre todos os workspaces, mas só processos vivos.
- **O radar da bandeja** (SPEC-041, `tray_radar.dart`) lê o `workspaceInboxProvider` de cada workspace.
- **A notificação com o robô** (SPEC-086, `agentRequestsProvider`) sai das Atividades.

O card do Quadro (SPEC-030) usa ainda `boardAttentionReason`. E o que não é processo vivo não aparece em nenhum desses lugares: um achado crítico do bug finder, uma issue cancelada, uma sugestão de débito do agente, uma pergunta em aberto de uma spec que está para rodar. Fica cada um na sua tela.

Esta spec cria **uma fonte só**, o registro `needsMe`, e faz a caixa e os quatro pontos acima lerem dela. Nenhum item é calculado duas vezes, e o número do menu, o do radar e o da caixa são sempre o mesmo.

A caixa **só organiza**. As ações levam ao lugar onde a decisão já existe ou repetem a ação que já existe lá (aprovar, recusar, responder). Ela não cria um caminho novo de decisão.

### Exemplo

> São 16:10 e a pessoa volta do almoço. O menu mostra **Início · 7**. Ela aperta `Ctrl+J`, e a caixa abre com três faixas:
>
> - **Agente parado (2):** a Ada (SPEC-121) pede para rodar `flutter test` há 14 min; o gate da etapa 3 da SPEC-122 espera uma escolha, e a opção recomendada vem com a crítica **grave** (SPEC-115) no próprio item.
> - **Entrega travada (1):** o PR #498 tem conflito com a main.
> - **Para decidir (4):** a issue #490 foi cancelada e a SPEC-119 ainda está em execução; o bug finder achou um **crítico** de confiança alta em `issue_new_spec.dart:142`; a SPEC-124 tem 2 perguntas em aberto e está marcada para o Autopilot das 18h; o agente sugeriu um débito na sessão de ontem.
>
> Ela aperta `A` na Ada e o item some. Com `Enter` no gate, abre o modal de decisão da SPEC-122. Adia a pergunta da SPEC-124 para "amanhã 9h" com `S`, e dispensa a sugestão de débito com `D`, que pede confirmação porque dispensar uma sugestão é recusá-la. O menu passa a mostrar **Início · 3**, o mesmo número do tooltip da bandeja.

## Requisitos

### A fonte única

- R1 · **Registro `needsMe`.** Um provider puro junta todas as fontes de todos os workspaces abertos e devolve uma lista de `NeedItem`. Cada item tem:
  - tipo e faixa (R3);
  - workspace;
  - referência (`SPEC-122 · etapa 3`, `PR #498`, `#490`, `bug a1b2c3`);
  - título e motivo, cada um em uma linha;
  - desde quando espera;
  - destino (o mesmo `AlertTarget` da SPEC-086);
  - semente do robô, quando houver agente (SPEC-076 R5);
  - **chave estável**, o tipo mais o ID da fonte, que sobrevive a reabrir o app.
- R2 · **Fontes.** As fontes de hoje e as novas:

  | Tipo | Fonte | Faixa |
  |---|---|---|
  | aprovação (sessão, Prompt, VIBE) | `SessionManager.approvals`, `ConversationManager` | 1 |
  | pergunta do agente, plano pronto | `AgentRequest` (`agent_alerts.dart`) | 1 |
  | segredo encontrado | `secretBlocksProvider` (SPEC-085) | 1 |
  | etapa em `needs_input` ou gate à espera de escolha | `specStepsProvider`, `boardAttentionReason` | 1 |
  | conflito de merge ou de rebase na etapa | `spec_runner.dart`, `step_decision_apply.dart` | 2 |
  | PR com problema (checks falhando, conflito, mudanças pedidas) | `prHasProblem`, `prBabysitterProvider` | 2 |
  | sessão interrompida ou que falhou | `buildInbox` (`interrupted`) | 2 |
  | aguardando review | `reviewQueueProvider` | 3 |
  | perguntas em aberto de uma spec prestes a rodar (R4) | `spec_file.dart`, `spec_answers.dart` | 3 |
  | issue cancelada ou duplicada com spec em andamento | `issueDivergenceOf` (SPEC-116) | 3 |
  | achado novo alto ou crítico com confiança média ou alta | `BugStore` (SPEC-117) | 3 |
  | sugestão de débito pendente ou "pago de carona?" | `DebtBoard`, `DebtLinksRepo` (SPEC-112) | 4 |
  | decisão pendente (DP) ligada a uma spec em andamento | `DebtBoard.decisions` | 4 |

  A **crítica grave** (SPEC-115) não vira item próprio. Ela sobe o gate onde aparece para o topo da faixa 1 e mostra o selo no item. Assim o mesmo gate não aparece duas vezes.
- R3 · **Prioridade.** Quatro faixas, nesta ordem:
  1. **Agente parado:** há um processo esperando a pessoa agora;
  2. **Entrega travada:** nada espera, mas uma spec ou um PR não anda sem ela;
  3. **Para decidir:** pede uma decisão, sem prazo imediato;
  4. **Para revisar:** sugestões e pendências leves.

  Dentro de uma faixa, o que espera há mais tempo vem primeiro. Um gate com crítica grave e um achado crítico sobem para o topo da sua faixa. Workspaces não mudam a ordem; o nome do workspace aparece no item quando há mais de um.
- R4 · **Perguntas em aberto só quando importam.** Uma spec com perguntas em aberto entra na caixa só quando vai rodar: está na fila do Autopilot, está agendada, ou a pessoa clicou em "Executar" e o app avisou. Spec em rascunho, parada, não entra; as perguntas continuam no painel da Specs (`spec_questions_panel.dart`).
- R5 · **Um item por coisa.** O mesmo pedido visto por duas fontes vira um item só. Por exemplo, a aprovação de uma etapa aparece no `SessionManager` e na `Activity`, mas é um item com a chave da aprovação. Quando o pedido é respondido, o item sai em até 2 segundos, em todos os pontos de leitura (R12).

### A caixa

- R6 · **Onde mora.** A tela **Início** passa a ser a caixa. A lista "Para você" vira a caixa de todos os workspaces, com o filtro "Só este workspace". O Início tem três colunas: a lista, o detalhe do item selecionado e o painel "Agora", que também respeita o filtro "Só este workspace" (D10). O menu lateral mantém o item Início, com o contador âmbar da caixa (ver P1).
- R7 · **Atalho global.** `Ctrl+J` abre Início com o primeiro item selecionado, de qualquer tela. A paleta (`Ctrl+K`) ganha "Para você", que também aparece ao buscar "o que precisa de mim" (D9). A folha de atalhos (`Ctrl+/`) lista os atalhos do R9.
- R8 · **Linha do item.** Cada linha tem:
  - o robô do agente, quando houver, ou o ícone do tipo;
  - a referência e o título;
  - o motivo;
  - "há 14 min";
  - os selos que se aplicam: crítica grave, gravidade do achado, estado da issue;
  - as ações rápidas do tipo: Aprovar e Recusar na aprovação; Abrir no resto.

  Um painel ao lado mostra o detalhe do item selecionado com as ações completas, as mesmas da tela de origem.
- R9 · **Teclado.** Na caixa:
  - `J` e `K` (ou setas) andam pelos itens;
  - `Enter` abre o destino;
  - `A` aprova e `R` recusa, só em aprovação;
  - `S` adia (R10);
  - `D` dispensa (R11);
  - `U` desfaz a última ação de adiar ou dispensar;
  - `1` a `4` filtram pela faixa e `0` limpa o filtro.

  Os atalhos globais `Ctrl+Shift+A` e `Ctrl+Shift+D` (aprovar ou recusar a mais antiga) passam a usar a ordem da caixa.
- R10 · **Adiar.** Opções: 1 hora, até amanhã às 9h, até a próxima mudança do item. Um item adiado sai da lista, do contador, do radar e da notificação, e volta na hora marcada ou quando a fonte muda (por exemplo, um novo comentário no PR). A aba "Adiados" mostra os adiados, com "Trazer de volta". Itens da faixa 1 podem ser adiados por no máximo 1 hora, porque um agente está parado esperando.
- R11 · **Dispensar.** Só nas faixas 3 e 4. Dispensar não muda a fonte, a não ser nos casos abaixo, que pedem confirmação:
  - **sugestão de débito:** dispensar é recusar a sugestão (SPEC-112);
  - **achado do bug finder:** dispensar só tira da caixa; o achado continua "novo" na aba Bugs. Para não voltar em varreduras, a pessoa usa o "Descartar" da SPEC-117.

  O item dispensado não volta, a não ser que a fonte mude de estado (por exemplo, a issue é reaberta e cancelada de novo). A aba "Dispensados" mostra os dos últimos 30 dias, com "Desfazer".
- R12 · **Vazio.** Sem itens, a caixa mostra "Nada esperando por você", com a contagem dos adiados e a hora do próximo que volta.

### Os pontos que passam a ler da caixa

- R13 · **Menu lateral.** O contador de Início é o total da caixa, sem os adiados e os dispensados. O de Atividades continua a contar só os processos vivos que precisam de você (a faixa 1), lido do mesmo registro. `navBadgesProvider` passa a ler `needsMe`.
- R14 · **Radar da bandeja.** O selo "Para você" acende com qualquer item da faixa 1; o selo "Problema", com a faixa 2. O menu da bandeja lista, sob "Para você", os itens das faixas 1 e 2 na ordem da caixa, até 6, e "Mais N em Início". O tooltip conta o total da caixa. `tray_radar.dart` deixa de chamar `workspaceInboxProvider`.
- R15 · **Atividades.** A aba "Precisa de você" passa a se chamar "Para você" e mostra as atividades cujo item da faixa 1 está na caixa e não está adiado. `Activity.needsYou` continua existindo para a pose do robô, mas a contagem vem do registro.
- R16 · **Notificações.** A notificação com o robô (SPEC-086) sai para os itens novos da faixa 1, como hoje. Os itens novos da faixa 2 e os achados críticos saem como notificação sem robô, com o ícone do app, só uma vez por item. Itens adiados e dispensados não notificam. O sino da barra de título continua sendo o histórico do que aconteceu, não a caixa.
- R17 · **Card do Quadro.** O selo "Para você" e o motivo do card (SPEC-030 R4) vêm do item da caixa para aquela spec. O card continua pulsando enquanto a fonte espera, mesmo com o item adiado: adiar silencia a caixa e os avisos, não o estado da spec (ver P3).

## Decisões

- D1 · **Fonte única, sem cópia.** O registro é derivado em memória das fontes, como o `buildInbox` de hoje. Só o estado de adiado e dispensado é gravado, numa tabela nova `NeedSnoozes` (chave estável, até quando, dispensado em, motivo), na próxima migração livre.
- D2 · **A caixa não decide nada nova.** Toda ação é a mesma da tela de origem, chamada pelo mesmo código.
- D3 · **Crítica grave não é item.** Ela qualifica o gate onde aparece (R2), para não duplicar o pedido.
- D4 · **O sino continua.** O sino é histórico; a caixa é o que falta fazer. Abrir um não marca o outro.
- D5 · **A caixa mora no Início** (P1a): a lista "Para você" vira a caixa de todos os workspaces, sem item novo no menu.
- D6 · **Escopo padrão: todos os workspaces** (P2a), com o filtro "Só este workspace".
- D7 · **Adiar não tira o pulso do card** (P3a): silencia caixa, contador, radar e notificação; o pulso continua sendo o lembrete (SPEC-030 R5).
- D8 · **DPs só de spec em andamento** (P4a).
- D9 · **O nome é "Para você" em todo lugar** (Início, menu, bandeja, Atividades, paleta); "o que precisa de mim" é só termo de busca na paleta. Validado no canvas em 12/12/2026.
- D10 · **O Início tem três colunas** (lista, detalhe, Agora) e o "Agora" também respeita o filtro "Só este workspace". Validado no canvas em 12/12/2026.
- D11 · **Adiar também esconde o cartão flutuante.** Um pedido de aprovação adiado na caixa some do cartão flutuante (`GlobalApprovals`) até o adiamento vencer; depois ele volta, se o pedido continuar pendente. Decidido em 13/12/2026.
- D12 · **Conflito de PR avisa uma vez só.** O aviso de conflito vem só da caixa "Para você" (R16, faixa 2); o babysitter (`PrBabysitter`) deixa de notificar "PR com conflito". Os outros avisos dele (PR mergeado ou fechado, CI vermelho depois da correção automática) continuam. Decidido em 13/12/2026.

## Perguntas em aberto

Nenhuma. Respondidas no grill de 12/12/2026 (veja as Decisões).

## Fora do escopo

- Um motor de automação por eventos e gatilhos (a outra metade da seção 3.7 da comparação).
- Responder pela caixa o que hoje pede uma tela própria: o modal de decisão do gate, o diálogo de issues do bug finder, o editor de spec. A caixa só abre essas telas.
- Notificar fora do app (e-mail, celular).
- Mudar o que conta como "precisa de você" nas Atividades (SPEC-076 R2) ou as regras contra spam da SPEC-086.

## Design

- **Núcleo:** `lib/features/home/needs_me.dart`, com `NeedItem`, `NeedKind`, `NeedBand`, a função pura `buildNeedsMe` e o `needsMeProvider`. Ela absorve o `buildInbox` de `home_inbox.dart`, que vira um adaptador e depois sai. As fontes novas entram como funções pequenas:
  - `needsFromIssues` (sobre `issue_divergence.dart` e `issue_state_watcher.dart`);
  - `needsFromBugs` (sobre `bug_store.dart` e `bug_issue_watcher.dart`);
  - `needsFromDebts` (sobre `debt_board.dart` e `DebtLinksRepo`);
  - `needsFromOpenQuestions` (sobre `spec_file.dart`, `spec_answers.dart` e `autopilot.dart`);
  - `needsFromCritique` (sobre `critique_state.dart`, que só marca o gate).
- **Dedup e chave:** `need_key.dart`, com a chave estável de cada tipo (ID da aprovação, `spec:step`, número do PR, `fp` do achado, número da issue, ID do débito).
- **Adiar e dispensar:** tabela `NeedSnoozes`, repositório `need_snoozes_repo.dart` em `lib/data/repos/` e um timer que traz de volta os adiados vencidos.
- **Tela:** `lib/features/home/home_screen.dart` troca `_Inbox` por `widgets/needs_me_list.dart` e `widgets/need_detail.dart`. As ações de cada tipo saem de `_InboxRow` e de `global_approvals.dart` para `need_actions.dart`, que as duas telas usam.
- **Atalhos:** `OpenNeedsMeIntent` (`Ctrl+J`) em `lib/ui/shell/shell_intents.dart`; os atalhos da lista ficam no widget; a folha em `shortcut_sheet.dart` e a entrada na `command_palette.dart`.
- **Pontos de leitura:**
  - `navBadgesProvider` (`home_inbox.dart`) e `side_bar.dart`;
  - `trayRadarProvider` (`tray_radar.dart`);
  - `activitiesNeedingYouProvider` (`activities_state.dart`);
  - `agentRequestsProvider` e `AgentAlerts` (`agent_alerts.dart`), que filtram os adiados;
  - `boardAttentionReason` (`board_rules.dart`).
- **Destino:** `AlertTarget` e `openAlertTarget` (`alert_target.dart`) ganham os destinos novos: aba Bugs com o achado, Specs com o painel de perguntas, Débitos e decisões com a linha, a spec com o aviso da issue.

## Telas

Canvas validado pelo usuário em 12/12/2026: <https://claude.ai/artifact/7BzxitJxU8M1auV5QnYwCy> (cópia e PNGs em `docs/mockups/spec-123/`).

1. Início · a caixa "Para você" de todos os workspaces, com as quatro faixas e o gate com crítica grave selecionado
2. Filtro "Só este workspace" · a aprovação ASK do `wget`; o "Agora" mostra só esse workspace
3. Ação feita pela caixa · `A` aprova e o item sai
4. Adiar · o menu de opções
5. Aba "Adiados" · o card no Quadro continua pulsando
6. Dispensar · a confirmação de uma sugestão de débito
7. Aba "Dispensados" · o achado continua novo na aba Bugs
8. Caixa vazia · "Nada esperando por você"
9. Menu, bandeja, Atividades e Quadro · o mesmo número lido da caixa
10. Paleta e folha de atalhos

## Tarefas

- T1 · **Registro** (R1–R5): `NeedItem`, `buildNeedsMe`, as fontes de hoje e as novas, chave e dedup. Verificar: testes puros de cada fonte, da ordem das faixas, da crítica grave subindo o gate e da dedup aprovação/atividade.
- T2 · **Adiar e dispensar** (R10, R11): tabela, migração, repositório, timer e a volta quando a fonte muda. Verificar: testes com relógio falso e da migração.
- T3 · **A caixa** (R6–R9, R12): tela, detalhe, ações extraídas e teclado. Verificar: testes de widget de cada tipo, dos atalhos e do vazio.
- T4 · **Pontos de leitura** (R13–R17): menu, radar, Atividades, notificações e card lendo do registro. Verificar: um teste que monta as mesmas fontes e confere que os cinco números batem.
- T5 · **Ponta a ponta** no app compilado, com dados isolados e dois workspaces, e o guia de uso. Verificar: prints e relatório.

## Critérios de aceite

- [ ] Com dois workspaces, a caixa mostra os itens dos dois, na ordem das faixas, e o filtro mostra só um.
- [ ] Um achado crítico do bug finder, uma issue cancelada com spec em andamento e uma sugestão de débito aparecem na caixa sem abrir as telas de origem.
- [ ] Um gate com crítica grave aparece uma vez só, no topo da faixa 1, com o selo.
- [ ] O contador de Início, o tooltip da bandeja e o total da caixa são sempre iguais; responder um pedido tira o item de todos em até 2 segundos.
- [ ] `Ctrl+J` abre a caixa de qualquer tela; `J`, `K`, `Enter`, `A`, `R`, `S`, `D` e `U` funcionam.
- [ ] Um item adiado some da caixa, do contador, do radar e da notificação, e volta na hora marcada ou quando a fonte muda.
- [ ] Um item da faixa 1 não pode ser dispensado nem adiado por mais de 1 hora.
- [ ] Dispensar um achado não o descarta na aba Bugs; dispensar uma sugestão de débito pede confirmação e a recusa.
