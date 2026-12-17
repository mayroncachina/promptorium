import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/code/worktree_terminal.dart';
import 'package:promptorium/features/sessions/widgets/session_terminal.dart';

/// SPEC-133: "Apagar projeto" closes the Código terminals in the project
/// first; a shell whose folder is there blocks the Recycle Bin on Windows.
void main() {
  test('closeWithin closes the terminals at or under the folder only', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(worktreeTerminalsProvider.notifier);
    n.state = {
      for (final p in ['/ws/app', '/ws/app/pacote', '/ws/app-2', '/wt/x'])
        p: SessionTerminal(p),
    };
    await n.closeWithin('/ws/app');
    expect(c.read(worktreeTerminalsProvider).keys, ['/ws/app-2', '/wt/x']);
  });
}
