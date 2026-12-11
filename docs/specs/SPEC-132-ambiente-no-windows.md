---
id: SPEC-132
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 519
depende-de: [SPEC-128]
---

# Ambiente no Windows

[Issue #519](https://github.com/mayroncachina/promptorium/issues/519)

## Objetivo

O painel Ambiente (SPEC-072) é o lugar em que a pessoa descobre o que falta para o app funcionar. No Windows, ele dá instruções de Linux e não mostra duas dependências que decidem se as execuções funcionam: o shell dos comandos e o Python dos hooks. Esta spec ajusta o painel para os dois sistemas, com o mesmo código e textos vindos da camada de plataforma.

**Causa:** a correção do git sugere `sudo apt install git` (`environment_panel.dart:163`). O item "Colar imagens" depende de `xclip`/`wl-paste` (`environment_check.dart:262`), que não existem no Windows. Os hooks dependem de `python3` (SPEC-128 R9), e os gates de um shell (SPEC-128 R4), mas o painel não mostra nenhum dos dois. Num Windows 11 (10/12/2026), `python3` era só o atalho da Microsoft Store, e o app não avisou.

### Exemplo

> A pessoa abre o Promptorium no Windows pela primeira vez e vai em Criar projeto novo.
>
> Hoje: o Ambiente mostra Git, Claude Code, GitHub e Pasta. Algumas correções sugerem comandos de Linux (`apt`) para Git e área de transferência. Nada avisa que os hooks vão ficar desligados por falta de Python.
>
> Depois: o Ambiente mostra também "Shell dos comandos" (Git Bash) e "Python 3 (hooks)" com aviso e `winget install Python.Python.3.12` para copiar. O `gh` vem com `winget install GitHub.cli`.

## Requisitos

- R1 · **Shell dos comandos.** Item novo: mostra o shell escolhido pela SPEC-128 e o caminho. No Linux, `bash`. No Windows, Git Bash ou, sem ele, `cmd` com aviso e o comando do Git for Windows.
- R2 · **Python 3 (hooks).** Item novo nos dois sistemas, de aviso (não bloqueia): mostra a versão achada ou "não encontrado", descartando o atalho da Store. Diz o que fica desligado sem ele.
- R3 · **Comandos por sistema.** Toda correção que sugere instalação usa o gerenciador do sistema: `winget` no Windows, `apt` no Linux. Os comandos ficam numa tabela da camada de plataforma, não espalhados pelas telas.
- R4 · **Origem do Claude Code.** A linha do Claude diz de onde veio (instalador nativo, winget, npm), para a pessoa saber como atualizar.
- R5 · **Colar imagens só onde faz sentido.** No Windows, o item "Colar imagens (opcional)" some, porque a SPEC-129 lê a área de transferência sem ferramenta externa.
- R6 · **Caminho longo.** No Windows, a linha da Pasta avisa quando a pasta dos worktrees já usa mais de ~200 caracteres, porque arquivos do projeto podem passar do limite de 260.
- R7 · **Mesma tela.** Os itens e o layout são os mesmos nos dois sistemas; só textos, comandos e itens opcionais mudam.

## Decisões

- D1 · **Python é aviso, não bloqueio**: o app funciona sem hooks, só com menos proteção.
- D2 · **`winget` como padrão no Windows**: vem com o Windows 11 e é o que o próprio Claude Code oferece.

## Perguntas em aberto

- P1 · Mostrar os itens novos também nas Configurações, e não só em Criar projeto novo? (recomendação: sim, em Configurações › Ambiente)
- P2 · Oferecer um botão "Instalar" que roda o `winget`? (recomendação: não; copiar o comando e "Abrir no terminal" bastam)

## Fora do escopo

- Instalar dependências pelo app.
- Ambiente de desenvolvimento do próprio Promptorium (SPEC-130 R6).

## Design

- **Checagem:** `lib/features/project/environment_check.dart` ganha `EnvKind.shell` e `EnvKind.python`; usa `platformShell` e a busca de Python da SPEC-128.
- **Tela:** `lib/features/project/widgets/environment_panel.dart` e a tabela de comandos de instalação em `lib/core/system/install_hints.dart`.

## Telas

Mock em `docs/mockups/spec-132/` (HTML em `mock.html`):

![Ambiente no Windows](../mockups/spec-132/1-ambiente-windows.png)

## Tarefas

- T1 · **Itens novos** (R1, R2, R4). Verificar: testes da checagem com plataforma fingida.
- T2 · **Comandos por sistema** (R3, R5, R6). Verificar: testes de widget do painel no Linux e no Windows.
- T3 · **Ponta a ponta** no Windows sem Python e sem `gh`. Verificar: prints.

## Critérios de aceite

- [ ] No Windows, nenhum comando sugerido usa `sudo` ou `apt`.
- [ ] O painel mostra o shell dos comandos e o Python nos dois sistemas.
- [ ] Com só o atalho da Store, o Python aparece como aviso.
- [ ] "Colar imagens" não aparece no Windows.
- [ ] No Linux, o painel continua com os mesmos itens de hoje mais Shell e Python.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- O texto do "Hoje" estava errado sobre o `gh` [L]: a linha do GitHub abre o `installUrl` (site), não sugere `apt`. Quem sugere `apt` são as linhas do **Git** e da **área de transferência**.
- R4: identificar a origem do Claude Code (winget, npm, instalador) pelo **caminho** do executável, não por comando extra.

**Faltando**
- R6 · **Caminhos longos**: o Ambiente mostra se `HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled` = 1 e se `git config core.longpaths` = true, com o comando para ligar. Neste PC estava 0 [R]. Mesma decisão da SPEC-127 e SPEC-135 R1.
- Outros textos de Linux: `preview_browser:23`, `prototype_thumbnails:29`, `idea_import:19`, `codex_probe:249`.

**Critérios de aceite testáveis**
- No Windows, nenhuma correção sugerida contém `apt`, `sudo`, `brew` ou `chmod`.
- Sem Python: a linha "Python 3 (hooks)" aparece em aviso e explica que o Vigia de segredos fica desligado.
