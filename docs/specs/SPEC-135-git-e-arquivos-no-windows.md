---
id: SPEC-135
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 522
depende-de: [SPEC-127]
---

# Git e arquivos no Windows

[Issue #522](https://github.com/mayroncachina/promptorium/issues/522)

## Objetivo

Três limites do sistema de arquivos do Windows quebram o ciclo de vida dos worktrees e a leitura dos arquivos do projeto: caminhos com mais de 260 caracteres, pastas que não podem ser apagadas enquanto um processo está dentro delas, e fins de linha CRLF. Esta spec trata os três, com o mesmo código nos dois sistemas.

**Causa e evidência** (reproduzidas num Windows 11 em 11/12/2026):

- **Caminho longo.** Os worktrees ficam em `~\.promptorium\worktrees\<repo>\<slug>`, o que já gasta parte dos 260 caracteres. Num repo com um arquivo fundo, `git worktree add` sai com `fatal: cannot create directory ... Filename too long` (código 128). Com `-c core.longpaths=true`, funciona. O app não passa essa opção em nenhum lugar.
- **Pasta em uso.** Com um processo parado dentro do worktree (terminal, dev server, observador de pastas), `git worktree remove --force` sai com `Permission denied` (código 255). O git já apagou os arquivos e tirou o worktree do registro, mas a pasta vazia fica. O app trata o código como falha e continua achando que o worktree existe (`git_service.dart:442`).
- **CRLF.** O Git for Windows vem com `core.autocrlf=true`, então specs, `CLAUDE.md` e `config.yml` chegam com `\r\n`. O código tem 187 `split('\n')`. Algumas leituras já tratam `\r` (o frontmatter em `spec_file.dart`), outras não: num teste, a montagem do corpo da issue não achou `## Requisitos`.

### Exemplo

> No Windows, a pessoa executa uma spec num projeto Next.js com `node_modules` fundo e, no fim, faz o merge.
>
> Hoje: a criação do worktree falha com "Filename too long". Se passar, no merge o terminal do worktree ainda está aberto, a remoção dá erro e o worktree aparece de novo no Quadro, vazio.
>
> Depois: o worktree é criado com `core.longpaths`. Na remoção, o app encerra o que roda ali, tenta de novo e, se o git já tirou o worktree do registro, apaga a pasta vazia e segue.

## Requisitos

### Caminho longo

- R1 · **`core.longpaths`.** No Windows, toda chamada ao git feita pelo app passa `-c core.longpaths=true` (no `_git` de `git_service.dart` e nas chamadas diretas). No Linux, a opção não é passada (é ignorada lá, mas não precisa).
- R2 · **Aviso antes.** O Ambiente avisa quando a pasta dos worktrees já é longa (SPEC-132 R6). Com o Windows sem "caminhos longos" ligado no registro (`LongPathsEnabled`), o app avisa que outros programas (npm, Flutter) podem falhar mesmo com o git funcionando.

### Remover worktree

- R3 · **Ordem.** Antes de `git worktree remove`, o app encerra o que ele mesmo abriu ali: dev server (já faz, `beforeRemoveWorktree`), terminal do worktree, sessões e o observador de pastas (`DirWatcher`), que no Windows prende a pasta.
- R4 · **Nova tentativa.** Se a remoção falhar com "Permission denied" ou "being used by another process", o app espera e tenta de novo (3 vezes, até ~2 s no total).
- R5 · **Resultado pelo estado, não pelo código.** Depois da remoção, o app confere `git worktree list`. Se o worktree saiu do registro, a remoção conta como feita, e uma pasta vazia que sobrou é apagada (ou fica para a limpeza da Higiene). Se ainda está no registro, o erro aparece com o motivo e "Tentar de novo".

### Fins de linha

- R6 · **Ler sem `\r`.** Os arquivos do projeto lidos pelo app (specs, `CLAUDE.md`, `AGENTS.md`, `config.yml`, skills, agentes, notas) passam por uma função `readTextNormalized` que troca `\r\n` por `\n` para análise. As posições usadas para editar continuam valendo no texto original.
- R7 · **Escrever do jeito que estava.** Ao editar um arquivo (status da spec, `depende-de`, issue), o app mantém o fim de linha que o arquivo já usa. Arquivo novo usa `\n`.
- R7a · **Conflitos com CRLF.** As regex de marcador de conflito (`RegExp(r'^={7}$')` e as outras três, em `conflict_resolution.dart:323` e `restack.dart:176`) aceitam `\r?` antes do fim. Hoje, no Windows, todo conflito tem CRLF e o painel de conflito fica vazio.
- R7b · **Replay com CRLF.** Em "Arquivo neste ponto" (`edit_diff.dart:268`), o `old_string` do Claude vem com `\n` e o arquivo com `\r\n` ("o trecho antigo não está no arquivo"). A edição é aplicada no texto normalizado e o CRLF volta depois.
- R8 · **Saída de processos.** Saídas de CLIs são divididas com `LineSplitter` (que aceita `\r\n`), não `split('\n')`.

### Restaurar sem mudar os bytes

- R8a · **Pontos de restauração e fork com `core.autocrlf=false`.** Desfazer, refazer e o fork da sessão usam `read-tree -u --reset`, `reset --hard` e `stash apply`. Com o `core.autocrlf=true` do Git for Windows, o arquivo da pessoa volta com outros fins de linha: `'turno 1\n'` vira `'turno 1\r\n'` (`restore_service_test.dart:781`, `:841`, `:864`; fork em `session_manager.dart:1283` e `:1293`). Os comandos de captura e restauração passam `-c core.autocrlf=false` (e `core.safecrlf=false`), nos dois sistemas: o arquivo volta byte a byte como estava.

### Maiúsculas no NTFS

- R8b · **Renomear só a caixa não apaga o arquivo.** Em `restorePaths` (`git_service.dart:1011`), `Foo.dart` → `foo.dart` chega como "apagado + adicionado". O restore grava o arquivo e depois apaga o "ausente", que no NTFS é o mesmo arquivo: **o arquivo some**. O app apaga antes de restaurar e compara caminhos sem diferenciar maiúsculas no Windows.

### Nomes de branch

- R9 · **Maiúsculas.** No Windows, o git recusa `spec-1` se já existe `Spec-1` (testado: "a branch named 'spec-1' already exists"). Todo nome de branch gerado pelo app sai em minúsculas, e as comparações de branch ignoram maiúsculas no Windows.

### Corrida no SpecRunner

- R10 · **Ref descartado.** O `catch` de `_advance` (`spec_runner.dart:3636`) usa o `ref` depois de o provider ser descartado ("Cannot use the Ref of Provider<SpecRunner> after it has been disposed"). Aparece no Windows porque o git é mais lento, mas vale para os dois sistemas: checar `ref.mounted` antes de usar.

## Decisões

- D1 · **`-c core.longpaths=true` por chamada**, sem mudar a configuração global do git da pessoa.
- D2 · **Conferir o registro do git** em vez de confiar no código de saída: é o que diz se o worktree ainda existe.
- D3 · **Não forçar `\n` no checkout** (sem `.gitattributes` imposto ao projeto da pessoa): o app se adapta ao arquivo.

## Perguntas em aberto

- P1 · Oferecer ligar `LongPathsEnabled` (precisa de administrador)? (recomendação: só explicar no aviso, com o link da Microsoft)
- P2 · Pasta vazia que sobrou: apagar na hora ou deixar para a Higiene? (recomendação: tentar na hora, e a Higiene pega o que sobrar)

## Fora do escopo

- Encerrar processos que o app não abriu (um terminal da própria pessoa dentro do worktree): o app só explica qual pasta está em uso.
- O `core.autocrlf` dos repositórios temporários dos testes (SPEC-130).

## Design

- **Git:** `lib/core/git/git_service.dart` (`_git` com `core.longpaths` no Windows; `removeWorktree` com R3–R5).
- **Arquivos:** `lib/core/fs/text_file.dart` (`readTextNormalized`, `writeKeepingEol`), usado por `spec_file.dart`, `issue_body.dart`, `agent_file.dart`, skills e `project_config.dart`.
- **Processos:** troca de `split('\n')` por `LineSplitter` nas saídas de CLIs.

## Telas

Sem canvas. O erro de remoção ganha o motivo e "Tentar de novo" no cartão que já existe.

## Tarefas

- T1 · **`core.longpaths`** (R1, R2). Verificar: no Windows, `git worktree add` de um repo com caminho de 300 caracteres funciona pelo app.
- T2 · **Remoção** (R3–R5). Verificar: teste com processo falso preso na pasta; no Windows, merge com o terminal do worktree aberto.
- T3 · **CRLF** (R6–R8). Verificar: testes de spec, issue e config com arquivos CRLF, nos dois sistemas; editar o status mantém CRLF.

## Critérios de aceite

- [ ] No Windows, worktrees com caminhos acima de 260 caracteres são criados.
- [ ] Remover um worktree com o terminal do app aberto nele funciona sem sobrar worktree fantasma.
- [ ] Specs, `CLAUDE.md` e `config.yml` com CRLF são lidos como os com LF.
- [ ] O painel de conflito mostra os blocos em arquivos CRLF.
- [ ] Restaurar um arquivo renomeado só na caixa mantém o arquivo.
- [ ] Desfazer, refazer e fork devolvem os arquivos com os mesmos bytes no Windows.
- [ ] Editar uma spec CRLF pelo app não troca os fins de linha do arquivo.
- [ ] No Linux, nada muda.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- O worktree fica em `<base>/<repo>-<slug>` (não `<base>/<slug>`).
- R7a: só a fixture `_mid` quebra.
- R8a, linhas: `git_service:815`, `:821`, `:831-833`, `:854-855`, `:861`, `:1009`. Alternativa sem CRLF: ler o conteúdo com `git cat-file -p <blob>`.
- R8b: a função está em `:990` e o laço em `:1018-1023`; reproduzido no Windows: **o arquivo foi apagado** [R].
- R10: o ponto é `spec_runner:3640`.
- R9 era vago: o risco está em `pr_import` e nas comparações de caminho (SPEC-127).
- R8 estava exagerado: só vale quando o arquivo muda de fim de linha.
- R1: passar `-c core.longpaths=true` **sempre**, não só quando o caminho é longo.

**Faltando**
- Se `git worktree add -b` falhar no meio, a branch fica órfã: apagar a branch criada antes de mostrar o erro.
- Outros pontos que chamam `worktree add/remove` sem passar pela função única.
- `core.autocrlf=false` só nas operações de captura, restauração e clone (`-c` por comando), **nunca** no `git config --global`.
- Um único `gitBaseArgs()`: `-c core.quotepath=false -c core.longpaths=true -c core.safecrlf=false`.

**Critérios de aceite testáveis**
- Snapshot e restauração de um arquivo CRLF no Windows: bytes idênticos antes/depois.
- Worktree com caminho > 260 caracteres: criado e removido sem erro.
