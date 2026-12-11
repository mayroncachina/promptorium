---
id: SPEC-129
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 516
depende-de: [SPEC-128]
---

# Integração com o desktop do Windows

[Issue #516](https://github.com/mayroncachina/promptorium/issues/516)

## Objetivo

No Windows, os pontos em que o app conversa com o sistema não funcionam: abrir links e pastas, o terminal do worktree, o terminal externo, colar imagem, notificações e a bandeja. Esta spec faz cada um usar o recurso do Windows e acerta o identificador do app.

**Causa:** abrir URL e pasta usa `xdg-open` em 18 arquivos. O terminal do worktree usa `$SHELL` ou `/bin/bash` (`worktree_terminal.dart:12`). O terminal externo procura `gnome-terminal` e afins (`worktree_launcher.dart`). Colar imagem usa `xclip`/`wl-paste` (`clipboard_image.dart`). As notificações usam D-Bus e só ligam com `Platform.isLinux` (`app_notifier.dart:147`), e a bandeja também (`main.dart:91`), embora o `tray_manager` funcione no Windows. O banco fica em `%APPDATA%\com.example\promptorium` porque a pasta `windows/` é gerada pelo `flutter create` com o identificador padrão (conferido em 10/12/2026).

### Exemplo

> No Windows, a pessoa clica em "Abrir PR no GitHub", abre o terminal do worktree e cola um print no Prompt.
>
> Hoje: nada acontece no clique, o terminal não abre e o print não é colado.
>
> Depois: o navegador abre o PR, o terminal abre com PowerShell na pasta do worktree e o print entra como anexo.

## Requisitos

- R1 · **Abrir links e pastas.** Uma função `openExternal(alvo)`: `xdg-open` no Linux; no Windows, `explorer.exe` para pastas e `rundll32 url.dll,FileProtocolHandler` (ou `cmd /c start ""`) para URLs e arquivos. Substitui os 18 usos de `xdg-open`, inclusive as checagens `used == 'xdg-open'` em `review_screen.dart` e `step_decision_compile.dart`.
- R2 · **Terminal do worktree.** No Windows, o shell padrão é `pwsh.exe` se existir, senão `powershell.exe`, senão `cmd.exe` (`worktree_terminal.dart`). O PTY usa ConPTY (`flutter_pty`).
- R3 · **Terminal externo.** "Abrir no terminal" usa Windows Terminal (`wt.exe -d <pasta>`) se existir, senão `powershell.exe` numa janela nova (`worktree_launcher.dart`).
- R4 · **Colar imagem.** No Windows, a imagem da área de transferência é lida pelo PowerShell (`Get-Clipboard -Format Image`) ou por API nativa, salva como PNG temporário (`clipboard_image.dart`).
- R5 · **Notificações.** No Windows, as notificações do app usam notificações do sistema (toast) por um pacote com suporte a Windows ou por PowerShell, com o mesmo texto e o mesmo clique (abrir a sessão) do Linux (`desktop_notifications.dart`, `app_notifier.dart`, `agent_alerts.dart`).
- R6 · **Bandeja.** O ícone da bandeja e o radar (SPEC-020, SPEC-041) ligam também no Windows, com ícone `.ico` (`main.dart`, `tray_service.dart`).
- R7 · **Identificador e pasta `windows/`.** Hoje a janela e a barra de tarefas mostram o ícone do Flutter e o `.exe` diz `CompanyName "com.example"`. A pasta `windows/` passa a ser versionada, com nome da empresa, produto, ícone e versão do Promptorium no `Runner.rc`. O banco vai para `%APPDATA%\promptorium` (ou o identificador escolhido), e o CI (`build-windows`) deixa de rodar o `flutter create`.

- R8 · **Pacote completo.** `promptorium.exe` e os plugins (`window_manager`, `file_selector`, `desktop_drop`, `screen_retriever`, `flutter_pty`) dependem de `MSVCP140.dll`, `VCRUNTIME140.dll` e `VCRUNTIME140_1.dll` (`dumpbin /dependents`, 11/12). O `build-windows` (`action.yml:56`) só compacta a pasta Release, sem elas: num Windows sem o Visual C++ Redistributable, o app nem abre. O CI copia as três DLLs de `Microsoft.VC143.CRT` para o `.zip`.
- R9 · **Pasta de dados explícita.** A pasta do banco vem do `path_provider` e depende do `CompanyName` (`app_database.dart:1897`): corrigir o `com.example` (R7) mudaria a pasta sem aviso e pareceria perda de dados. No Windows, a pasta passa a ser explícita (`%APPDATA%\promptorium`), com migração única da pasta antiga na abertura (resolve a P2).

## Decisões

- D1 · **`rundll32 url.dll,FileProtocolHandler` para URLs**: não passa pelo `cmd`, então `&` na URL não quebra.
- D2 · **Versionar `windows/`** em vez de gerar no CI: o nome, o ícone e o identificador ficam estáveis entre versões.

## Perguntas em aberto

- P1 · Identificador do app no Windows (`CompanyName` e pasta de dados)? (recomendação: empresa "Promptorium", pasta `%APPDATA%\promptorium`)
- P2 · Mover o banco de quem já usou o `.zip` experimental de `com.example\promptorium`? (recomendação: sim, uma vez, na abertura)
- P3 · Notificações por pacote nativo ou por PowerShell? (recomendação: pacote, se houver um mantido; PowerShell como reserva)

## Fora do escopo

- Instalador `.msix` ou `.exe` e atualização automática no Windows (o `.zip` continua).
- Processos e shell dos comandos (SPEC-128).

## Design

- **Novo:** `lib/core/system/open_external.dart` (R1) e a parte Windows de `clipboard_image.dart` e `desktop_notifications.dart`.
- **Arquivos com `xdg-open`:** `core/dev/preview_browser.dart`, `core/update/installer.dart`, `core/system/worktree_launcher.dart`, `features/board/widgets/step_decision_compile.dart`, `features/issues/widgets/issue_badge.dart`, `features/issues/widgets/issue_import_dialog.dart`, `features/issues/widgets/new_spec_issue_option.dart`, `features/mcp/codex_mcp_state.dart`, `features/project/widgets/environment_panel.dart`, `features/repository/releases/releases_tab.dart`, `features/review/review_screen.dart`, `features/review/review_service.dart`, `features/sessions/sessions_screen.dart`, `features/sessions/widgets/dev_server_control.dart`, `features/sessions/widgets/point_button.dart`, `features/settings/ai_memory_view.dart`, `features/settings/providers_view.dart`, `features/specs/prototype/prototype_view.dart`.
- **Pasta `windows/`:** `windows/runner/Runner.rc`, `windows/runner/resources/app_icon.ico` e `.github/actions/build-windows/action.yml`.

## Telas

Sem canvas: as telas não mudam. O PR leva prints no Windows da notificação, da bandeja e do terminal do worktree.

## Tarefas

- T1 · **Abrir links e pastas** (R1). Verificar: testes de `openExternal` com plataforma fingida; clique em PR e pasta no Windows.
- T2 · **Terminais** (R2, R3). Verificar: terminal do worktree abre com PowerShell na pasta certa.
- T3 · **Área de transferência, notificações e bandeja** (R4–R6). Verificar: prints no Windows.
- T4 · **Pasta `windows/` e identificador** (R7). Verificar: build do CI sem `flutter create`; banco na pasta nova.

## Critérios de aceite

- [ ] Links, PRs, issues e pastas abrem no Windows a partir de todas as telas que hoje usam `xdg-open`.
- [ ] O terminal do worktree abre com PowerShell (ou `cmd`) na pasta do worktree.
- [ ] Colar um print no Prompt funciona no Windows.
- [ ] Notificação de "precisa de você" aparece no Windows e abre a sessão ao clicar.
- [ ] O ícone da bandeja aparece no Windows com o radar.
- [ ] O banco não fica mais em `com.example`, e o CI compila sem gerar `windows/`.
- [ ] O `.zip` abre num Windows limpo, sem o Visual C++ Redistributable.
- [ ] Depois de trocar o identificador, os dados da versão anterior aparecem.
- [ ] No Linux, nada muda.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- Tamanho: são 16 chamadas de `xdg-open` em 15 arquivos, mais 3 checagens `used == 'xdg-open'` que decidem a mensagem de erro; todas passam pela função única da R1.
- R4, print/imagem da área de transferência: usar `powershell.exe` (5.1, vem no Windows). O `pwsh` 7 não tem `Get-Clipboard -Format Image` [L].
- Editor externo: o VS Code no PATH é `code.cmd`; abrir pelo caminho resolvido (SPEC-128 R1/R3), nunca por nome.
- "Abrir terminal aqui com comando": no Windows, `wt.exe -d <pasta>` se existir; senão `cmd.exe /k` com `start`. Sem `x-terminal-emulator`/`gnome-terminal`.

**Critérios de aceite testáveis**
- `openExternal(url)` no Windows chama `explorer.exe`/`ShellExecute` (registro do fake), nunca `xdg-open`; com a abertura falhando, a mensagem não cita `xdg-open`.
- `grep -rn "'xdg-open'" lib/` só acha a camada de plataforma.
- Ícone da bandeja e da janela aparecem no build da CI (o `.ico` está versionado em `windows/runner/resources`).
