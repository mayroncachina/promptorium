/// What the screens need to know about a session and the permission
/// levels (SPEC-118 R11): whether it runs in the "Por níveis" mode, the
/// classifier context of the session and the pattern of a "Sempre
/// permitir neste projeto".
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../features/project/project_config.dart';
import '../claude/claude_args.dart';
import '../claude/managed_hooks.dart';
import 'action_classifier.dart';
import 'command_checker.dart';
import 'permission_level.dart';
import 'permission_rules_store.dart';
import 'shell_parse.dart';

/// Whether the session [sessionId] runs in the "Por níveis" access mode
/// (R6): the single place the screens ask it. The session row keeps the
/// mode as `niveis` (T3); a session not loaded yet counts as not in it.
final usesPermissionLevelsProvider = Provider.family<bool, String>(
  (ref, sessionId) =>
      ref
          .watch(sessionPermissionsProvider(sessionId))
          .value
          ?.session
          .permissionMode ==
      ClaudePermissionMode.levels.cliValue,
);

/// The user's home (for `~`, `~/.ssh`…).
String permissionHome() => Platform.environment['HOME'] ?? '/';

/// The classifier context of a session in [workspace]: its folder (root
/// or worktree), branch, the project's `config.yml`, the person's levels
/// and the app rules of the project, and the worktree rules (`git -C` /
/// `cd` on the root; no forced push on a PR brought into the app).
PermissionContext sessionPermissionContext({
  required Session session,
  required String projectPath,
  required ProjectConfig config,
  required PermissionSettings settings,
  required List<AppPermissionRule> appRules,
  String? home,
}) {
  final foreignPr = session.prUrl != null && session.specId == null;
  return PermissionContext(
    sessionDir: session.worktreePath,
    home: home ?? permissionHome(),
    sessionBranch: session.branch,
    config: config,
    settings: settings,
    appRules: appRules,
    sessionRules: blockRules(
      root: projectPath,
      cwd: session.worktreePath,
      extra: foreignPr ? prForcePushRules : const [],
    ).skip(builtinBlockRules.length).toList(),
  );
}

/// What the classifier knows about a run in [cwd] (a session or a VIBE):
/// its folder and branches, the project's `config.yml`, the person's
/// profile and the app rules of the project (read now: a rule created
/// mid-run counts), and the run's own HUMAN ONLY rules (a PR brought into
/// the app, `git -C` on the root of a worktree). Shared by the sessions and
/// the VIBEs (SPEC-118 R6, R8).
Future<PermissionContext> loadPermissionContext(
  PermissionRulesStore store, {
  required String cwd,
  String? root,
  String? branch,
  String? baseBranch,
  bool foreignPr = false,
}) async {
  final project = root ?? cwd;
  return PermissionContext(
    sessionDir: cwd,
    home: Platform.environment['HOME'] ?? '',
    sessionBranch: branch,
    mainBranch: baseBranch ?? 'main',
    config: ProjectConfig.loadSync(project),
    settings: await store.loadSettings(),
    appRules: await store.rulesFor(project),
    sessionRules: blockRules(
      extra: foreignPr ? prForcePushRules : const [],
      root: root,
      cwd: cwd,
    ).skip(builtinBlockRules.length).toList(),
  );
}

/// The session and its project, for the approval card.
typedef SessionPermissions = ({
  Session session,
  String projectPath,
  ActionClassifier classifier,
});

/// The classifier of a session by id; null for an unknown session (a
/// Prompt conversation).
final sessionPermissionsProvider =
    FutureProvider.family<SessionPermissions?, String>((ref, sessionId) async {
      final session = await ref.watch(sessionsRepoProvider).getById(sessionId);
      if (session == null) return null;
      final ws = await ref
          .watch(workspacesRepoProvider)
          .getById(session.workspaceId);
      if (ws == null) return null;
      final settings = await ref.watch(permissionSettingsProvider.future);
      final rules = await ref.watch(appPermissionRulesProvider(ws.path).future);
      final config = await ref.watch(projectConfigProvider(ws.path).future);
      return (
        session: session,
        projectPath: ws.path,
        classifier: ActionClassifier(
          sessionPermissionContext(
            session: session,
            projectPath: ws.path,
            config: config,
            settings: settings,
            appRules: rules,
          ),
        ),
      );
    });

/// The pattern of "Sempre permitir neste projeto" for [decision] (R11,
/// D5): null when it cannot become one rule (not ASK nor CHECKED, a
/// CHECKED the conferente said dangerous (SPEC-126 D5), or two parts that
/// would need different rules).
///
/// A shell part gives its first words up to the first flag, path or value,
/// at most three, and `*` (`flutter build apk --release` →
/// `flutter build apk*`); when that would be the bare program (`rm*`,
/// `curl*`), the whole part instead, without `*`. Another tool gives its
/// exact text (`mcp__linear__create_issue`).
String? alwaysAllowPattern(PermissionDecision decision, {bool shell = true}) {
  final level = decision.level;
  if (level != PermissionLevel.ask && level != PermissionLevel.checked) {
    return null;
  }
  if (decision.check?.verdict == CheckVerdict.dangerous) return null;
  final patterns = {
    for (final p in decision.parts)
      if (p.level == level) shell ? commandPattern(p.text) : p.text.trim(),
  };
  if (patterns.length != 1 || patterns.single.isEmpty) return null;
  return patterns.single;
}

final _plainWord = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_:@+-]*$');

/// `flutter build apk --release` → `flutter build apk*`;
/// `rm -rf build` → `rm -rf build` (never the bare `rm*`).
String commandPattern(String command) {
  final (w, _) = normalizeWords(shellWords(command));
  if (w.isEmpty) return '';
  final keep = <String>[w.first];
  for (final x in w.skip(1)) {
    if (keep.length == 3 || !_plainWord.hasMatch(x)) break;
    keep.add(x);
  }
  if (keep.length == 1 && w.length > 1) {
    return w.map((x) => x.replaceAll('\n', ' ')).join(' ');
  }
  return '${keep.join(' ')}*';
}
