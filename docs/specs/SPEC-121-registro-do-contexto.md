---
id: SPEC-121
status: rascunho
versao: 0.31.0
tipo: recurso
issue: 494
depende-de: [SPEC-082, SPEC-085, SPEC-087, SPEC-098, SPEC-104, SPEC-105, SPEC-110, SPEC-113, SPEC-119]
---

# Registro do contexto de cada execução

[Issue #494](https://github.com/mayroncachina/promptorium/issues/494)

## Objetivo

Cada execução de um agente pelo app passa a guardar um **registro do contexto**: quais versões das instruções, da spec, da memória, das skills e dos servidores MCP ela recebeu, com que provedor, modelo e esforço, e que texto o app acrescentou ao prompt. Com isso, a pessoa compara duas execuções e vê **o que mudou entre elas**. Isso responde à pergunta "por que a etapa saiu diferente ontem?" sem precisar adivinhar.

Hoje o app já guarda pedaços desse registro, mas espalhados e incompletos:

- o evento `promptorium_run` (SPEC-087 R7, `ContextEventTypes.runEvent` em `context_tracker.dart`) guarda o provedor, o modelo, o limite de compactação, o agente traduzido do Codex e os `instructionSources` que o Codex diz ter carregado (SPEC-104 R2);
- o `system/init` do Claude Code, gravado em `session_events`, traz os servidores MCP e os plugins (`run_extensions.dart`);
- `step_runs` (SPEC-035, SPEC-109) guarda o provedor, o modelo, o esforço, os tokens e o resultado de cada tentativa, mas não guarda o contexto;
- `sessions.runConfig` guarda o modo e o esforço só das execuções Codex.

Ninguém guarda a **versão** do `AGENTS.md`/`CLAUDE.md`, da spec, da memória ou das skills. E nada compara duas execuções.

O registro guarda **só hashes e metadados**: nome, tamanho, hash e, quando couber, um resumo pequeno e não sensível. Nunca guarda o conteúdo das instruções, da memória ou dos prompts.

### Exemplo

> A etapa R3 da SPEC-140 passou no gate ontem, na primeira tentativa. Hoje, numa nova execução, ela falhou duas vezes: o agente passou a usar `print` e deixou de rodar o `flutter analyze`.
>
> No painel de etapas, a pessoa abre "Tentativas da R3" e marca a de ontem e a de hoje. A comparação mostra três diferenças:
> - o `AGENTS.md` mudou (`a3f9…` → `71c2…`, de 212 para 180 linhas, commit `4e1d0b2`: "enxuga instruções");
> - a skill `flutter-dev` saiu (desligada às 10h12);
> - o modelo foi de `opus` para `sonnet`, porque o desvio de cota levou a etapa para outra regra.
>
> O resto (a spec, a memória e o MCP) está igual. A pessoa clica em "Ver diff do AGENTS.md" e vê que a linha "rode `flutter analyze` antes de commitar" foi cortada.

## Requisitos

### O que se grava

- R1 · **Um registro por execução.** Toda vez que o app inicia ou retoma um processo de agente de uma **sessão** (Claude e Codex) ou de uma **etapa do Quadro**, ele grava um registro do contexto. O registro é montado no mesmo ponto em que o `promptorium_run` é gravado hoje (`session_manager.dart`) e não atrasa o início da execução em mais de 200 ms num projeto médio. As execuções estruturadas (`runStructured`: revisor, verificador, crítica, bug finder), as conversas do Prompt e o best-of-N ficam para depois (ver Fora do escopo); o coletor é o mesmo e os ganchos entram sem mudar o formato.
- R2 · **Instruções.** Para o `AGENTS.md` e o `CLAUDE.md` da raiz e para os aninhados que se aplicam ao cwd, o registro guarda o caminho, o tamanho, as linhas, o sha256 e o blob do git, quando o arquivo está versionado e limpo. Também guarda o estado da SPEC-113 (`AgentsMdState`: fonte única, import ausente, duas fontes) e, no Codex, os `instructionSources` reportados, para separar "previsto" de "carregado" (SPEC-104 R2). Se o arquivo passar do limite de 32 KiB do Codex, o registro marca o corte (SPEC-113 R11).
- R3 · **Spec.** O registro guarda o caminho da spec, o sha256 do arquivo, o blob do git, o commit do HEAD e se o arquivo tinha mudanças fora de commit. Guarda também o hash do texto das etapas enviadas, inclusive `REV1` e `R3.1` (`spec_steps.body`). Isso já existe em parte no `planHash`, que é usado só para a classificação.
- R4 · **Memória.** O registro guarda o hash e o número de linhas de `.promptorium/memoria.md` (`project_memory.dart`), que vai no prompt das etapas. Com o ai-memory ligado (SPEC-098), guarda se os hooks estavam ativos nessa execução e os ids das passagens abertas do projeto no início, sem o texto delas.
- R5 · **Skills.** O registro guarda o nome, a origem (projeto, usuário, plugin, Codex) e o hash (`skillHash` de `skill_repository.dart`) das skills que a execução enxerga. No Codex, a lista vem do `skills/list`, com `enabled`. No Claude Code, vem do `system/init` e das pastas `.claude/skills`. O registro não guarda o texto do `SKILL.md`.
- R6 · **MCP.** O registro guarda o nome, o transporte, o estado da conexão e o número de ferramentas de cada servidor ativo, além dos desligados pela execução (`deniedMcpServers`, `mcp_servers={}` do Codex, `disabled_tools`). Também guarda o hash das regras por ferramenta (`mcp_rules.dart`). Nunca guarda a URL com token, as variáveis de ambiente nem os cabeçalhos.
- R7 · **Provedor e execução.** O registro guarda o provedor, a versão da CLI, o modelo pedido e o efetivo, o esforço, o modo de permissão, o limite de compactação, o agente (`.claude/agents` ou a tradução do Codex), o tipo da etapa no Orquestrador e o desvio de cota (SPEC-109), quando houver.
- R8 · **O que o app acrescentou ao prompt.** O registro guarda o hash e o tamanho de cada pedaço que o app põe no prompt ou no `--append-system-prompt`: o modelo do prompt da etapa, as instruções dos subagentes (`spec_runner.dart`), as correções do revisor, a memória do projeto e o texto livre da pessoa no Executar. Para cada pedaço guarda um **rótulo** ("instruções de subagente: 2", "correções REV1"), nunca o texto.
- R9 · **Nada sensível.** Antes de gravar, o registro passa pelo vigia de segredos (SPEC-085). Um campo com cara de segredo, mesmo num rótulo, é trocado por `•••`. Caminhos absolutos fora do projeto viram `~/…`.

### Onde se vê

- R10 · **Card "Contexto desta execução".** No Replay (SPEC-082) e no painel Contexto da sessão (SPEC-087), um card lista o registro por grupo: Instruções, Spec, Memória, Skills, MCP, Execução e Acréscimos do app. Cada item mostra o resumo e o hash curto e diz se foi **carregado** (prova do agente) ou só **previsto** (configuração). Uma sessão retomada mostra um registro por execução, com um seletor. Uma sessão sem registro (anterior a esta spec) não mostra o card.
- R11 · **Tentativas da etapa.** A lista **Tentativas** que a SPEC-119 (R11) cria no painel da etapa (`step_trace_panel.dart`) ganha, em cada tentativa, o selo "contexto mudou" quando o registro difere do da tentativa anterior, e a ação **Comparar**. O painel de etapas do Quadro (`spec_steps_panel.dart`) não ganha lista própria: só um link "Tentativas" que abre esse painel.
- R12 · **Comparar duas execuções.** "Comparar" abre a diferença entre dois registros: duas tentativas da mesma etapa, duas sessões ou a última tentativa de uma etapa e o registro que a execução de agora teria, calculado antes de rodar (é o que alimenta o R14). Só aparece o que mudou, agrupado como no R10, e cada mudança diz o antes e o depois.
- R13 · **Ver o diff do arquivo.** Uma mudança num arquivo versionado (instruções, spec, memória, skill de projeto) oferece "Ver diff", que roda `git diff <blob-antes> <blob-depois>`. Sem blob, porque o arquivo não estava commitado, ou quando o blob some do repositório, a ação explica que só o hash ficou registrado.
- R14 · **Aviso ao re-executar.** Ao re-executar uma etapa cuja última tentativa falhou, o diálogo mostra uma linha discreta com o que mudou desde ela ("desde a última tentativa mudou: AGENTS.md, modelo"), calculada como no R12. A linha não bloqueia e some quando nada mudou.

## Decisões

- D1 · **Hash e metadado, não conteúdo.** O banco local não vira cópia das instruções nem da memória. O conteúdo antigo, quando existir, vem do git pelo blob.
- D2 · **Prova antes de configuração.** Como no SPEC-104 R2 e no SPEC-087 R4: "carregado" só com evidência do agente (`instructionSources`, `system/init`, `skills/list`). O resto fica como "previsto".
- D3 · **Um registro por início de processo.** O registro é feito por início de processo, não por turno: retomar a sessão gera outro registro, e mandar mensagem no mesmo processo não gera.
- D4 · **Tabela própria.** O registro vai numa tabela nova, `RunContexts` (id, sessão, seq do evento, versão do formato, JSON e hash do registro inteiro), com uma coluna `contextId` em `step_runs`. O `promptorium_run` passa a levar só o `contextId`. Migração **v43** (a v42 é da SPEC-119).
- D5 · **Só hashes, sempre.** Nenhum snapshot de texto, nem de arquivo não versionado. Sem blob no git, o "Ver diff" explica que só o hash ficou registrado.
- D6 · **Vive com a sessão.** O registro é apagado em cascata com a sessão. Sem limpeza por idade.
- D7 · **Aviso só ao re-executar o que falhou** (R14): uma linha discreta, sem bloquear.
- D8 · **Uma lista de Tentativas.** A SPEC-119 cria a lista no `step_trace_panel.dart`; esta spec só acrescenta o selo e o Comparar.

## Fora do escopo

- Reproduzir uma execução com o contexto antigo, ou seja, voltar os arquivos e rodar de novo. O registro só mostra; restaurar continua com o ponto de restauração (SPEC-084, SPEC-110).
- O "Agent Execution Trace" completo do documento de origem (eventos, artefatos e métricas unificados). Esta spec cobre só a parte de contexto.
- Contexto hierárquico por organização ou departamento (seção 4.9 de origem).
- Enviar o registro para fora da máquina ou incluí-lo em issues e PRs.
- Medir quanto cada fonte pesa no contexto, que já está no painel da SPEC-087.
- Nesta versão: o registro das execuções estruturadas (`runStructured`: revisor, verificador, crítica, bug finder), das conversas do Prompt e do best-of-N. O coletor fica pronto para elas.
- Reconstruir um registro parcial para sessões anteriores a esta spec (a partir do `promptorium_run` v1 e do `system/init`).

## Design

- **Núcleo:** `lib/features/context/run_context/`:
  - `run_context.dart`: modelos `RunContext`, `RunContextItem` (grupo, chave, resumo, hash, blob, evidência) e `RunContextDiff`;
  - `run_context_collector.dart`: monta o registro a partir do `InstructionsInventory` e `agentsMdState` (`workspace_assets.dart`, `instructions_files.dart`), do `ProjectMemory`, do `AiMemoryWiring` e das passagens (`lib/core/memory/`), do `SkillRepository`/`skillHash` e do `CodexSkillsInventory`, de `mcp_config.dart`/`codex_mcp_overrides.dart`/`run_extensions.dart`/`mcp_rules.dart` e das preferências (`run_prefs.dart`, `provider_preferences.dart`);
  - `run_context_diff.dart`: a diferença por chave, com o rótulo do antes e do depois;
  - `run_context_redact.dart`: o R9, que reusa o detector da SPEC-085.
- **Ganchos:** o `runEvent` de `context_tracker.dart` ganha o `contextId`. O coletor roda onde o `runEvent` já é chamado (`session_manager.dart` perto da linha 2050), para sessões e etapas. Os acréscimos do prompt (R8) saem de `spec_runner.dart`, que já monta o prompt da etapa e as instruções dos subagentes.
- **Prova:** o `system/init` (Claude) e o `instructionSources` (Codex) completam o registro quando chegam: o item passa de "previsto" para "carregado". A lógica é a mesma de `context_sources.dart`.
- **Banco (D4):** tabela `RunContexts` em `lib/data/db/app_database.dart` e a coluna `step_runs.contextId`, gravada em `_recordRuns` (`spec_runner.dart`). Repositório `run_contexts_repo.dart` em `lib/data/repos/`. Migração **v43** em `migrations.dart`, com `schema_versions.dart` regenerado.
- **Telas:** `widgets/run_context_card.dart`, no `replay_side_panel.dart` e no painel Contexto; o selo e o Comparar na lista de Tentativas da SPEC-119 (`step_trace_panel.dart`), com um link no `spec_steps_panel.dart`; e `run_context_compare_dialog.dart`, com "Ver diff" via `lib/core/git/`.

## Telas

Canvas validado no Claude Design: https://claude.ai/artifact/U6Xchm78Syyw75K7XrqsJG (cópia em `docs/mockups/spec-121/canvas/`).

1. Replay · card "Contexto desta execução", com os grupos, os selos carregado/previsto e o seletor de execução.
   ![Contexto desta execução](https://raw.githubusercontent.com/mayroncachina/promptorium/f2b05f674ce351606b89f5b9c5f346ec2970d82e/docs/mockups/spec-121/1-contexto-da-execucao.png)
2. Lista "Tentativas" (da SPEC-119) com o selo "contexto mudou", o Comparar por linha e as execuções anteriores.
   ![Tentativas com contexto mudou](https://raw.githubusercontent.com/mayroncachina/promptorium/f2b05f674ce351606b89f5b9c5f346ec2970d82e/docs/mockups/spec-121/2-tentativas-contexto.png)
3. Comparar duas tentativas: só as diferenças, antes → depois, por grupo.
   ![Comparar](https://raw.githubusercontent.com/mayroncachina/promptorium/f2b05f674ce351606b89f5b9c5f346ec2970d82e/docs/mockups/spec-121/3-comparar.png)
4. Ver diff do `AGENTS.md` entre dois blobs, e o caso sem blob.
   ![Ver diff](https://raw.githubusercontent.com/mayroncachina/promptorium/f2b05f674ce351606b89f5b9c5f346ec2970d82e/docs/mockups/spec-121/4-ver-diff.png)
5. Refazer etapa com a linha "desde a última tentativa mudou…" (R14).
   ![Refazer](https://raw.githubusercontent.com/mayroncachina/promptorium/f2b05f674ce351606b89f5b9c5f346ec2970d82e/docs/mockups/spec-121/5-refazer-o-que-mudou.png)

## Tarefas

- T1 · **Modelo, coletor e banco** (R1–R9): modelos, coletor por grupo, redação, tabela, migração e repositório. Verificar: testes do coletor com um workspace temporário (git com arquivo limpo e sujo, aninhados, memória, skills, MCP falso), teste do R9 com segredos plantados e teste da migração.
- T2 · **Ganchos nas execuções** (R1, R7, R8): sessões, etapas do Quadro e `step_runs.contextId`; a prova do agente completando o registro. Verificar: testes com o provedor falso do Claude e do Codex e medida do tempo de coleta.
- T3 · **Diferença e diff** (R12, R13, R14): `run_context_diff.dart` e "Ver diff" por blob. Verificar: testes de diff (igual, item novo, item removido, hash mudou, sem blob).
- T4 · **Telas** (R10, R11, R14): card, selo e Comparar na lista de Tentativas da SPEC-119, e a linha no diálogo de re-executar. Verificar: testes de widget de cada estado, inclusive sessão sem registro.
- T5 · **Ponta a ponta** no app compilado, com dados isolados: rodar uma etapa, mudar o `AGENTS.md` e desligar uma skill, rodar de novo e comparar. Verificar: prints e relatório.

## Critérios de aceite

- [ ] Toda execução de sessão e de etapa do Quadro grava um registro com instruções, spec, memória, skills, MCP, execução e acréscimos do app.
- [ ] O registro não contém o texto das instruções, da memória ou do prompt; um segredo plantado num rótulo aparece como `•••`.
- [ ] No Codex, o `AGENTS.md` aparece como "carregado" só depois do `instructionSources`; antes, aparece como "previsto".
- [ ] Duas tentativas da mesma etapa, com o `AGENTS.md` mudado e uma skill a menos, mostram exatamente essas duas diferenças, e nada mais.
- [ ] "Ver diff" mostra o diff do arquivo pelo blob do git; sem blob, explica que só o hash ficou registrado.
- [ ] O selo "contexto mudou" aparece na tentativa cujo registro difere do anterior.
- [ ] Uma sessão anterior à 0.31.0 abre sem erro e sem o card.
- [ ] Re-executar uma etapa que falhou, depois de mudar o `AGENTS.md`, mostra no diálogo a linha "desde a última tentativa mudou: AGENTS.md".
- [ ] Coletar o registro não atrasa o início da execução em mais de 200 ms num projeto médio.
