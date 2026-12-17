import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'claude_args.dart';
import 'claude_event.dart';
import 'context_usage.dart';
import '../process/platform_process.dart';

/// `Process.start` signature subset, injected so tests can fake the CLI.
typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

Future<Process> _defaultStarter(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
}) => startCli(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  environment: environment,
);

/// An image sent with a message (`image` content block, base64).
@immutable
class ImagePart {
  const ImagePart({required this.mediaType, required this.base64, this.name});

  /// `image/png`, `image/jpeg`, `image/gif` or `image/webp`.
  final String mediaType;
  final String base64;

  /// File name (display only).
  final String? name;
}

/// A long-lived `claude -p` stream-json session (plano, Fases 0.2 / 0.3).
///
/// stdout is parsed line by line into [events]; stderr goes to [logs]. The
/// stdin stays open until [stop] (closing it early makes the CLI abort
/// pending permission prompts).
///
/// [events] closes when stdout ends or, at the latest, [stdoutGrace] after
/// the process exits: a child left behind (MCP server, hook, background
/// shell) inherits the pipes and would keep them open forever, and the
/// session would look alive with a dead process.
class ClaudeProcess {
  ClaudeProcess._(
    this._process,
    this.executable,
    this.args, {
    Duration stdoutGrace = const Duration(seconds: 2),
  }) {
    _events = StreamController<ClaudeEvent>.broadcast(onListen: _flush);
    _logs = StreamController<String>.broadcast();
    _stdoutSub = _process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onLine, onDone: _onStdoutDone, onError: _onStreamError);
    _stderrSub = _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          _log,
          onError: _onStreamError,
          onDone: () {
            if (!_stderrDone.isCompleted) _stderrDone.complete();
          },
        );
    // Broken pipe after exit must not crash the app.
    _process.stdin.done.catchError((Object e) {
      _log('stdin: $e');
    });
    _exitCode = _process.exitCode.then((code) {
      _exited = true;
      return code;
    });
    unawaited(
      _exitCode.then((_) async {
        try {
          await _outputDone.future.timeout(stdoutGrace);
        } on TimeoutException {
          _log('stdout ainda aberto após a saída do claude; encerrando');
          await _stdoutSub.cancel();
          await _stderrSub.cancel();
          await _finish();
        }
      }),
    );
  }

  /// Starts `executable ...options.toArgs()` in [workingDirectory].
  ///
  /// [executable] should come from the startup check (see
  /// `claudeExecutableProvider` in `claude_cli.dart`).
  static Future<ClaudeProcess> start(
    ClaudeOptions options, {
    required String workingDirectory,
    String executable = 'claude',
    Map<String, String>? environment,
    ProcessStarter? starter,
    Duration stdoutGrace = const Duration(seconds: 2),
  }) async {
    final args = options.toArgs();
    final process = await (starter ?? _defaultStarter)(
      executable,
      args,
      workingDirectory: workingDirectory,
      environment: environment,
    );
    return ClaudeProcess._(process, executable, args, stdoutGrace: stdoutGrace);
  }

  final Process _process;
  final String executable;
  final List<String> args;

  late final StreamController<ClaudeEvent> _events;
  late final StreamController<String> _logs;
  late final StreamSubscription<String> _stdoutSub;

  /// Completed when stderr ends (it usually closes before stdout).
  final _stderrDone = Completer<void>();
  late final StreamSubscription<String> _stderrSub;
  late final Future<int> _exitCode;
  bool _exited = false;
  bool _stdinClosed = false;
  final _outputDone = Completer<void>();
  Future<void> _writes = Future.value();

  /// Events received before the first listener (delivered on listen).
  final List<ClaudeEvent> _backlog = [];

  /// Inputs of unanswered permission requests (used as `updatedInput`).
  final Map<String, Map<String, dynamic>> _pending = {};

  int get pid => _process.pid;

  /// Parsed stdout lines (broadcast). Closes when stdout ends.
  Stream<ClaudeEvent> get events => _events.stream;

  /// stderr lines and internal warnings (broadcast).
  Stream<String> get logs => _logs.stream;

  Future<int> get exitCode => _exitCode;

  bool get isRunning => !_exited;

  /// Permission requests still waiting for [allow] / [deny].
  Iterable<String> get pendingRequestIds => _pending.keys;

  /// Sends a user message; with [images] the content is a list of blocks
  /// (images first, then the text).
  Future<void> send(String text, {List<ImagePart> images = const []}) =>
      _write({
        'type': 'user',
        'message': {
          'role': 'user',
          'content': images.isEmpty
              ? text
              : [
                  for (final i in images)
                    {
                      'type': 'image',
                      'source': {
                        'type': 'base64',
                        'media_type': i.mediaType,
                        'data': i.base64,
                      },
                    },
                  {'type': 'text', 'text': text},
                ],
        },
        'parent_tool_use_id': null,
      });

  /// Approves a `can_use_tool` request. [updatedInput] defaults to the
  /// original tool input; pass one of the request's `permissionSuggestions`
  /// in [updatedPermissions] for "Sempre permitir".
  Future<void> allow(
    String requestId, {
    Map<String, dynamic>? updatedInput,
    List<Object?>? updatedPermissions,
  }) {
    final input = updatedInput ?? _pending[requestId] ?? const {};
    _pending.remove(requestId);
    return _write(
      controlResponse(requestId, {
        'behavior': 'allow',
        'updatedInput': input,
        'updatedPermissions': ?updatedPermissions,
      }),
    );
  }

  /// Denies a `can_use_tool` request; [message] is shown to the model.
  Future<void> deny(String requestId, String message) {
    _pending.remove(requestId);
    return _write(
      controlResponse(requestId, {'behavior': 'deny', 'message': message}),
    );
  }

  int _controlSeq = 0;

  /// Changes the permission mode of the live process
  /// (`control_request` `set_permission_mode`; verified on CLI 2.1.302,
  /// docs/pesquisa/hooks-settings-stream-json.md §2).
  Future<void> setPermissionMode(ClaudePermissionMode mode) => _write({
    'type': 'control_request',
    'request_id': 'promptorium-mode-${++_controlSeq}',
    'request': {'subtype': 'set_permission_mode', 'mode': mode.cliFlag},
  });

  /// Asks for the context usage (`get_context_usage`, `detail: summary`):
  /// no model turn (SPEC-087 R12). The answer arrives in [events] as an
  /// [UnknownEvent] of type [contextUsageType]; an error answer is dropped.
  Future<void> requestContextUsage() =>
      _write(contextUsageRequest('$contextUsageRequestPrefix${++_controlSeq}'));

  /// `control_response` envelope (plano, Fase 0.3).
  @visibleForTesting
  static Map<String, dynamic> controlResponse(
    String requestId,
    Map<String, dynamic> response,
  ) => {
    'type': 'control_response',
    'response': {
      'subtype': 'success',
      'request_id': requestId,
      'response': response,
    },
  };

  /// SIGTERM, then SIGKILL if the process is still alive after [timeout].
  Future<int> stop({Duration timeout = const Duration(seconds: 5)}) async {
    if (!_exited) {
      _process.kill(ProcessSignal.sigterm);
      try {
        await _exitCode.timeout(timeout);
      } on TimeoutException {
        _log('claude não encerrou após SIGTERM; enviando SIGKILL');
        _process.kill(ProcessSignal.sigkill);
      }
    }
    final code = await _exitCode;
    await _closeStdin();
    return code;
  }

  // --- internals -------------------------------------------------------------

  Future<void> _write(Map<String, dynamic> message) {
    final line = '${jsonEncode(message)}\n';
    // Serialized: IOSink forbids writes while a flush is pending.
    return _writes = _writes.then((_) async {
      if (_exited || _stdinClosed) {
        _log('stdin fechada; mensagem descartada');
        return;
      }
      try {
        _process.stdin.add(utf8.encode(line));
        await _process.stdin.flush();
      } catch (e) {
        _log('stdin: $e');
      }
    });
  }

  Future<void> _closeStdin() async {
    if (_stdinClosed) return;
    _stdinClosed = true;
    await _writes;
    try {
      await _process.stdin.close();
    } catch (_) {
      // already broken
    }
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    for (final event in ClaudeEvent.parseLine(line)) {
      switch (event) {
        case PermissionRequest(:final requestId, :final input):
          _pending[requestId] = input;
        case ControlCancel(:final requestId):
          _pending.remove(requestId);
        case UnknownEvent(:final json) when _isContextAnswer(json):
          final r = json['response'] as Map;
          final usage = r['subtype'] == 'success' && r['response'] is Map
              ? contextUsageEvent(
                  Map<String, dynamic>.from(r['response'] as Map),
                )
              : null;
          if (usage == null) {
            _log('get_context_usage: ${r['error'] ?? 'resposta inesperada'}');
          } else {
            _emit(UnknownEvent(usage));
          }
          continue;
        default:
          break;
      }
      _emit(event);
    }
  }

  static bool _isContextAnswer(Map<String, dynamic> j) =>
      j['type'] == 'control_response' &&
      j['response'] is Map &&
      '${(j['response'] as Map)['request_id']}'.startsWith(
        contextUsageRequestPrefix,
      );

  void _emit(ClaudeEvent event) {
    if (_events.hasListener) {
      _events.add(event);
    } else {
      _backlog.add(event);
    }
  }

  void _flush() {
    if (_backlog.isEmpty) return;
    final copy = List.of(_backlog);
    _backlog.clear();
    copy.forEach(_events.add);
  }

  void _onStreamError(Object e) => _log('stream: $e');

  void _log(String line) {
    if (!_logs.isClosed) _logs.add(line);
  }

  Future<void> _onStdoutDone() async {
    // `asFuture` on a subscription that already finished never completes
    // (SPEC-071 R13): wait on a flag set by stderr's own onDone instead.
    await _stderrDone.future;
    await _stdoutSub.cancel();
    await _finish();
  }

  /// Closes [events] (once): stdout ended, or the grace after exit ran out.
  Future<void> _finish() async {
    if (_outputDone.isCompleted) return;
    _outputDone.complete();
    await _events.close();
    await _exitCode;
    await _closeStdin();
    await _logs.close();
  }
}
