# Bug finder

A aba **Projeto › Bugs** faz um code review do código que já está na main, procurando defeitos, sem spec nenhuma. O agente só lê: ele não escreve no repositório. O que ele acha fica numa tabela, e você decide o que vira issue, correção, débito ou spec.

## Procurar

- **Onde:** o repositório inteiro, uma pasta, as mudanças desde uma tag ou commit, ou os arquivos de uma spec. A tela diz quantos arquivos e linhas entram. O que está em `bugs.ignorar` no `.promptorium/config.yml` fica de fora.
- **Procurar:** os focos (concorrência e async, nulos e limites, erros engolidos, recursos não liberados, segurança, lógica e casos de borda, desempenho). Desempenho vem desligado. O padrão de um projeto fica em `bugs.focos`.
- **Profundidade:** **Rápida** faz um passe só com todos os focos, sem conferência. **Padrão** faz um passe por foco e depois um passe que tenta derrubar cada suspeita. **Profunda** lê mais em volta.
- **Provar:** para cada achado alto ou crítico, escreve um teste que falha hoje, numa worktree descartável, e confere se ele passa com a correção. Precisa de `testes:` no `config.yml` (ex.: `testes: "python3 -m unittest {arquivo}"`). Sem ele, a opção fica desligada e diz por quê.
- **Agente:** a linha "Bug finder" em **Configurações › Modelo e consumo › Provedor por tipo**. O padrão é Claude Code com opus e esforço alto.
- **Teto:** o máximo de tokens da varredura (300 mil por padrão, ou `bugs.teto-tokens`). Ao bater o teto, a varredura para, guarda o que já foi conferido e lista as outras suspeitas como **Não conferidas**.

Antes de começar, a tela mostra a estimativa de tempo e de tokens. Ela costuma ficar abaixo do gasto real quando a prova está ligada.

## Em andamento

A barra mostra a etapa (mapear, caçar, conferir, provar), o foco da vez e o que o agente está lendo. As suspeitas aparecem na lista assim que surgem. A riscada foi derrubada pela conferência. Você pode sair da tela: a varredura segue, e o sino avisa no fim. **Parar** guarda o que já foi conferido.

## Achados

A tabela tem gravidade, confiança e issue, com filtros por gravidade e por estado (novos, com issue, descartados). Achado de baixa confiança aparece apagado. O painel ao lado conta os achados por foco, diz quantas suspeitas a conferência derrubou (**Ver por quê** mostra o motivo de cada uma) e quais achados já tinham issue.

O detalhe mostra o que acontece, como reproduzir, o trecho do código, a correção sugerida e o teste que prova, com a linha do erro de hoje.

Na varredura seguinte do mesmo escopo, o mesmo bug é reconhecido pela impressão digital (arquivo, símbolo, foco e título). Ele mantém a issue, o descarte ou a correção em andamento. Se o agente escreveu o título de outro jeito, o app procura um achado anterior do mesmo arquivo e símbolo com título parecido. O que não voltou aparece como "não encontrado de novo".

## O que fazer com um achado

- **Criar issue:** abre a issue no GitHub ou no GitLab (o remote `origin`, com `gh` ou `glab`), uma por achado ou uma agrupada. A issue leva as labels `bug`, `bug-finder` e a gravidade, um marcador oculto e o link para as linhas fixado no SHA. Se já existe uma issue parecida, o diálogo avisa e oferece **Comentar na #N**. O selo da issue segue o estado: fechada como concluída, o achado fica resolvido; fechada como não planejada (no GitLab, com uma das `labels-cancelada`), o achado é descartado.
- **Corrigir agora:** abre uma sessão numa worktree nova `fix/bug-…`, com o achado, a correção e o teste no prompt. O PR sai pelo Review.
- **Virar débito:** abre o registro de débito já preenchido. Você revisa antes de salvar.
- **Virar uma spec:** com vários achados marcados, cria uma spec do tipo `correcao`, um requisito por achado.
- **Descartar:** pergunta o motivo (falso positivo, não vale a pena, já sabia) e grava em `.promptorium/bugs-descartados.yml`. Commite esse arquivo para o time não rever o mesmo achado. **Desfazer descarte** tira a linha.

## Rodar sozinho

No painel **Rodar sozinho**: **Desligado**, **Toda semana** ou **Após merge na main** (grava `bugs.agendar`). A agendada roda só com o app aberto, na profundidade rápida e sem prova, e olha só as mudanças: desde a última agendada, ou as do merge. Se a semanal ficou para trás com o app fechado, ela roda na próxima abertura, com um aviso. O sino só toca quando aparece um achado alto ou crítico com confiança média ou alta.
