---
id: SPEC-120
status: rascunho
versao: 0.32.0
tipo: recurso
issue: 493
depende-de: [SPEC-117, SPEC-116, SPEC-115, SPEC-073, SPEC-076]
---

# Automações por evento: "quando X, faça Y"

[Issue #493](https://github.com/mayroncachina/promptorium/issues/493)

## Objetivo

O Promptorium ganha **automações por evento**: regras do tipo "quando X acontecer, faça Y", por projeto, guardadas no `.promptorium/config.yml`. Um evento é algo que o app já percebe, como um merge na main, uma issue fechada, o CI que falhou, um comentário novo no PR ou uma tag nova. Uma ação é algo que o app já sabe fazer: rodar o bug finder (SPEC-117), rodar a crítica de abordagem (SPEC-115), revisar a spec de novo, abrir a correção do CI (SPEC-073) ou só avisar no sino.

Hoje cada automático tem a sua chave e o seu relógio. O bug finder roda toda semana ou depois de merge (`bugs.agendar`, em `bug_schedule.dart`). O "Corrigir CI" automático depende de `review.corrigir-ci: automatico`. O Autopilot tem o início agendado (`autopilot.dart`, `scheduleTick`). O "Acompanhar PR" consulta os PRs a cada 2 minutos. Cada um tem a sua regra de teto e de recuperação, e nem todos respeitam o "Pausar automáticos" (SPEC-076 R8): o `BugScheduler` não consulta `automationPaused`. A pessoa não tem um lugar só para ver o que roda sozinho, o que disparou e quanto gastou.

As regras rodam **só com o app aberto**, como o agendamento do bug finder (SPEC-117 P4). O que acontecer com o app fechado é recuperado na próxima abertura. Cada regra tem um **teto de tokens**, e nada destrutivo acontece sem a pessoa.

### Exemplo

> Em Projeto › Automações, a pessoa cria a regra "Bugs depois do merge": **quando** a main avançar, **se** o merge tocar `lib/**`, **faça** o bug finder na profundidade rápida, só nas mudanças do merge, com teto de 60 mil tokens. Modo: automático.
>
> Na sexta ela fecha o app. No sábado, dois PRs são mergeados pelo GitHub. Na segunda, ao abrir, o sino diz: "2 eventos enquanto o app estava fechado · Bugs depois do merge rodou uma vez para os dois merges". A varredura gasta 41 mil tokens e acha um bug alto, que aparece na aba Bugs.
>
> Na mesma manhã, o CI do PR da SPEC-031 fica vermelho. A regra "CI falhou → corrigir" está em modo **perguntar**: o sino mostra "CI falhou na SPEC-031 · Corrigir CI?", com "Corrigir" e "Ignorar". Ela clica em Corrigir, e o fluxo da SPEC-073 segue como sempre.

## Requisitos

### Regras

- R1 · **O que é uma regra.** Uma regra tem nome, um evento (**quando**), condições opcionais (**se**), uma ação com os seus parâmetros (**faça**), o modo, o teto de tokens e o estado (ligada ou desligada). Cada regra tem um `id` estável, usado no histórico e nos cursores de recuperação.
- R2 · **Eventos.** Sete eventos, todos tirados do que o app já consulta:
  - **merge na main:** a branch padrão (local ou a do remoto) avançou, como no `_afterMerge` do `bug_schedule.dart`;
  - **issue fechada:** uma issue ligada a uma spec fechou (concluída ou cancelada), pela checagem do `issue_state_watcher.dart` (SPEC-074, SPEC-116);
  - **CI falhou:** um check do PR de uma spec ficou vermelho num commit novo (`PrStatus` do `pr_babysitter.dart`);
  - **PR recebeu comentário:** um comentário ou review novo no PR de uma spec, de outra pessoa que não o próprio app;
  - **nova tag:** uma tag nova no repositório (`readLocalTags`, depois do `git fetch --tags` que o app já faz);
  - **spec criada:** uma spec nova na pasta de specs, pela Nova spec ou pela importação de issues;
  - **horário:** toda semana ou todo dia, num dia e numa hora, para cobrir o agendamento semanal de hoje.
- R3 · **Condições.** Cada evento tem filtros próprios, todos opcionais:
  - merge e tag: caminhos tocados (globs) e o padrão da tag (`v*`);
  - issue: labels e o motivo do fechamento;
  - CI: nome do job ou do workflow;
  - comentário: autor (com "não eu" marcado por padrão) e se é review pedindo mudança;
  - spec: tipo (`recurso`, `correcao`…).
- R4 · **Ações.** Seis ações, todas reaproveitando o que existe:
  - **bug finder:** profundidade (rápida ou padrão) e focos; o escopo vem do evento (as mudanças do merge, as desde a tag anterior, os arquivos da spec); nunca prova com teste (como na SPEC-117 R21);
  - **crítica de abordagem:** critica as Decisões da spec do evento (gate `specDecisions` do `critique_service.dart`);
  - **revisar de novo:** roda o revisor automático da spec do evento (`auto_reviewer.dart`, `review`);
  - **corrigir CI:** chama o `CiFixer.fix` da SPEC-073, que manda o log para a sessão da spec;
  - **rodar CI de novo:** só os jobs que falharam (`CiFixer.rerun`);
  - **só avisar:** uma notificação no sino, sem agente e sem tokens.

  Cada ação lista os eventos em que faz sentido. O editor só oferece as combinações válidas: crítica e revisão pedem um evento com spec; corrigir CI pede o evento CI falhou.
- R5 · **Modos.** **Automático** roda sem perguntar. **Perguntar** deixa no sino e em Atividades um pedido com "Rodar" e "Ignorar", que expira em 24 horas. Ações que só leem (bug finder, crítica, revisão, só avisar) podem ser automáticas. Ações que mexem no PR (corrigir CI, rodar CI de novo) começam em perguntar. A exceção é a conversão: a regra "CI falhou → corrigir" que vem de `review.corrigir-ci: automatico` continua automática (D14).
- R6 · **Nada destrutivo.** Nenhuma ação faz merge, fecha issue, apaga branch, faz force push ou descarta um achado. O único commit que uma regra pode gerar é o da correção de CI, pelo fluxo da SPEC-073, com o limite dela: uma correção automática por commit vermelho, e parada se a correção também ficar vermelha.

### Execução

- R7 · **Só com o app aberto.** Um motor único confere os eventos ao abrir o app e num timer, sem nada instalado no sistema. Os eventos de PR e de CI vêm do `tick` que o app já faz a cada 2 minutos (`main.dart`); os de git, de tag e de horário, a cada 10 minutos; os de issue, junto com a checagem de 10 minutos do `issue_state_watcher`.
- R8 · **Recuperação.** Cada regra guarda um cursor por workspace: o último head visto, a última tag, o último comentário, o último horário cumprido. Na abertura, o motor compara o cursor com o estado atual. Os eventos perdidos de uma mesma regra viram **uma execução só**: dois merges viram uma varredura do intervalo inteiro. Um horário perdido roda uma vez. A recuperação olha no máximo 7 dias para trás; o resto é registrado como "perdido" no histórico, sem rodar. O sino resume a recuperação numa notificação só.
- R9 · **Teto de tokens.** Cada regra tem um teto por execução (padrão: 60 mil) e um teto por dia (padrão: 200 mil), ambos ajustáveis. O teto por execução é passado à ação: o bug finder já para no teto (SPEC-117 R8); a crítica e a revisão param e guardam o que tiverem. Ao bater o teto do dia, a regra fica "em espera até amanhã" e avisa uma vez. O gasto vem do `usage_ledger.dart`.
- R10 · **Cota.** Antes de rodar, o motor olha a janela de 5 horas (`quota_forecast.dart`). Acima de 80% de uso, a execução fica na fila e tenta de novo depois da renovação. A estimativa de cada execução aparece no pedido do modo perguntar.
- R11 · **Pausar automáticos.** O interruptor da SPEC-076 R8 segura todas as regras: os eventos continuam sendo registrados e os cursores não avançam, e quem volta a ligar vê "N eventos esperando", com "Rodar agora" e "Descartar".
- R12 · **Sem laço e sem pilha.** Uma regra não roda duas vezes ao mesmo tempo no mesmo workspace. Um evento causado por uma ação de regra (o commit da correção do CI, por exemplo) leva a marca da origem e não dispara a mesma regra de novo. Se a ação já está rodando por outro caminho (uma varredura aberta à mão, uma correção de CI em andamento), a execução vira "já em andamento" e não começa outra.

### Telas e histórico

- R13 · **Aba Automações.** A tela Projeto ganha a aba "Automações", depois de "Bugs". Ela lista as regras com o evento, a ação, o modo, o estado, a última execução e o gasto do dia, e um interruptor por regra. Há três modelos prontos: "Bugs depois do merge", "Bugs toda semana" e "CI falhou → corrigir (perguntar)".
- R14 · **Editor de regra.** Uma frase montada em blocos: "Quando [evento] · se [condições] · faça [ação] · [modo] · até [teto]". Uma prévia diz o que a regra teria disparado nos últimos 7 dias ("teria rodado 3 vezes"), sem rodar nada.
- R15 · **Histórico.** Cada execução fica guardada: regra, evento, origem (ao vivo, recuperada, pedida), modo, resultado (rodou, ignorada, em espera, já em andamento, perdida, falhou), tokens e o link para o que a ação produziu (a varredura, a crítica, a rodada de review, a correção do CI).
- R16 · **Atividades e sino.** A ação de uma regra aparece em Atividades como já aparece hoje (a varredura, a correção do CI), com o selo "por regra" e o nome dela. Os pedidos do modo perguntar entram na seção "precisa de você" de Atividades e no sino. A notificação do sistema segue as regras contra spam da SPEC-086: uma por regra, que se atualiza.

### Configuração

- R17 · **No `config.yml`.** As regras ficam em `automacoes:`, uma lista:

  ```yaml
  automacoes:
    - id: bugs-apos-merge
      nome: Bugs depois do merge
      quando: merge-na-main
      se: { caminhos: ["lib/**"] }
      faca: bug-finder
      com: { profundidade: rapida }
      modo: automatico
      teto-tokens: 60000
      teto-dia: 200000
  ```

  As chaves que o editor grava são estas. `quando:` aceita `merge-na-main`, `issue-fechada`, `ci-falhou`, `pr-comentario`, `nova-tag`, `spec-criada` e `horario`. `faca:` aceita `bug-finder`, `critica`, `revisar`, `corrigir-ci`, `rodar-ci` e `avisar`. Escritos à mão, o app também lê os apelidos `bugs`, `critica-de-abordagem`, `revisao`, `revisar-de-novo`, `rodar-ci-de-novo` e `so-avisar`, mas o editor grava sempre a chave canônica.

  O editor grava no arquivo sem perder comentários nem a ordem das outras seções, como o `ProjectConfig` já faz. Um `config.yml` inválido mostra o erro na aba e desliga só a regra com problema.
- R18 · **Ligar na máquina.** Uma regra que chega pelo repositório (um colega a commitou) começa **desligada nesta máquina**, com o aviso "Regra nova do projeto: ligar?". O estado ligada ou desligada fica no `app_settings`, por workspace e por regra.
- R18b · **Regra alterada no projeto.** Ao ligar uma regra (ou salvá-la pelo editor desta máquina), o app guarda a impressão dela: evento, condições, ação com parâmetros, modo e tetos. Se o arquivo chegar com essa impressão diferente (um colega mudou a regra e commitou), a regra volta a ficar **desligada nesta máquina**, com o aviso "Regra alterada no projeto: revisar e ligar?" e o que mudou. Mudar só o nome não desliga.

## Decisões

- D1 · **Só com o app aberto.** Já decidido para o agendamento do bug finder (SPEC-117 P4); vale para todas as regras. Nada de cron, systemd ou serviço em segundo plano.
- D2 · **Recuperar o perdido.** O que aconteceu com o app fechado roda na próxima abertura, agrupado por regra (R8).
- D3 · **Teto por regra.** Toda regra tem teto de tokens; não existe regra sem teto.
- D4 · **Nada destrutivo sem a pessoa** (R6). Ações que escrevem começam em perguntar.
- D5 · **Config no repositório.** As regras ficam em `.promptorium/config.yml`; o histórico e os cursores ficam no banco local e no `app_settings`.
- D6 · **Só ações que já existem.** A spec não cria agente novo nem prompt livre: cada ação chama um serviço que já existe.
- D7 · **O agendamento do bug finder vira regra** (P1a). `bugs.agendar` vira as regras-modelo "Bugs depois do merge" e "Bugs toda semana"; o "Rodar sozinho" da aba Bugs cria ou edita a regra, o `BugScheduler` vira fonte de eventos do motor e o app lê o `bugs.agendar` antigo e oferece converter.
- D8 · **Regra de um colega chega desligada** (P2a) nesta máquina até a pessoa ligar (R18).
- D9 · **Recuperar: uma execução por regra** (P3a) cobrindo tudo o que perdeu, até 7 dias.
- D10 · **"Corrigir CI" automático vira regra** (P4a): o app converte `review.corrigir-ci: automatico` na regra "CI falhou → corrigir".
- D11 · **Só PRs que o app conhece** (P5a) geram eventos: os de specs e sessões, porque as ações precisam da sessão.
- D12 · **Crítica só com "spec criada"** (P6a), para ficar pronta antes de a pessoa abrir a spec.
- D13 · **Aba "Automações" no Projeto** (P7a), porque as regras são do projeto.
- D14 · **A conversão respeita a escolha anterior.** A regra "CI falhou → corrigir" convertida de `review.corrigir-ci: automatico` continua automática; regras novas que mexem no PR começam em perguntar (R5).
- D15 · **Regra alterada por colega volta a desligar** (decidido em 12/12/2026, R18b). Ninguém roda nesta máquina uma ação que a pessoa não aprovou; renomear não conta como mudança.
- D15 · **"Rodar sozinho" com duas caixas.** O "Rodar sozinho" da aba Bugs vira duas caixas de marcar, "Depois do merge" e "Toda semana", cada uma ligando a sua regra.
- D16 · **"Pausar automáticos" continua em Atividades.** A aba Automações mostra o estado e um botão de pausar e retomar.

## Perguntas em aberto

Nenhuma. Respondidas no grill de 12/12/2026 (veja as Decisões).

## Fora do escopo

- Rodar com o app fechado (serviço do sistema, cron, nuvem).
- Ações em sequência ("faça A, depois B") e condições com "ou"/"não" combinados.
- Ações destrutivas: merge, fechar issue, apagar branch, descartar achado.
- Prompt livre como ação ("rode este prompt quando…"): fica para uma spec própria, com outro modelo de risco.
- Webhooks do GitHub ou do GitLab: os eventos vêm da consulta que o app já faz.
- Migrar o Autopilot agendado (`autopilot.dart`) para regras.

## Design

- **Núcleo:** `lib/features/automations/`:
  - `automation_rule.dart`: `AutomationRule`, `AutomationEvent`, `AutomationAction`, `AutomationMode` e as condições; leitura e escrita de `automacoes:`;
  - `automation_events.dart`: as fontes de evento. O merge reaproveita `BugScheduleGit.defaultBranchHeads` e `isAncestor` (`lib/features/bugs/bug_schedule.dart`); a issue escuta as mudanças de `issueStateChange` (`lib/features/issues/issue_state_watcher.dart`); CI e comentários comparam o `PrStatus` novo com o anterior no `PrBabysitter._check` (`lib/features/review/pr_babysitter.dart`); a tag usa `readLocalTags` (`lib/features/repository/releases/releases_state.dart`); a spec criada vem do `WorkspaceWatcher` (`lib/features/specs/workspace_watcher.dart`);
  - `automation_engine.dart`: timer, cursores, recuperação, agrupamento, teto, cota, pausa e trava por regra. Segue o desenho do `BugScheduler` (relógio e período injetáveis, sem timer nos testes) e é iniciado em `lib/main.dart`, no lugar de `bugSchedulerProvider.start()`;
  - `automation_actions.dart`: o adaptador de cada ação. Bug finder: `bugScanApiProvider.start` com `scheduled: true`. Crítica: `CritiqueService.critique` com `CritiqueGate.specDecisions` (`lib/features/critique/`). Revisão: `AutoReviewer.review(specId)` (`lib/features/review/auto_reviewer.dart`). CI: `CiFixer.fix(sessionId, auto: true)` e `rerun` (`lib/features/review/ci_fixer.dart`). Aviso: `notificationsRepoProvider.add`;
  - `automation_store.dart`: o histórico e o gasto do dia.
- **Pausa:** `automationPaused(ref)` (`lib/features/activities/automation_pause.dart`) passa a valer para o motor inteiro, o que corrige a falta de pausa no agendamento do bug finder.
- **Cota e gasto:** `quotaSamplesProvider` (`lib/features/activities/quota_forecast.dart`) para a janela de 5 h; `UsageLedger.record` (`lib/features/cost/usage_ledger.dart`) com a origem `automacao:<id>`.
- **Atividades e sino:** uma origem "por regra" nas atividades existentes (`lib/features/activities/activity.dart`) e o pedido do modo perguntar como alerta (`lib/features/notifications/agent_alerts.dart`, `alert_target.dart`), com as regras de agrupamento da SPEC-086.
- **Config:** `AutomationsConfig` em `lib/features/project/project_config.dart`, ao lado de `BugsConfig` e `ReviewerConfig`; conversão de `bugs.agendar` e `review.corrigir-ci` (P1, P4).
- **Banco:** tabela `AutomationRuns` (workspace, regra, evento, origem, modo, resultado, tokens, alvo, datas). Migração: a próxima versão livre de `lib/data/db/app_database.dart` quando for implementada. Cursores e "ligada nesta máquina" no `app_settings`, como `bugScheduleWeeklyKey`.
- **Telas:** `lib/features/automations/widgets/automations_tab.dart`, `rule_editor.dart`, `rule_preview.dart`, `automation_history.dart` e `automation_request_card.dart`. A aba entra em `lib/features/project/project_screen.dart`.

## Telas

A desenhar no canvas:

1. Projeto › Automações · lista de regras, com os modelos prontos e o gasto do dia
2. Editor de regra · quando / se / faça / modo / teto, com a prévia dos últimos 7 dias
3. Histórico de execuções de uma regra
4. Pedido do modo perguntar · no sino e em Atividades ("CI falhou na SPEC-031 · Corrigir CI?")
5. Recuperação na abertura · "2 eventos enquanto o app estava fechado"
6. Regra nova do projeto · "ligar nesta máquina?"
7. Aba Bugs › Rodar sozinho com as caixas "Depois do merge" e "Toda semana", cada uma ligando a sua regra (D15)

## Tarefas

- T1 · **Modelo e config** (R1–R4, R17, R18): regras, eventos, ações, condições, leitura e escrita de `automacoes:`, ligar por máquina. Verificar: testes de parse e de escrita do yml (comentários preservados, regra inválida isolada).
- T2 · **Fontes de evento** (R2, R3, R7): merge, issue, CI, comentário, tag, spec criada e horário. Verificar: testes com git, `gh` e relógio falsos, um por evento e por condição.
- T3 · **Motor** (R5, R8–R12, R18b): cursores, recuperação agrupada, tetos, cota, pausa, trava e marca de origem. Verificar: testes de app fechado por 3 dias, teto do dia, cota acima de 80%, pausa e evento causado pela própria regra.
- T4 · **Ações e migração** (R4, R6, P1, P4): os seis adaptadores, a conversão de `bugs.agendar` e de `review.corrigir-ci`, e o `BugScheduler` como fonte de evento. Verificar: os testes do `bug_schedule` continuam passando pela regra; a correção de CI respeita "uma vez por commit vermelho".
- T5 · **Telas** (R13–R16): aba, editor, prévia, histórico, pedido, recuperação, regra nova. Verificar: testes de widget de cada estado.
- T6 · **Ponta a ponta** no app compilado, com dados isolados, contra os repositórios `promptorium-e2e` no GitHub e no GitLab. Verificar: prints e relatório.

## Critérios de aceite

- [ ] Uma regra criada na aba Automações aparece em `automacoes:` no `config.yml`, e uma regra escrita à mão no arquivo aparece na aba.
- [ ] Um merge na main que toca `lib/**` dispara o bug finder rápido só nas mudanças do merge; um que não toca, não.
- [ ] Com o app fechado durante dois merges, a abertura roda uma varredura só para o intervalo e avisa uma vez.
- [ ] Ao bater o teto por execução a ação para; ao bater o teto do dia a regra espera até o dia seguinte e avisa uma vez.
- [ ] "Pausar automáticos" segura todas as regras, inclusive a do bug finder, e ao voltar mostra os eventos esperando.
- [ ] Uma regra no modo perguntar não roda nada até "Rodar", e o pedido expira em 24 horas.
- [ ] Nenhuma regra faz merge, fecha issue, apaga branch ou faz force push; a correção de CI automática para se o commit dela ficar vermelho.
- [ ] Uma regra commitada por outra pessoa chega desligada nesta máquina.
- [ ] Uma regra ligada aqui e depois alterada por outra pessoa (ação, evento, condições, modo ou teto) volta desligada com "Regra alterada no projeto"; só renomear não a desliga.
- [ ] O histórico mostra cada execução com a origem, o resultado, os tokens e o link para o que ela produziu.
