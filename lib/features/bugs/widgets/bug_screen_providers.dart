// SPEC-117 T3 · What the screens of the bug finder watch. Everything comes
// from the contract's providers (T1, T2, T4); the two hooks at the end are
// where the config of T1/T5 plugs in.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database.dart' show Workspace;
import '../bug_contract.dart';

/// The history of a workspace (R1), newest first.
final bugScansProvider = FutureProvider.autoDispose.family<List<BugScan>, int>(
  (ref, workspaceId) =>
      ref.watch(bugStoreProvider).scans(workspaceId, limit: 20),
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

// --- hooks for T1 / T5 ------------------------------------------------------------

/// The focuses marked when the form opens (R3: saved per project in
/// `bugs.focos`). TODO(SPEC-117 T1): read `BugsConfig.focos` from the
/// project config; until then, [BugFocus.defaults].
final bugDefaultFocusesProvider = Provider.family<List<BugFocus>, String>(
  (ref, workspacePath) => BugFocus.defaults,
);

/// "Rodar sozinho" (R21): reads and writes `bugs.agendar`.
abstract class BugScheduleSetting {
  BugSchedule read(String workspacePath);
  Future<void> write(String workspacePath, BugSchedule schedule);
}

/// TODO(SPEC-117 T5): write `bugs.agendar` in `.promptorium/config.yml`
/// (and read it back). Until then the choice lives in memory.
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
  (ref) => MemoryBugScheduleSetting(),
);
