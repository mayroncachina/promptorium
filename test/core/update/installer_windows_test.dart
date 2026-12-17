import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:promptorium/core/update/installer.dart';
import 'package:promptorium/core/update/update_check.dart';

ReleaseAsset _a(String n) => ReleaseAsset(
  name: n,
  url: 'https://github.com/o/r/releases/download/v1/$n',
);

/// A `.zip` like the release's (`Compress-Archive Release\*`).
File _zip(String dir, Map<String, String> files, {String name = 'p.zip'}) {
  final archive = Archive();
  for (final e in files.entries) {
    final bytes = e.value.codeUnits;
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  final f = File(p.join(dir, name));
  f.writeAsBytesSync(ZipEncoder().encode(archive));
  return f;
}

void main() {
  group('SPEC-131 · atualização no Windows', () {
    final release = [
      _a('promptorium_0.34.0_amd64.deb'),
      _a('promptorium-0.34.0-linux-x64.tar.gz'),
      _a('promptorium-0.34.0-windows-x64.zip'),
    ];

    test('R1: Windows picks only the .zip; Linux never the .zip', () {
      expect(
        pickAsset(release, windows: true)!.name,
        'promptorium-0.34.0-windows-x64.zip',
      );
      expect(
        pickAsset(release, windows: false)!.name,
        'promptorium_0.34.0_amd64.deb',
      );
      expect(pickAsset(release.take(2).toList(), windows: true), isNull);
      expect(noPackageMessage(windows: true), contains('Windows'));
    });

    test('R1: the .zip of the release passes the download check', () {
      validateAsset(release.last);
      expect(
        () => validateAsset(_a('promptorium-0.34.0-windows-arm64.zip')),
        throwsA(isA<FileSystemException>()),
      );
    });

    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('upd-win');
    });
    tearDown(() => root.delete(recursive: true));

    test('R4: extracts the files at the top of the .zip', () async {
      final zip = _zip(root.path, {
        'promptorium.exe': 'novo',
        'data/flutter_assets/a.txt': 'a',
      });
      final dest = p.join(root.path, 'out');
      await UpdateInstaller.extractZip(zip, dest);
      expect(File(p.join(dest, 'promptorium.exe')).readAsStringSync(), 'novo');
      expect(
        File(p.join(dest, 'data', 'flutter_assets', 'a.txt')).existsSync(),
        isTrue,
      );
    });

    test('R4: a single top folder is stripped', () async {
      final zip = _zip(root.path, {
        'promptorium-0.34.0/promptorium.exe': 'novo',
        'promptorium-0.34.0/x.dll': 'dll',
      });
      final dest = p.join(root.path, 'out');
      await UpdateInstaller.extractZip(zip, dest);
      expect(File(p.join(dest, 'promptorium.exe')).existsSync(), isTrue);
    });

    test('R4: an entry outside the folder is refused', () async {
      final zip = _zip(root.path, {
        'promptorium.exe': 'novo',
        '../fora.txt': 'x',
      });
      await expectLater(
        UpdateInstaller.extractZip(zip, p.join(root.path, 'out')),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(p.join(root.path, 'fora.txt')).existsSync(), isFalse);
    });

    test(
      'R4: install puts the .zip in <app>.next, the open copy stays',
      () async {
        final app = Directory(p.join(root.path, 'Promptorium'))..createSync();
        File(p.join(app.path, 'promptorium.exe')).writeAsStringSync('velho');
        final zip = _zip(root.path, {
          'promptorium.exe': 'novo',
        }, name: 'promptorium-0.34.0-windows-x64.zip');
        final installer = UpdateInstaller(
          executable: p.join(app.path, 'promptorium.exe'),
          forWindows: true,
        );
        expect(await installer.prefersDeb(), isFalse);
        await installer.install(zip);
        expect(
          File(p.join(app.path, 'promptorium.exe')).readAsStringSync(),
          'velho',
        );
        expect(
          File(p.join(installer.stagingDir, 'promptorium.exe'))
              .readAsStringSync(),
          'novo',
        );
      },
    );

    test('R4: a .zip without the executable leaves nothing behind', () async {
      final app = Directory(p.join(root.path, 'Promptorium'))..createSync();
      File(p.join(app.path, 'promptorium.exe')).writeAsStringSync('velho');
      final zip = _zip(root.path, {'outro.exe': 'x'});
      final installer = UpdateInstaller(
        executable: p.join(app.path, 'promptorium.exe'),
        forWindows: true,
      );
      await expectLater(
        installer.install(zip),
        throwsA(isA<FileSystemException>()),
      );
      expect(Directory(installer.stagingDir).existsSync(), isFalse);
    });

    test('R5: the PowerShell helper gets every value as a parameter', () {
      final cmd = const UpdateInstaller().windowsRelaunchCommand(
        r'C:\Temp\promptorium-update.ps1',
        4242,
        r'D:\Programas\Promptorium\promptorium.exe',
        version: '0.34.0',
        appDir: r'D:\Programas\Promptorium',
        staging: r'D:\Programas\Promptorium.next',
        downloadDir: r'C:\Temp\promptorium-update-x',
      );
      expect(cmd.take(9), [
        'powershell',
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        r'C:\Temp\promptorium-update.ps1',
      ]);
      Map<String, String> params() {
        final m = <String, String>{};
        for (var i = 9; i < cmd.length; i += 2) {
          m[cmd[i]] = cmd[i + 1];
        }
        return m;
      }

      expect(params(), {
        '-procId': '4242',
        '-exe': r'D:\Programas\Promptorium\promptorium.exe',
        '-version': '0.34.0',
        '-app': r'D:\Programas\Promptorium',
        '-next': r'D:\Programas\Promptorium.next',
        '-dl': r'C:\Temp\promptorium-update-x',
        '-wait': '30',
      });
      // Swaps only after the old process is gone, and undoes on failure.
      const s = UpdateInstaller.windowsRelaunchScript;
      expect(
        s.indexOf('Get-Process'),
        lessThan(s.indexOf('Rename-Retry \$app')),
      );
      expect(s, contains('Rename-Retry \$prev \$app'));
    });
  });
}
