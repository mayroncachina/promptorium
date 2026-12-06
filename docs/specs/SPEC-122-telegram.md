---
id: SPEC-122
status: rascunho
versao: 0.33.0
tipo: recurso
issue: 495
depende-de: [SPEC-086, SPEC-076, SPEC-085, SPEC-033, SPEC-117]
---

# Avisos e respostas pelo Telegram

[Issue #495](https://github.com/mayroncachina/promptorium/issues/495)

## Objetivo

O Promptorium já avisa quando um agente precisa da pessoa: a notificação com o robô (SPEC-086), o radar na bandeja (SPEC-041) e o selo de Atividades (SPEC-076). Tudo isso só funciona **na frente do PC**. Se a pessoa sai para almoçar com o Autopilot rodando, a SPEC-073 para na R4 esperando uma aprovação, e o trabalho fica parado até ela voltar.

Esta spec liga o app a um **bot do Telegram da própria pessoa**. Quando algo precisa dela, o app manda uma mensagem curta para o celular: uma aprovação, uma pergunta do agente, uma etapa parada no gate, uma varredura de bugs que terminou. A pessoa responde por ali: aprova ou recusa, escolhe uma opção, escreve a resposta, manda tentar de novo ou parar.

O Telegram é **só um adaptador**. O estado continua no app: o pedido, a decisão e o registro de quem decidiu ficam no banco local, como hoje. O celular só vê um resumo e aperta os mesmos botões que a janela aperta. Não há servidor: o app conversa com a API do Telegram por long polling, a partir do desktop, e **só funciona com o app aberto**.

Na mesma entrega, o app ganha uma abstração pequena de **canal de aviso**, para que outros canais (e-mail, ntfy, Slack) possam entrar depois sem mexer no núcleo. Só o Telegram é implementado.

### Exemplo

> Às 12:10, a pessoa deixa o Autopilot rodando a SPEC-073 e sai. Às 12:25, o agente da R4 (o robô Ada) pede para rodar `flutter test test/pagamento`. A janela está sem foco há 15 min, então o app manda no Telegram:
>
> **Ada · SPEC-073 · Pagamento com Pix**
> Precisa de você na R4: rodar `flutter test test/pagamento`
> [Permitir] [Recusar] [Ver no app]
>
> Ela toca em "Permitir". A mensagem vira "✓ Permitido pelo celular às 12:26", e a sessão segue. Na timeline da sessão aparece "Aprovado via Telegram". Às 12:40 chega outra: "SPEC-073 parou no gate da R5: 2 testes falharam". Ela toca em "Corrigir o gate". Quando volta, às 13:30, o app mostra no Início o que foi decidido de longe.

## Requisitos

### Ligar o bot

- R1 · **Configurações › Celular.** Uma seção nova em Configurações, no grupo do app, com:
  - o estado: desligado, aguardando pareamento, conectado (com o nome do bot e do chat) ou sem conexão (desde quando);
  - o passo a passo para criar o bot no @BotFather, com o link;
  - o campo do token, mascarado depois de salvo, e "Trocar token" e "Desconectar";
  - os eventos que avisam (R8), quando avisar (R9) e "Mandar mensagem de teste".
- R2 · **Token guardado com segurança.** O token **nunca** vai para o `app_settings`, para o `config.yml`, para os logs ou para o banco. Fica no chaveiro do sistema (Secret Service, ver P1). Ao salvar, o app valida o token com `getMe` e mostra o `@nome` do bot; um token inválido não é salvo.
- R3 · **Pareamento.** Depois do token, o app mostra um código de 6 dígitos, válido por 10 min. A pessoa manda `/parear 123456` para o bot, num **chat privado**. O app grava o `chat_id` e o `user id` de quem mandou e responde "Pareado com o Promptorium de <máquina>". Código errado ou vencido não pareia; depois de 5 tentativas erradas, o código é trocado. Grupos e canais são recusados.
- R4 · **Só o chat pareado.** Toda mensagem ou botão que não venha do `chat_id` **e** do `user id` pareados é ignorada sem resposta. A seção mostra quantas mensagens foram ignoradas desde a última abertura. "Desconectar" apaga o token do chaveiro, esquece o chat e manda "Desconectado" ao chat antigo.
- R5 · **Long polling, só com o app aberto.** O app chama `getUpdates` com espera longa (50 s), a partir do desktop, guardando o `offset` para não repetir nada. Sem rede, tenta de novo com espera crescente (até 5 min) e mostra "sem conexão desde 14:02". Ao sair do app, manda "Promptorium fechado: avisos pausados". Ao abrir, descarta os botões tocados com o app fechado (R14) e manda "Promptorium aberto" só se houver algo pendente.
- R6 · **Um app por bot.** Se o app detectar outro `getUpdates` no mesmo token (erro 409 da API), para o polling e avisa na seção: "Este bot está ligado em outra máquina". Não há disputa entre duas instâncias.

### O que avisa

- R7 · **A mesma fonte dos avisos de hoje.** O canal recebe os mesmos pedidos que a notificação da SPEC-086 (`agentRequests`, `AlertKind`: aprovação, pergunta, plano pronto, etapa esperando, segredo bloqueado) e os itens do inbox (`InboxKind.needsAnswer`, `prProblem`). Não há uma segunda lógica de "o que precisa de você".
- R8 · **Eventos.** Cada um com um interruptor:
  - aprovação de ferramenta (ligado);
  - pergunta do agente (ligado);
  - plano pronto (ligado);
  - etapa parada no gate ou esperando você (ligado);
  - commit bloqueado pelo vigia de segredos (ligado; só o aviso, sem os achados);
  - varredura de bugs terminou, com achado alto ou crítico (SPEC-117; ligado);
  - spec concluída ou falhou (desligado);
  - PR com problema (desligado).
- R9 · **Quando avisar.** Três modos (ver P3): "Só quando estou longe" (padrão: a janela sem foco há N min, padrão 10, ou a tela bloqueada), "Sempre" e "Só no modo fora", ligado à mão pela bandeja ou por `/fora` no Telegram. Com a pessoa na frente do PC, nada vai para o celular.
- R10 · **Contra spam.** Valem as regras da SPEC-086: uma mensagem por agente, **editada** quando o pedido muda; um resumo quando três ou mais pedem em 15 s; nada repetido. O app respeita o limite da API (no máximo uma mensagem por segundo no chat) com uma fila.

### O que vai na mensagem

- R11 · **Formato.** Título com o robô e o agente (`Ada · SPEC-073 · Pagamento com Pix`), uma linha com o pedido e os botões. O workspace entra no título quando há mais de um aberto. Nada de diffs, trechos de código, conteúdo de arquivos, variáveis de ambiente ou caminhos absolutos. O comando de uma aprovação vai cortado em 80 caracteres.
- R12 · **Vigia de segredos na saída.** Todo texto, antes de sair, passa pelo `SecretScanner` (SPEC-085). O que for achado vai mascarado (`sk_live_51H…`). Se o pedido inteiro for sobre um segredo (aviso de commit bloqueado), a mensagem diz só "commit bloqueado pelo vigia de segredos na SPEC-073" e o botão "Ver no app".
- R13 · **Vigia na entrada.** Um texto livre vindo do celular que tenha um segredo **não é repassado** ao agente. O bot responde "Parece ter um segredo; mande pelo app" e apaga a mensagem do chat (`deleteMessage`).

### Responder pelo celular

- R14 · **As mesmas ações da janela.** Cada botão chama a mesma função que a janela chama, com o mesmo efeito:

  | Pedido | Botões | Função |
  |---|---|---|
  | Aprovação | Permitir · Recusar | `SessionManager.approve` (sem `always`) e `deny` |
  | Pergunta (`AskUserQuestion`) | uma por opção, até 4 · Responder com texto | a resposta da pergunta, como na sessão |
  | Plano pronto | Aprovar o plano · Pedir mudança (texto) | a aprovação do plano de hoje |
  | Etapa parada no gate | Tentar de novo · Corrigir o gate · Parar a spec | `SpecRunner.recheck`, `fixGate` e `stopActivity` |
  | Decisão da SPEC-033 já gerada | uma por opção, até 4 · Abrir no app | a escolha do modal; o "Compilar" com diff fica no app |
  | Varredura de bugs | Ver no app | nenhuma ação remota |

  "Sempre permitir" **não** existe no celular (ver P4).
- R15 · **Texto livre.** "Responder com texto" e "Pedir mudança" põem o bot em espera de resposta (`force_reply`) daquele pedido. A próxima mensagem do chat pareado vai para o pedido, depois do R13. Uma mensagem solta, sem pedido em espera, recebe a lista de comandos.
- R16 · **Pedido já resolvido.** Se o pedido foi resolvido na janela, expirou ou o app reiniciou, o botão responde "Já resolvido no app" e a mensagem é editada com o estado final. Nenhuma ação é aplicada duas vezes: o app confere o pedido no próprio estado antes de agir.
- R17 · **A mensagem segue o estado.** Resolvido no celular: "✓ Permitido pelo celular às 12:26". Resolvido na janela: "Resolvido no app às 12:31", sem botões. Assim o chat nunca mostra um botão vivo para um pedido morto.
- R18 · **Comandos.** `/status` (o resumo do radar: quantos rodando, quantos precisam de você, com uma linha por pedido aberto), `/fora` e `/voltei` (o modo fora, R9), `/pausar` e `/retomar` (o "Pausar automáticos" da SPEC-076) e `/ajuda`. Nenhum comando inicia sessão, cria spec ou roda algo novo.

### Registro

- R19 · **Rastro no app.** Toda ação vinda do celular entra na timeline da sessão e nas Atividades com "via Telegram", e o aviso no app (`AlertNotice`) mostra "Aprovado pelo celular: Ada · SPEC-073". No Início, um cartão "Decidido de longe" lista o que foi feito desde a última vez que a janela teve foco.
- R20 · **O banco guarda só o vínculo.** Uma tabela `RemoteMessages` liga o id da mensagem no Telegram ao pedido (`AlertTarget`), com o estado e quem resolveu. O texto da mensagem não é guardado. Migração v42 (a próxima livre).

## Decisões

- D1 · **O canal é adaptador.** O núcleo fala com uma interface `NotifyChannel`; o Telegram é a primeira implementação. Nenhum estado mora no Telegram: o histórico do chat é descartável.
- D2 · **Bot da pessoa, sem servidor.** Cada pessoa cria o próprio bot no @BotFather. Nada passa por um servidor do Promptorium; o app chama `api.telegram.org` direto, por long polling.
- D3 · **Só com o app aberto.** Não há daemon, serviço do sistema nem webhook. Com o app fechado, não há avisos, e o app diz isso ao fechar.
- D4 · **Só leitura e decisão.** Pelo celular a pessoa decide o que já está pedido. Não cria sessão, spec, issue ou commit, e não vê código.
- D5 · **Sem dependência nova de HTTP.** O cliente usa o `HttpClient` do `dart:io`; o chaveiro usa o pacote `dbus` que já existe (SPEC-086).

## Perguntas em aberto

- P1 · **Onde guardar o token?**
  - a) Secret Service pelo DBus (`org.freedesktop.secrets`, GNOME Keyring e KWallet), e, sem chaveiro, recusar e explicar. **Recomendada.**
  - b) Secret Service e, sem chaveiro, um arquivo `0600` em `~/.config/promptorium/` com aviso.
  - c) Um arquivo `0600` sempre.
- P2 · **Quanto do pedido vai na mensagem?**
  - a) O tipo do pedido, a spec e a etapa, e o comando cortado em 80 caracteres e mascarado. **Recomendada.**
  - b) Só o tipo e a spec ("Ada precisa de você na SPEC-073"), e o detalhe no app.
  - c) O pedido inteiro, mascarado.
- P3 · **Quando avisar por padrão?**
  - a) "Só quando estou longe": janela sem foco há 10 min ou tela bloqueada. **Recomendada.**
  - b) "Só no modo fora", ligado à mão.
  - c) Sempre, junto com a notificação do sistema.
- P4 · **Aprovar ferramentas de risco pelo celular?**
  - a) Sim, só "permitir uma vez"; "Sempre permitir" fica no app. **Recomendada.**
  - b) Sim, mas `Bash` com `rm`, `git push --force` ou fora do workspace pede "Abrir no app".
  - c) Não: aprovações só mostram "Ver no app".
- P5 · **Vários PCs com o mesmo bot?**
  - a) Um bot por máquina; o segundo app avisa e para (R6). **Recomendada.**
  - b) Um bot para várias máquinas, com o nome da máquina em cada mensagem e um só fazendo polling.

## Fora do escopo

- Outros canais (e-mail, ntfy, Slack, Discord, WhatsApp): só a interface fica pronta.
- Servidor, webhook ou serviço que rode com o app fechado.
- Grupos, tópicos e mais de uma pessoa no mesmo bot.
- Iniciar trabalho pelo celular: nova sessão, nova spec, VIBE, "Corrigir agora".
- Mandar arquivos, imagens, diffs ou o robô como imagem.
- Voz (o ditado da SPEC-087 não vale aqui).

## Design

- **Canal:** `lib/core/channels/notify_channel.dart` com a interface `NotifyChannel` (`start`, `stop`, `send(OutgoingAlert) → ChannelMessageRef`, `update(ref, OutgoingAlert)`, `close(ref, String estado)`, `Stream<IncomingReply> replies`, `ChannelStatus status`) e os modelos neutros `OutgoingAlert` (id, tipo, título, linha, ações) e `IncomingReply` (ref, ação ou texto, remetente).
- **Telegram:** `lib/core/channels/telegram/`:
  - `telegram_api.dart`: `getMe`, `getUpdates`, `sendMessage`, `editMessageText`, `answerCallbackQuery`, `deleteMessage`, com `HttpClient` e `callback_data` curto (`<id do aviso>:<ação>`, até 64 bytes);
  - `telegram_channel.dart`: o polling, o `offset`, a fila de 1 msg/s, o 409 e o filtro do chat pareado;
  - `telegram_pairing.dart`: o código, a validade e as tentativas.
- **Chaveiro:** `lib/core/system/secret_store.dart`, no Secret Service pelo `dbus`, no mesmo estilo de `lib/core/system/desktop_notifications.dart`.
- **Núcleo:** `lib/features/remote/`:
  - `remote_alerts.dart`: escuta `agentRequestsProvider` e o inbox (`lib/features/home/home_inbox.dart`), reaproveita o planejador contra spam de `lib/features/notifications/agent_alerts.dart` (`AlertsMemory`) e decide "estou longe" com `windowActiveProvider`;
  - `remote_actions.dart`: traduz `IncomingReply` para `SessionManager.approve`/`deny` (`lib/features/sessions/session_manager.dart`), `SpecRunner.recheck`/`fixGate` (`lib/features/board/spec_runner.dart`), `stopActivity` e a pausa (`lib/features/activities/activity_actions.dart`, `automation_pause.dart`), sempre conferindo o pedido antes (R16);
  - `remote_text.dart`: monta o texto e passa pelo `SecretScanner` (`lib/core/secrets/secret_scanner.dart`).
- **Abrir no app:** "Ver no app" e "Abrir no app" só marcam o pedido; quando a janela ganha foco, `openAlertTarget` (`lib/features/notifications/alert_target.dart`) leva até ele.
- **Telas:** `lib/features/settings/remote_view.dart`, entrada nova em `settings_sections.dart`; cartão "Decidido de longe" no Início; item "Modo fora" no menu da bandeja (`lib/core/tray_service.dart`).
- **Banco:** tabela `RemoteMessages` (canal, `message_id`, alvo, estado, resolvido por, datas) e as chaves `celular.*` no `app_settings` (eventos, modo, minutos, `chat_id`, `user id`, `offset`). Migração v42 em `lib/data/db/migrations.dart`.
- **Mock:** canvas no Claude Design, a desenhar e validar antes de implementar.

## Telas

A desenhar no canvas:

1. Configurações › Celular, desligado: o passo a passo do @BotFather e o campo do token.
2. Pareamento: o código de 6 dígitos, o tempo restante e "aguardando /parear".
3. Configurações › Celular, conectado: bot e chat, eventos, quando avisar, ignoradas, teste e "Desconectar"; e o estado "sem conexão" e "ligado em outra máquina".
4. No Telegram, os avisos: aprovação com Permitir/Recusar; pergunta com as opções; etapa parada no gate; resumo de três agentes; varredura de bugs; commit bloqueado só com "Ver no app".
5. No Telegram, depois da resposta: a mesma mensagem editada ("✓ Permitido pelo celular às 12:26", "Resolvido no app às 12:31"), o `force_reply` do texto livre e o "Parece ter um segredo".
6. No Telegram, os comandos: `/status`, `/fora`, `/ajuda`, e "Promptorium fechado: avisos pausados".
7. No app, de volta: o cartão "Decidido de longe" no Início, a linha "via Telegram" na timeline e o "Modo fora" na bandeja.

## Tarefas

- T1 · **Canal e chaveiro** (R2, R5, R6, D1, D5): `NotifyChannel`, `secret_store.dart`, a API e o canal do Telegram com polling, fila e 409. Verificar: testes com um servidor HTTP falso (polling, `offset`, espera crescente, 409, limite de 1 msg/s) e do chaveiro com um DBus falso.
- T2 · **Pareamento e filtro** (R3, R4). Verificar: testes de código certo, vencido, errado cinco vezes, grupo recusado e mensagem de outro chat ignorada.
- T3 · **Avisos** (R7–R12, R17, R20): `remote_alerts.dart`, `remote_text.dart`, tabela e migração (a próxima versão livre). Verificar: testes de "estou longe", contra spam com edição, resumo, máscara de segredo e teste da migração.
- T4 · **Respostas** (R13–R16, R18, R19): `remote_actions.dart`, comandos e o rastro. Verificar: testes de cada linha da tabela do R14 com `SessionManager` e `SpecRunner` falsos, pedido já resolvido, texto com segredo e nenhuma ação dupla.
- T5 · **Telas** (R1, R19): Configurações › Celular, cartão do Início e bandeja. Verificar: testes de widget de cada estado.
- T6 · **Ponta a ponta** no app compilado, com dados isolados e um bot de teste real, pilotado com xdotool, e o guia de uso. Verificar: prints do app e do chat, e relatório.

## Critérios de aceite

- [ ] O token fica no chaveiro e não aparece no banco, no `app_settings`, no `config.yml` nem nos logs.
- [ ] Só o chat e o usuário pareados conseguem acionar o app; outra conta é ignorada.
- [ ] Com a janela sem foco há 10 min, uma aprovação chega no Telegram; com a janela em foco, não chega.
- [ ] "Permitir" no celular libera a sessão, a mensagem vira "✓ Permitido pelo celular" e a timeline mostra "via Telegram".
- [ ] Uma pergunta respondida pela opção ou por texto chega ao agente como se fosse respondida na janela.
- [ ] Uma etapa parada no gate aceita "Tentar de novo", "Corrigir o gate" e "Parar a spec" pelo celular.
- [ ] Um pedido resolvido na janela deixa a mensagem sem botões, e um toque atrasado responde "Já resolvido no app".
- [ ] Nenhuma mensagem leva diff, código ou segredo sem máscara; um texto com segredo vindo do celular não chega ao agente.
- [ ] Com o app fechado não há polling, e o chat recebeu "avisos pausados".
- [ ] Um segundo app com o mesmo token para e avisa, sem roubar as respostas.
