---
id: SPEC-127
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 514
depende-de: []
---

# Pasta do usuário e caminhos no Windows

[Issue #514](https://github.com/mayroncachina/promptorium/issues/514)

## Objetivo

No Windows, o app não sabe onde fica a pasta do usuário e monta caminhos que só funcionam no Linux. Esta spec cria um ponto único para a pasta do usuário e para montar e comparar caminhos, e troca os usos espalhados pelo código.

**Causa:** o código lê `Platform.environment['HOME']` em 33 pontos (30 arquivos). Só `agent_trailer.dart` e `activity_log.dart` caem para `USERPROFILE`. Aberto pelo Explorer, o Windows não define `HOME` (conferido em 10/12/2026 num Windows 11: `HOME` ausente, `USERPROFILE` = `C:\Users\<nome>`). O resultado são caminhos como `/.promptorium/worktrees` (raiz do disco), `/.promptorium/run` e `/.claude`. Além disso, os caminhos são montados com `'$a/$b'` e comparados com `startsWith('$raiz/')`, o que falha quando um lado vem com `\` (`file_selector`, `Directory.current`) e o outro com `/` (saída do git).

### Exemplo

> A pessoa instala o Promptorium no Windows, abre `D:\workspace\loja` e executa a SPEC-031.
>
> Hoje: o worktree é criado em `D:\.promptorium\worktrees\loja\...` (raiz do disco da pasta atual), os hooks em `\.promptorium\run`, e o app não acha os transcripts em `C:\Users\Ana\.claude`. A tela Arquivos alterados mostra o caminho inteiro em vez de `~\...`.
>
> Depois: o worktree vai para `C:\Users\Ana\.promptorium\worktrees\loja\...`, os hooks para `C:\Users\Ana\.promptorium\run`, e o app acha os transcripts.

## Requisitos

- R1 · **Pasta do usuário única.** Uma função `userHome()` em `lib/core/fs/` devolve, nesta ordem, `HOME`, `USERPROFILE`, `HOMEDRIVE`+`HOMEPATH`. Nunca devolve `''` nem `/`: sem nenhuma, lança erro com mensagem clara. Os testes podem injetar o ambiente.
- R2 · **Trocar os usos.** Os 33 pontos que leem `HOME` passam a usar `userHome()`. A lista está em Design.
- R3 · **Montar caminhos com `package:path`.** Caminhos de arquivos locais (worktrees, run, cache, `.claude`, `.codex`, `.promptorium`) são montados com `p.join`. Caminhos que vão para o git, URLs ou chaves do banco continuam com `/`.
- R4 · **Comparar caminhos normalizados.** Toda comparação de prefixo ou igualdade entre caminhos locais usa `p.isWithin`, `p.equals` ou `p.normalize` (e, no Windows, sem diferenciar maiúsculas). Vale para `tildePath`, para "Caminho fora do worktree" e para a associação de arquivos a worktrees.
- R4a · **Editor de código.** A guarda de `worktree_files.dart:258` e `:268`, que compara com `'$realRoot/'`, passa a usar `p.isWithin` com os caminhos resolvidos. Hoje, no Windows, todo arquivo dá "Caminho fora do worktree" e a aba Código não abre, não salva, não cria, não renomeia e não apaga arquivos (`:279` a `:417`; o teste recebe `NotOpened`). O `replay_data.dart:312` já faz do jeito certo.
- R4b · **Comparações de worktree que já quebram fluxos.** Achados no teste do Windows (11/12/2026), todos pela mesma causa (`C:/...` do git contra `C:\...` do app):
  - `spec_runner.dart:1914`: a etapa 2 de uma spec não acha o worktree da etapa 1 e tenta criá-lo de novo ("o diretório do worktree já existe"). **No Windows, toda spec com mais de uma etapa trava na segunda.**
  - `orchestrator/quota_diverter.dart`: "não é a raiz de um worktree".
  - `hygiene_scan.dart:518` (`samePath`, `:332`): o worktree de uma sessão viva aparece como órfão e a Higiene oferece limpá-lo.
  - `dir_watcher.dart:38`: o observador repassa o caminho com `\` e quem chama compara com `'$dir/'`, então specs, grafo e skills não se atualizam sozinhos no Windows.
  - `spec_verifier.dart:331`: `startsWith('$root/')` faz toda evidência virar "não verificável", e a verificação de spec nunca fecha.
  - `gitleaks.dart:106`: o prefixo `'${tmp.path}/src/'` não casa com o caminho que o gitleaks devolve (`C:\…\src\…`), o caminho fica absoluto, com a pasta temporária aleatória dentro do fingerprint (`:62`), e **a dispensa de um achado nunca vale**: o achado bloqueante volta em toda rodada.
  - `repo_setup.dart:157`: `endsWith('/config.yml')` não reconhece a sobra de uma criação que falhou, e repetir a criação diz que a pasta "não está vazia".
  - Só na tela: instruções aninhadas aparecem como `sub\CLAUDE.md` (`workspace_assets.dart:241`), fontes do Codex com caminho absoluto (`codex_provider.dart:231`, `context_sources.dart:343`), e Dockerfile e Makefile sem detecção de linguagem (`code_language.dart:85`, `split('/').last`).
  - `git_root.dart:69` (`folderName` com `split('/')`): com o `repoRoot` vindo com `\`, `addWorktree` monta `…\wt/D:\…\repo-spec-…` e falha (errno 123). Acontece onde o `GitService` é criado com caminho do Dart (`repo_setup.dart:44`, `:100`, `:127`, `:167`, `worktree_files`, `bug_scope_files`).
  - Aba Código › Busca: o `rg` devolve `.\lib\a.dart` e `normalizeRelative` recusa (`code_panels.dart:568`, `:593`); nenhum resultado abre. Usar `--path-separator /`.
  - Aba Código › Problemas: `lib\a.dart:12:5` não abre e `D:\…:12:5` (eslint, tsc) some, porque a regex corta no `D:` (`code_panels.dart:43` a `:86`).
  - Handoff e Comparar levam caminhos absolutos, inclusive de fora do repositório (`@D:\ws\lib\a.dart`, `C:\Users\…\.claude\plans`), porque o teste é `startsWith('/')` (`compare_handoff.dart:163`, `session_summary.dart:78`).
  - Bug finder aceita `D:/ws/…` como caminho relativo (`bug_scan_service.dart:304`); o achado não abre nem casa com débitos.
- R5 · **Caminho da saída do git.** Caminhos que o git devolve (`rev-parse --show-toplevel`, `worktree list`, `parseWorktreeList` e `pruneDryRun` em `git_service.dart:488` e `:514`) são convertidos com `p.normalize` antes de comparar com caminhos do app.
- R6 · **Cache e dados.** No Windows, os caches que hoje usam `$XDG_CACHE_HOME` ou `~/.cache` (`prototype_thumbnails.dart`, `preview_browser.dart`) passam para `%LOCALAPPDATA%\promptorium`.
- R7 · **`~` na tela.** `tildePath` mostra `~\...` no Windows, com a barra do sistema.
- R7a · **Nomes de pasta válidos nos dois sistemas.** `projectNamePattern` (`project_service.dart:32`) passa a recusar os nomes reservados do Windows (`con`, `prn`, `aux`, `nul`, `com1`–`com9`, `lpt1`–`lpt9`, com ou sem extensão) e nomes terminados em ponto ou espaço, também no Linux, para um projeto criado num sistema abrir no outro. Testado no Windows: `nul` falha ao criar a pasta e `loja.` vira `loja` sem aviso.
- R8 · **Linux sem mudança.** No Linux todos os caminhos continuam os mesmos de hoje (sem migração de dados).

## Decisões

- D1 · **Manter `~/.promptorium` no Windows** (`%USERPROFILE%\.promptorium`), como o Claude Code faz com `~/.claude`, em vez de `%APPDATA%`: a documentação e o suporte ficam iguais nos dois sistemas.
- D2 · **Uma função só para a pasta do usuário**, sem cópias locais com `?? ''`: o erro aparece num lugar, e não como um caminho estranho na raiz do disco.

## Perguntas em aberto

- P1 · Worktrees em `%USERPROFILE%\.promptorium` ou em `%LOCALAPPDATA%\promptorium`? (recomendação: `%USERPROFILE%`, D1)
- P2 · Corrigir também caminhos longos (mais de 260 caracteres) com `\\?\`? (recomendação: fora desta spec, só avisar no ambiente)

## Fora do escopo

- Executar processos (SPEC-128) e integração com o desktop (SPEC-129).
- Migrar dados de quem já usou o `.zip` experimental com caminhos na raiz do disco. A spec só registra no CHANGELOG onde procurar.

## Design

- **Novo:** `lib/core/fs/user_home.dart` (`userHome`, `appCacheDir`) e testes com ambiente injetado (Linux e Windows).
- **Usos de `HOME` a trocar (R2):** `core/fs/project_paths.dart`, `core/git/git_service.dart` (worktrees), `core/git/git_root.dart`, `core/git/repo_setup.dart`, `core/git/agent_trailer.dart`, `core/claude/claude_cli.dart`, `core/claude/managed_hooks.dart`, `core/claude/run_extensions.dart`, `core/claude/transcript_reader.dart`, `core/codex/codex_cli.dart`, `core/codex/codex_provider.dart`, `core/dev/dev_server.dart`, `core/dev/preview_browser.dart`, `core/memory/ai_memory_wiring.dart`, `core/memory/ai_memory_cli.dart`, `core/providers/workspace_assets.dart`, `features/agents/agent_repository.dart`, `features/board/widgets/spec_canvas.dart`, `features/project/project_service.dart`, `features/project/environment_check.dart`, `features/project/custom_stack.dart`, `features/project/widgets/start_screen.dart`, `features/project/widgets/environment_panel.dart`, `features/repository/hygiene/hygiene_scan.dart`, `features/repository/activity/activity_log.dart`, `features/sessions/widgets/preview_tab.dart`, `features/settings/codex_consumption.dart`, `features/settings/ai_memory_view.dart`, `features/specs/prototype/prototype_thumbnails.dart`, `ui/shell/workspace_picker.dart`.
- **Comparações (R4, R5):** `tildePath` em `project_paths.dart`, `git_root.dart` (o teste `git_root_test` corta a pasta procurando `/`), `ai_memory_wiring.dart` (`/cfg/codex\config.toml`), e o guarda de "Caminho fora do worktree".

## Telas

Sem canvas: nenhuma tela muda. O PR leva prints do app no Windows mostrando o worktree criado em `%USERPROFILE%\.promptorium`.

## Tarefas

- T1 · **`userHome()` e cache** (R1, R6). Verificar: testes unitários com ambiente de Linux e de Windows.
- T2 · **Trocar os 33 usos** (R2, R3, R7). Verificar: `grep "environment\['HOME'\]" lib` só acha `user_home.dart`; testes existentes passam no Linux.
- T3 · **Comparações normalizadas** (R4, R5). Verificar: `git_root_test`, `ai_memory_wiring_test` e os testes de worktree passam no Windows.
- T4 · **Ponta a ponta no Windows**: abrir um repo em `D:\`, executar uma spec e conferir onde o worktree, os hooks e o banco foram criados. Verificar: prints e relatório.

## Critérios de aceite

- [ ] Com o app aberto pelo Explorer (sem `HOME`), o worktree é criado em `%USERPROFILE%\.promptorium\worktrees`.
- [ ] No Windows, uma spec de várias etapas reaproveita o worktree da etapa anterior.
- [ ] A Higiene nunca lista o worktree de uma sessão viva como órfão.
- [ ] Specs, grafo e skills se atualizam sozinhos no Windows ao mudar arquivos.
- [ ] A verificação de spec fecha no Windows.
- [ ] No Windows, dispensar um achado do gitleaks vale nas rodadas seguintes.
- [ ] O editor de código abre e salva arquivos do worktree no Windows.
- [ ] Nenhuma pasta `.promptorium` aparece na raiz de `C:\` ou `D:\`.
- [ ] O app acha os transcripts em `%USERPROFILE%\.claude`.
- [ ] `~\...` aparece nas telas que encurtam caminhos.
- [ ] No Linux, worktrees, hooks e caches continuam nos mesmos lugares.
- [ ] Os testes de caminhos (`git_root_test`, `ai_memory_wiring_test`, worktrees) passam no Windows.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- R1, ordem: no Windows, `USERPROFILE`, depois `HOMEDRIVE`+`HOMEPATH`, depois `HOME`; no Linux, `HOME`. O Claude Code usa `os.homedir()` (= `USERPROFILE`); um `HOME` customizado faria o app procurar o `.claude` em outro lugar. `userHome` aceita o `env` injetado (`transcript_reader`, `preview_browser`, `prototype_thumbnails`, `ai_memory_*` já recebem um).
- R5, forma canônica: no Windows, `p.normalize` e letra do drive em maiúscula, comparando sempre com `p.equals`/`p.isWithin`. O banco guarda `ws.path` como o git devolve (`C:/…`); se `resolveGitRoot` passar a normalizar, linhas antigas só casam com `p.equals` (ou migração).
- R7a: `con.txt` é criado sem erro no Windows 11; só `nul` falha (errno 161) e `loja.` vira `loja` [R]. A recusa é regra do app. "Terminado em espaço" sai (o padrão já recusa espaço).
- Linhas: `spec_runner:1915`; `git_root:72-75` (`split` em `:73`); `git_service:489`; `session_summary:79`; `quota_diverter:147-157` (`real()` em `:150`); `samePath` em `hygiene_scan:332`/`_norm` `:334`, usados em `:511`, `:515`, `:518`; o observador repassa em `dir_watcher:39-43` e quem compara é `workspace_watcher.dart:92`, `:95-117`, `:141`; `gitleaks:107`.
- O caso `/cfg/codex\config.toml` é do teste (`ai_memory_wiring.dart:331-333`) e vai para a SPEC-130 R3a.
- `p.windows.isAbsolute('/x')` é **true**, e `Directory('/x').isAbsolute` é false [R]: validar com `p.rootPrefix` de drive ou UNC.

**Maior causa de falha no log** [R]: sem `HOME`, `project_paths.dart:6-8` monta `'//workspace'` e `existsSync` **lança** `FileSystemException errno=161`, derrubando a tela Projeto e a Começar.

**Faltando**
- Comparações de caminho fora da lista: `hygiene_scan:346-351` (outro `tildePath`); `ai_memory_wiring:161` (regex só aceita `(?:/|~/)`) e `:305-307`; `agent_editor:197,200`, `mcp_screen:1180`, `ai_memory_view:100` (til); **`project_service:225`** (`startsWith('${git.worktreesBase}/')`: "Apagar projeto" nunca apaga a sobra do worktree); **`review_service:3652-3668`** (`norm()` POSIX na guarda do merge); `graph_watcher:54`, `prototype_service:850`, `code_screen:207`, `session_manager:2364-2366`, `replay_step:550`, `timeline:1067`, `timeline_view:936`, `tool_expanded_view:274`, `skills_screen:257`, `bug_scan_service:111`, `bug_scope_files:52`.
- Validação: `normalizeRelative` (`worktree_files:217-239`) aceita `C:/x` como relativo; `git_root:45-48` usa `Directory.isAbsolute` e mostra `/home/voce/projeto`; `expandHome` (`:27-33`) não trata `~\`.
- R9 · **CRLF nos leitores do app**: frontmatter, specs, `SKILL.md` e `config.yml` aceitam `\r\n` (no Windows os repositórios ficam CRLF no disco). Evidência: `skill_catalog_test` espera `'---\n'` e recebe `'---\r\n'`. A escrita mantém o fim de linha (SPEC-135 R7).
- Casos de borda nos testes: acento e espaço, UNC `\\srv\share\repo`, raiz `D:\`, OneDrive, drive com caixa diferente.
- MAX_PATH: `LongPathsEnabled=0` neste PC [R]; decisão única com a SPEC-132 R6 e a SPEC-135 R1.

**Critérios de aceite testáveis**
- `userHome(env, isWindows)`: `{USERPROFILE:'C:\Users\Ana'}` → `C:\Users\Ana`; `{HOME:'/home/ana'}` no Linux → `/home/ana`; `{}` → erro; nunca `''` nem `/`.
- Teste parametrizado com `p.windows`/`p.posix`: `('C:/r','C:\r\lib\a')` dentro; `('c:\R','C:/r/')` iguais; `('/r','/r2/a')` fora.
- `flutter test` no Windows sem `HOME`: nenhum `Exists failed, path='//workspace'`.
- No Linux, os caminhos de worktrees, run e cache ficam byte a byte iguais.

**Testes do Windows que devem passar**: `HOME`: `project_screen_test` 25, `start_screen_test` 9, `project_instructions_tab_test` 4, `section_transition_test` 4, `app_shell_test` 2, `preferences_test` 2. Comparação de caminho: worktree "já existe" 9 (`step_decision` 3, `spec_runner` 2, `spec_runner_codex` 1, `escalation` 1, `spec_runner_orchestrator` 1, `codex_session` 1); editor `worktree_files_test` 3, `code_model_test` 4, `code_screen_test` 1; `git_root_test` 1, `releases_tab_test` 1, `git_service_test` 1; Higiene `hygiene_scan_test` 4, `hygiene_cleaner_test` 3, `hygiene_tab_test` 2; `graph_tab_test` 1, `spec_discovery_test` 2, `DirWatcher` 1, `spec_verifier_test` 1; `workspace_assets_test` 3, `instructions_files_test` 3, `unify_service_test` 1, `agent_repository_test` 1, `project_service_test` 1, `skill_catalog_test` 3, `app_mcp_config_test` 1; e boa parte dos 35 "condição não atingida".
