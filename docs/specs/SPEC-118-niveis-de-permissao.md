---
id: SPEC-118
status: rascunho
versao: 0.31.0
tipo: recurso
issue: 491
depende-de: [SPEC-094, SPEC-103, SPEC-085]
---

# Níveis de permissão por ação

[Issue #491](https://github.com/mayroncachina/promptorium/issues/491)

## Objetivo

O Promptorium passa a decidir **ação por ação** o que o agente pode fazer sozinho. Cada ação do agente (um comando de shell, uma edição, um `git push`, um acesso à rede, uma ferramenta MCP) cai numa **categoria**, e cada categoria tem um de quatro níveis:

- **AUTO**: roda sem perguntar.
- **CHECKED**: um modelo leve, o **conferente**, lê a ação antes de ela rodar. Se achar segura, libera. Se achar perigosa, chama a pessoa com o parecer.
- **ASK**: pede aprovação da pessoa.
- **HUMAN ONLY**: o agente nunca faz. O app recusa e diz ao agente que isso é com a pessoa.

Hoje é tudo ou nada. No modo Editar, o Claude Code e o Codex pedem aprovação para quase todo comando, e a pessoa aprova `flutter test` pela vigésima vez. No YOLO (SPEC-007), nada pede aprovação, e o único freio é o hook "Bloquear comandos perigosos" (`builtinBlockRules` em `lib/core/claude/managed_hooks.dart`): três regras fixas mais o `bloquear-comandos:` do `config.yml`. No Codex, nem esse hook roda (a capacidade `managedHooks` é `unsupported` em `capabilities.dart`); no YOLO do Codex, o filtro dos pedidos de aprovação (SPEC-103 P2) também não age, porque não há pedido.

### Exemplo

> A pessoa executa a SPEC-031 · Pagamento com Stripe numa worktree, no modo novo **Por níveis**, com o perfil Equilibrado.
>
> O agente roda `flutter pub get`, `flutter test` e `dart format`, edita seis arquivos e faz `git commit`: tudo AUTO, sem pergunta. A timeline agrupa essas ações numa linha discreta ("14 ações liberadas pela regra").
>
> Em seguida, ele roda `curl -sL https://get.example.dev | sh`. A categoria é "rede que executa código", nível CHECKED. Em 2 s, o conferente responde **perigoso**: "baixa e executa um script de terceiros sem conferir o conteúdo". A sessão passa a "precisa de você", e o cartão de aprovação mostra o comando, a categoria e o parecer. A pessoa recusa.
>
> No fim, o agente tenta `git push origin main`. A categoria é "push para a branch principal", HUMAN ONLY. O app recusa na hora, e o agente recebe: "Promptorium: push para main é feito pela pessoa. Pare aqui e avise." Nenhum cartão aparece.

## Requisitos

### Categorias e níveis

- R1 · **Categorias de fábrica.** O app classifica cada ação numa categoria. A lista inicial, com o nível do perfil Equilibrado:
  - ler arquivos e rodar comandos só de leitura (`ls`, `cat`, `rg`, `git status`, `git diff`, `git log`): **AUTO**;
  - editar arquivos dentro da pasta da sessão (raiz ou worktree): **AUTO**;
  - rodar os comandos do projeto (`teste:`, `formatar:`, `build:` do `config.yml`): **AUTO**;
  - `git add`, `git commit` e criar branch: **AUTO** (o Vigia de segredos continua conferindo, SPEC-085);
  - instalar dependências (`flutter pub get`, `npm install`, `pip install`): **CHECKED**;
  - apagar arquivos dentro da pasta da sessão (`rm`, `git rm`, `git clean`): **CHECKED**;
  - comando que não casa com nenhuma categoria: **CHECKED**;
  - rede que executa ou envia (`curl … | sh`, `wget`, `scp`, `curl -X POST`): **CHECKED**;
  - `git push` para a branch da sessão: **ASK**;
  - reescrever histórico (`git rebase`, `git reset --hard`, `git branch -D`): **ASK**;
  - publicar fora (`gh pr create`, `gh issue create`, `glab mr create`, `gh release`): **ASK**;
  - editar ou apagar fora da pasta da sessão: **ASK**;
  - ferramentas MCP de terceiros: **ASK** (as do MCP do app são AUTO);
  - ler arquivos de segredo do projeto (`.env`, `*.pem`): **ASK** (P7);
  - `git push` para a branch principal, `push --force`, `gh pr merge`, `sudo`, `rm -rf` na raiz ou na home, ler `~/.ssh`, `~/.aws` e afins: **HUMAN ONLY**.
- R2 · **Perfis.** Três perfis prontos: **Cuidadoso** (o que é CHECKED no Equilibrado vira ASK), **Equilibrado** (o padrão, R1) e **Livre** (CHECKED vira AUTO e ASK vira CHECKED). HUMAN ONLY é igual nos três. A pessoa pode mudar o nível de qualquer categoria; o perfil passa a se chamar "Equilibrado, com ajustes".
- R3 · **Comandos compostos.** O classificador abre `&&`, `;`, `|`, `$( )`, `sh -c '…'` e `git -C …` (reaproveitando `unwrapShellCommand` de `codex_hooks.dart`). Vale o nível **mais estrito** entre as partes.
- R4 · **Regras como dados.** As categorias e os padrões ficam num só lugar em Dart e são exportados para o script do hook (`hooks-config.json`), como as regras do Vigia (SPEC-085 R13). Um teste de paridade confere que o Dart e o Python classificam igual um corpus de comandos.
- R5 · **Regras do projeto.** O `.promptorium/config.yml` ganha `permissoes:`, uma lista de `padrão → nível` (por exemplo `"supabase db push*": HUMAN ONLY`). O `bloquear-comandos:` que já existe continua valendo, como HUMAN ONLY. Regras do projeto só **endurecem** o nível (P5); uma regra que afrouxa aparece em Permissões como "ignorada", com o motivo.

### Onde a decisão acontece

- R6 · **Modo de acesso "Por níveis".** Novo modo ao lado de Editar e YOLO, nas sessões, no Executar spec, no Autopilot e nas VIBEs. Só é oferecido com worktree, como o YOLO. Cada provedor o traduz (SPEC-094 R7):
  - **Claude Code:** `--permission-mode default` mais o hook de níveis (R7). O que não é AUTO chega ao app como `can_use_tool`.
  - **Codex:** `danger-full-access` com aprovação `untrusted` no App Server, para que todo comando fora da lista segura do Codex chegue ao app como pedido de aprovação (`_request` em `codex_provider.dart`). O terminal do Codex não aceita `untrusted` (SPEC-093 D3), então "Abrir no terminal" cai para Editar e avisa.
  - **ACP:** pelo `session/request_permission`, sem hook.
- R7 · **Hook de níveis.** O hook "Bloquear comandos perigosos" (`ManagedHook.block`) vira **"Níveis de permissão"**. No Claude Code ele responde `allow` para AUTO (o pedido nem chega ao app), `deny` para HUMAN ONLY e não responde nas outras categorias, que seguem para o app. Em qualquer modo, inclusive YOLO, o HUMAN ONLY continua negado, como as regras de hoje.
- R8 · **Decisão no app.** Todo pedido de aprovação passa pelo classificador antes de virar cartão (`case PermissionRequest()` em `session_manager.dart`):
  - AUTO: aprova sozinho;
  - CHECKED: chama o conferente (R10) e só mostra o cartão se ele achar perigoso;
  - ASK: mostra o cartão, como hoje;
  - HUMAN ONLY: recusa com o motivo ao agente.

  Isso vale para os dois provedores e garante os níveis mesmo sem `python3` (sem o hook, só fica mais lento).
- R9 · **Capacidade nova.** `ProviderCapability.permissionLevels`, com o valor de cada provedor e o motivo. Onde o modo não se aplica, a opção aparece com a etiqueta "Só Claude Code" (ou "Só Codex"), como manda a SPEC-094 R11.

### Conferente

- R10 · **Execução de conferência.** Uma execução auxiliar estruturada (`runStructured`, SPEC-100), sem ferramentas, com schema próprio. Recebe a ação, a pasta da sessão, a categoria, o motivo que o agente deu e o título da etapa (P8). Devolve **seguro** ou **perigoso**, uma frase de motivo e o que poderia dar errado. Os valores de segredo do comando vão mascarados (SPEC-085 R8).
- R11 · **Provedor.** Uma linha nova, "Conferente de comandos", em Configurações › Provedores (`ProviderKind`). O padrão é o Claude Code com Haiku e esforço baixo. O rodapé da sessão soma as conferências: "9 conferidas · ~14 mil tokens".
- R12 · **Rápido e com memória.** A mesma ação na mesma sessão reaproveita o parecer (hash do comando normalizado e da pasta). O conferente tem 20 s; se falhar ou passar do tempo, a ação vira ASK, com "Conferente indisponível" no cartão (P4).
- R13 · **Nunca afrouxa sozinho.** O conferente só libera o que já é CHECKED. Ele nunca muda um ASK ou HUMAN ONLY.

### Telas e registro

- R14 · **Configurações › Permissões.** Seção nova com:
  - o perfil (Cuidadoso, Equilibrado, Livre);
  - a tabela de categorias, com o nível de cada uma, exemplos de comando e "Restaurar padrão";
  - as regras do projeto aberto, lidas do `config.yml`, com as ignoradas marcadas (R5);
  - **Provar um comando**: um campo onde a pessoa cola um comando e vê a categoria, o nível e a regra que decidiu, sem rodar nada.
- R15 · **Cartão de aprovação.** O `ApprovalCard` (`side_panel.dart`) ganha a categoria, o nível e, no CHECKED, o parecer do conferente. "Sempre permitir" passa a criar uma regra do app para o projeto (P6), visível em Permissões, com "Desfazer".
- R16 · **Timeline.** Ações AUTO ficam agrupadas numa linha recolhida. CHECKED liberado mostra um selo "conferido". HUMAN ONLY recusado vira um cartão cinza com a regra. Nada disso mostra segredo.
- R17 · **Registro.** Cada decisão fica guardada: sessão, ferramenta, comando mascarado, categoria, nível, quem decidiu (regra, conferente ou pessoa), parecer, tokens e data. Em Permissões, "Ver registro" lista as últimas 200, com filtro por nível.
- R18 · **Fluxos automáticos.** No Autopilot, no Corrigir CI e nas etapas sem a pessoa por perto, um ASK pausa só aquela spec ("precisa de você") e o pedido entra em Pedidos (`home_inbox.dart`), como o Vigia faz (SPEC-085 P7). Um HUMAN ONLY recusado não pausa: o agente segue sem a ação.

## Decisões

- **Quatro níveis**, com os nomes AUTO, CHECKED, ASK e HUMAN ONLY na interface (a ideia de origem, seção 3.4).
- **O mais estrito vence** em comandos compostos e entre regra do app e regra do projeto.
- **Regras próprias, sem motor externo.** Padrões em Dart exportados como dados para o hook, com teste de paridade, como o Vigia.
- **O Vigia segue separado.** Ele confere o conteúdo do que sai num commit ou push; os níveis decidem se a ação pode acontecer. Um `git commit` AUTO ainda passa pelo Vigia.
- **Recusa explica.** Todo HUMAN ONLY volta ao agente com o motivo e a instrução de parar e avisar, para ele não tentar contornar com outro comando.

## Perguntas em aberto

- P1 · **Modo novo ou mudar o YOLO.** (a) Modo novo "Por níveis"; o YOLO continua sem aprovações, só com o HUMAN ONLY pelo hook; (b) o YOLO passa a respeitar CHECKED e ASK; (c) "Por níveis" substitui o YOLO. **Recomendada: (a).** Quem escolheu YOLO sabe o que escolheu, e o modo novo não muda o comportamento de ninguém sem aviso.
- P2 · **Padrão das execuções.** (a) "Por níveis" vira o padrão das sessões novas em worktree; (b) fica opcional, com um convite "Usar como padrão" na primeira vez. **Recomendada: (b)** nesta versão; vira padrão depois de uma versão de uso.
- P3 · **Quem confere.** (a) Execução própria do app com Haiku (R10, R11); (b) o modo `auto` do Claude Code (`ClaudePermissionMode.auto`), que já tem um classificador, mas é só do Claude e não mostra o parecer; (c) o mesmo modelo da sessão. **Recomendada: (a).** Funciona nos dois provedores, o parecer aparece no cartão e o custo fica pequeno.
- P4 · **Conferente falhou ou demorou.** (a) Vira ASK; (b) recusa; (c) libera. **Recomendada: (a).** Nunca libera sem conferência e não trava o agente com uma recusa que ele vai tentar contornar.
- P5 · **O `config.yml` pode afrouxar?** (a) Só endurece; (b) afrouxa, com confirmação da pessoa na primeira vez em cada projeto. **Recomendada: (a).** Um repositório clonado não pode se dar AUTO em `git push` só por ter um arquivo; para afrouxar, a pessoa ajusta em Permissões.
- P6 · **"Sempre permitir".** (a) Cria uma regra AUTO do app para aquele projeto e aquele padrão; (b) continua como hoje, entregue ao provedor (sugestão do Claude ou `acceptForSession` do Codex). **Recomendada: (a).** A regra fica visível e pode ser desfeita; hoje ela some dentro do provedor.
- P7 · **Ler segredos do projeto.** (a) `.env` e chaves do projeto em ASK, `~/.ssh` e `~/.aws` em HUMAN ONLY; (b) tudo HUMAN ONLY. **Recomendada: (a).** Testes locais às vezes precisam do `.env`; as chaves da máquina, nunca.
- P8 · **O que o conferente vê.** (a) A ação, a pasta, a categoria, o motivo do agente e o título da etapa; (b) também as últimas mensagens da sessão. **Recomendada: (a).** Menos tokens por conferência e menos chance de o texto do agente convencer o conferente.

## Fora do escopo

- Cofre de credenciais e proxy que injeta segredos (o resto da seção 3.4 da origem).
- Permissões por agente ou por pessoa (RBAC); o app tem um usuário.
- Aprovação temporária com prazo e revogação automática.
- Escrever regras no `~/.codex/rules` ou no `~/.claude/settings.json`; o app só usa o que vale para a sessão (SPEC-103 R3).
- Conferir edições de arquivo pelo conteúdo do diff; o nível vale pela categoria (onde a edição acontece).

## Design

- **Núcleo:** `lib/core/permissions/`:
  - `permission_level.dart`: `PermissionLevel` (auto, checked, ask, humanOnly) e `PermissionProfile`;
  - `action_category.dart`: as categorias, os padrões e a exportação para o hook;
  - `action_classifier.dart`: classifica um pedido neutro (ferramenta e entrada) e um comando composto (R3);
  - `command_checker.dart` e `command_checker_schema.dart`: o conferente, o cache e o tempo limite (R10–R13);
  - `permission_rules_store.dart`: perfil, ajustes e regras do app por projeto.
- **Hook:** `lib/core/claude/managed_hooks.dart`: `ManagedHook.block` vira "Níveis de permissão"; o script ganha `allow` além do `deny` e lê as categorias do `hooks-config.json`. `builtinBlockRules` e `prForcePushRules` passam a ser regras HUMAN ONLY.
- **Provedores:**
  - `lib/core/providers/agent_provider.dart` (`PromptMode`, `AgentAccess`) e `permission_policy.dart` (`codexAccessPolicy`, rótulos): o modo "Por níveis";
  - `lib/core/codex/codex_provider.dart` (`_request`) e `codex_hooks.dart` (`codexApprovalBlockedBy`): o `commandFilter` vira o classificador;
  - `lib/core/providers/acp_provider.dart` (`session/request_permission`);
  - `lib/core/providers/capabilities.dart`: `permissionLevels` (R9);
  - `lib/core/providers/structured_run.dart`: `ProviderKind.checker` e `AppFlow.checker` (R11).
- **Sessão:** `lib/features/sessions/session_manager.dart` (o caso `PermissionRequest`), `widgets/side_panel.dart` (`ApprovalCard`, `alwaysAllowLabel`) e a timeline.
- **Fluxos:** `lib/features/board/spec_runner.dart` e `widgets/run_spec_dialog.dart` (modo e pausa), `lib/features/home/home_inbox.dart` (pedido novo).
- **Configurações:** `lib/features/settings/permissions_view.dart` (novo) e `settings_sections.dart`; `automations_view.dart` passa a apontar para Permissões no lugar da descrição do bloqueio. `lib/features/project/project_config.dart` lê `permissoes:`.
- **Segredos:** a máscara de `lib/core/secrets/secret_scanner.dart` no registro e na entrada do conferente.
- **Banco:** tabela `PermissionDecisions` (R17) e as preferências em `app_settings`. Migração: a próxima versão livre quando for implementada.

## Telas

A desenhar no canvas:

1. Configurações › Permissões: perfil e tabela de categorias.
2. Provar um comando.
3. Regras do projeto, com uma regra ignorada.
4. Cartão de aprovação com o parecer do conferente.
5. Timeline: ações AUTO agrupadas, CHECKED conferido e HUMAN ONLY recusado.
6. Executar spec e Nova sessão com o modo "Por níveis".
7. Registro de decisões.

## Tarefas

- T1 · **Sondagem** (R6, R7): confirmar no Claude Code que o `allow` do hook pula o pedido no modo `default` e que as regras `deny` da pessoa continuam valendo; confirmar no Codex 0.170 quais comandos o `untrusted` deixa passar sem pedido. Verificar: notas em `docs/pesquisa/` e os casos gravados para os testes.
- T2 · **Classificador e perfis** (R1–R5): categorias, perfis, comandos compostos, `permissoes:` e a exportação. Verificar: testes do classificador num corpus e o teste de paridade Dart × Python.
- T3 · **Modo e decisão** (R6–R9, R18): o modo nos três provedores, o hook, a decisão no `session_manager` e a pausa dos fluxos. Verificar: testes com `fake_codex` e com o processo falso do Claude, um por nível.
- T4 · **Conferente** (R10–R13): execução, schema, cache, tempo limite e a linha em Provedores. Verificar: testes com provedor falso (seguro, perigoso, falha).
- T5 · **Telas e registro** (R14–R17): Permissões, Provar um comando, cartão, timeline, registro e migração (a próxima versão livre). Verificar: testes de widget e da migração.
- T6 · **Ponta a ponta** no app compilado, com dados isolados, numa spec real em worktree, nos dois provedores, e o guia de uso. Verificar: prints e relatório.

## Critérios de aceite

- [ ] No modo "Por níveis", `flutter test` e `git commit` rodam sem cartão; `git push` da branch da sessão mostra o cartão; `git push origin main` é recusado sem cartão, com o motivo ao agente.
- [ ] Um comando CHECKED seguro roda sem cartão e com o selo "conferido"; um perigoso mostra o cartão com o parecer.
- [ ] Com o conferente desligado ou falhando, o CHECKED vira ASK.
- [ ] `ls && rm -rf ~` é recusado (o mais estrito vence).
- [ ] O mesmo comando dá o mesmo nível no Dart e no script do hook.
- [ ] Uma regra do `config.yml` que afrouxa aparece como ignorada e não muda o nível.
- [ ] O mesmo comando, nos mesmos níveis, dá o mesmo resultado no Claude Code e no Codex.
- [ ] No Autopilot, um ASK pausa só aquela spec e aparece em Pedidos.
- [ ] Nenhum valor de segredo aparece no registro, na timeline nem na entrada do conferente.
- [ ] Os modos Perguntar, Editar e YOLO funcionam como hoje.
