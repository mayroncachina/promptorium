import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/process/platform_process.dart';

void main() {
  group('Windows browser (SPEC-139 R1)', () {
    const env = {
      'ProgramFiles': r'C:\Program Files',
      'ProgramFiles(x86)': r'C:\Program Files (x86)',
      'LOCALAPPDATA': r'C:\Users\ana\AppData\Local',
      'PATH': '',
    };

    test('Chrome before Edge in the default folders', () {
      expect(windowsBrowserCandidates(env), [
        r'C:\Program Files\Google\Chrome\Application\chrome.exe',
        r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
        r'C:\Users\ana\AppData\Local\Google\Chrome\Application\chrome.exe',
        r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
        r'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
      ]);
    });

    test('only Edge installed: Edge', () async {
      const edge =
          r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe';
      final found = await findWindowsBrowser(
        environment: env,
        exists: (f) => f == edge,
        run: (_, _) async => ProcessResult(1, 1, '', ''),
      );
      expect(found, edge);
    });

    test('registry App Paths as the last resort', () async {
      const chrome = r'E:\Apps\Chrome\chrome.exe';
      final found = await findWindowsBrowser(
        environment: env,
        exists: (f) => f == chrome,
        run: (_, args) async => args[1].contains('chrome.exe')
            ? ProcessResult(
                1,
                0,
                '\r\nHKEY_LOCAL_MACHINE\\...\\chrome.exe\r\n'
                    '    (Padrão)    REG_SZ    "$chrome"\r\n',
                '',
              )
            : ProcessResult(1, 1, '', ''),
      );
      expect(found, chrome);
    });

    test('nothing installed: null', () async {
      final found = await findWindowsBrowser(
        environment: env,
        exists: (_) => false,
        run: (_, _) async => ProcessResult(1, 1, '', ''),
      );
      expect(found, isNull);
    });
  });

  group('loopbackPortFree (SPEC-139 R3)', () {
    test('busy on 127.0.0.1', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      expect(await loopbackPortFree(s.port), isFalse);
      await s.close();
    });

    test('busy only on ::1', () async {
      ServerSocket s;
      try {
        s = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          0,
          v6Only: true,
        );
      } on SocketException {
        markTestSkipped('sem IPv6 aqui');
        return;
      }
      expect(await loopbackPortFree(s.port), isFalse);
      await s.close();
      expect(await loopbackPortFree(s.port), isTrue);
    });
  });
}
