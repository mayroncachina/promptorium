import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../app_shutdown.dart';
import 'update_check.dart';
import '../process/platform_process.dart';

/// Picks the package of a release for this system (SPEC-131 R1). Linux:
/// `.deb` when [preferDeb] (pkexec is available), `.tar.gz` otherwise,
/// falling back to the other format. Windows: only the
/// `-windows-x64.zip`. Null when the release has no compatible asset, never
/// the package of another system.
ReleaseAsset? pickAsset(
  List<ReleaseAsset> assets, {
  bool preferDeb = true,
  bool? windows,
}) {
  ReleaseAsset? find(bool Function(String name) ok) {
    for (final a in assets) {
      if (ok(a.name.toLowerCase())) return a;
    }
    return null;
  }

  if (windows ?? Platform.isWindows) {
    return find((n) => n.endsWith('-windows-x64.zip'));
  }
  final deb = find((n) => n.endsWith('.deb')),
      tar = find((n) => n.endsWith('.tar.gz'));
  return preferDeb ? (deb ?? tar) : (tar ?? deb);
}

/// What the card says when the release has no package for this system.
String noPackageMessage({bool? windows}) => (windows ?? Platform.isWindows)
    ? 'Nenhum pacote compatível com o Windows.'
    : 'Nenhum pacote compatível com o Linux.';

final _debName = RegExp(r'^promptorium_[0-9][\w.+~-]*_amd64\.deb$');
final _tarName = RegExp(r'^promptorium-[0-9][\w.+~-]*-linux-x64\.tar\.gz$');
final _zipName = RegExp(r'^promptorium-[0-9][\w.+~-]*-windows-x64\.zip$');

/// Throws [FileSystemException] unless [asset] is a package this app ships:
/// an `https://github.com/.../releases/download/...` URL whose last segment is
/// the asset name, and a name matching the `.deb` / `.tar.gz` / `.zip`
/// patterns.
void validateAsset(ReleaseAsset asset) {
  final uri = Uri.tryParse(asset.url);
  if (uri == null || uri.scheme != 'https') {
    throw FileSystemException('Download recusado: só HTTPS (${asset.url}).');
  }
  if (uri.host != 'github.com') {
    throw FileSystemException(
      'Download recusado: host ${uri.host} não é github.com.',
    );
  }
  final segs = uri.pathSegments;
  if (!segs.contains('releases') ||
      !segs.contains('download') ||
      segs.last != asset.name) {
    throw FileSystemException(
      'Download recusado: URL fora do padrão (${asset.url}).',
    );
  }
  if (!_debName.hasMatch(asset.name) &&
      !_tarName.hasMatch(asset.name) &&
      !_zipName.hasMatch(asset.name)) {
    throw FileSystemException(
      'Download recusado: nome de pacote inesperado (${asset.name}).',
    );
  }
}

bool _trustedRedirect(Uri u) =>
    u.scheme == 'https' &&
    (u.host == 'github.com' ||
        u.host.endsWith('.github.com') ||
        u.host.endsWith('.githubusercontent.com'));

/// One step of a download. [file] is set only on the last event.
@immutable
class DownloadProgress {
  const DownloadProgress({required this.received, this.total, this.file});

  final int received;

  /// Null when the server didn't send a length.
  final int? total;
  final File? file;

  /// 0..1, or null when the total is unknown.
  double? get fraction =>
      total == null || total! <= 0 ? null : (received / total!).clamp(0.0, 1.0);
}

/// The launcher of the new copy didn't start (SPEC-070 R4): nothing was
/// closed, and the installed version opens on the next start.
class RelaunchFailed implements Exception {
  const RelaunchFailed(this.cause);

  final Object cause;

  @override
  String toString() => 'o lançador não iniciou: $cause';
}

class UpdateInstaller {
  /// A download silent for this long has failed.
  static const stallTimeout = Duration(seconds: 30);

  /// Where the `.deb` installs the app.
  static const debExecutable = '/opt/promptorium/promptorium';

  /// How long the launcher waits for this process to end (R3).
  static const relaunchWait = Duration(seconds: 30);

  const UpdateInstaller({
    this.tempRoot,
    this.skipUrlCheck = false,
    this.executable,
    this.logger,
    this.forWindows,
  });

  /// Tests: the system to update as (default: this one).
  final bool? forWindows;

  /// Whether this copy updates the Windows way (`.zip`, PowerShell helper).
  bool get windows => forWindows ?? Platform.isWindows;

  /// Where each step of the update is written (R5). Default: stdout, which
  /// the desktop session sends to the `journalctl`.
  final void Function(String message)? logger;

  void log(String message) => (logger ?? debugPrint)(message);

  /// Tests only: lets the download talk to a local http server.
  @visibleForTesting
  final bool skipUrlCheck;

  /// Where the fresh download directory is created (default: system temp).
  final Directory? tempRoot;

  /// The running executable (default: [Platform.resolvedExecutable]).
  final String? executable;

  String get _executable => executable ?? Platform.resolvedExecutable;

  /// Whether the update should be the `.deb`: only when this copy is the
  /// one the `.deb` installs (`/opt/promptorium`) and `pkexec` exists. A
  /// copy extracted elsewhere (`~/.local/share/promptorium/app`) gets the
  /// `.tar.gz` over itself: the `.deb` would install a second copy in /opt
  /// and the restart would open this old one again.
  Future<bool> prefersDeb() async =>
      !windows &&
      _executable.startsWith('/opt/promptorium/') &&
      await hasPkexec();

  /// Whether `pkexec` is on the PATH (needed to install a `.deb`).
  Future<bool> hasPkexec() async {
    try {
      return (await Process.run('which', ['pkexec'])).exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Installs the downloaded [file], records the version for the next start
  /// ([markInstalled], R6), then restarts on the installed copy ([restart]).
  /// Throws (before closing anything) when the installation fails, and
  /// [RelaunchFailed] when the launcher doesn't start: the version is put in
  /// place anyway ([applyStaged]) and the app stays open. [onInstalled] runs
  /// once the package is installed.
  Future<void> installAndRestart(
    File file, {
    required String version,
    required AppShutdown shutdown,
    Future<void> Function()? markInstalled,
    void Function()? onInstalled,
  }) async {
    await install(file);
    log('atualização: instalado');
    try {
      await markInstalled?.call();
    } catch (e) {
      log('atualização: marca da versão: $e');
    }
    onInstalled?.call();
    // Only the directory [download] created, never a package from elsewhere.
    final dl = file.parent.path;
    final downloadDir = p.basename(dl).startsWith('promptorium-update-')
        ? dl
        : '';
    try {
      await restart(
        executable: relaunchExecutable(file),
        version: version,
        shutdown: shutdown,
        downloadDir: downloadDir,
      );
    } on RelaunchFailed {
      // Without the launcher, the staged copy goes in place here, so closing
      // and opening the app by hand opens the new version (R4).
      await applyStaged();
      if (downloadDir.isNotEmpty) await _deleteDownload(downloadDir);
      rethrow;
    }
  }

  /// The directory of this copy (the one the `.tar.gz` updates).
  String get appDir => File(_executable).parent.path;

  /// Where the `.tar.gz` is extracted before it replaces [appDir] (R11).
  String get stagingDir => '$appDir.next';

  /// The copy [stagingDir] replaced, kept until the next update (R11).
  String get previousDir => '$appDir.prev';

  /// Puts the extracted copy in place of this one: [appDir] becomes
  /// [previousDir] and [stagingDir] becomes [appDir]. Nothing to do without
  /// a staged copy. Used when the launcher, which normally does it after
  /// this process ends, didn't start (R4, R11).
  Future<void> applyStaged() async {
    final next = Directory(stagingDir);
    if (!next.existsSync()) return;
    try {
      final prev = Directory(previousDir);
      if (await prev.exists()) await prev.delete(recursive: true);
      await Directory(appDir).rename(previousDir);
      try {
        await next.rename(appDir);
      } catch (_) {
        await Directory(previousDir).rename(appDir);
        rethrow;
      }
      log('atualização: versão nova no lugar ($appDir)');
    } catch (e) {
      log('atualização: não deu para trocar as pastas: $e');
    }
  }

  static Future<void> _deleteDownload(String dir) async {
    try {
      await Directory(dir).delete(recursive: true);
    } catch (_) {}
  }

  /// The executable the installation of [package] updated: the `.deb` puts
  /// it in /opt/promptorium, the `.tar.gz` over this copy (R3).
  String relaunchExecutable(File package) =>
      package.path.toLowerCase().endsWith('.deb') ? debExecutable : _executable;

  /// The launcher of the new copy (R3): a shell of its own session waits up
  /// to [relaunchWait] for [pid] to end, then opens [executable]. Its lines
  /// go to the journal as `promptorium-update`.
  ///
  /// - [pid] still alive after the wait gets SIGTERM, then SIGKILL: two
  ///   copies never share the database (R3);
  /// - a staged copy ([staging]) replaces [appDir], the old one becoming
  ///   `<appDir>.prev` (R11);
  /// - [downloadDir] is deleted (R12);
  /// - the new copy's output goes to the journal (`systemd-cat`) or, without
  ///   it, to `promptorium.log` in `$XDG_STATE_HOME/promptorium`: a detached
  ///   process has it on /dev/null (R8).
  List<String> relaunchCommand(
    int pid,
    String executable, {
    String version = '',
    String appDir = '',
    String staging = '',
    String downloadDir = '',
  }) {
    final tenths = relaunchWait.inMilliseconds ~/ 100;
    const script = r'''
say() {
  if command -v logger >/dev/null 2>&1; then
    logger -t promptorium-update -- "$1"
  fi
}
pid=$1 exe=$2 version=$3 app=$4 next=$5 dl=$6 tenths=$7 i=0
while kill -0 "$pid" 2>/dev/null; do
  if [ "$i" -ge "$tenths" ]; then
    say "o app antigo ($pid) ainda está aberto; encerrando"
    kill -TERM "$pid" 2>/dev/null
    sleep 2
    kill -KILL "$pid" 2>/dev/null
    sleep 0.2
    break
  fi
  sleep 0.1
  i=$((i + 1))
done
if [ -n "$next" ] && [ -d "$next" ]; then
  rm -rf "$app.prev"
  if mv "$app" "$app.prev"; then
    if mv "$next" "$app"; then
      say "versão nova no lugar ($app)"
    else
      say "não deu para pôr a versão nova no lugar; voltando"
      mv "$app.prev" "$app"
    fi
  else
    say "não deu para trocar as pastas ($app)"
  fi
fi
[ -n "$dl" ] && rm -rf "$dl"
say "abrindo a ${version:-versão nova} ($exe)"
if command -v systemd-cat >/dev/null 2>&1; then
  exec systemd-cat -t promptorium "$exe"
fi
log="${XDG_STATE_HOME:-$HOME/.local/state}/promptorium"
mkdir -p "$log"
exec "$exe" >>"$log/promptorium.log" 2>&1
''';
    return [
      'setsid',
      'sh',
      '-c',
      script,
      'promptorium-update',
      '$pid',
      executable,
      version,
      appDir,
      staging,
      downloadDir,
      '$tenths',
    ];
  }

  /// The PowerShell helper of the Windows update (SPEC-131 R5), run with
  /// [windowsRelaunchCommand]: waits up to `wait` seconds for `procId` to
  /// end (then ends it), renames `app` to `app.prev` and `next` to `app`
  /// (retrying while Windows still holds the files; undoing on failure),
  /// deletes `dl`, opens `exe` and deletes itself.
  static const windowsRelaunchScript = r'''
param(
  [int]$procId, [string]$exe, [string]$version, [string]$app,
  [string]$next, [string]$dl, [int]$wait
)
$deadline = (Get-Date).AddSeconds($wait)
while (Get-Process -Id $procId -ErrorAction SilentlyContinue) {
  if ((Get-Date) -gt $deadline) {
    Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    break
  }
  Start-Sleep -Milliseconds 100
}
function Rename-Retry([string]$from, [string]$to) {
  for ($i = 0; $i -lt 40; $i++) {
    try {
      Rename-Item -LiteralPath $from -NewName (Split-Path $to -Leaf) -ErrorAction Stop
      return $true
    } catch { Start-Sleep -Milliseconds 250 }
  }
  return $false
}
if ($next -and (Test-Path -LiteralPath $next)) {
  $prev = "$app.prev"
  if (Test-Path -LiteralPath $prev) {
    Remove-Item -LiteralPath $prev -Recurse -Force -ErrorAction SilentlyContinue
  }
  if (Rename-Retry $app $prev) {
    if (-not (Rename-Retry $next $app)) {
      Rename-Retry $prev $app | Out-Null
    }
  }
}
if ($dl) { Remove-Item -LiteralPath $dl -Recurse -Force -ErrorAction SilentlyContinue }
Start-Process -FilePath $exe
Remove-Item -LiteralPath $PSCommandPath -Force -ErrorAction SilentlyContinue
''';

  /// `powershell -File <script> …` of [windowsRelaunchScript].
  List<String> windowsRelaunchCommand(
    String script,
    int pid,
    String executable, {
    String version = '',
    String appDir = '',
    String staging = '',
    String downloadDir = '',
  }) => [
    'powershell',
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'Bypass',
    '-WindowStyle',
    'Hidden',
    '-File',
    script,
    '-procId',
    '$pid',
    '-exe',
    executable,
    '-version',
    version,
    '-app',
    appDir,
    '-next',
    staging,
    '-dl',
    downloadDir,
    '-wait',
    '${relaunchWait.inSeconds}',
  ];

  /// The environment of the launcher: this one, without the `PROMPTORIUM_*`
  /// variables of this run (R3).
  static Map<String, String> relaunchEnvironment(Map<String, String> env) => {
    for (final e in env.entries)
      if (!e.key.startsWith('PROMPTORIUM_')) e.key: e.value,
  };

  /// Starts [command] detached from this process.
  @protected
  Future<void> startLauncher(List<String> command) async {
    await Process.start(
      command.first,
      command.sublist(1),
      mode: ProcessStartMode.detached,
      environment: relaunchEnvironment(Platform.environment),
      includeParentEnvironment: false,
      // Never inside the app folder: on Windows the helper renames it.
      workingDirectory: Directory.systemTemp.path,
    );
  }

  /// Starts the launcher of [executable], then stops the app through
  /// [shutdown] and exits (R2). Without the launcher nothing is closed:
  /// [RelaunchFailed]. A copy staged in [stagingDir] goes in place, and
  /// [downloadDir] is deleted, once this process ends (R11, R12).
  Future<void> restart({
    required String executable,
    required String version,
    required AppShutdown shutdown,
    String downloadDir = '',
  }) async {
    // The .tar.gz and the .zip update this copy; the .deb, /opt.
    final staged = executable == _executable;
    try {
      if (windows) {
        // SPEC-131 R5: a PowerShell helper swaps the folders once this
        // process is gone (Windows does not let an open .exe be replaced).
        final script = File(
          p.join(Directory.systemTemp.path, 'promptorium-update.ps1'),
        );
        await script.writeAsString(windowsRelaunchScript);
        await startLauncher(
          windowsRelaunchCommand(
            script.path,
            pid,
            executable,
            version: version,
            appDir: staged ? appDir : '',
            staging: staged ? stagingDir : '',
            downloadDir: downloadDir,
          ),
        );
      } else {
        await startLauncher(
          relaunchCommand(
            pid,
            executable,
            version: version,
            appDir: staged ? appDir : '',
            staging: staged ? stagingDir : '',
            downloadDir: downloadDir,
          ),
        );
      }
    } catch (e) {
      log('atualização: o lançador não iniciou: $e');
      throw RelaunchFailed(e);
    }
    log('atualização: lançador iniciado');
    await shutdown.exitProcess(log: (m) => log('atualização: $m'));
  }

  /// `.deb`: `pkexec apt install`; `.tar.gz`: extracted over the executable's
  /// directory when it is writable.
  Future<void> install(File file) async {
    final name = file.path.toLowerCase();
    if (name.endsWith('.deb')) {
      if (!await hasPkexec()) {
        throw const FileSystemException(
          'pkexec não encontrado; não dá para instalar o .deb.',
        );
      }
      final r = await Process.run('pkexec', [
        'apt',
        'install',
        '-y',
        file.path,
      ]);
      if (r.exitCode != 0) {
        throw ProcessException(
          'pkexec',
          ['apt', 'install'],
          '${r.stderr}'.trim(),
          r.exitCode,
        );
      }
    } else if (name.endsWith('.tar.gz')) {
      // Extracted beside this copy, not over it: the open app keeps its own
      // files, and the old copy stays as `.prev` (R11).
      final dir = Directory(appDir);
      if (!await _writable(dir) || !await _writable(dir.parent)) {
        throw FileSystemException(
          'Sem permissão de escrita em ${dir.parent.path}.',
        );
      }
      final staging = Directory(stagingDir);
      if (await staging.exists()) await staging.delete(recursive: true);
      await staging.create();
      // The archive has a single top-level directory (see scripts/package.sh).
      final r = await Process.run('tar', [
        '-xzf',
        file.path,
        '-C',
        staging.path,
        '--strip-components=1',
      ]);
      final exe = File('${staging.path}/${_executable.split('/').last}');
      if (r.exitCode != 0 || !await exe.exists()) {
        await staging.delete(recursive: true).catchError((_) => staging);
        throw ProcessException(
          'tar',
          ['-xzf'],
          r.exitCode != 0
              ? '${r.stderr}'.trim()
              : 'o pacote não tem ${exe.path.split('/').last}',
          r.exitCode,
        );
      }
    } else if (name.endsWith('.zip')) {
      // SPEC-131 R4: the Windows .zip, extracted in Dart (no tar/unzip),
      // beside this copy like the .tar.gz.
      final dir = Directory(appDir);
      if (!await _writable(dir) || !await _writable(dir.parent)) {
        throw FileSystemException(
          'Sem permissão de escrita em ${dir.parent.path}. Não dá para '
          'atualizar sozinho: baixe a versão nova pela página da release.',
        );
      }
      final staging = Directory(stagingDir);
      if (await staging.exists()) await staging.delete(recursive: true);
      await staging.create();
      final exeName = p.basename(_executable);
      try {
        await extractZip(file, staging.path);
        if (!await File(p.join(staging.path, exeName)).exists()) {
          throw FileSystemException('o pacote não tem $exeName');
        }
      } catch (_) {
        await staging.delete(recursive: true).catchError((_) => staging);
        rethrow;
      }
    } else {
      throw const FileSystemException('Formato de pacote não suportado.');
    }
  }

  /// Extracts the `.zip` [file] into [dest]. The package has the files at
  /// the top (`Compress-Archive …\Release\*`); a single top folder is
  /// stripped too. Entries that would land outside [dest] (`..`, absolute
  /// paths) and links are refused.
  static Future<void> extractZip(File file, String dest) async {
    final input = InputFileStream(file.path);
    try {
      final archive = ZipDecoder().decodeStream(input);
      final names = [
        for (final e in archive)
          e.name.replaceAll(r'\', '/').replaceFirst(RegExp(r'^\./'), ''),
      ];
      final tops = {
        for (final n in names)
          if (n.isNotEmpty) n.split('/').first,
      };
      final strip =
          tops.length == 1 &&
          names.every((n) => n.isEmpty || n.contains('/') || n.endsWith('/'));
      final root = p.normalize(p.absolute(dest));
      for (final (i, entry) in archive.indexed) {
        var name = names[i];
        if (strip) name = name.split('/').skip(1).join('/');
        if (name.isEmpty) continue;
        if (entry.isSymbolicLink) {
          throw FileSystemException('Link no pacote recusado: ${entry.name}');
        }
        final target = p.normalize(p.join(root, name));
        if (p.isAbsolute(name) || !p.isWithin(root, target)) {
          throw FileSystemException('Caminho fora da pasta: ${entry.name}');
        }
        if (!entry.isFile) {
          await Directory(target).create(recursive: true);
          continue;
        }
        await File(target).parent.create(recursive: true);
        await File(target).writeAsBytes(entry.content, flush: true);
      }
    } finally {
      await input.close();
    }
  }

  /// Opens [url] in the browser (the release page, the links of Sobre).
  /// Errors only log.
  Future<void> openReleasePage(String url) async {
    try {
      if (Platform.isWindows) {
        await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
      } else {
        await Process.run(systemOpener, openArgs(url));
      }
    } catch (e) {
      debugPrint('abrir $url: $e');
    }
  }

  static Future<bool> _writable(Directory dir) async {
    try {
      final probe = await File('${dir.path}/.promptorium-write-test').create();
      await probe.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// GETs [uri], following redirects by hand so every hop stays on https and
  /// on GitHub's hosts (the release CDN is `*.githubusercontent.com`).
  Future<HttpClientResponse> _open(HttpClient client, Uri uri) async {
    client.autoUncompress = false;
    for (var hop = 0; hop < 5; hop++) {
      final req = await client.getUrl(uri)
        ..followRedirects = false;
      req.headers.set('User-Agent', 'promptorium');
      final res = await req.close();
      if (res.isRedirect) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        final next = loc == null ? null : uri.resolve(loc);
        if (next == null || (!skipUrlCheck && !_trustedRedirect(next))) {
          throw FileSystemException('Redirecionamento recusado: $loc.');
        }
        uri = next;
        continue;
      }
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}', uri: uri);
      }
      return res;
    }
    throw const FileSystemException('Redirecionamentos demais.');
  }

  /// Lowercase hex digest from the release's `<name>.sha256`, or null when the
  /// release doesn't publish one.
  Future<String?> _expectedSha256(
    HttpClient client,
    ReleaseAsset asset,
    List<ReleaseAsset> releaseAssets,
  ) async {
    for (final a in releaseAssets) {
      if (a.name != '${asset.name}.sha256') continue;
      if (!skipUrlCheck) {
        final uri = Uri.tryParse(a.url);
        if (uri == null || uri.scheme != 'https' || uri.host != 'github.com') {
          throw FileSystemException('Download recusado: ${a.url}.');
        }
      }
      final res = await _open(client, Uri.parse(a.url));
      final body = await res.transform(utf8.decoder).join();
      final m = RegExp(r'\b[0-9a-fA-F]{64}\b').firstMatch(body);
      if (m == null) {
        throw FileSystemException('Arquivo ${a.name} inválido.');
      }
      return m.group(0)!.toLowerCase();
    }
    return null;
  }

  /// Downloads [asset] into a new, empty temporary directory, emitting
  /// progress; the last event carries the file. [releaseAssets] is searched for
  /// a `<name>.sha256` to check the digest. Aborts (deleting the download,
  /// throwing [FileSystemException]) when the URL, the name, the size or the
  /// digest doesn't check out. Cancelling the subscription deletes it too, by
  /// the next chunk or by [stallTimeout].
  Stream<DownloadProgress> download(
    ReleaseAsset asset, {
    List<ReleaseAsset> releaseAssets = const [],
  }) async* {
    if (!skipUrlCheck) validateAsset(asset);
    final root = tempRoot ?? Directory.systemTemp;
    final dir = await root.createTemp('promptorium-update-');
    final file = File('${dir.path}/${asset.name.split('/').last}');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    var delivered = false;
    try {
      final expectedSha = await _expectedSha256(client, asset, releaseAssets);
      final res = await _open(client, Uri.parse(asset.url));
      final total = res.contentLength >= 0 ? res.contentLength : null;
      final sink = file.openWrite();
      final digestOut = _DigestSink();
      final digest = crypto.sha256.startChunkedConversion(digestOut);
      var received = 0;
      try {
        yield DownloadProgress(received: 0, total: total);
        await for (final chunk in res.timeout(stallTimeout)) {
          sink.add(chunk);
          digest.add(chunk);
          received += chunk.length;
          yield DownloadProgress(received: received, total: total);
        }
      } finally {
        await sink.close();
      }
      digest.close();
      final want = asset.size ?? total;
      if (want != null && received != want) {
        throw FileSystemException(
          'Tamanho do download não confere ($received de $want bytes).',
        );
      }
      if (expectedSha != null && digestOut.hex != expectedSha) {
        throw const FileSystemException('SHA-256 do download não confere.');
      }
      delivered = true;
      yield DownloadProgress(received: received, total: total, file: file);
    } finally {
      // `finally` and not `catch`: a cancelled subscription ends the generator
      // at a `yield`, without an exception.
      client.close(force: true);
      if (!delivered) {
        await dir.delete(recursive: true).catchError((_) => dir);
      }
    }
  }
}

final updateInstallerProvider = Provider<UpdateInstaller>(
  (ref) => const UpdateInstaller(),
);

class _DigestSink implements Sink<crypto.Digest> {
  String? hex;

  @override
  void add(crypto.Digest data) => hex = data.toString();

  @override
  void close() {}
}
