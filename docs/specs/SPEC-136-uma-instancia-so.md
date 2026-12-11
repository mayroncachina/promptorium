---
id: SPEC-136
status: rascunho
versao: 0.33.0
tipo: correcao
issue: 523
depende-de: [SPEC-128]
---

# Uma instância só

[Issue #523](https://github.com/mayroncachina/promptorium/issues/523)

## Objetivo

Abrir o Promptorium de novo, com ele já aberto, cria uma segunda cópia que usa o mesmo banco e os mesmos worktrees. Esta spec faz a segunda abertura trazer a janela que já existe, no Linux e no Windows, com o mesmo código.

**Causa:** `main.dart` não tem trava de instância. Num Windows 11 (11/12/2026), a segunda cópia abriu normalmente, com o mesmo `promptorium.sqlite`, sem erro de lock nem aviso. As duas rodam a limpeza de processos órfãos e a retenção na abertura. As duas também têm Autopilot, agendamentos e observadores próprios, então podem iniciar a mesma spec ou disputar o mesmo worktree. No Linux, o código é o mesmo; lá o problema aparece menos porque a bandeja leva a pessoa à janela aberta.

### Exemplo

> No Windows, a pessoa minimiza o Promptorium para a bandeja e, mais tarde, clica no atalho da área de trabalho.
>
> Hoje: abre uma segunda janela, vazia de estado, que começa a limpar "órfãos" e a rodar o Autopilot ao lado da primeira.
>
> Depois: a janela que já estava aberta volta para a frente, com um aviso discreto, e nada novo começa.

## Requisitos

- R1 · **Trava.** Na abertura, antes de abrir o banco, o app pega uma trava exclusiva num arquivo da pasta de dados (`RandomAccessFile.lock`, que funciona nos dois sistemas) e grava nela o pid e uma porta local.
- R2 · **Avisar a primeira.** Se a trava já está com outra cópia, a nova se conecta à porta local (só `127.0.0.1`) e pede "mostrar". A primeira mostra a janela, inclusive se estava só na bandeja, foca e exibe "O Promptorium já estava aberto: trouxe a janela para a frente." A nova fecha sem abrir janela.
- R3 · **Argumentos.** O pedido leva os argumentos da segunda abertura (ex.: uma pasta), para a primeira abrir o workspace pedido.
- R4 · **Primeira travada.** Se a primeira não responde em 3 s, a nova mostra "O Promptorium parece travado", com "Cancelar" e "Fechar a outra e abrir". Fechar usa o encerramento da camada de plataforma (SPEC-128) e só então pega a trava.
- R5 · **Testes e dados isolados.** Com dados isolados (pasta de dados de teste, como nos testes ponta a ponta), a trava é a da pasta isolada, para permitir duas cópias de propósito.

## Decisões

- D1 · **Trava por arquivo + porta local**, sem pacote nativo: funciona igual nos dois sistemas e o arquivo some com o processo.
- D2 · **A porta só aceita "mostrar" e "abrir pasta"**, de `127.0.0.1`, com um token gravado no arquivo de trava: nada além disso pode ser pedido por ali.

## Perguntas em aberto

- P1 · Mostrar o aviso da R2 ou só trazer a janela? (recomendação: aviso discreto de 3 s, para a pessoa entender por que nada novo abriu)

## Fora do escopo

- Várias janelas na mesma cópia.
- Sincronizar duas cópias com pastas de dados diferentes.

## Design

- **Novo:** `lib/core/app_instance.dart` (trava, porta, token, pedido), chamado no começo de `main.dart`.
- **Janela:** mostrar e focar com `window_manager`; o aviso usa a central de notificações que já existe.

## Telas

Mock em `docs/mockups/spec-136/` (HTML em `mock.html`):

![Uma instância só: hoje, depois e primeira travada](../mockups/spec-136/1-instancia-unica.png)

## Tarefas

- T1 · **Trava e porta** (R1, R2, R5). Verificar: testes com duas travas em processos separados; com dados isolados, duas cópias abrem.
- T2 · **Argumentos e travada** (R3, R4). Verificar: segunda abertura com pasta abre o workspace na primeira; com a primeira suspensa, o diálogo aparece.
- T3 · **Ponta a ponta** no Linux e no Windows, com a primeira na bandeja. Verificar: prints.

## Critérios de aceite

- [ ] Abrir o app de novo traz a janela existente, nos dois sistemas, e não cria outra.
- [ ] Com a primeira na bandeja, ela volta para a frente.
- [ ] Nunca há duas cópias usando o mesmo banco sem a pessoa escolher isso no diálogo da R4.
- [ ] A porta local recusa pedidos sem o token.

## Conferência no código (11/12/2026)

Conferido contra a `main` (f030b82), o log do `flutter test` no Windows e testes no PC. [R] = reproduzido no Windows; [L] = lido no código ou no log. Onde este bloco diverge do texto acima, vale este bloco.

**Mais grave do que parecia** [L]: a segunda instância roda `killOrphans` (`startup_controller:201`) e **mata os processos `claude` vivos da primeira**, porque acha que são órfãos. Abrir o app duas vezes derruba as sessões em andamento. Prioridade sobe para **Alta**.

**Detalhes de implementação**
- Trava: lock de intervalo num arquivo da pasta de dados, num deslocamento de 1 MiB (não o byte 0, que outros leitores tocam). No Linux, `fcntl` é por processo: não abrir o mesmo arquivo duas vezes no processo.
- Respeitar `PROMPTORIUM_DATA_DIR`: duas pastas de dados = duas instâncias permitidas.
- `main(List<String> args)` para repassar argumentos (ex.: pasta a abrir) à primeira instância.
- Checar a trava **antes** de `waitUntilReadyToShow` (`main.dart:58`), para a segunda janela nem piscar.
- No Windows, chamar `AllowSetForegroundWindow` para a primeira instância conseguir vir para frente.

**Critérios de aceite testáveis**
- Abrir o app com uma sessão rodando e abrir de novo: a sessão continua viva e a janela existente vem para frente.
- Matar a primeira instância com o Gerenciador de Tarefas: a próxima abre normalmente (a trava cai com o processo).
