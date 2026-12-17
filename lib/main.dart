import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/app_instance.dart';
import 'data/db/app_database.dart' show databaseDirectory;
import 'core/app_shutdown.dart';
import 'core/claude/usage_poller.dart';
import 'core/providers/quota_source.dart';
import 'core/dev/dev_server.dart';
import 'core/dev/preview_browser.dart';
import 'core/git/git_service.dart';
import 'core/perf/frame_monitor.dart';
import 'core/system/window_bounds.dart';
import 'core/tray_backend_native.dart';
import 'core/tray_service.dart';
import 'features/sessions/codex_workspace_release.dart';
import 'features/activities/quota_forecast.dart';
import 'features/cost/quota_ruler.dart';
import 'features/board/autopilot.dart';
import 'features/board/spec_runner.dart';
import 'features/automations/automation_engine.dart';
import 'features/home/tray_radar.dart';
import 'features/notifications/agent_alerts.dart';
import 'features/notifications/need_alerts.dart';
import 'features/repository/graph/commit_model_badge.dart';
import 'features/repository/graph/graph_tab.dart' show graphAuthorBadgeProvider;
import 'features/review/pr_babysitter.dart';
import 'features/sessions/restore/restore_service.dart'
    show restoreServiceProvider;
import 'features/sessions/session_manager.dart';
import 'ui/theme/tokens.dart';

/// Kept for the app's lifetime: the native icon goes away with its wrapper.
TrayService? _tray;

/// The lock of the data folder, held while the app runs (SPEC-136).
AppInstance? appInstance;

Future<void> main([List<String> args = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();

  // window_manager 0.5 quick start:
  // ~/.pub-cache/hosted/pub.dev/window_manager-0.5.2/README.md ("Usage").
  await windowManager.ensureInitialized();

  // SPEC-136: one copy per data folder. Checked before the window shows
  // (a second window would flash) and before the database and the startup
  // steps — their cleanup of orphan processes would end the live sessions
  // of the copy already open.
  final (:open, :instance) = await _singleInstance(args);
  if (!open) exit(0);

  // The window must fit the screen's usable area, also on Windows with a
  // small screen or a high scale, where 1440×900 / 1100×700 overflow it and
  // block Maximize (SPEC-114).
  final area = await _primaryVisibleArea();
  final bounds = initialWindowBounds(area?.size, area?.origin);
  final windowOptions = WindowOptions(
    size: bounds.size,
    minimumSize: bounds.minimumSize,
    center: bounds.position == null,
    backgroundColor: AppColors.backgroundSolid,
    title: 'Promptorium',
  );
  windowManager.waitUntilReadyToShow(windowOptions, () async {
    final position = bounds.position;
    if (position != null) await windowManager.setPosition(position);
    await windowManager.show();
    await windowManager.focus();
  });

  // Closing the window must not leave `claude` processes orphaned: intercept
  // the close (window_manager 0.5.2 `setPreventClose` + `onWindowClose`), stop every
  // session process / PTY, then destroy the window.
  final container = ProviderContainer(
    overrides: [
      // The model of the agents' commits beside the author (SPEC-045 R9).
      graphAuthorBadgeProvider.overrideWithValue(commitModelBadge),
    ],
  );
  // A worktree that goes away (merge, discard) stops its development server
  // first (SPEC-051 R5).
  // Its restore points go with it (SPEC-084 R13).
  GitService.beforeRemoveWorktree = (path) => Future.wait([
    container.read(devServerRegistryProvider).stopWorktree(path),
    container.read(previewBrowserProvider).close(path),
    container
        .read(restoreServiceProvider)
        .dropWorktree(path)
        .catchError((Object e) => debugPrint('pontos de $path: $e')),
  ]);
  await windowManager.setPreventClose(true);
  final closeHandler = _CloseHandler(container);
  windowManager.addListener(closeHandler);
  // A second copy asked for the window (SPEC-136 R2): bring it to the
  // front, also from the tray, with a notice.
  void showRequested(List<String> requestArgs) {
    unawaited(() async {
      if (await windowManager.isMinimized()) await windowManager.restore();
      await windowManager.show();
      await windowManager.focus();
      container.read(secondLaunchNoticeProvider.notifier).bump();
      if (requestArgs.isNotEmpty) {
        debugPrint('segunda abertura com argumentos: $requestArgs');
      }
    }());
  }

  appInstance = instance;
  if (instance != null) {
    instance.onShowRequest = showRequested;
    for (List<String>? r; (r = instance.takePending()) != null;) {
      showRequested(r!);
    }
  }
  // Tray icon on Linux (SPEC-020): show/hide the window; "Sair" takes the
  // same path as closing it. Without a tray it only logs (R7).
  _tray = TrayService(
    isLinux: Platform.isLinux,
    backend: NativeTrayBackend.new,
    window: const WindowManagerTrayWindow(),
    onQuit: closeHandler.close,
    onItem: (id) => openRadarItem(container, id),
  );
  unawaited(_tray!.start());
  // The radar on the tray (SPEC-041): the listener also keeps it alive while
  // the window is hidden.
  container.listen(
    trayRadarProvider,
    (_, radar) => _tray?.update(radar.status),
    fireImmediately: true,
  );
  // SPEC-086: the notification with the robot when an agent needs the
  // person and the window is in the background (lifecycle `resumed` = in
  // front: focused, not minimized, not hidden).
  // The binding keeps the listener for the app's lifetime.
  AppLifecycleListener(
    onStateChange: (s) => container
        .read(windowActiveProvider.notifier)
        .set(s == AppLifecycleState.resumed),
  );
  container.listen(agentAlertsProvider, (_, _) {});
  // SPEC-123 R16: the band 2 and the critical findings, without a robot.
  container.listen(needAlertsProvider, (_, _) {});
  // SPEC-096 R15: leaving a workspace ends its idle Codex processes.
  container.listen(codexWorkspaceReleaseProvider, (_, _) {});
  // SPEC-076 R7: the readings of the quota feed the forecast from now on.
  container.read(quotaSamplesProvider);
  // SPEC-081 R3: and the ruler of the cost per spec.
  container.read(quotaRulerProvider);
  // Plan usage in the footer: `claude -p /usage` costs no tokens.
  final usage = container.read(usagePollerProvider);
  unawaited(usage.refresh());
  Timer.periodic(const Duration(minutes: 5), (_) => usage.refresh());
  // SPEC-097 R1, P1: the Codex quota without a turn, at start and every 5
  // minutes while the Codex is active or running.
  container.read(codexQuotaProvider);
  final codexQuota = container.read(codexQuotaPollerProvider);
  unawaited(codexQuota.start());
  Timer.periodic(const Duration(minutes: 5), (_) => codexQuota.tick());
  // Idle sessions (no activity for the configured time) free their process.
  Timer.periodic(const Duration(minutes: 1), (_) {
    container.read(sessionManagerProvider.notifier).closeIdle();
    // Scheduled autopilots (F17).
    container.read(autopilotProvider.notifier).scheduleTick();
    // "Retomar quando renovar" (SPEC-109 R8).
    container.read(specRunnerProvider).resumeDue();
  });
  // PRs under "Acompanhar PR" (F16).
  Timer.periodic(
    const Duration(minutes: 2),
    (_) => container.read(prBabysitterProvider.notifier).tick(),
  );

  // SPEC-120 R7: the automations by event, at start (the recovery of what
  // happened with the app closed, R8) and on a timer. The engine also ticks
  // the `bugs.agendar` not converted to rules yet (SPEC-117 R21, D7).
  unawaited(container.read(automationEngineProvider).start());

  // Frame timings to a file, only with PROMPTORIUM_QUADROS (SPEC-049 R7).
  FrameMonitor.fromEnvironment();

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const PromptoriumApp(),
    ),
  );
}

/// Whether this copy opens, with the lock of the data folder; it closes
/// when another copy answered or the person cancelled (SPEC-136 R1–R4).
Future<({bool open, AppInstance? instance})> _singleInstance(
  List<String> args,
) async {
  const close = (open: false, instance: null);
  final Directory dir;
  final AppInstance? first;
  try {
    dir = await databaseDirectory();
    first = await AppInstance.tryAcquire(dir);
  } catch (e) {
    // No data folder or no lock: the startup shows the folder's error.
    debugPrint('trava de instância indisponível — $e');
    return (open: true, instance: null);
  }
  if (first != null) return (open: true, instance: first);
  final asked = await askFirstInstance(dir, args);
  if (asked.result == SecondInstance.shown) return close;
  // R4: the other copy holds the lock but does not answer.
  final closeOther = await _askFrozen();
  if (!closeOther || asked.pid == null || asked.pid == pid) return close;
  Process.killPid(asked.pid!, ProcessSignal.sigkill);
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final again = await AppInstance.tryAcquire(dir);
    if (again != null) return (open: true, instance: again);
  }
  return close;
}

/// "O Promptorium parece travado" (SPEC-136 R4): true = close the other
/// copy and open this one.
Future<bool> _askFrozen() async {
  final answer = Completer<bool>();
  await windowManager.waitUntilReadyToShow(
    const WindowOptions(
      size: Size(460, 220),
      center: true,
      backgroundColor: AppColors.backgroundSolid,
      title: 'Promptorium',
    ),
    () async {
      await windowManager.show();
      await windowManager.focus();
    },
  );
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'O Promptorium parece travado',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              const Text(
                'Outra cópia está aberta e não respondeu. Fechar a outra '
                'encerra as sessões dela.',
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => answer.complete(false),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => answer.complete(true),
                    child: const Text('Fechar a outra e abrir'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
  final close = await answer.future;
  if (close) await windowManager.hide();
  return close;
}

/// The window's close button goes through [AppShutdown], like the tray's
/// "Sair" and the update (SPEC-070 R2).
class _CloseHandler with WindowListener {
  _CloseHandler(this.container);

  final ProviderContainer container;

  @override
  void onWindowClose() => close();

  Future<void> close() => container.read(appShutdownProvider).closeWindow();
}

/// Usable area (without the taskbar) of the primary display, in logical
/// pixels; `null` when it cannot be read, so the window opens as before
/// (SPEC-114 R1, R6).
Future<({Size? size, Offset? origin})?> _primaryVisibleArea() async {
  try {
    final display = await screenRetriever.getPrimaryDisplay();
    return (size: display.visibleSize, origin: display.visiblePosition);
  } catch (_) {
    return null;
  }
}
