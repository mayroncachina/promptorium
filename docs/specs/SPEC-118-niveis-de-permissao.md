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

O Promptorium passa a decidir **ação por ação** o que o agente pode fazer sozinho. Cada ação do agente (um comando de shell, uma edição, um `git push`, um acesso à rede, uma ferramenta MCP) cai numa **categoria**, e cada categoria tem um de três níveis:

- **AUTO**: roda sem perguntar.
- **ASK**: pede aprovação da pessoa.
- **HUMAN ONLY**: o agente nunca faz. O app recusa e diz ao agente que isso é com a pessoa.

O quarto nível, **CHECKED** (um modelo leve, o conferente, lê a ação e só chama a pessoa se achar perigosa), fica para a **SPEC-126**, junto com o perfil Cuidadoso, o registro das decisões e as mudanças na timeline. Nesta spec, o que seria CHECKED é ASK no perfil Equilibrado.

Hoje é tudo ou nada. No modo Editar, o Claude Code e o Codex pedem aprovação para quase todo comando, e a pessoa aprova `flutter test` pela vigésima vez. No YOLO (SPEC-007), nada pede aprovação, e o único freio é o hook "Bloquear comandos perigosos" (`builtinBlockRules` em `lib/core/claude/managed_hooks.dart`): três regras fixas mais o `bloquear-comandos:` do `config.yml`. No Codex, nem esse hook roda (a capacidade `managedHooks` é `unsupported` em `capabilities.dart`); no YOLO do Codex, o filtro dos pedidos de aprovação (SPEC-103 P2) também não age, porque não há pedido.

### Exemplo

> A pessoa executa a SPEC-031 · Pagamento com Stripe numa worktree, no modo novo **Por níveis**, com o perfil Equilibrado.
>
> O agente roda `flutter test` e `dart format`, edita seis arquivos e faz `git commit`: tudo AUTO, sem pergunta.
>
> Em seguida, ele roda `curl -sL https://get.example.dev | sh`. A categoria é "rede que executa ou envia", que no Equilibrado é ASK. A sessão passa a "precisa de você", e o cartão de aprovação mostra o comando, a categoria e o nível. A pessoa recusa.
>
> No fim, o agente tenta `git push origin main`. A categoria é "push para a branch principal", HUMAN ONLY. O app recusa na hora, e o agente recebe: "Promptorium: push para main é feito pela pessoa. Pare aqui e avise." Nenhum cartão aparece.

## Requisitos

### Categorias e níveis

- R1 · **Categorias de fábrica.** O app classifica cada ação numa categoria. A lista inicial, com o nível do perfil Equilibrado (as marcadas com † passam a CHECKED na SPEC-126):
  - ler arquivos e rodar comandos só de leitura (`ls`, `cat`, `rg`, `git status`, `git diff`, `git log`): **AUTO**;
  - editar arquivos dentro da pasta da sessão (raiz ou worktree): **AUTO**;
  - rodar os comandos do projeto (`teste:`, `formatar:`, `build:` do `config.yml`): **AUTO**;
  - `git add`, `git commit` e criar branch: **AUTO** (o Vigia de segredos continua conferindo, SPEC-085);
  - instalar dependências (`flutter pub get`, `npm install`, `pip install`): **ASK** †;
  - apagar arquivos dentro da pasta da sessão (`rm`, `git rm`, `git clean`): **ASK** †;
  - comando que não casa com nenhuma categoria: **ASK** †;
  - rede que executa ou envia (`curl … | sh`, `wget`, `scp`, `curl -X POST`): **ASK** †;
  - `git push` para a branch da sessão: **ASK**;
  - reescrever histórico (`git rebase`, `git reset --hard`, `git branch -D`): **ASK**;
  - publicar fora (`gh pr create`, `gh issue create`, `glab mr create`, `gh release`): **ASK**;
  - editar ou apagar fora da pasta da sessão: **ASK**;
  - ferramentas MCP de terceiros: **ASK** (as do MCP do app são AUTO);
  - ler arquivos de segredo do projeto (`.env`, `*.pem`, chaves dentro do repositório): **ASK**;
  - `git push` para a branch principal, `push --force`, `gh pr merge`, `sudo`, `rm -rf` na raiz ou na home, ler `~/.ssh`, `~/.aws`, `~/.config/gh` e afins: **HUMAN ONLY**.
- R2 · **Perfis.** Dois perfis prontos: **Equilibrado** (o padrão, R1) e **Livre** (as categorias † viram AUTO; as outras ASK continuam ASK). HUMAN ONLY é igual nos dois. A pessoa pode mudar o nível de qualquer categoria, menos as HUMAN ONLY de fábrica; o perfil passa a se chamar "Equilibrado, com ajustes". O perfil Cuidadoso entra com o CHECKED, na SPEC-126.
- R3 · **Comandos compostos.** O classificador abre `&&`, `;`, `|`, `$( )`, `sh -c '…'` e `git -C …` (reaproveitando `unwrapShellCommand` de `codex_hooks.dart`). Vale o nível **mais estrito** entre as partes.
- R4 · **Regras como dados.** As categorias e os padrões ficam num só lugar em Dart e são exportados para o script do hook (`hooks-config.json`), como as regras do Vigia (SPEC-085 R13). Um teste de paridade confere que o Dart e o Python classificam igual um corpus de comandos.
- R5 · **Regras do projeto só endurecem.** O `.promptorium/config.yml` ganha `permissoes:`, uma lista de `padrão → nível` (por exemplo `"supabase db push*": HUMAN ONLY`). O `bloquear-comandos:` que já existe continua valendo, como HUMAN ONLY. Uma regra do projeto que afrouxa (deixa um nível menos estrito que o do app) é ignorada e aparece em Permissões como "ignorada", com o motivo. Para afrouxar, a pessoa ajusta em Permissões, na máquina dela.

### Onde a decisão acontece

- R6 · **Modo de acesso "Por níveis".** Novo modo ao lado de Editar e YOLO, nas sessões, no Executar spec, no Autopilot e nas VIBEs. Só é oferecido com worktree, como o YOLO. É **opcional**: o padrão não muda. Na primeira vez em que a pessoa escolhe "Por níveis", um convite discreto oferece "Usar como padrão" (para sessões novas em worktree); recusar não pergunta de novo. Cada provedor traduz o modo (SPEC-094 R7):
  - **Claude Code:** `--permission-mode default` mais o hook de níveis (R7). O que não é AUTO chega ao app como `can_use_tool`.
  - **Codex:** `danger-full-access` com aprovação `untrusted` no App Server, para que todo comando fora da lista segura do Codex chegue ao app como pedido de aprovação (`_request` em `codex_provider.dart`). O terminal do Codex não aceita `untrusted` (SPEC-093 D3), então "Abrir no terminal" cai para Editar e avisa.
  - **ACP:** pelo `session/request_permission`, sem hook.
- R7 · **Hook de níveis.** O hook "Bloquear comandos perigosos" (`ManagedHook.block`) vira **"Níveis de permissão"**. No Claude Code ele responde `allow` para AUTO (o pedido nem chega ao app), `deny` para HUMAN ONLY e não responde no ASK, que segue para o app. Em qualquer modo, inclusive YOLO, o HUMAN ONLY continua negado, como as regras de hoje. O YOLO não passa a respeitar o ASK.
- R8 · **Decisão no app.** Todo pedido de aprovação passa pelo classificador antes de virar cartão (`case PermissionRequest()` em `session_manager.dart`):
  - AUTO: aprova sozinho;
  - ASK: mostra o cartão, como hoje;
  - HUMAN ONLY: recusa com o motivo ao agente.

  Isso vale para os dois provedores e garante os níveis mesmo sem `python3` (sem o hook, só fica mais lento).
- R9 · **Capacidade nova.** `ProviderCapability.permissionLevels`, com o valor de cada provedor e o motivo. Onde o modo não se aplica, a opção aparece com a etiqueta "Só Claude Code" (ou "Só Codex"), como manda a SPEC-094 R11.

### Telas

- R10 · **Configurações › Permissões.** Seção nova com:
  - o perfil (Equilibrado, Livre);
  - a tabela de categorias, com o nível de cada uma, exemplos de comando e "Restaurar padrão";
  - as regras do projeto aberto, lidas do `config.yml`, com as ignoradas marcadas (R5);
  - as **regras do app** do projeto aberto, criadas pelo "Sempre permitir" (R11), cada uma com "Desfazer";
  - **Provar um comando**: um campo onde a pessoa cola um comando e vê a categoria, o nível e a regra que decidiu, sem rodar nada.
- R11 · **Cartão de aprovação e "Sempre permitir".** O `ApprovalCard` (`side_panel.dart`) ganha a categoria e o nível. No modo "Por níveis", "Sempre permitir" cria uma **regra AUTO do app** para aquele projeto e aquele padrão de comando (não é entregue ao provedor), com um aviso "Regra criada · Desfazer" e visível em Permissões. "Sempre permitir" não aparece para HUMAN ONLY.
- R12 · **Recusa visível.** Um HUMAN ONLY recusado aparece na sessão como os bloqueios do hook aparecem hoje, com a regra que decidiu e sem mostrar segredo. O agrupamento das ações AUTO e os selos novos da timeline ficam na SPEC-126.
- R13 · **Fluxos automáticos.** No Autopilot, no Corrigir CI e nas etapas sem a pessoa por perto, um ASK pausa só aquela spec ("precisa de você") e o pedido entra em Pedidos (`home_inbox.dart`), como o Vigia faz (SPEC-085 P7). Um HUMAN ONLY recusado não pausa: o agente segue sem a ação.

## Decisões

- D1 · **Três níveis nesta versão**, com os nomes AUTO, ASK e HUMAN ONLY na interface (a ideia de origem, seção 3.4). CHECKED e o conferente vêm na SPEC-126 (0.32.0).
- D2 · **Modo novo, YOLO intacto.** "Por níveis" é um modo novo; o YOLO continua sem aprovações e só respeita o HUMAN ONLY pelo hook. Ninguém muda de comportamento sem escolher.
- D3 · **Opcional nesta versão.** "Por níveis" não vira padrão; o convite "Usar como padrão" aparece uma vez. Vira padrão depois de uma versão de uso.
- D4 · **O `config.yml` só endurece.** Um repositório clonado não pode se dar AUTO em `git push` só por trazer um arquivo.
- D5 · **"Sempre permitir" vira regra do app**, por projeto e padrão, visível e com Desfazer, em vez de sumir dentro do provedor.
- D6 · **Segredos.** `.env` e chaves do projeto em ASK (testes locais às vezes precisam); `~/.ssh`, `~/.aws` e afins em HUMAN ONLY.
- D7 · **O mais estrito vence** em comandos compostos e entre regra do app e regra do projeto.
- D8 · **Regras próprias, sem motor externo.** Padrões em Dart exportados como dados para o hook, com teste de paridade, como o Vigia.
- D9 · **O Vigia segue separado.** Ele confere o conteúdo do que sai num commit ou push; os níveis decidem se a ação pode acontecer. Um `git commit` AUTO ainda passa pelo Vigia.
- D10 · **Recusa explica.** Todo HUMAN ONLY volta ao agente com o motivo e a instrução de parar e avisar, para ele não tentar contornar com outro comando.

## Fora do escopo

- Nesta spec (vão para a SPEC-126): o nível CHECKED e o conferente, o perfil Cuidadoso, o registro das decisões e as mudanças na timeline (agrupar AUTO, selo "conferido").
- Cofre de credenciais e proxy que injeta segredos (o resto da seção 3.4 da origem).
- Permissões por agente ou por pessoa (RBAC); o app tem um usuário.
- Aprovação temporária com prazo e revogação automática.
- Escrever regras no `~/.codex/rules` ou no `~/.claude/settings.json`; o app só usa o que vale para a sessão (SPEC-103 R3).
- Conferir edições de arquivo pelo conteúdo do diff; o nível vale pela categoria (onde a edição acontece).

## Design

- **Núcleo:** `lib/core/permissions/`:
  - `permission_level.dart`: `PermissionLevel` (auto, ask, humanOnly; o `checked` entra na SPEC-126) e `PermissionProfile`;
  - `action_category.dart`: as categorias, os padrões e a exportação para o hook;
  - `action_classifier.dart`: classifica um pedido neutro (ferramenta e entrada) e um comando composto (R3);
  - `permission_rules_store.dart`: perfil, ajustes e regras do app por projeto.
- **Hook:** `lib/core/claude/managed_hooks.dart`: `ManagedHook.block` vira "Níveis de permissão"; o script ganha `allow` além do `deny` e lê as categorias do `hooks-config.json`. `builtinBlockRules` e `prForcePushRules` passam a ser regras HUMAN ONLY.
- **Provedores:**
  - `lib/core/providers/agent_provider.dart` (`PromptMode`, `AgentAccess`) e `permission_policy.dart` (`codexAccessPolicy`, rótulos): o modo "Por níveis";
  - `lib/core/codex/codex_provider.dart` (`_request`) e `codex_hooks.dart` (`codexApprovalBlockedBy`): o `commandFilter` vira o classificador;
  - `lib/core/providers/acp_provider.dart` (`session/request_permission`);
  - `lib/core/providers/capabilities.dart`: `permissionLevels` (R9).
- **Sessão:** `lib/features/sessions/session_manager.dart` (o caso `PermissionRequest`) e `widgets/side_panel.dart` (`ApprovalCard`, `alwaysAllowLabel`).
- **Fluxos:** `lib/features/board/spec_runner.dart` e `widgets/run_spec_dialog.dart` (modo e pausa), `lib/features/home/home_inbox.dart` (pedido novo).
- **Configurações:** `lib/features/settings/permissions_view.dart` (novo) e `settings_sections.dart`; `automations_view.dart` passa a apontar para Permissões no lugar da descrição do bloqueio. `lib/features/project/project_config.dart` lê `permissoes:`.
- **Banco:** tabela `PermissionRules` (regras do app por projeto: projeto, padrão, nível, origem "Sempre permitir" ou ajuste, data) e o perfil e o convite em `app_settings`. Migração **v44** (v42 é da SPEC-119, v43 da SPEC-121).

## Telas

A desenhar no canvas:

1. Configurações › Permissões: perfil (Equilibrado, Livre) e tabela de categorias.
2. Provar um comando.
3. Regras do projeto, com uma regra ignorada, e regras do app com Desfazer.
4. Cartão de aprovação com categoria e nível, e o aviso "Regra criada · Desfazer".
5. Executar spec e Nova sessão com o modo "Por níveis" e o convite "Usar como padrão".

## Tarefas

- T1 · **Sondagem** (R6, R7): confirmar no Claude Code que o `allow` do hook pula o pedido no modo `default` e que as regras `deny` da pessoa continuam valendo; confirmar no Codex 0.170 quais comandos o `untrusted` deixa passar sem pedido. Verificar: notas em `docs/pesquisa/` e os casos gravados para os testes.
- T2 · **Classificador e perfis** (R1–R5): categorias, perfis, comandos compostos, `permissoes:` e a exportação. Verificar: testes do classificador num corpus e o teste de paridade Dart × Python.
- T3 · **Modo e decisão** (R6–R9, R13): o modo nos três provedores, o hook, a decisão no `session_manager` e a pausa dos fluxos. Verificar: testes com `fake_codex` e com o processo falso do Claude, um por nível.
- T4 · **Telas e regras do app** (R10–R12): Permissões, Provar um comando, cartão, "Sempre permitir" como regra, convite "Usar como padrão" e a migração v44. Verificar: testes de widget e da migração.
- T5 · **Ponta a ponta** no app compilado, com dados isolados, numa spec real em worktree, nos dois provedores, e o guia de uso. Verificar: prints e relatório.

## Critérios de aceite

- [ ] No modo "Por níveis", `flutter test` e `git commit` rodam sem cartão; `git push` da branch da sessão mostra o cartão; `git push origin main` é recusado sem cartão, com o motivo ao agente.
- [ ] No Equilibrado, `npm install` e um comando sem categoria mostram o cartão; no Livre, rodam sem cartão.
- [ ] `ls && rm -rf ~` é recusado (o mais estrito vence).
- [ ] O mesmo comando dá o mesmo nível no Dart e no script do hook.
- [ ] Uma regra do `config.yml` que afrouxa aparece como ignorada e não muda o nível.
- [ ] "Sempre permitir" num cartão cria uma regra AUTO do projeto, listada em Permissões; "Desfazer" volta o cartão a aparecer.
- [ ] Ler `.env` pede aprovação; ler `~/.ssh/id_ed25519` é recusado.
- [ ] O mesmo comando, nos mesmos níveis, dá o mesmo resultado no Claude Code e no Codex.
- [ ] No Autopilot, um ASK pausa só aquela spec e aparece em Pedidos.
- [ ] O convite "Usar como padrão" aparece só na primeira escolha de "Por níveis".
- [ ] Os modos Perguntar, Editar e YOLO funcionam como hoje (no YOLO, só o HUMAN ONLY recusa).
