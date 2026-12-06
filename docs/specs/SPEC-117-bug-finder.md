---
id: SPEC-117
status: rascunho
versao: 0.30.0
tipo: recurso
issue: ISSUE_N
depende-de: [SPEC-116]
---

# Bug finder: caçar bugs no código e virar issues

[Issue #ISSUE_N](https://github.com/mayroncachina/promptorium/issues/ISSUE_N)

## Objetivo

O Promptorium ganha um **bug finder**: um agente que lê o código que já existe e procura defeitos, como um code review especializado em bugs. Cada achado vem com arquivo e linha, um cenário de falha concreto, a gravidade, a confiança e uma correção sugerida. A pessoa decide o que fazer com cada um: criar uma issue (pelo cliente de issues da SPEC-116, no GitHub ou no GitLab), corrigir numa sessão, registrar como débito ou descartar.

Hoje só existe o revisor automático do Review, que olha o **diff de um PR contra a spec**. Um bug que já está na main, num arquivo que nenhuma spec tocou, só aparece quando alguém tropeça nele. O bug finder olha o **código que existe**, sem spec nenhuma, atrás de defeitos.

O bug finder **só aponta**. A varredura é somente leitura. Nada vira issue, spec, débito ou commit sem a pessoa.

### Exemplo

> Na aba Projeto › Bugs, a pessoa escolhe a pasta `lib/features/issues/`, deixa os seis focos padrão e a profundidade padrão, e clica em "Procurar bugs". A estimativa diz ~7 min e ~210 mil tokens.
>
> Seis minutos depois, o sino avisa: 7 achados, 4 suspeitas derrubadas na conferência. O primeiro é **crítico**, com confiança **alta**: "Dois cliques em 'Criar issue' criam duas issues", em `issue_new_spec.dart:142`. A trava olha o estado antes de um `await` e só o muda depois dele. O achado traz o trecho marcado, a correção (mudar o estado antes do `await`) e um teste que falha hoje e passa com a correção.
>
> A pessoa marca os três achados provados por teste e clica em "Criar 3 issues". O app avisa que a #455 parece ser o mesmo bug de um deles. Ela comenta na #455 e cria as outras duas.

## Requisitos

### Varredura

- R1 · **Aba Bugs.** A tela Projeto ganha a aba "Bugs", depois de "Saúde". A aba mostra a nova varredura, a varredura em andamento ou os achados da última varredura, e embaixo o histórico.
- R2 · **Onde procurar.** Quatro escopos:
  - o repositório inteiro;
  - uma pasta;
  - as mudanças desde uma tag ou um commit;
  - os arquivos de uma spec, ou seja, os que os commits dela tocaram.

  A tela mostra quantos arquivos e linhas entram. Respeita o `.gitignore` e uma lista `bugs.ignorar` no `config.yml` (padrão: arquivos gerados, `*.g.dart`, `*.freezed.dart`, `build/`, `vendor/`, `node_modules/`).
- R3 · **Focos.** Sete focos, cada um com um passe próprio:
  - concorrência e async;
  - nulos e limites;
  - erros engolidos;
  - recursos não liberados;
  - segurança;
  - lógica e casos de borda;
  - desempenho, desligado por padrão.

  Os focos marcados ficam salvos por projeto.
- R4 · **Profundidade.** Três níveis:
  - **Rápida:** um passe só com todos os focos, sem conferência.
  - **Padrão:** um passe por foco e a conferência (R6).
  - **Profunda:** como a padrão, com mais orçamento de leitura por arquivo e o grafo de chamadas entre arquivos (SPEC-045).
- R5 · **Agente.** Uma linha nova, "Bug finder", em Configurações › Provedores. O padrão é o Claude Code com Opus e esforço alto; o Codex também serve (SPEC-004). A varredura roda em **somente leitura**:
  - ferramentas de leitura e busca, sem escrita e sem shell que altere arquivos;
  - na raiz do repositório;
  - saída estruturada (`runStructured`, SPEC-100), com schema próprio.

  O rodapé mostra o provedor, o modelo e os tokens.
- R6 · **Conferência.** Na profundidade padrão e na profunda, cada suspeita passa por um segundo passe que tenta **derrubá-la**. Ele procura um chamador que já trata o caso, uma condição que torna o caso impossível ou um teste que já cobre o caso. Uma suspeita derrubada não vira achado, mas fica visível em "Ver por quê", com o motivo. Uma suspeita que resiste vira achado e leva o resumo da tentativa ("o conferente tentou derrubar…").
- R7 · **Provar com teste.** Uma opção, ligada por padrão: para cada achado **alto** ou **crítico** que restar, o agente escreve um teste que falha hoje e passa com a correção sugerida. Esse passe roda numa **worktree descartável**, a partir do HEAD, com o comando de teste do projeto (`config.yml`, SPEC-048). A worktree é apagada no fim. Sobram só o arquivo do teste e o resultado, guardados com o achado. Sem comando de teste configurado, a opção fica desabilitada e explica o motivo.
- R8 · **Estimativa e teto.** Antes de começar, a tela estima o tempo, os tokens e o efeito no uso de 5 horas, pelo tamanho do escopo, pelos focos e pela profundidade. Cada varredura tem um teto de tokens: o padrão é 300 mil, ajustável na tela e em `bugs.teto-tokens`. Ao bater o teto, a varredura para, guarda as suspeitas já conferidas e marca as outras como "não conferidas".
- R9 · **Em andamento.** A tela mostra:
  - o progresso por etapa: mapear, caçar (foco a foco), conferir e provar;
  - as suspeitas chegando, com o estado "a conferir" ou "derrubada";
  - o que o agente está lendo.

  A pessoa pode sair da tela; o sino avisa quando terminar. "Parar" guarda o que já foi conferido. Fechar o app no meio marca a varredura como interrompida, com o mesmo efeito do "Parar".

### Achados

- R10 · **O que um achado leva:**
  - título de uma linha;
  - foco;
  - arquivo e linhas;
  - o trecho de código, com até 15 linhas em volta;
  - "o que acontece";
  - "como reproduzir", com passos concretos;
  - **gravidade** (crítico, alto, médio ou baixo: o estrago se acontecer);
  - **confiança** (alta, média ou baixa: a chance de ser bug de verdade);
  - a correção sugerida, como diff;
  - o resumo da conferência;
  - o teste que prova, quando houver (R7).

  O achado também leva uma **impressão digital** (`fp`), o hash do arquivo, do símbolo que o contém, do foco e do título normalizado. Ela não depende do número da linha, então sobrevive a pequenas mudanças no código.
- R11 · **Lista.** Uma tabela com seleção múltipla e filtros por gravidade e por estado (novos, com issue, descartados). Achados de confiança baixa aparecem apagados. O painel ao lado mostra:
  - quantos achados há por foco;
  - as suspeitas derrubadas;
  - os achados que já têm issue.
- R12 · **Detalhe.** Mostra tudo do R10 e as ações: "Criar issue", "Corrigir agora", "Virar débito" e "Descartar".
- R13 · **Mesmo bug, varredura seguinte.** Um achado cuja impressão digital já existe:
  - **com issue:** volta com o selo da issue;
  - **descartado:** não volta;
  - **corrigido:** some quando o bug não aparece mais.

  Um achado que estava aberto e não aparece na nova varredura do mesmo escopo fica como "não encontrado de novo", sem sumir sozinho.

### O que fazer com um achado

- R14 · **Criar issues.** Pelo cliente da SPEC-116 (`IssueHostClient`), no GitHub ou no GitLab. O diálogo mostra:
  - a prévia de cada issue;
  - a opção "uma por achado" ou "uma com todos";
  - as caixas "incluir a correção sugerida", "incluir o teste que prova" e "atribuir a mim".

  O título é `[bug] <título>`. As labels são as de `issues.labels-bug` (padrão `bug`), a gravidade e `bug-finder`; o app cria as que faltarem. O corpo traz:
  - o achado, com o link fixado no SHA da varredura;
  - a correção;
  - o teste, num bloco recolhido;
  - o marcador escondido `<!-- promptorium:bug fp=<impressão digital> -->`.

  Sem milestone.
- R15 · **Issue parecida.** Antes de criar, o app procura:
  - uma issue com o mesmo marcador (`findByMarker`): nesse caso liga o achado a ela, sem criar outra;
  - issues abertas com título parecido: mostra "#N parece o mesmo bug", com "Comentar na #N" e "Criar mesmo assim".

  O comentário traz o achado, com o mesmo formato do corpo.
- R16 · **Estado da issue.** Um achado com issue mostra o selo da SPEC-116 (aberta, em PR, mergeado, concluída, cancelada, duplicada) e segue a mesma checagem. Quando a issue fecha como concluída ou por merge, o achado fica **resolvido**. Quando fecha como cancelada, fica **descartado**, com o motivo "issue cancelada".
- R17 · **Corrigir agora.** Abre uma sessão do agente numa **worktree nova** (`fix/bug-<fp curto>`), a partir da branch padrão. O prompt já traz o achado, a correção sugerida e o teste que prova. Não há spec. O PR sai pelo Review de sempre. O achado mostra "correção em andamento" com o link da sessão e fica resolvido quando a branch é mergeada.
- R18 · **Virar débito.** Abre o registro de débito da SPEC-112 já preenchido: título, arquivo, motivo e o achado como contexto.
- R19 · **Virar uma spec.** Com vários achados marcados, cria uma spec do tipo `correcao` com um requisito por achado. Ela entra na pasta de specs e segue o fluxo normal; com a SPEC-116 ligada, ganha issue.
- R20 · **Descartar.** Pergunta o motivo: falso positivo, não vale a pena ou já sabia. Grava a impressão digital, o motivo, a data e quem descartou em `.promptorium/bugs-descartados.yml`, no repositório, para quem quiser commitar e compartilhar com o time. As varreduras seguintes não mostram de novo o que está nesse arquivo (R13). "Desfazer descarte" tira a linha do arquivo.

### Rodar sozinho

- R21 · **Agendamento.** São três opções por projeto: desligado (padrão), toda semana ou depois de merge na main. A agendada roda só com o app aberto. Se o horário passou com o app fechado, ela roda na próxima abertura, com um aviso. Usa a profundidade rápida e escaneia:
  - toda semana: as mudanças desde a última agendada;
  - depois de merge na main: as mudanças do merge.

  Só avisa (sino) quando acha um achado alto ou crítico com confiança média ou alta, e nunca prova com teste.

## Decisões

- P1 · **Onde guardar:** os achados e o histórico ficam no banco local (migração v41). Só os descartes vão para o repositório (`.promptorium/bugs-descartados.yml`), para o time não rever o que alguém já descartou.
- P2 · **"Corrigir agora":** abre uma sessão numa worktree nova, com a correção e o teste, sem spec. O PR sai pelo Review.
- P3 · **Gasto:** estimativa antes e teto por varredura (300 mil tokens por padrão). Ao bater o teto, para e guarda o que já foi conferido.
- P4 · **Agendada:** só com o app aberto, e roda na próxima abertura se perdeu o horário. Nada é instalado no sistema.
- P5 · **Somente leitura:** a varredura nunca escreve. Só o "Provar com teste" escreve, numa worktree descartável que é apagada no fim.
- P6 · **Diferente do revisor:** o revisor do Review continua igual, olhando o diff do PR contra a spec. O bug finder não lê spec e não entra no "Pronto para merge?".
- P7 · **Lugar:** aba "Bugs" no Projeto. Não há item novo no menu lateral.
- P8 · **Provedor padrão:** Claude Code com Opus e esforço alto, numa linha própria em Provedores. Achar bug pede o modelo mais forte; o teto (P3) segura o gasto.

## Perguntas em aberto

Nenhuma. As quatro decisões de implementação (P1–P4) foram fechadas em 06/12. O canvas foi validado na mesma data, e ajustes futuros entram depois.

## Fora do escopo

- Corrigir sozinho, sem a pessoa: nenhum achado vira commit sem "Corrigir agora".
- Varredura de dependências (CVE) e análise estática por ferramenta externa (linters, SAST). O bug finder é o agente lendo o código.
- Entrar no "Pronto para merge?" ou bloquear merge.
- Criar MR no GitLab pelo "Corrigir agora" (depende do DT-55, como na SPEC-116).

## Design

- **Núcleo:** `lib/features/bugs/`:
  - `bug_scan_service.dart`: escopo, passes por foco, conferência e teto;
  - `bug_scan_schema.dart`;
  - `bug_models.dart`: `BugScan`, `BugFinding`, `BugSeverity`, `BugConfidence` e `BugFocus`;
  - `bug_fingerprint.dart`;
  - `bug_scan_state.dart`;
  - `bug_estimate.dart`.
- **Provar:** `bug_prover.dart`, que cria a worktree descartável (como o best-of-N do `spec_runner`), roda o teste antes e depois da correção e apaga a worktree.
- **Descartes:** `bug_dismissals.dart` lê e grava `.promptorium/bugs-descartados.yml`.
- **Issues:** `bug_issue.dart` monta o corpo e o marcador e reusa `IssueHostClient`, `findByMarker`, `ensureLabels` e o selo de estado da SPEC-116 (`issue_state_watcher`).
- **Telas:** `widgets/bugs_tab.dart`, `bug_scan_form.dart`, `bug_scan_progress.dart`, `bug_findings_table.dart`, `bug_finding_detail.dart` e `bug_issues_dialog.dart`. A aba entra em `lib/features/project/project_screen.dart`.
- **Ações:** "Corrigir agora" usa a criação de sessão em worktree que já existe (`lib/features/sessions/`). "Virar débito" usa o diálogo da SPEC-112. "Virar uma spec" usa o `SpecService`.
- **Agendamento:** `bug_schedule.dart`, que roda ao abrir o app e num timer, e escuta o merge na main pelo monitor de branches que já existe.
- **Provedor:** `AppFlow.bugFinder` em `structured_run.dart` e uma linha em `provider_kind_card.dart`.
- **Banco:** tabelas `BugScans` (escopo, focos, profundidade, provedor, modelo, tokens, estado e datas) e `BugFindings` (scan, fp, campos do R10, estado, issue e sessão). Migração v41.
- **Config:** `bugs:` no `config.yml` (`ignorar`, `teto-tokens`, `focos`, `agendar`) e `issues.labels-bug`.
- **Mock:** [canvas no Claude Design](https://claude.ai/artifact/1EkTMGx3Ukj1DYpbGCMwQz), validado em 06/12; cópia em `docs/mockups/spec-117/canvas/`.

## Telas

1 · Projeto › Bugs · nova varredura

![Nova varredura](../mockups/spec-117/1-nova-varredura.png)

2 · Varredura em andamento

![Varredura rodando](../mockups/spec-117/2-varredura-rodando.png)

3 · Achados

![Achados](../mockups/spec-117/3-achados.png)

4 · Detalhe do achado

![Detalhe do achado](../mockups/spec-117/4-detalhe-do-achado.png)

5 · Criar issues

![Criar issues](../mockups/spec-117/5-criar-issues.png)

6 · A issue do achado no GitHub

![Issue no GitHub](../mockups/spec-117/6-issue-no-github.png)

## Tarefas

- T1 · **Núcleo da varredura** (R2–R6, R8, R10): modelos, schema, serviço com passes e conferência, impressão digital, estimativa e teto, tabelas e migração v41, e a linha do provedor. Verificar: testes do serviço com um provedor falso (passes, conferência derrubando, teto parando), da impressão digital e da migração.
- T2 · **Provar com teste** (R7): worktree descartável, teste antes e depois, limpeza. Verificar: testes com um repositório temporário e um comando de teste falso.
- T3 · **Telas** (R1, R9, R11–R13): aba, formulário, progresso, tabela e detalhe. Verificar: testes de widget de cada estado e da reaparição (com issue, descartado, não encontrado de novo).
- T4 · **Ações** (R14–R20): issues (com a parecida e o estado), "Corrigir agora", débito, spec e descartes no yml. Verificar: testes com o cliente de issues falso da SPEC-116, do yml e do prompt da sessão.
- T5 · **Agendamento** (R21). Verificar: testes do relógio falso (semana, horário perdido, merge) e do aviso só para alto ou crítico.
- T6 · **Ponta a ponta** no app compilado, com dados isolados, contra os repositórios de teste `promptorium-e2e` no GitHub e no GitLab, e o guia de uso. Verificar: prints e relatório.

## Critérios de aceite

- [ ] A aba Bugs roda uma varredura nos quatro escopos, com a estimativa antes e o progresso durante.
- [ ] A varredura não escreve nada no repositório; só o "Provar com teste" usa uma worktree descartável, que some no fim.
- [ ] Na profundidade padrão, uma suspeita que um chamador já trata é derrubada e aparece em "Ver por quê".
- [ ] Um achado alto ou crítico vem com um teste que falha hoje e passa com a correção, quando há comando de teste.
- [ ] Ao bater o teto de tokens, a varredura para e guarda o que já foi conferido.
- [ ] "Criar issues" cria no GitHub e no GitLab, com labels, marcador e link fixado no SHA; uma issue com o mesmo marcador é ligada em vez de criada.
- [ ] O selo da issue segue o estado, e o achado fica resolvido quando a issue fecha concluída ou por merge.
- [ ] Um achado descartado não volta na varredura seguinte, nem na máquina de outra pessoa que tenha o `bugs-descartados.yml`.
- [ ] "Corrigir agora" abre uma sessão numa worktree nova, com o achado no prompt.
- [ ] A varredura agendada roda com o app aberto, recupera o horário perdido e só avisa nos altos ou críticos.
