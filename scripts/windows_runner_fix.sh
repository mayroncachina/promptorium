#!/usr/bin/env bash
# Ajustes no runner do Windows gerado pelo `flutter create` (o repositório
# não versiona windows/). Idempotente; falha se o modelo do Flutter mudou,
# para o ajuste não sumir em silêncio.
#
# SPEC-129 · travamento ao fechar: o window_manager fecha com
# PostQuitMessage e o controlador do Flutter é destruído em ~FlutterWindow
# enquanto o Windows ainda manda mensagens à janela; o MessageHandler lê o
# ponteiro já liberado (0xC0000005 em flutter_windows.dll). Zerar o
# unique_ptr antes (reset) faz o MessageHandler ver nullptr.
set -euo pipefail
f="${1:-windows/runner/flutter_window.cpp}"
fixed='FlutterWindow::~FlutterWindow() { flutter_controller_ = nullptr; }'
if grep -qF "$fixed" "$f"; then
  echo "runner já ajustado: $f"
  exit 0
fi
if ! grep -qF 'FlutterWindow::~FlutterWindow() {}' "$f"; then
  echo "modelo inesperado em $f: ajuste o scripts/windows_runner_fix.sh" >&2
  exit 1
fi
sed -i 's/FlutterWindow::~FlutterWindow() {}/FlutterWindow::~FlutterWindow() { flutter_controller_ = nullptr; }/' "$f"
echo "runner ajustado: $f"
