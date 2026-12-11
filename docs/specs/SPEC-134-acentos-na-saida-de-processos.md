---
id: SPEC-134
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 521
depende-de: [SPEC-128]
---

# Acentos na saída de processos

[Issue #521](https://github.com/mayroncachina/promptorium/issues/521)

## Objetivo

No Windows, textos com acento que vêm do git e de outros CLIs podem aparecer quebrados ("especificaÃ§Ã£o") ou com escapes ("\303\247"). Como o app e os projetos são em português, isso aparece em nomes de arquivo, mensagens de commit e títulos de spec. Esta spec faz toda saída de processo ser lida como UTF-8, igual nos dois sistemas.

**Causa:** o runner padrão já lê UTF-8 tolerante (`lenientUtf8`, `process_runner.dart`), mas 32 chamadas a `Process.run` não passam `stdoutEncoding`/`stderrEncoding`. Nelas, o Dart usa `systemEncoding`, que no Linux é UTF-8 e no Windows é a página de código do sistema (ex.: 1252 ou 850). Entre elas estão leituras do git (`spec_verifier.dart:145`, `preview_reload.dart:76` e `:82`), a busca com `rg` (`code_panels.dart:593`), o catálogo de skills (`skill_catalog.dart:155`), o `codex mcp list` (`codex_mcp_overrides.dart:42`) e o `gitleaks` (`gitleaks.dart:90`). Também não há `core.quotepath=false` nas chamadas ao git, então nomes de arquivo com acento vêm com escapes octais nos dois sistemas.

### Exemplo

> No Windows, o projeto tem `docs/specs/SPEC-012-configuração.md` e um commit "Ajusta descrição".
>
> Hoje: a busca do Código mostra o arquivo com o nome quebrado, e o verificador de spec não acha o arquivo que o git listou com escapes.
>
> Depois: nome e mensagem aparecem com os acentos certos nas duas plataformas.

## Requisitos

- R1 · **UTF-8 em toda saída.** Toda chamada a `Process.run`, `Process.start` e `runKillingOnTimeout` lê stdout e stderr com `lenientUtf8`. As chamadas sem encoding que leem texto (git, `rg`, skills, `codex`, `gitleaks`) passam a usar o runner padrão; as que só disparam algo (`kill`, `chmod`, abrir link) saem com a camada de plataforma da SPEC-128.
- R2 · **Regra no lint.** Um teste (ou regra de análise) falha se aparecer `Process.run(` sem `stdoutEncoding` fora da camada de plataforma, para o problema não voltar.
- R3 · **Git sem escapes.** As chamadas ao git passam `-c core.quotepath=false`, para os caminhos com acento virem como texto.
- R3a · **Listas de arquivos com `-z`.** `--name-only` e `--diff-filter=U` (`review_service.dart:2086`, `:2157`, `:3340`, `:3360`; `restack.dart:89`) passam a usar `-z`, para nomes com acento, espaço ou aspas virem exatos. Hoje voltam como `"a\303\247\303\243o.dart"` e o arquivo não é achado, nos dois sistemas.
- R4 · **Saída de CLIs no Windows.** Ao iniciar processos no Windows, o app define `PYTHONIOENCODING=utf-8` e, para comandos do usuário pelo `cmd` (SPEC-128), `chcp 65001`, para os gates mostrarem acentos certos no log.
- R5 · **Entrada.** Texto enviado ao stdin dos CLIs (prompts, stream-json) é sempre codificado em UTF-8 (conferir `claude_process.dart` e `codex_rpc.dart`).

## Decisões

- D1 · **UTF-8 tolerante (`allowMalformed`) em todo lugar**, como o runner padrão já faz: um byte inválido vira � em vez de derrubar a leitura.

## Perguntas em aberto

- P1 · Teste de regra (R2) ou uma regra de `custom_lint`? (recomendação: teste simples que varre `lib/`, sem dependência nova)

## Fora do escopo

- Nomes de arquivo com caracteres que o Windows não aceita (`:`, `?`, `*`).
- Fins de linha (CRLF) nos arquivos do projeto.

## Design

- **Chamadas a trocar:** as 32 listadas por `Process.run(` sem `Encoding` em `lib/` (lista no PR), quase todas para o `ProcessRunner` padrão.
- **Git:** `git_service.dart` (`_git`) e as chamadas diretas ao git fora dele.
- **Teste de regra:** `test/core/process_encoding_rule_test.dart`.

## Telas

Sem telas.

## Tarefas

- T1 · **Encoding nas 32 chamadas** (R1) e teste de regra (R2). Verificar: o teste passa e falha ao reintroduzir uma chamada sem encoding.
- T2 · **Git e ambiente** (R3, R4, R5). Verificar: num repo com arquivo e commit acentuados, a busca, o verificador e a timeline mostram os acentos no Windows e no Linux.

## Critérios de aceite

- [ ] Nenhuma chamada a `Process.run` sem encoding fora da camada de plataforma.
- [ ] Arquivos e commits com acento aparecem certos no Windows e no Linux.
- [ ] O log de um gate com saída acentuada aparece certo no Windows.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- Tamanho: 31 das 37 chamadas `Process.run` em `lib/` não passam `stdoutEncoding`; em `test/` são mais 67.
- `gitleaks` sai da lista (a saída é JSON em UTF-8 por arquivo, não pelo console).
- `spec_verifier` já usa `-z`; tirar da lista.
- `git merge-tree -z` muda o formato da saída (NUL entre seções): o parser muda junto, com teste.
- R5 está certo como está.

**Faltando**
- Decodificadores estritos que lançam com cp1252: `mcp_cli:388`, `session_terminal:62` → `utf8.decode(…, allowMalformed:true)`.
- Mais listas de arquivos sem `-z` (`ls-files`, `diff --name-only`, `status --porcelain`) e chamadas diretas ao git sem `-c core.quotepath=false`. Juntar em `gitBaseArgs()` (ver SPEC-135).
- `rg`: passar `--path-separator /` para a saída casar com os caminhos do app.

**Critérios de aceite testáveis**
- Repositório com `ação/é.md` no Windows: Arquivos, diff e Revisão mostram o nome com acento, sem `\303\247`.
- Teste com saída cp1252 fingida (`0xE7`): nenhum `FormatException`.
