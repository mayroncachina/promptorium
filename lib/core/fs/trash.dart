import 'dart:convert';
import 'dart:io';

/// Moving files to the system trash (SPEC-133 R1): `gio trash` on Linux,
/// the Recycle Bin through PowerShell on Windows. Same contract on both:
/// either the item can be restored from the trash, or nothing is removed
/// and [TrashException] says why (R4: never a permanent delete).

class TrashException implements Exception {
  const TrashException(this.message, {this.noTrash = false});
  final String message;

  /// The place has no trash (network share, pen drive): nothing was done.
  final bool noTrash;

  @override
  String toString() => message;
}

/// The name of the trash in the UI texts: "Lixeira" is the Windows name.
String trashName({bool? windows}) =>
    (windows ?? Platform.isWindows) ? 'Lixeira' : 'lixeira';

/// Exit code of [windowsTrashScript] when the drive has no Recycle Bin.
const windowsNoTrashExit = 3;

/// PowerShell that sends `$env:PROMPTORIUM_TRASH` to the Recycle Bin. The
/// path goes in the environment (no quoting). Only fixed drives have a
/// Recycle Bin: on a network share or a removable drive the
/// `SendToRecycleBin` of .NET deletes for good, so it exits
/// [windowsNoTrashExit] before touching anything.
const windowsTrashScript = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
trap { [Console]::Error.WriteLine($_.Exception.GetBaseException().Message); exit 1 }
$p = $env:PROMPTORIUM_TRASH
if (-not (Test-Path -LiteralPath $p)) { exit 0 }
$full = [System.IO.Path]::GetFullPath($p)
$root = [System.IO.Path]::GetPathRoot($full)
if ($root.StartsWith('\\')) { exit 3 }
$drive = New-Object System.IO.DriveInfo($root)
if ($drive.DriveType -ne [System.IO.DriveType]::Fixed) { exit 3 }
Add-Type -AssemblyName Microsoft.VisualBasic
$ui = [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs
$bin = [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
if (Test-Path -LiteralPath $full -PathType Container) {
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($full, $ui, $bin)
} else {
  [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($full, $ui, $bin)
}
''';

typedef TrashRun = Future<ProcessResult> Function(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
});

Future<ProcessResult> _run(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
}) => Process.run(
  executable,
  args,
  environment: environment,
  // The script writes UTF-8 (acentos da mensagem de erro).
  stdoutEncoding: const Utf8Codec(allowMalformed: true),
  stderrEncoding: const Utf8Codec(allowMalformed: true),
);

/// Moves [path] (file or folder) to the trash.
Future<void> moveToTrash(
  String path, {
  bool? windows,
  TrashRun run = _run,
}) async {
  final win = windows ?? Platform.isWindows;
  final name = trashName(windows: win);
  final ProcessResult r;
  try {
    r = win
        ? await run(
            'powershell',
            [
              '-NoProfile',
              '-NonInteractive',
              '-ExecutionPolicy',
              'Bypass',
              '-Command',
              windowsTrashScript,
            ],
            environment: {'PROMPTORIUM_TRASH': path},
          )
        : await run('gio', ['trash', '--', path]);
  } on ProcessException catch (e) {
    throw TrashException(
      'Não foi possível mover para a $name '
      '(${win ? 'PowerShell' : 'gio'} não encontrado): ${e.message}',
    );
  }
  if (win && r.exitCode == windowsNoTrashExit) {
    throw TrashException(
      'Este local não tem $name (unidade de rede ou removível): nada foi '
      'apagado. Apague pelo Explorador de Arquivos, se quiser.',
      noTrash: true,
    );
  }
  if (r.exitCode != 0) {
    final err = '${r.stderr}'.trim();
    throw TrashException(
      'Não foi possível mover para a $name'
      '${err.isEmpty ? '' : ': $err'}',
    );
  }
}
