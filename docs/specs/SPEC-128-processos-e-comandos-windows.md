---
id: SPEC-128
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 515
depende-de: [SPEC-127]
---

# Processos e comandos no Windows

[Issue #515](https://github.com/mayroncachina/promptorium/issues/515)

## Objetivo

No Windows, o app chama comandos que só existem no Linux e não acha CLIs instalados via npm. Por isso timeouts, gates, testes do projeto, hooks e limpeza de processos falham, quase sempre sem mostrar erro. Esta spec cria uma camada de plataforma para iniciar, achar e encerrar processos e troca as chamadas diretas por ela.

**Causa:** o código chama direto `setsid`, `kill -TERM -<pid>`, `bash -c`, `sh -c`, `which`, `env`, `du`, `chmod` e lê `/proc/<pid>/...`. Os CLIs são iniciados com `Process.start('claude', ...)` sem `runInShell`, o que no Windows só acha `.exe`: instalações via npm criam `claude.cmd` e `codex.cmd`. Os hooks dependem de `python3`, que no Windows costuma ser só o atalho da Microsoft Store (conferido em 10/12/2026). Num Windows 11, o `flutter test` teve 392 falhas, ~55 delas `ProcessException` de `chmod`, `sh` e `which`.

### Exemplo

> A pessoa instalou o Codex com `npm i -g @openai/codex` no Windows e roda uma spec com gate de testes `flutter test`.
>
> Hoje: o app diz "Codex não encontrado"; o gate não roda porque `bash` não está no PATH; e, se o teste trava, o timeout não encerra os filhos.
>
> Depois: o app acha `codex.cmd` em `%APPDATA%\npm`, o gate roda no shell do Windows e, no timeout, `taskkill /T /F` encerra a árvore inteira.

## Requisitos

### Achar e iniciar

- R1 · **Achar executáveis.** Uma função `findExecutable(nome)` usa `which` no Linux e `where` no Windows, e aceita `.exe`, `.cmd` e `.bat` (ordem do `PATHEXT`). Substitui as chamadas a `which` em `gh_cli.dart`, `review_host.dart`, `worktree_launcher.dart`, `prototype_thumbnails.dart`, `clipboard_image.dart` e `installer.dart`.
- R2 · **Candidatos dos CLIs.** No Windows, `claude` e `codex` procuram também em `%USERPROFILE%\.local\bin\*.exe`, `%LOCALAPPDATA%\Microsoft\WinGet\Links\*.exe` e `%APPDATA%\npm\*.cmd` (`claude_cli.dart`, `codex_cli.dart`).
- R3 · **Iniciar `.cmd`.** Quando o executável resolvido é `.cmd` ou `.bat`, o processo é iniciado pelo `cmd.exe /d /s /c` com os argumentos escapados (ou `runInShell: true`), em todos os pontos que iniciam CLIs (`claude_process.dart`, `codex_provider.dart`, `codex_probe.dart`, `codex_quota.dart`, `codex_thread_ops.dart`, `mcp_cli.dart`, `codex_mcp_cli.dart`, `acp_provider.dart`, `workspace_assets.dart`).

### Shell

- R3a · **Limite do `cmd`.** Pelo `cmd.exe`, a linha de comando tem limite de 8.191 caracteres; argumentos longos para os CLIs vão por arquivo ou stdin (SPEC-137).
- R4 · **Comandos do usuário.** Gates, testes, scripts de preparo do worktree e o dev server rodam num shell da plataforma: `bash -c` no Linux; no Windows, Git Bash se existir (`<git>\bin\bash.exe`, achado a partir de `git --exec-path` ou da pasta do `git.exe`), senão `cmd.exe /d /s /c`. **Nunca o `bash` do PATH**: com o WSL instalado, `bash` resolve para `C:\Windows\System32\bash.exe` e o comando roda dentro do Linux do WSL, com outros caminhos e outro git. **Confirmado em 11/12:** o gate rodou `testes:` e `lint:` dentro do WSL (`/usr/bin/git`, cwd `/mnt/d/…`) e passou verde no ambiente errado. O `CreateProcess` acha `System32\bash.exe` antes do PATH, mesmo com o Git Bash instalado; num PC sem WSL, não há `bash` nenhum. O shell escolhido aparece no log da etapa (`shell_runner.dart`, `review_service.dart`, `dev_server.dart`).
- R4a · **Aspas nos caminhos.** Caminhos montados dentro de comandos de shell vão sempre entre aspas e com `/`. Hoje os prints de antes/depois do Vibe (`vibe_service.dart:349` e `:366`) põem `{saida}` sem aspas: no Windows vira `C:UsersMayron…/antes.png: No such file`, e no Linux quebra com espaço no caminho.
- R5 · **Variáveis de ambiente.** As variáveis passadas a scripts (porta do dev server, `GIT_INDEX_FILE`) vão pelo parâmetro `environment` do `Process`, nunca por `env VAR=... cmd` (`git_service.dart:307`). Hoje isso derruba os pontos de restauração no Windows: só o primeiro é gravado ("git não encontrado (git read-tree HEAD)") e "Desfazer turno" e "Voltar a antes deste turno" não funcionam.

### Encerrar

- R6 · **Árvore de processos.** Uma função `killTree(pid, {force})`: no Linux, o `kill` no grupo (como hoje, com `setsid`); no Windows, `taskkill /PID <pid> /T` e, com `force`, `/F`. Substitui `setsid` e `kill` em `process_runner.dart`, `shell_runner.dart`, `codex_provider.dart`, `codex_rpc.dart`, `dev_server.dart` e `orphans.dart`.
- R7 · **Processos órfãos e dev server.** No Windows, a linha de comando e a pasta de um pid vêm de `wmic`/PowerShell (`Get-CimInstance Win32_Process`) em vez de `/proc`. Se não der para ler, o órfão não é encerrado (nunca mata por engano).

### Arquivos e hooks

- R7a · **Pasta gravável sem `test -w`.** A checagem da pasta em "Criar projeto novo" roda `test -w` (`environment_check.dart:511`), que não existe no Windows: o painel sempre diz "Sem permissão de escrita" e bloqueia a criação. Passa a criar e apagar um arquivo de teste (como o `_writable` do atualizador), nos dois sistemas.
- R8 · **Sem `chmod` e `du` no Windows.** `chmod` só roda fora do Windows (`app_mcp_config.dart`, `worktree_files.dart`; o `agent_trailer.dart` já faz isso). O tamanho de pastas na higiene do repo é somado em Dart no Windows (`hygiene_scan.dart`).
- R9 · **Python dos hooks.** Os hooks procuram `python3`, `python` e `py -3`, nesta ordem, e só aceitam um que responda `--version` com Python 3 (descarta o atalho da Store). A mensagem "sem python3" passa a "Python 3 não encontrado" (`managed_hooks.dart`, `codex_hooks.dart` e telas).
- R9a · **Hook que não roda não pode liberar em silêncio.** Ver a correção na conferência abaixo: hoje o app já não registra os hooks sem `python3` (o Vigia fica desligado, com aviso); o risco é depois da R9, se o comando do hook continuar fixo em `python3`.
- R10 · **Hooks de commit.** Os scripts `#!/bin/sh` do repasse (`agent_trailer.dart`) rodam pelo `sh` do Git for Windows, que o git já usa para hooks. A spec só confere isso no Windows e documenta.

## Decisões

- D1 · **Uma camada `lib/core/process/platform_process.dart`**, em vez de `if (Platform.isWindows)` espalhado: os testes podem fingir a plataforma.
- D2 · **Git Bash antes do `cmd`** para comandos do usuário: os gates e scripts das specs foram escritos em sintaxe de shell, e quem usa git no Windows quase sempre tem o Git Bash. O PowerShell 5.1, padrão do Windows, nem aceita `&&` (o próprio `config.yml` do Promptorium usa `flutter analyze && flutter test`), por isso ele não é o padrão.
- D3 · **Na dúvida, não mata.** Sem conseguir ler a linha de comando de um pid, o órfão fica vivo.

## Perguntas em aberto

- P1 · Sem Git Bash, usar `cmd` ou PowerShell para os comandos do usuário? (recomendação: `cmd`, que aceita `&&` e não depende de política de execução)
- P2 · Mostrar no Ambiente do projeto qual shell será usado? (recomendação: sim, uma linha "Shell dos comandos")

## Fora do escopo

- Pasta do usuário e caminhos (SPEC-127).
- Terminal interativo, abrir links e notificações (SPEC-129).
- Suporte a WSL.

## Design

- **Novo:** `lib/core/process/platform_process.dart` com `findExecutable`, `startCli`, `platformShell`, `killTree` e `readProcessInfo`, cada um com implementação Linux e Windows e testes com plataforma injetada.
- **Pontos a trocar:** listados em R1–R9.
- **Ambiente do projeto:** `environment_check.dart` mostra o Python e o shell encontrados.

## Telas

Sem canvas. Muda só o texto do aviso de Python (R9) e, se P2 for aceita, uma linha no painel Ambiente.

## Tarefas

- T1 · **Camada de plataforma** (R1, R3, R6, R7). Verificar: testes unitários com plataforma Linux e Windows fingida.
- T2 · **CLIs** (R2, R3). Verificar: no Windows, o app acha `claude` instalado pelo winget e `codex` instalado pelo npm.
- T3 · **Shell e variáveis** (R4, R5). Verificar: `shell_runner`, `worktree_setup_test` (`porta=4002`) e testes do review passam no Windows.
- T4 · **Arquivos e hooks** (R8–R10). Verificar: hooks ligados com `python` do Windows; commit de agente recebe o trailer.
- T5 · **Ponta a ponta no Windows**: uma spec com gate de testes que trava, para conferir o timeout e o encerramento da árvore. Verificar: relatório.

## Critérios de aceite

- [ ] O app acha `claude` (winget ou instalador nativo) e `codex` (npm) no Windows e inicia sessões com os dois.
- [ ] Gates e scripts de preparo rodam no Windows, com o shell usado no log.
- [ ] No timeout, a árvore de processos é encerrada e nenhum filho fica vivo.
- [ ] Nenhum `ProcessException` de `chmod`, `which`, `setsid`, `kill`, `env`, `du` ou `sh` no `flutter test` do Windows.
- [ ] Com Python instalado como `python` ou `py`, os hooks ficam ligados.
- [ ] "Desfazer turno" funciona no Windows (um ponto de restauração por turno).
- [ ] Sem Python válido, os hooks não são registrados e o app avisa; nenhum hook quebrado libera um commit com segredo.
- [ ] Com o WSL instalado, os gates rodam no Git Bash (ou `cmd`), nunca no WSL.
- [ ] "Criar projeto novo" aceita uma pasta gravável no Windows.
- [ ] No Linux, o comportamento não muda.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- R9a estava exagerado [L]: `pythonAvailable()` já exige saída 0 (`managed_hooks:1078-1085`) e `session_manager:2173` não registra os hooks quando falha. Hoje, no Windows, o efeito é **o Vigia de segredos e os bloqueios ficarem desligados** (com aviso), não um commit liberado. Os 9009 são de 16 testes (`managed_hooks_secrets_test` 10, `secret_parity_test` 6). O risco real vem depois da R9: `commandOf` (`:994`) usa `python` com padrão `'python3'` (`:898`), e o provider (`:1090-1093`) não passa o interpretador achado. **Novo texto:** o comando do hook usa o caminho absoluto do interpretador aprovado na R9, nunca `python3` fixo.
- R3 [R]: um `.cmd` com caminho absoluto **inicia direto** pelo `Process.run`, mas os argumentos passam pelas regras do `cmd`: `50%OS%` vira `50MINGW64_NT-…`, `l1\nl2` vira `l1`, `x^y` vira `xy`. Quebra o `--append-system-prompt` multilinha e o `-c project_doc_fallback_filenames=["CLAUDE.md"]` do Codex. **Novo texto:** para `.cmd`/`.bat` de npm, resolver o shim para `node <arquivo .js>` e iniciar o `node` direto; se não der, recusar argumentos com quebra de linha, `%`, `^` ou `"` e mandá-los por arquivo ou stdin (SPEC-137). Nunca `runInShell`.
- R1: a saída do `where` vem em cp850 [R]. Fazer `findExecutable` em Dart (PATH × PATHEXT, sem processo), testável com plataforma fingida.
- R4, achar o Git Bash: a raiz é o `git --exec-path` (ex.: `C:/Program Files/Git/ucrt64/libexec/git-core`) até `\(mingw64|ucrt64|clangarm64)\`, ou o pai de `cmd` em `…\Git\cmd\git.exe`; o bash é `<raiz>\bin\bash.exe`. Pelo Git Bash, `environment:{PROMPTORIUM_PORT:4002}` chega (`porta=4002`); pelo `bash` do PATH (WSL), não chega (`porta=`) [R].
- R5: `ProcessRunner` (`process_runner:13-16`) não tem `environment`. Escolher: o typedef ganha o parâmetro (e os fakes mudam) ou o `GitService` ganha um runner próprio.
- R7: `wmic` não existe no Windows 11 [R]; usar `Get-CimInstance Win32_Process` (~360 ms por chamada). Ele dá `CommandLine`, mas **não** a pasta nem o ambiente: `ProcInfo.cwd`/`environ` (`dev_server:105-110`, `:124-135`) ficam sem equivalente e `pgrp` (`:113-121`) não se aplica. `isSessionProcess`/`isCodexAppServer` (`orphans:22-32`) esperam a linha terminar em `claude` ou `/codex`; no Windows é `"C:\…\claude.exe" …` ou `node …\codex.js`.

**Faltando**
- **`dev_server.dart:452-456`: `setsid sh -c` sem alternativa — no Windows o dev server nunca inicia.**
- `dev_server:169`: `ss -ltnpH` para achar o dono da porta (Windows: `Get-NetTCPConnection` ou `netstat -ano`).
- `review_service:2216`: `bash -lc` em `runSpecTests` (cai no WSL).
- `codex_provider:174-175` testa `/usr/bin/setsid`; `ai_memory_cli:86` usa `PATH.split(':')`, o bit de execução (`:96`) e o nome sem `.exe` (`:90`).
- `app_mcp_config:45`: pular o `chmod` no Windows (dono único desta correção: SPEC-138 R1) e documentar que o token fica protegido pela ACL do perfil.

**Critérios de aceite testáveis**
- `platformShell(isWindows:true, gitExecPath:'C:/Program Files/Git/ucrt64/libexec/git-core')` → `C:\Program Files\Git\bin\bash.exe`; sem Git → `cmd.exe /d /s /c`; nunca `bash` nem `System32\bash.exe`.
- `runShell('echo "porta=$PROMPTORIUM_PORT"', environment:{…4002})` → `porta=4002`, e `uname` não contém "microsoft".
- Gate com `sleep 600 &` e um filho: depois do timeout, o filho não existe (`Get-Process -Id` / `kill -0`).
- Só com o atalho da Store: `pythonAvailable=false` e nenhum hook registrado; com `py -3`, o `command` no `settings.json` começa pelo caminho absoluto do `python.exe`.
- `.cmd`: argumento com `%OS%` e quebra de linha chega intacto ou é recusado com mensagem.

**Testes do Windows que devem passar**: `git_snapshot_test` 4, `restore_service_test` 13, `restore_retention_test` 5, `worktree_setup_test` 1, `step_gate_test` 6 (com a 130 R3a), `vibe_guard_test` 1, fork 1, `environment_check_test` "Pasta" 1, `app_mcp_config_test` 6, `app_mcp_server_test` 1, `process_runner_test` R16 1, `ai_memory_cli_test` 9 (com a 130).
