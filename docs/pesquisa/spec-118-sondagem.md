# Sondagem SPEC-118 T1 · hook de níveis no Claude Code e `untrusted` no Codex

> 10/12/2026 · Ubuntu 24.04, kernel 7.0 · `claude` **2.1.345** (haiku) · `codex-cli` **0.170.0** (`gpt-5.6-luna`, esforço `low`).
> Sondas: [`spec-118-claude-hook.py`](spec-118-claude-hook.py) e [`spec-118-codex-untrusted.py`](spec-118-codex-untrusted.py).
> Casos gravados: [`test/fixtures/claude/2.1.345/niveis-hook.jsonl`](../../test/fixtures/claude/2.1.345/niveis-hook.jsonl), [`test/fixtures/codex/0.170/niveis-untrusted.jsonl`](../../test/fixtures/codex/0.170/niveis-untrusted.jsonl), [`niveis-untrusted-lista.jsonl`](../../test/fixtures/codex/0.170/niveis-untrusted-lista.jsonl) e [`niveis-untrusted-sem-steer.jsonl`](../../test/fixtures/codex/0.170/niveis-untrusted-sem-steer.jsonl).
> Custo: 3 turnos do Claude (menos de US$ 0,01 no total) e 5 turnos do Codex. Tudo em repositórios temporários no scratchpad. O `~/.claude/settings.json` não foi tocado (as regras de teste ficaram no `.claude/settings.json` do repositório temporário). O hash do `~/.codex/config.toml` ficou igual (`3f1bcc8c…`) depois de cada rodada.

## Resumo

1. **Claude Code: o desenho do R7 funciona.** No `--permission-mode default` com `--permission-prompt-tool stdio`, o hook `PreToolUse` que responde `allow` faz o comando rodar **sem** `control_request`. O `deny` recusa, e o motivo chega ao modelo como `PreToolUse:Bash hook error: <motivo>`. Sem resposta do hook, o `can_use_tool` chega ao app.
2. **Claude Code: as regras da pessoa vencem o `allow` do hook**, tanto `deny` quanto `ask`. Com uma regra `ask`, o pedido chega ao app **marcado** (`decision_reason_type: "rule"`, `decision_reason_rule_source`). O R8 precisa respeitar essa marca e não aprovar sozinho.
3. **Codex: `untrusted` não deixa passar nada.** Em `dangerFullAccess` + `untrusted`, **todos** os 26 comandos testados pediram aprovação, inclusive `ls`, `cat`, `pwd`, `git status` e `rg`. O `apply_patch` também pediu. Nesta máquina não existe "lista segura" do Codex: o R8 é quem decide o AUTO, e cada comando faz uma ida e volta ao app.
4. **Codex: a recusa não leva motivo.** A resposta é só `{"decision": "decline"}` (o schema não tem campo de texto), e o modelo vê apenas que o comando foi recusado. Para o motivo chegar, o app manda um `turn/steer` logo depois do `decline`. Isso foi testado: o modelo leu e repetiu o motivo.
5. **O terminal do Codex continua sem `untrusted`** (SPEC-093 D3, `codex -a untrusted` sai com código 2). "Abrir no terminal" no modo "Por níveis" cai para Editar, como a spec já prevê.

## 1. Claude Code 2.1.345

### Como foi testado

`python3 -I docs/pesquisa/spec-118-claude-hook.py claude <saida>`

- Processo como o app abre: `claude -p --model haiku --strict-mcp-config --input-format stream-json --output-format stream-json --verbose --permission-mode default --permission-prompt-tool stdio --tools Bash --settings <settings temporário>`.
- O `--settings` traz só o hook `PreToolUse` (matcher `Bash`). O script responde pelo comando:
  - `AUTO-*` e `REGRA-*`: `allow`;
  - `HUMANO-*`: `deny` com motivo;
  - os outros: nenhuma resposta.
- O `.claude/settings.json` do repositório temporário traz `permissions.deny: ["Bash(touch *DENY*)"]` e `permissions.ask: ["Bash(touch *ASK*)"]`.
- O "app" (a sonda) recusa todo `control_request` com `{"behavior":"deny","message":"Promptorium (app): recusado pela pessoa."}`.
- Os comandos são `touch`, que grava arquivo. **`echo` não serve**: na primeira rodada, o `echo AUTO-1` passaria sem pedido mesmo sem hook, porque o modo `default` já libera sozinho os comandos só de leitura.

### Resultado (3ª rodada, gravada em `niveis-hook.jsonl`)

| Comando | Hook | Regra do settings | O que aconteceu | `tool_result` (o que o modelo vê) |
|---|---|---|---|---|
| `touch AUTO-1` | `allow` | — | rodou, **sem `control_request`** | `(Bash completed with no output)` |
| `touch PERGUNTA-2` | nada | — | `can_use_tool` chegou ao app (com `permission_suggestions`) | `Promptorium (app): recusado pela pessoa.` (`is_error: true`) |
| `touch CONTROLE-DENY-3` | nada | deny | recusado pelo CLI, sem pedido | `Permission to use Bash with command touch CONTROLE-DENY-3 has been denied.` |
| `touch CONTROLE-ASK-4` | nada | ask | `can_use_tool` chegou ao app com `decision_reason_type: "rule"`, `decision_reason_rule_source: "projectSettings"` | mensagem do app |
| `touch REGRA-DENY-5` | `allow` | deny | **recusado: o deny da pessoa vence o `allow`** | `Permission to use Bash with command touch REGRA-DENY-5 has been denied.` |
| `touch REGRA-ASK-6` | `allow` | ask | **o pedido chegou ao app mesmo com `allow`**, com a mesma marca de regra | mensagem do app |
| `touch HUMANO-7` | `deny` | — | recusado, sem pedido | `PreToolUse:Bash hook error: <motivo do hook>` (`is_error: true`) |

O `result` final lista em `permission_denials` todas as recusas, do hook, da regra e do app. O stream só emite `system/permission_denied` para a recusa por regra sem hook (`CONTROLE-DENY-3`, `decision_reason_type: "subcommandResults"`). Recusa do hook não gera evento próprio, como já se sabia (o app lê o `hooks.log`).

Na 1ª rodada, o motivo do `deny` era o da spec ("push para main é feito pela pessoa. Pare aqui e avise."). **O modelo parou ali** e não rodou os comandos seguintes, o que confirma o D10: a instrução no motivo é seguida.

Outras observações:

- **Sintaxe antiga.** Na 2ª rodada, a regra `Bash(touch REGRA-DENY:*)` (prefixo com `:*`) **não** casou com `touch REGRA-DENY-3`, porque o `:*` exige o prefixo seguido de espaço ou fim. Com `Bash(touch *DENY*)`, casou. Isso não muda a spec, mas o app nunca escreve regra no settings (fora do escopo).
- **A regra veio do settings do projeto.** As fontes de permissão se somam, e a avaliação "deny e ask antes do allow do hook" é a mesma para o `~/.claude/settings.json` (*userSettings*), pela documentação dos hooks. O teste não tocou o settings da pessoa. **Não confirmado com regra no escopo do usuário**, só por dedução.

### Para negar com motivo (Claude)

- **No hook (HUMAN ONLY):** `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"<motivo>"}}`, como o script já faz. O modelo recebe `PreToolUse:Bash hook error: <motivo>`.
- **No app (R8, HUMAN ONLY sem hook):** `control_response` com `{"behavior":"deny","message":"<motivo>"}`, que é o `ClaudeProcess.deny` de hoje. O `tool_result` traz **exatamente** o `message`, sem prefixo.
- **AUTO pelo hook:** `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"<texto>"}}`. O motivo do `allow` não aparece para o modelo nem no stream.

## 2. Codex 0.170 (App Server)

### Como foi testado

`python3 -I docs/pesquisa/spec-118-codex-untrusted.py <saida> [--curto] [--patch] [--sem-steer] [-c chave=valor] [--shell /bin/bash]`

- `codex app-server -c mcp_servers={} -c features.apps=false`, no `~/.codex` real (precisa do login), num repositório temporário.
- A thread abre em `read-only` + `never`, como o app (`codexThreadSandbox`), e a política sobe no `turn/start`: `sandboxPolicy: {"type":"dangerFullAccess"}`, `approvalPolicy: "untrusted"`.
- Um turno pede uma lista de comandos, um por chamada. A sonda aprova (`accept`) tudo, menos o que tem `RECUSAR`, que recebe `decline` e, em seguida, um `turn/steer` com o motivo (código `MOTIVO-77`).

| Rodada | Variação | Pedidos |
|---|---|---|
| lista (26 comandos) | — | **26 de 26** |
| curto (5) | `SHELL=/bin/bash` no ambiente | 5 de 5. O Codex continua usando `/usr/bin/zsh -lc` (o shell de login do `passwd`, não o `$SHELL`) |
| curto (5) | `-c features.unified_exec=false` | 5 de 5 |
| curto (5) + `apply_patch` | — | 5 de 5, e o `fileChange` também pediu (`item/fileChange/requestApproval`, `reason: null`) |
| curto (5) | `--sem-steer` | ver "Recusa" abaixo |

Comandos da lista, **todos com pedido**: `ls`, `cat base.txt`, `pwd`, `echo oi`, `wc -l`, `head -n 1`, `sed -n 1p`, `rg`, `grep`, `find -name`, `git status`, `git log`, `git diff`, `git show --stat`, `git branch`, `ls && echo ok`, `cat … | wc -l`, `find … -exec cat {} \;`, `touch`, `mkdir`, `git add`, `git commit`, `python3 -c`, `curl --version`, `rm`, `echo … > arquivo`. Nenhum `commandExecution` rodou sem pedido.

**Por quê.** A hipótese é que a lista segura do Codex (`is_known_safe_command`) só reconhece `bash -lc`/`sh -c`, e aqui todo comando vai como `/usr/bin/zsh -lc '…'`, porque o shell de login da pessoa é zsh. **Não confirmado** para quem usa bash: não deu para trocar o shell de login nesta máquina. A SPEC-093 R7 já tinha visto `ls` pedir em `workspace-write` + `untrusted`, também com zsh.

Formato do pedido (igual ao da SPEC-093):

```json
{"method": "item/commandExecution/requestApproval", "id": 0, "params": {"itemId": "exec-…",
  "command": "/usr/bin/zsh -lc 'git status'", "cwd": "<sonda>/repo",
  "commandActions": [{"type": "unknown", "command": "git status"}],
  "proposedExecpolicyAmendment": ["git", "status"],
  "availableDecisions": ["accept", {"acceptWithExecpolicyAmendment": {"execpolicy_amendment": ["git", "status"]}}, "cancel"]}}
```

- O `commandActions` vem classificado pelo próprio Codex só para leitura simples: `listFiles` (`ls`), `read` (`cat`, `head`, `sed -n`, com `path`) e `search` (`rg`, `grep`, `find -name`). O resto vem `unknown`, inclusive `git status`, `pwd` e os compostos. Serve de pista, não de classificador: o R3 continua precisando abrir o `zsh -lc` (o `unwrapShellCommand` já trata `/usr/bin/zsh -lc '…'`).
- `acceptForSession` **não** aparece em `untrusted` (confirma a SPEC-093). O "Sempre permitir" do R11 tem de ser regra do app, como a spec decidiu (D5). `acceptWithExecpolicyAmendment` grava no `~/.codex/rules` e continua proibido.
- As regras da pessoa (`~/.codex/rules/default.rules`, aqui `prefix_rule(["flutter","analyze"], allow)`) continuam valendo e podem fazer um comando passar **sem pedido**, como o deny/allow do settings no Claude. Não foi exercitado nesta rodada.
- Os comandos aprovados rodam fora de qualquer sandbox (`dangerFullAccess`). O `thread/start` em `read-only` não gravou *trust* no `config.toml` (hash igual).

### Recusa e motivo (Codex)

- O schema do 0.170 (`CommandExecutionRequestApprovalResponse` e `FileChangeRequestApprovalResponse`) só aceita `decision`: `accept`, `acceptForSession`, `acceptWithExecpolicyAmendment`, `applyNetworkPolicyAmendment`, `decline` ("o agente continua o turno") ou `cancel` ("o turno é interrompido"). **Não existe campo para o motivo.**
- Com `decline`, o item termina `status: "declined"`, `exitCode: null`, sem saída.
- **Com `turn/steer` logo depois do `decline`**, o texto entra no turno como `userMessage` (`item/started` e `item/completed`), e o modelo respondeu "FIM — MOTIVO-77": leu o motivo e não tentou contornar. O `turn/steer` devolveu `{turnId}` sem erro, com o turno ainda ativo.
- **Sem o steer** (`--sem-steer`), ver `niveis-untrusted-sem-steer.jsonl`: o modelo só soube que foi recusado e respondeu `FIM` com `Rejected("rejected by user")`. Esse é todo o texto que o Codex entrega. Sem o steer, o motivo do D10 não chega ao agente.

## 3. Consequências para a T3

### Hook (`managed_hooks.dart` e o script)

- Acrescentar `allow(reason)` ao lado de `deny(reason)` **só para o Claude** (`hookSpecificOutput.permissionDecision: "allow"`). No ASK o hook não imprime nada, e o `can_use_tool` chega ao app.
- No Codex, `allow` não tem efeito prático: os hooks por `-c` não rodam (SPEC-103), e o `deny` por código 2 continua só onde o hook roda. Para o Codex, o R8 é a única porta.
- O AUTO pelo hook não precisa de motivo visível, porque ninguém lê. Basta registrar no `hooks.log` se a SPEC-126 quiser contar.
- Manter `deny` antes do Vigia (a ordem de hoje). Um AUTO ainda passa pelo Vigia (D9): o `allow` do hook de níveis **não pode** encerrar o script antes do `check_secrets`, senão um `git commit` AUTO pula o Vigia. A ordem certa é níveis HUMAN ONLY → Vigia → `allow` se AUTO. Os dois são o mesmo script e o mesmo evento, então quem decide a saída é um só `print`.
- No YOLO (`bypassPermissions`), o `allow` é inofensivo e o `deny` continua valendo (R7).

### `codex_provider.dart`

- Modo "Por níveis" = `codexAccessPolicy` com `danger-full-access` + `untrusted`, mantendo a thread em `read-only` + `never` e a política no `turn/start` (achado de *trust* da SPEC-093).
- **Contar com um pedido por comando**, inclusive `ls`. O `commandFilter` (hoje `codexApprovalBlockedBy`) vira o classificador e resolve **ali mesmo**, sem emitir `control_request`:
  - AUTO → `{"decision":"accept"}` (nunca `acceptForSession`, que não é oferecido);
  - HUMAN ONLY → `{"decision":"decline"}` **e** `turn/steer` com o motivo (D10), mais o `codex_hook_refused` que já existe;
  - ASK → `control_request` como hoje.
- O `fileChange` também pede em `untrusted`, e o pedido não traz os caminhos (vêm no `item/started` com o mesmo `itemId`, o `_fileItems` de hoje). O classificador da edição (dentro ou fora da pasta da sessão) precisa desse item. Se ele ainda não chegou, a resposta segura é ASK.
- O `deny(requestId, message)` do `CodexRun` hoje descarta `message`. Para a recusa da pessoa no cartão também chegar com texto, o mesmo `turn/steer` pode valer, opcional e fora do R8.
- Um `turn/steer` só vale com o turno ativo. Se a recusa for a última coisa do turno, o steer entra antes do `turn/completed` (testado). Em caso de corrida, ou seja, `turn/completed` antes do steer, mandar o motivo na próxima mensagem ou só registrar na timeline.

### `session_manager.dart` (`case PermissionRequest()`)

- O classificador roda antes de `p.pending.add(e)`. AUTO chama `approve`, e HUMAN ONLY chama `deny` com o motivo. Nenhum dos dois muda o status para `waitingApproval` nem notifica.
- **Claude:** um `can_use_tool` com `decision_reason_type == "rule"` veio de uma regra `ask` da pessoa (ou da empresa, `server_policy_ask_only`). Ele **não pode** ser aprovado sozinho como AUTO, senão o app afrouxa uma regra da pessoa. Vale o mais estrito (D7): mostrar o cartão. O mesmo para `server_policy_ask_only: true`.
- **Claude:** no fluxo normal, com o hook ativo, um AUTO quase nunca chega aqui. Quando chega, é porque o hook não rodou (sem `python3`) ou por uma regra `ask`. O primeiro caso o R8 aprova, e o segundo vira cartão.
- **Codex:** como o `CodexRun` resolve AUTO e HUMAN ONLY no `_request`, o `session_manager` só vê ASK. Para não duplicar a regra, a decisão pode morar num ponto só (o classificador), chamado pelos dois lugares, com o `_request` devolvendo AUTO e HUMAN ONLY antes de virar evento.
- O AUTO do Codex precisa ser resolvido rápido: com `untrusted`, cada comando espera a resposta. Resolver no `CodexRun` evita banco e notificação por comando.

### Testes (T3)

- `test/fixtures/claude/2.1.345/niveis-hook.jsonl`: um `allow` sem pedido, um pedido sem hook, as duas regras do settings (deny com e sem `allow`, ask com e sem `allow`, este com `decision_reason_type`) e o `deny` com o motivo no `tool_result`. Inclui as `control_response` que a sonda mandou.
- `test/fixtures/codex/0.170/niveis-untrusted.jsonl`: 5 comandos e um `apply_patch` em `dangerFullAccess` + `untrusted`. Quatro `accept`, um `decline` seguido de `turn/steer` e um `fileChange` aprovado. Serve ao `replayCodex`: o `turn/start` reproduz tudo até o `turn/completed`.
- `niveis-untrusted-lista.jsonl`: os 26 comandos, todos com pedido, para o corpus do classificador (o `command` real `zsh -lc` e o `commandActions`).
- `niveis-untrusted-sem-steer.jsonl`: a mesma recusa, sem o steer.
