---
id: SPEC-140
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 528
depende-de: [SPEC-128, SPEC-129]
---

# Terminal no Windows

[Issue #528](https://github.com/mayroncachina/promptorium/issues/528)

## Objetivo

Os terminais do app (terminal da sessão, da aba Código e do ai-memory) usam o `flutter_pty` 0.4.2. A parte Windows desse pacote tem cinco bugs que quebram caminhos com acento, sobem o `claude` sem as variáveis do sistema, travam a interface e deixam processos órfãos. Esta spec corrige o uso no app e o pacote, com o mesmo código Dart nos dois sistemas.

**Causa e evidência** (código de `flutter_pty` 0.4.2, `src/flutter_pty_win.c`, conferido no Windows 11 em 11/12/2026):

1. **Acento.** As linhas 42, 60, 107 e 144 convertem UTF-8 para UTF-16 byte a byte (`(WCHAR)x[j]`). Um caminho como `Área de Trabalho`, uma pasta do OneDrive ou um nome de usuário acentuado dá "Failed to create process".
2. **Ambiente quase vazio.** Com `environment: null`, o pacote monta o ambiente do zero (TERM, LANG, HOME, PATH). O `claude` sobe sem `SYSTEMROOT`, `TEMP`, `APPDATA`, `USERPROFILE` e `PATHEXT`, o que derruba rede, npm e git dentro do terminal.
3. **Argumentos sem aspas.** Argumentos com espaço se partem, e `claude.cmd`/`codex.cmd` não são achados.
4. **`Sleep(1000)`** (linha 365): cada terminal aberto congela a interface por 1 segundo.
5. **Órfãos.** O pacote só mata o processo raiz e nunca chama `ClosePseudoConsole`. Com shim `.cmd`, o `node … claude` continua rodando depois de fechar o terminal, e o código de saída aparece como 4294967295.

## Requisitos

- R1 · **Ambiente completo, sempre.** O app passa `{...Platform.environment, ...extra}` em todo `Pty.start` (`session_terminal.dart:50`, `worktree_terminal.dart`, ai-memory), nunca `null`. Nos dois sistemas.
- R2 · **Executável resolvido.** O app passa o caminho absoluto do executável, resolvido pela camada de plataforma (SPEC-128 R1), e no Windows inicia `.cmd` por `cmd.exe /d /s /c` com os argumentos escapados.
- R3 · **Encerrar a árvore.** Fechar um terminal encerra a árvore de processos (`killTree`, SPEC-128 R6), nos dois sistemas.
- R4 · **Fork do pacote só na parte Windows.** Um fork do `flutter_pty` corrige `flutter_pty_win.c`: `MultiByteToWideChar` para caminhos, argumentos e ambiente; aspas nos argumentos (regras do `CommandLineToArgvW`); sem `Sleep`; `ClosePseudoConsole` ao encerrar; código de saída com sinal certo. Ligado por `dependency_overrides` até a correção entrar no pacote original (PR para o mantenedor).
- R5 · **Shell padrão.** O terminal da aba Código usa o shell da SPEC-129 R2 (PowerShell ou `cmd` no Windows), nunca `/bin/bash` quando `SHELL` falta.

## Decisões

- D1 · **Fork mínimo e temporário**, só no código C do Windows: o Dart e o Linux continuam os do pacote original.

## Perguntas em aberto

- P1 · Trocar de pacote (ex.: um PTY mantido com suporte melhor a Windows) em vez de fork? (recomendação: fork agora, avaliar troca depois)

## Fora do escopo

- Recursos novos do terminal (abas, divisão).

## Design

- **App:** `lib/features/sessions/widgets/session_terminal.dart`, `lib/features/code/worktree_terminal.dart` e o terminal do ai-memory.
- **Pacote:** fork em `github.com/mayroncachina/flutter_pty` (ou `third_party/flutter_pty`), `pubspec.yaml` com `dependency_overrides`.

## Telas

Sem telas.

## Tarefas

- T1 · **Uso no app** (R1–R3, R5). Verificar: testes do terminal com ambiente e argumentos; no Windows, o terminal da sessão abre o `claude` com rede e git funcionando.
- T2 · **Fork** (R4). Verificar: terminal numa pasta `D:\Área de teste\`, argumento com espaço, abrir 5 terminais sem travar a interface, fechar sem deixar `node.exe` órfão.

## Critérios de aceite

- [ ] O terminal abre em pastas com acento e espaço no Windows.
- [ ] Dentro do terminal, `claude`, `git` e `npm` funcionam com rede.
- [ ] Abrir um terminal não congela a interface.
- [ ] Fechar o terminal não deixa processos rodando.
- [ ] No Linux, nada muda.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Novo achado** [L]: `flutter_pty.dart:88-91` monta a linha no Windows repetindo o executável nos argumentos, e a sessão roda `claude claude --resume <id>`. O primeiro argumento vira "prompt" e o resume não acontece como esperado. Correção no wrapper do app (não no pacote): passar só os argumentos depois do executável.

**Critérios de aceite testáveis**
- Abrir o terminal de uma sessão no Windows: o processo filho tem a linha `claude --resume <id>` (conferir com `Get-CimInstance Win32_Process`).
