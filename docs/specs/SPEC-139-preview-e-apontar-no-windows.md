---
id: SPEC-139
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 526
depende-de: [SPEC-128, SPEC-129]
---

# Preview e Apontar no Windows

[Issue #526](https://github.com/mayroncachina/promptorium/issues/526)

## Objetivo

No Windows, o Preview, o Apontar e as miniaturas dos protótipos não acham um navegador, deixam o navegador "não encerrado corretamente" e podem subir um segundo servidor de dev na mesma porta. Esta spec acerta os três, com o mesmo código nos dois sistemas.

**Causa e evidência** (teste no Windows 11, 11/12/2026):

- **Navegador.** A busca só conhece `google-chrome` e `chromium` pelo PATH (`prototype_thumbnails.dart:11`, `preview_browser.dart`), e usa `which`. No Windows o Chrome fica em `%ProgramFiles%\Google\Chrome\Application\chrome.exe` e quase todo mundo tem o Edge (`msedge.exe`), que aceita as mesmas flags.
- **Fechar.** `process.kill()` (`preview_browser.dart:560`) mata o navegador na hora. Na próxima abertura, ele mostra "não foi encerrado corretamente".
- **Porta.** O teste de porta livre (`dev_server.dart:187` e `:228`) só tenta `127.0.0.1`. Vite e Next no Windows escutam em `::1`, então o app acha a porta livre e sobe um segundo servidor.

## Requisitos

- R1 · **Achar o navegador.** Ordem: o configurado pela pessoa; no Linux, `google-chrome`, `chromium`, `chromium-browser`; no Windows, Chrome e Edge nos caminhos padrão (`%ProgramFiles%`, `%ProgramFiles(x86)%`, `%LOCALAPPDATA%`) e pelo registro (`App Paths`). O Ambiente mostra qual foi achado.
- R2 · **Fechar direito.** Antes de encerrar o processo, o app manda `Browser.close` pelo CDP e espera até 2 s; só então encerra a árvore (SPEC-128).
- R3 · **Porta nos dois endereços.** A porta só conta como livre se estiver livre em `127.0.0.1` e em `::1` (quando o IPv6 existe). A checagem de "servidor já rodando" tenta os dois.
- R4 · **Perfil isolado.** O perfil do navegador do Preview fica na pasta de cache do app (SPEC-127 R6), nunca no perfil da pessoa.

## Decisões

- D1 · **Edge como reserva no Windows**: vem com o sistema e usa o mesmo protocolo (CDP) do Chrome.

## Perguntas em aberto

- P1 · Deixar a pessoa escolher o navegador em Configurações? (recomendação: sim, um campo "Navegador do Preview" com "Automático")

## Fora do escopo

- Firefox (não tem o CDP completo).

## Design

- `lib/core/dev/preview_browser.dart` (busca, perfil, `Browser.close`), `lib/features/specs/prototype/prototype_thumbnails.dart` (mesma busca) e `lib/core/dev/dev_server.dart` (porta).

## Telas

Sem canvas: só uma linha "Navegador do Preview" no Ambiente (SPEC-132) e, se P1 for aceita, o campo em Configurações.

## Tarefas

- T1 · **Busca do navegador** (R1, R4). Verificar: testes com sistema de arquivos falso nos dois sistemas; no Windows, Preview abre com o Edge sem Chrome instalado.
- T2 · **Fechar** (R2). Verificar: abrir e fechar o Preview 3 vezes sem o aviso de encerramento.
- T3 · **Porta** (R3). Verificar: com um Vite em `::1:5173`, o app não sobe outro.

## Critérios de aceite

- [ ] No Windows, Preview, Apontar e miniaturas funcionam com Chrome ou só com Edge.
- [ ] Fechar o Preview não deixa o aviso de "não foi encerrado corretamente".
- [ ] O app não sobe um segundo servidor de dev numa porta usada em `::1`.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Correções**
- A checagem de porta é só em `dev_server:187`.
- A R4 já existe em outra forma: a pasta base usa `HOME` (corrige com a SPEC-127).
- O fallback de abrir no navegador é `xdg-open` (`:262`): passa pela função da SPEC-129.
- Depois de `Browser.close`, matar a árvore do Chrome (no Windows sobram processos filhos).

**Critérios de aceite testáveis**
- Preview no Windows: abre, aponta um elemento, fecha, e nenhum `chrome.exe` do app fica rodando.
