---
id: SPEC-138
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 525
depende-de: [SPEC-127, SPEC-128]
---

# MCP e skills no Windows

[Issue #525](https://github.com/mayroncachina/promptorium/issues/525)

## Objetivo

No Windows, o servidor MCP do próprio app fica desligado sem aviso, servidores MCP adicionados pelo app chegam quebrados, e o catálogo de skills mostra nomes errados, baixa scripts que não rodam e pode travar esperando login. Esta spec corrige os três, com o mesmo código nos dois sistemas.

**Causa e evidência** (teste no Windows 11, 11/12/2026):

- **MCP do app desligado.** `app_mcp_config.dart:45` roda `chmod 600` sem guarda. No Windows lança `ProcessException`, que é engolida, e a sessão sobe sem `--mcp-config`. Log: "servidor MCP: execução sem o servidor — ProcessException … chmod 600". O app perde as ferramentas próprias em toda sessão.
- **Barra invertida como escape.** `splitCommandLine` (`mcp_cli.dart:330`) trata `\` como escape fora de aspas, então `C:\Users\me\srv.exe` vira `C:Usersmesrv.exe`.
- **`npx`, `npm`, `pnpm` são `.cmd`.** O Claude Code exige `cmd /c` para eles no Windows (o próprio `claude mcp list` avisa). `buildMcpAddArgs` (`mcp_cli.dart:271`), o add do Codex (`codex_mcp_cli.dart`) e "Copiar para o Codex" (`copy_to_codex.dart`) não acrescentam.
- **Skills.** `skill_catalog.dart:272` usa `split('/').last` e o nome vira `skills\revisar`, com `.github` aparecendo na lista. O `git clone` (`:216`) herda o `core.autocrlf=true` e os `.sh` das skills ficam CRLF (`$'\r': command not found`). O sync usa `GIT_TERMINAL_PROMPT=0` (`:155`), mas o Git Credential Manager do Windows abre uma janela de login e o sync espera para sempre.

## Requisitos

- R1 · **MCP do app ligado.** Sem `chmod` no Windows (a pasta do usuário já é privada); a permissão do arquivo vem da camada de plataforma (SPEC-128 R8). Se gravar a configuração falhar em qualquer sistema, o rodapé da sessão mostra "MCP do Promptorium desligado nesta sessão" com o motivo, em vez de seguir em silêncio.
- R2 · **Dividir comandos sem comer barras.** Fora de aspas, `\` só escapa aspas, espaço ou outra `\`. Caminhos como `C:\Users\me\srv.exe` passam intactos. No Linux, o comportamento com `\ ` (espaço escapado) continua.
- R3 · **`cmd /c` só no Windows.** Um helper acrescenta `cmd /c` quando o comando resolve para `.cmd`/`.bat` (npx, npm, pnpm, yarn), no add do Claude, no add do Codex e no "Copiar para o Codex". A tela mostra o comando como a pessoa digitou; a prévia "Comando que será executado" mostra o `cmd /c`.
- R4 · **Nomes de skills.** O catálogo usa `p.basename` e `p.split` para nome e pasta; `.github` e pastas ocultas ficam fora.
- R5 · **Clone sem CRLF.** O clone e o sync do catálogo passam `-c core.autocrlf=false`, para os scripts das skills rodarem.
- R6 · **Sync que não trava.** O sync roda com `GCM_INTERACTIVE=never` e `GIT_TERMINAL_PROMPT=0`, e com o tempo limite da SPEC-128. Se pedir login, o app diz que o repositório precisa de credencial.

- R7 · **Ligar skill ao Codex sem junction.** `workspace_assets.dart:757` cria `.agents/skills/<nome>` com `Link.create('../../.claude/skills/<nome>')`. No Windows o Dart cria uma *junction*, que sempre guarda o caminho absoluto (testado: o alvo virou `C:\Users\…`). O Git for Windows, sem symlinks, vê uma pasta comum e faz commit da cópia inteira, que deixa de acompanhar `.claude/skills` para quem usa Linux. No Windows, o app grava o link relativo direto no índice do git (`git update-index --cacheinfo 120000,…`) e uma cópia marcada como gerada no disco; no Linux continua o symlink relativo.

## Decisões

- D1 · **`cmd /c` invisível na lista**, visível na prévia: a pessoa reconhece o servidor pelo que digitou, e a prévia mostra o que roda de fato.

## Perguntas em aberto

- P1 · Corrigir servidores já gravados sem `cmd /c` (detectar e oferecer "Corrigir")? (recomendação: sim, um botão na lista de servidores no Windows)

## Fora do escopo

- Servidores MCP remotos (HTTP/SSE), que não dependem disso.

## Design

- **MCP:** `lib/core/mcp/app_mcp_config.dart`, `lib/features/mcp/mcp_cli.dart` (`splitCommandLine`, `buildMcpAddArgs`), `codex_mcp_cli.dart`, `copy_to_codex.dart` e `widgets/add_server_dialog.dart` (prévia).
- **Skills:** `lib/features/skills/skill_catalog.dart`.

## Telas

Mock em `docs/mockups/spec-138/` (HTML em `mock.html`):

![MCP no Windows: hoje e depois](../mockups/spec-138/1-mcp-windows.png)

## Tarefas

- T1 · **MCP do app** (R1). Verificar: no Windows, uma sessão mostra o servidor do Promptorium conectado; com falha forçada, o rodapé avisa.
- T2 · **Comandos MCP** (R2, R3). Verificar: testes de `splitCommandLine` com caminhos Windows e Linux; no Windows, adicionar `npx -y …` sobe o servidor.
- T3 · **Skills** (R4–R6). Verificar: testes do catálogo com caminhos Windows; script `.sh` de skill roda; sync de repo privado sem credencial termina com erro claro.

## Critérios de aceite

- [ ] No Windows, o servidor MCP do Promptorium sobe em toda sessão.
- [ ] Caminhos com `\` chegam intactos ao `claude mcp add`.
- [ ] Servidores com `npx` sobem no Windows, no Claude Code e no Codex.
- [ ] O catálogo mostra os nomes certos das skills, sem `.github`.
- [ ] O sync de skills nunca fica esperando login.
- [ ] Ligar uma skill ao Codex no Windows não grava no repositório um caminho absoluto nem uma cópia que se desatualiza.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções e faltas**
- Linhas: `buildMcpAddArgs` em `mcp_cli:222`, `splitCommandLine` em `:312`. Dentro de aspas, `\` também escapa: `"C:\Program Files\x"` perde as barras. Testar com caminho do Windows.
- Clone de skills: `git clone --config core.autocrlf=false` (com `-c` a opção some depois do `reset`). CRLF nos scripts é inofensivo no Git Bash.
- R7, link de skills: symlink pede Modo de Desenvolvedor; sem ele usar junção (`mklink /J`). Cobrir os dois casos em `linkedSkillDir` (`:764-775`).
- `app_mcp_config:44` deixa um arquivo vazio se a escrita falhar: escrever num temporário e renomear.
- Codex: `codex_mcp_cli:313` (add) passa pela mesma regra.
- `copy_to_codex:160-162`: não duplicar `cmd /c` se o comando já começa com ele.

**Critérios de aceite testáveis**
- Adicionar MCP com comando `"C:\Program Files\nodejs\npx.cmd" -y pacote`: o `settings.json` guarda o caminho intacto e o servidor sobe.
- Skill ligada sem Modo de Desenvolvedor: funciona via junção.
