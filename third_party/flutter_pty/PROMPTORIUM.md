# flutter_pty 0.4.2 · fork do Promptorium (SPEC-140 R4)

Cópia do pacote publicado [flutter_pty 0.4.2](https://pub.dev/packages/flutter_pty)
(licença MIT, ver `LICENSE`), ligada por `dependency_overrides` no
`pubspec.yaml` do app. Só `src/flutter_pty_win.c` muda; o Dart e o código
Linux/macOS são os do pacote original.

Correções no Windows:

- Caminhos, argumentos e ambiente em UTF-8 viram UTF-16 com
  `MultiByteToWideChar` (antes, byte a byte: acentos quebravam).
- A linha de comando é o argv com aspas pelas regras do `CommandLineToArgvW`,
  sem repetir o executável (antes saía `claude claude --resume <id>`).
- Sem o `Sleep(1000)` antes do `CreateProcessW`.
- As pontas do pipe que o console guarda são fechadas, e o
  `ClosePseudoConsole` roda quando o processo termina, então a saída fecha.
- Código de saída com sinal (NTSTATUS como `int` negativo, igual ao
  `Process.exitCode`).

Remover este diretório e o override quando a correção entrar no pacote.
