---
id: SPEC-137
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 524
depende-de: [SPEC-128]
---

# Argumentos longos para os CLIs

[Issue #524](https://github.com/mayroncachina/promptorium/issues/524)

## Objetivo

O app passa textos grandes para o Claude Code e o Codex como argumentos de linha de comando. No Windows, a linha inteira tem limite de 32.767 caracteres (8.191 quando passa pelo `cmd.exe`, caso dos CLIs instalados via npm). Acima disso o processo nem abre. Esta spec passa esses textos por arquivo ou stdin, igual nos dois sistemas.

**Causa:** `ClaudeArgs` (`lib/core/claude/claude_args.dart`) monta `--append-system-prompt <texto>` (linha 219), `--agents <json>` (linha 226, os agentes do projeto com o prompt inteiro de cada um) e `--json-schema <schema>` (linha 237). O Codex recebe as instruções por `-c <chave>=<texto>` (`codex_provider.dart:69` e `:78`). Num Windows 11 (11/12/2026), um argumento de 33.000 caracteres para o `claude.exe` falhou com "O nome do arquivo ou a extensão é muito grande", sem abrir o processo. No Linux o limite é de ~128 KB por argumento, então o problema também pode aparecer lá com muitos agentes. O prompt das sessões já vai pelo stdin (stream-json) e não é afetado.

### Exemplo

> No Windows, o projeto tem 8 agentes em `.claude/agents/`, cada um com ~4 mil caracteres, e a pessoa executa uma spec.
>
> Hoje: o `--agents` passa de 32 mil caracteres e a sessão não abre, com um erro de "nome do arquivo muito grande" que não diz nada à pessoa.
>
> Depois: os agentes vão num arquivo temporário da execução, e a sessão abre.

## Requisitos

- R1 · **Por arquivo quando o CLI aceita.** `--agents` recebe o caminho de um arquivo JSON (o CLI aceita JSON ou caminho; conferir na versão mínima suportada). O prompt de sistema usa `--append-system-prompt-file` e o schema usa a forma por arquivo, se existirem na versão mínima; senão, R2.
- R2 · **Por stdin quando não houver arquivo.** O que não tiver forma por arquivo vai na mensagem inicial do stream-json, ou numa execução que lê o texto do stdin.
- R3 · **Arquivos da execução.** Os arquivos ficam na pasta da execução (`~/.promptorium/run/<id>`, SPEC-127), com permissão só do usuário, e são apagados no fim. Nenhum segredo vai para eles.
- R4 · **Codex.** Não afetado (ver conferência): o Codex recebe as instruções por stdin (JSON-RPC). Só uma guarda: se um `-c` passar de 8.000 caracteres, falhar com mensagem clara.
- R5 · **Guarda.** Antes de iniciar, o app soma o tamanho da linha de comando; se ainda passar de 30 mil caracteres no Windows (ou 7 mil pelo `cmd`), mostra um erro claro com o argumento culpado, em vez do erro do sistema.

## Decisões

- D1 · **Mudar nos dois sistemas**, e não só no Windows: o caminho por arquivo é mais seguro em qualquer lugar e mantém um código só.

## Perguntas em aberto

- P1 · Versão mínima do Claude Code para `--append-system-prompt-file` (recomendação: conferir e subir a mínima se a opção for recente; senão, stdin)

## Fora do escopo

- O prompt das sessões, que já vai pelo stdin.
- Limites de tamanho do próprio modelo.

## Design

- **Claude:** `lib/core/claude/claude_args.dart` (`toArgs` grava os arquivos e passa os caminhos), com a pasta da execução vinda de `run_extensions.dart`.
- **Codex:** `lib/core/codex/codex_provider.dart` (instruções por arquivo).
- **Guarda:** na camada de plataforma (`startCli`, SPEC-128).

## Telas

Sem telas; só a mensagem de erro da R5.

## Tarefas

- T1 · **Claude por arquivo/stdin** (R1–R3). Verificar: testes de `ClaudeArgs` com agentes e schema de 50 mil caracteres; nenhum argumento acima de 1 mil caracteres.
- T2 · **Codex** (R4). Verificar: testes do provedor com instruções longas.
- T3 · **Guarda e ponta a ponta** (R5). Verificar: no Windows, sessão com 8 agentes grandes abre; bug finder e crítica rodam.

## Critérios de aceite

- [ ] Nenhum argumento passado aos CLIs carrega prompt, agentes ou schema inteiros.
- [ ] No Windows, sessões com muitos agentes grandes abrem, inclusive com o CLI instalado via npm.
- [ ] Os arquivos temporários da execução são apagados no fim.
- [ ] Linha de comando longa demais gera erro claro do app, não do sistema.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- `--agents` nunca é preenchido em produção [L]. Os textos longos de verdade são `--append-system-prompt` (`auto_reviewer:473`, `bug_prover:82`, `critique_service:192`, `prototype_service:122`) e `--json-schema` (`readonly_run:74`, `structured_run:800`). O `--json-schema` só aceita texto, não caminho.
- O Codex **não** é afetado: usa stdin JSON-RPC. A R4 vira só uma guarda.
- Limites medidos [R]: 32.000 caracteres abre, 33.000 falha (erro 206); pelo `cmd`, 8.000 abre e 8.200 falha.
- Arquivo: reaproveitar o esquema de arquivo com hash do `writeSettings` (`run_extensions:145-160`).
- Definir a versão mínima do Claude Code que aceita o prompt por arquivo (`--append-system-prompt-file` ou equivalente) e checá-la no Ambiente.

**Critérios de aceite testáveis**
- Revisão automática com prompt de 50.000 caracteres no Windows: a sessão abre e o prompt chega inteiro.
- Linha de comando montada ≤ 30.000 caracteres em todos os testes de `ClaudeArgs`.
