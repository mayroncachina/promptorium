---
id: SPEC-130
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 517
depende-de: [SPEC-127, SPEC-128]
---

# Testes e CI no Windows

[Issue #517](https://github.com/mayroncachina/promptorium/issues/517)

## Objetivo

Fazer o `flutter test` passar no Windows e rodar no CI, para que o suporte ao Windows não volte a quebrar sem ninguém ver.

**Causa:** o CI só roda testes no Linux; o workflow `windows.yml` é manual e só compila. Num Windows 11 com Flutter 3.47.7 (10/12/2026), o `flutter test` teve 4.112 testes passando, 392 falhando e 8 pulados, em 20 min. Além das causas do app (SPEC-127 e SPEC-128), os próprios testes assumem Linux:

| Causa | Falhas (aprox.) |
|---|---|
| `git commit` falha nos repos temporários: o Git for Windows vem com `core.autocrlf=true` no sistema, e os hooks `#!/bin/sh` do trailer | 70 |
| Testes que chamam `chmod`, `sh -c`, `which` e `git read-tree` direto | 55 |
| Esperas e timeouts (`session_test_utils.dart until`), efeito das outras causas | 50 |
| Caminhos com `/` e `\` misturados | 40 |
| Pasta temporária apagada com arquivo ou processo ainda aberto (`errno 32`), que deixa worktrees sujos para os testes seguintes | 30 |
| Variáveis não passadas a scripts via `sh` (`worktree_setup_test`) | poucas |
| Genéricas, consequência das acima | 100 |

Pastas que mais falham: `features/review` 96, `features/project` 55, `features/board` 51, `features/sessions` 22, `features/instructions` 19. Os testes também criam `D:\tmp\promptorium-test-preview`, por um `/tmp` fixo.

## Requisitos

- R1 · **Git isolado nos testes.** Os repos temporários dos testes são criados com `core.autocrlf=false`, `core.safecrlf=false`, usuário e e-mail locais, e `GIT_CONFIG_NOSYSTEM=1` no ambiente, para não depender da configuração do sistema. Um helper único em `test/` cria esses repos.
- R2 · **Sem comandos de Linux nos testes.** Testes que usam `sh -c` para fingir processos (`claude_process_test`, `process_runner_test`, `acp_robustness_test` e afins) passam a usar um executável Dart de apoio (`dart run test/support/fake_cli.dart`) ou o shell da SPEC-128. `chmod` só roda fora do Windows.
- R3 · **Pastas temporárias.** Os testes usam `Directory.systemTemp.createTemp` (nunca `/tmp` fixo) e, no `tearDown`, encerram os processos que abriram antes de apagar a pasta, com nova tentativa curta quando o Windows responder "arquivo em uso".
- R3a · **Esperados com `package:path`.** Testes que montam o esperado com `/` (`codex_sessions_096`, `hygiene_fixture`), o fake de `pr_import_test.dart:77` (`startsWith('/')`), o `step_gate_test.dart:46` (`cat C:\…` sem aspas), o `startup_controller` (`/nonexistent` vira `D:\nonexistent` e fica no disco) e o `gitIn` que lê com `systemEncoding` passam a usar `p.join`, aspas, a pasta temporária e UTF-8.
- R4 · **Testes só de Linux marcados.** O que é de Linux por natureza (D-Bus, `/proc`, `setsid`, `.deb`, `pkexec`) ganha `@TestOn('linux')` ou `skip` com motivo, em vez de falhar no Windows.
- R5 · **Job no CI.** O `ci.yml` ganha um job `windows-latest` que roda `flutter analyze` e `flutter test` (com Developer Mode/symlinks e MSVC já presentes no runner). Começa como não obrigatório e passa a obrigatório quando ficar verde por uma semana.
- R6 · **Documentar o ambiente.** `docs/guia/` ganha "Desenvolver no Windows": Git for Windows, Visual Studio 2022 Build Tools com C++, Modo de Desenvolvedor, Flutter 3.47.7, e o motivo de cada um (o pacote `cnativeapi` compila C até para o `flutter test`).

## Decisões

- D1 · **Corrigir os testes, não pular em massa.** Só o que é de Linux por natureza ganha `@TestOn('linux')` (R4).
- D2 · **Job não obrigatório no começo**, para não travar PRs enquanto as SPEC-127 a 129 entram.

## Perguntas em aberto

- P1 · O job do Windows roda em todo PR ou só no `main` e em releases? (recomendação: em todo PR, é a única forma de pegar regressão; ~20 min)
- P2 · Dividir os testes em shards no Windows para baixar o tempo? (recomendação: sim, 2 shards)

## Fora do escopo

- As correções do app em si (SPEC-127, SPEC-128, SPEC-129).
- Testes de interface ponta a ponta automatizados no Windows.

## Design

- **Novo:** `test/support/git_repo.dart` (R1), `test/support/fake_cli.dart` (R2), `test/support/temp_dir.dart` (R3).
- **CI:** `.github/workflows/ci.yml` (job `windows`) e `.github/actions/build-windows/action.yml`.
- **Guia:** `docs/guia/desenvolver-no-windows.md`.

## Telas

Sem telas.

## Tarefas

- T1 · **Helpers de git e pasta temporária** (R1, R3) e troca nos testes de `features/review`, `features/project` e `features/board`. Verificar: essas pastas passam no Windows.
- T2 · **Processos falsos** (R2) e marcação dos testes de Linux (R4). Verificar: nenhum `ProcessException` no log do Windows.
- T3 · **Job no CI** (R5). Verificar: job verde num PR de teste.
- T4 · **Guia** (R6). Verificar: alguém monta o ambiente do zero seguindo só o guia.

## Critérios de aceite

- [ ] `flutter test` passa no Windows, com os testes de Linux pulados com motivo.
- [ ] Nenhum teste cria pasta fora da pasta temporária do sistema.
- [ ] Os testes não dependem do `core.autocrlf` da máquina.
- [ ] O CI roda `flutter analyze` e `flutter test` no Windows em todo PR.
- [ ] O guia "Desenvolver no Windows" existe e lista todas as dependências.
