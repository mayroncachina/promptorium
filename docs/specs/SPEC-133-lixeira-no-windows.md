---
id: SPEC-133
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 520
depende-de: [SPEC-127, SPEC-128]
---

# Lixeira no Windows

[Issue #520](https://github.com/mayroncachina/promptorium/issues/520)

## Objetivo

No Windows, "Apagar projeto" fica sempre desligado e "Excluir" spec falha. Esta spec manda pastas e arquivos para a Lixeira do Windows com as mesmas proteções do Linux, usando o mesmo código.

**Causa:** a guarda `isUnsafeProjectPath` (`project_service.dart:423`) considera inseguro todo caminho que não começa com `/`, então no Windows nenhum projeto pode ser apagado, e o diálogo mostra "Por segurança, D:\workspace\loja não pode ser apagada pelo app." (`project_screen.dart:813`). A comparação com a pasta do usuário usa `HOME` e `/` (SPEC-127). E, mesmo que a guarda passasse, a lixeira é `gio trash` (`_gioTrash`, `project_service.dart:402`), que não existe no Windows. O "Excluir" de spec (`spec_service.dart:682`) usa a mesma lixeira e falha com "gio não encontrado".

### Exemplo

> A pessoa quer apagar o projeto `loja`, em `D:\workspace\loja`, no Windows.
>
> Hoje: o diálogo diz que a pasta não pode ser apagada pelo app, sem o campo de confirmação, e o botão fica desligado.
>
> Depois: o diálogo pede o nome do projeto, e a pasta vai para a Lixeira, de onde pode ser restaurada.

## Requisitos

- R1 · **Lixeira por plataforma.** Uma função `moveToTrash(path)` na camada de plataforma: `gio trash` no Linux (como hoje); no Windows, a Lixeira pelo Shell (`Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory/DeleteFile` com `SendToRecycleBin`, via PowerShell, ou `SHFileOperation`/`IFileOperation` por FFI).
- R2 · **Guarda com `package:path`.** `isUnsafeProjectPath` usa `p.isAbsolute`, `p.rootPrefix`, `p.equals` e `p.isWithin`: recusa a raiz de qualquer unidade (`C:\`, `D:\`, `\\servidor\pasta`), a pasta do usuário (SPEC-127) e os pais dela, e caminhos relativos. Exige pelo menos dois níveis abaixo da raiz, como hoje.
- R3 · **Os mesmos diálogos.** "Apagar projeto" e "Excluir" spec usam os mesmos textos; no Windows, "lixeira" vira "Lixeira" (o nome do Windows).
- R4 · **Nunca apaga de vez sem lixeira.** Se o local não tem lixeira (unidade de rede, alguns pendrives), nada é apagado e o app diz isso, com "Abrir no Explorer". Vale também no Linux, se `gio` falhar.

## Decisões

- D1 · **PowerShell primeiro, FFI depois se precisar**: o PowerShell vem com o Windows e é simples de testar; o FFI fica como melhoria se a chamada for lenta.
- D2 · **Sem apagar de vez como reserva**: apagar uma pasta de projeto sem volta é perigoso demais para ser automático.

## Perguntas em aberto

- P1 · PowerShell ou FFI para a Lixeira? (recomendação: PowerShell, D1)

## Fora do escopo

- Restaurar da Lixeira pelo app.
- Apagar worktrees (já é feito pelo `git worktree remove`; o caso de pasta em uso fica na SPEC-128 e na investigação de travas).

## Design

- **Novo:** `moveToTrash` em `lib/core/system/` (as duas implementações), usado por `trashFolderProvider`.
- **Guarda:** `isUnsafeProjectPath` em `project_service.dart`, com testes de caminhos Linux e Windows (`p.windows` e `p.posix` nos testes).
- **Telas:** só o texto de `project_screen.dart` e `spec_actions.dart` (R3) e o diálogo de falha (R4).

## Telas

Mock em `docs/mockups/spec-133/` (HTML em `mock.html`):

![Apagar projeto no Windows: hoje, depois e falha sem lixeira](../mockups/spec-133/1-lixeira-windows.png)

## Tarefas

- T1 · **Guarda** (R2). Verificar: testes com `C:\`, `D:\x`, `D:\workspace\loja`, `\\srv\p`, `C:\Users\Ana`, `C:\Users` e caminhos Linux.
- T2 · **Lixeira** (R1, R4). Verificar: no Windows, pasta e arquivo vão para a Lixeira; numa unidade de rede, nada é apagado.
- T3 · **Textos e ponta a ponta** (R3). Verificar: apagar um projeto e excluir uma spec no Windows e no Linux, com prints.

## Critérios de aceite

- [ ] No Windows, "Apagar projeto" pede o nome e move a pasta para a Lixeira.
- [ ] "Excluir" spec manda o arquivo para a Lixeira no Windows.
- [ ] `C:\`, `D:\`, a pasta do usuário e os pais dela continuam recusados.
- [ ] Sem lixeira disponível, nada é apagado e o app explica.
- [ ] No Linux, nada muda.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções e faltas**
- `p.windows.isAbsolute('/x')` é true [R]: a lixeira só aceita caminho com letra de drive (ou UNC, ver abaixo) em `p.rootPrefix`.
- `SHFileOperation`/`IFileOperation` com `FOF_ALLOWUNDO` **apaga de vez** quando o item não cabe na lixeira ou está em unidade de rede. Recusar UNC e unidades de rede/removíveis sem lixeira, e perguntar antes de apagar de vez.
- Outros pontos que apagam: `project_screen:815`, `project_service:197`.

**Critérios de aceite testáveis**
- Apagar um arquivo pelo app no Windows: ele aparece na Lixeira e volta com "Restaurar".
- `\\srv\share\x` ou `/x`: recusado, nada apagado.
