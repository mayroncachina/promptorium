// SPEC-117 T3 · What the screens of the bug finder watch. Everything comes
// from the contract's providers (T1, T2, T4); the two hooks at the end are
// where the config of T1/T5 plugs in.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database.dart' show Workspace;
import '../../project/project_config.dart';
import '../bug_contract.dart';

/// A finding to open in Projeto › Bugs (the box "Para você", SPEC-123):
/// the workspace and the fingerprint. The tab takes it when it can see the
/// finding in a scan.
typedef BugFocusRequest = ({int workspaceId, String fingerprint});

class BugFocusRequests extends Notifier<BugFocusRequest?> {
  @override
  BugFocusRequest? build() => null;

  void request(BugFocusRequest r) => state = r;

  void clear() => state = null;
}

final bugFocusProvider = NotifierProvider<BugFocusRequests, BugFocusRequest?>(
  BugFocusRequests.new,
);

/// The history of a workspace (R1), newest first, live: a scan a rule or
/// the schedule started shows up at once (SPEC-120, N2 of the re-E2E).
final bugScansProvider = StreamProvider.autoDispose.family<List<BugScan>, int>(
  (ref, workspaceId) =>
      ref.watch(bugStoreProvider).watchScans(workspaceId, limit: 20),
);

/// One scan, live (header of the findings).
final bugScanProvider = StreamProvider.autoDispose.family<BugScan?, int>(
  (ref, scanId) => ref.watch(bugStoreProvider).watchScan(scanId),
);

/// The findings of a scan, live (R11, R13).
final bugFindingsProvider = StreamProvider.autoDispose
    .family<List<BugFinding>, int>(
      (ref, scanId) => ref.watch(bugStoreProvider).watchFindings(scanId),
    );

/// The suspicions the refuting pass knocked down ("Ver por quê", R6).
final bugRefutedProvider = FutureProvider.autoDispose
    .family<List<BugSuspicion>, int>(
      (ref, scanId) => ref.watch(bugStoreProvider).refuted(scanId),
    );

/// The suspicions a stop or the cap left unverified (R8).
final bugUnverifiedProvider = FutureProvider.autoDispose
    .family<List<BugSuspicion>, int>(
      (ref, scanId) => ref.watch(bugStoreProvider).unverified(scanId),
    );

/// The live progress of a running scan (R9).
final bugProgressProvider = StreamProvider.autoDispose
    .family<BugScanProgress, int>(
      (ref, scanId) => ref.watch(bugScanApiProvider).progress(scanId),
    );

/// Whether "Provar" can be on (R7): false when there is no test command or
/// the prover is not there.
final bugProverAvailableProvider = FutureProvider.autoDispose
    .family<bool, Workspace>((ref, ws) async {
      try {
        return await ref.watch(bugProverProvider).available(ws);
      } catch (_) {
        return false;
      }
    });

/// The estimate of a request (R8). Keyed by a [BugEstimateKey].
final bugEstimateProvider = FutureProvider.autoDispose
    .family<BugEstimate, BugEstimateKey>(
      (ref, key) => ref.watch(bugScanApiProvider).estimate(key.ws, key.request),
    );

/// [Workspace] + the parts of a [BugScanRequest] the estimate depends on.
class BugEstimateKey {
  const BugEstimateKey(this.ws, this.request);

  final Workspace ws;
  final BugScanRequest request;

  List<Object?> get _parts => [
    ws.id,
    request.scope,
    request.focuses.map((f) => f.key).join(','),
    request.depth,
    request.prove,
  ];

  @override
  bool operator ==(Object other) =>
      other is BugEstimateKey &&
      _parts.length == other._parts.length &&
      Iterable<int>.generate(_parts.length)
          .every((i) => _parts[i] == other._parts[i]);

  @override
  int get hashCode => Object.hashAll(_parts);
}

// --- config (bugs: in config.yml) ------------------------------------------------

/// The focuses marked when the form opens (R3: `bugs.focos`).
final bugDefaultFocusesProvider = Provider.family<List<BugFocus>, String>((
  ref,
  workspacePath,
) {
  try {
    final f = ProjectConfig.loadSync(workspacePath).bugs.focuses;
    return f.isEmpty ? BugFocus.defaults : f;
  } catch (_) {
    return BugFocus.defaults;
  }
});

/// "Rodar sozinho" (R21): reads and writes `bugs.agendar`.
abstract class BugScheduleSetting {
  BugSchedule read(String workspacePath);
  Future<void> write(String workspacePath, BugSchedule schedule);
}

/// [BugScheduleSetting] over `.promptorium/config.yml`.
class ConfigBugScheduleSetting implements BugScheduleSetting {
  const ConfigBugScheduleSetting();

  @override
  BugSchedule read(String workspacePath) {
    try {
      return ProjectConfig.loadSync(workspacePath).bugs.schedule;
    } catch (_) {
      return BugSchedule.off;
    }
  }

  @override
  Future<void> write(String workspacePath, BugSchedule schedule) {
    final c = ProjectConfig.loadSync(workspacePath);
    return ProjectConfig.save(
      workspacePath,
      c.copyWith(bugs: c.bugs.copyWith(schedule: schedule)),
    );
  }
}

/// Kept for tests.
class MemoryBugScheduleSetting implements BugScheduleSetting {
  final _values = <String, BugSchedule>{};

  @override
  BugSchedule read(String workspacePath) =>
      _values[workspacePath] ?? BugSchedule.off;

  @override
  Future<void> write(String workspacePath, BugSchedule schedule) async =>
      _values[workspacePath] = schedule;
}

final bugScheduleSettingProvider = Provider<BugScheduleSetting>(
  (ref) => const ConfigBugScheduleSetting(),
);

/// A scan asked from outside (SPEC-120 R15: "Produziu" in the history of the
/// rules): Projeto opens the Bugs tab and the tab opens the scan.
class BugsOpenScan extends Notifier<int?> {
  @override
  int? build() => null;

  void open(int scanId) => state = scanId;

  int? consume() {
    final id = state;
    if (id != null) state = null;
    return id;
  }
}

final bugsOpenScanProvider = NotifierProvider<BugsOpenScan, int?>(
  BugsOpenScan.new,
);
