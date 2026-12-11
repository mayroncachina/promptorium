---
id: SPEC-131
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 518
depende-de: [SPEC-127, SPEC-128]
---

# Atualização no Windows

[Issue #518](https://github.com/mayroncachina/promptorium/issues/518)

## Objetivo

No Windows, o card de atualização do Sobre oferece o pacote do Linux. Ao clicar em "Atualizar agora", o app baixaria o `.tar.gz` e o extrairia por cima da cópia do Windows. Esta spec faz a atualização escolher o `.zip` do Windows e trocar a pasta do app depois que ele fecha, com o mesmo fluxo e o mesmo código do Linux.

**Causa:** `pickAsset` (`lib/core/update/installer.dart:14`) só conhece `.deb` e `.tar.gz`. `prefersDeb()` é falso no Windows, porque o executável não está em `/opt/promptorium`, então o card escolhe o `.tar.gz` do Linux (`update_flow.dart:101`). O `_tarName` só aceita `-linux-x64.tar.gz`, a extração usa `tar` e o reinício usa `setsid` e `sh` (`installer.dart:290`). Além disso, o Windows não deixa sobrescrever o `.exe` em uso. Hoje só `openReleasePage` trata o Windows.

### Exemplo

> A pessoa usa a 0.33.0 no Windows, em `D:\Programas\Promptorium`. Sai a 0.34.0, com `promptorium-0.34.0-windows-x64.zip` na release.
>
> Hoje: o card mostra o tamanho do `.tar.gz` do Linux e, em "Atualizar agora", tenta extrair o pacote do Linux com `tar` e reiniciar com `setsid`.
>
> Depois: o card mostra o `.zip` do Windows. O app baixa, confere o SHA-256, extrai em `D:\Programas\Promptorium.next`, fecha, e um ajudante PowerShell troca as pastas (`.prev` e `.next`) e reabre a 0.34.0.

## Requisitos

- R1 · **Pacote por plataforma.** `pickAsset` recebe a plataforma. No Windows, escolhe só `promptorium-<versão>-windows-x64.zip` (padrão novo `_zipName`). No Linux, continua `.deb` ou `.tar.gz`. Nunca escolhe o pacote de outro sistema.
- R2 · **Sem pacote, sem botão.** Sem `.zip` na release, o card do Windows mostra só "Abrir página da release", como o Linux faz quando não há pacote compatível.
- R3 · **Tamanho certo.** O tamanho mostrado no card (`updatePackageProvider`) é o do pacote que será baixado, o `.zip` no Windows.
- R4 · **Extrair.** O `.zip` é extraído em `<pasta do app>.next` com `package:archive` (puro Dart), nos dois sistemas, sem depender de `tar` ou `unzip`. A conferência de SHA-256 e de nome continua igual.
- R5 · **Trocar depois de fechar.** No Windows, o app grava um ajudante `promptorium-update.ps1` na pasta temporária, inicia com `powershell -NoProfile -ExecutionPolicy Bypass -File ...` desanexado, e fecha. O ajudante espera o pid sair (até 30 s), renomeia `<pasta>` para `.prev` e `.next` para `<pasta>`, e abre o `promptorium.exe` novo. Se a troca falhar, desfaz e reabre a versão antiga. O `applyStaged` (R11 da SPEC-070) cobre o caso de o ajudante não rodar.
- R6 · **Pasta protegida.** Se a pasta do app não é gravável (ex.: `C:\Program Files`), o card diz "Não dá para atualizar sozinho", com "Abrir página da release" e "Abrir a pasta do app" (mesma checagem `_writable` do Linux).
- R7 · **Textos.** No Windows, "Instalando e reiniciando…" não fala de senha (o Linux continua com "O sistema pode pedir sua senha" quando usa `pkexec`).

## Decisões

- D1 · **`.zip` + ajudante PowerShell** em vez de instalador `.msix`/`.exe`: é o pacote que a release já publica, e o fluxo fica igual ao do `.tar.gz` (pasta `.next`, troca, `.prev` guardada).
- D2 · **`package:archive` nos dois sistemas**: um caminho de extração só, sem `tar` no Linux e sem `Expand-Archive` no Windows.

## Perguntas em aberto

- P1 · Assinar o `.exe` (SmartScreen avisa em toda versão nova)? (recomendação: fora desta spec; registrar como débito)
- P2 · Manter só a última `.prev`? (recomendação: sim, como no Linux)

## Fora do escopo

- Instalador, atalho no menu Iniciar e associação de arquivos.
- Atualização silenciosa em segundo plano.

## Design

- **Núcleo:** `lib/core/update/installer.dart` (`pickAsset` com plataforma, `_zipName`, extração com `archive`, `restart` por plataforma) e um `UpdateHelper` com as duas versões do ajudante (shell no Linux, PowerShell no Windows).
- **Fluxo:** `lib/ui/shell/update_flow.dart` (pacote, estado sem pacote) e `about_update_card.dart` (textos R6, R7).
- **CI:** o `release.yml` já anexa o `.zip`; conferir que o nome segue `_zipName`.

## Telas

Mock em `docs/mockups/spec-131/` (HTML em `mock.html`):

![Atualização no Windows: disponível, reiniciando e pasta protegida](../mockups/spec-131/1-atualizacao-windows.png)

1. Disponível, com o `.zip` do Windows no card.
2. Reiniciando, com a troca de pastas.
3. Sem pacote ou pasta protegida.

## Tarefas

- T1 · **Escolha do pacote** (R1–R3). Verificar: testes de `pickAsset` com releases que têm só Linux, só Windows e os dois.
- T2 · **Extração e troca** (R4, R5). Verificar: testes da extração; no Windows, atualizar de uma versão de teste para outra.
- T3 · **Pasta protegida e textos** (R6, R7). Verificar: testes de widget do card nos dois sistemas.
- T4 · **Ponta a ponta** no Windows e no Linux, com uma release de teste. Verificar: prints e relatório.

## Critérios de aceite

- [ ] No Windows, o card nunca oferece `.deb` nem `.tar.gz`.
- [ ] Sem `.zip` na release, o Windows só oferece "Abrir página da release".
- [ ] A atualização no Windows troca a pasta e reabre na versão nova; em falha, reabre a antiga.
- [ ] Em `C:\Program Files`, o card explica e oferece o caminho manual.
- [ ] No Linux, `.deb` e `.tar.gz` continuam funcionando como hoje.
