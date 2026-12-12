# Canvas da SPEC-124 (cópia arquivada)

Cópia dos arquivos do canvas do Claude Design, de 12/12/2026, validado pelo usuário em 12/12/2026:
<https://claude.ai/artifact/5x5tSJ7AskoZVV8cetAHTd>.

| Arquivo | Artboard | PNG |
|---|---|---|
| `project/Main.dc.html` | 1 · Prompt › Comparar: dois lados prontos, Pedir parecer com estimativa e peso | `../1-prompt-pedir-parecer.png` |
| `project/Selo.dc.html` | 2 · Prompt: parecer chegou, selo Juiz recomenda B · alta | `../2-prompt-selo-do-juiz.png` |
| `project/Painel.dc.html` | 3 · Prompt › Ver parecer: critérios, ordem sorteada, aviso Claude × Codex | `../3-prompt-ver-parecer.png` |
| `project/Duelo.dc.html` | 4 · Quadro › Comparar A/B: sugestão Tentativas parecidas | `../4-quadro-sugestao-do-juiz.png` |
| `project/DueloParecer.dc.html` | 5 · Quadro: parecer por critério de aceite, gate, diff, segurança e custo | `../5-quadro-parecer-por-criterio.png` |
| `project/Parcial.dc.html` | 6 · Quadro: parecer parcial e o juiz divergiu da medida | `../6-quadro-parecer-parcial.png` |
| `project/Dupla.dc.html` | 7 · Leitura dupla discordante: empate só na faixa, confiança baixa | `../7-leitura-dupla-empate.png` |
| `project/Provedores.dc.html` | 8 · Configurações › Provedores: linha Juiz da comparação com as opções do juiz | `../8-provedores-linha-juiz.png` |
| `project/Autopilot.dc.html` | 9 · Autopilot parado com o parecer pronto (ilustrativo) | `../9-autopilot-parecer-pronto.png` |
| `project/Estados.dc.html` | 10 · Estados: desabilitado, lendo, gate vermelho, reaberto | `../10-estados-do-juiz.png` |

`Shell.dc.html` é a moldura do app (com o ícone do Prompt); `app.css` e `gate.css` vêm do canvas da SPEC-118; `judge.css` traz o selo do juiz, os vereditos por critério (atende, não atende, não dá para saber), a marca de medida, a divergência e o parcial. `Main.dc.html` e `Duelo.dc.html` têm a prop `estado` e são reaproveitados pelos artboards 2, 3 e 5. Ajustes da validação (decisões D9–D11 da spec): empate só na faixa do juiz; as opções do juiz ficam na linha "Juiz da comparação" de Provedores (sem seção Comparar); a tela do Autopilot é ilustrativa. PNGs gerados com Chrome headless, 1366×768.
