/// The classifier of the permission levels (SPEC-118 R1–R5, D4, D6–D8,
/// D10): puts each part of an action in a category and gives its level.
///
/// The hook script classifies the same way from [ActionClassifier.hookJson]
/// (Python `perm_classify_*` in `managed_hooks.dart`);
/// `test/core/permissions/permission_parity_test.dart` checks both.
library;

import 'package:flutter/foundation.dart';

import '../../features/project/project_config.dart';
import '../claude/managed_hooks.dart' show BlockRule;
import 'action_category.dart';
import 'command_checker.dart';
import 'permission_level.dart';
import 'permission_rules_store.dart';
import 'shell_parse.dart';

/// Who decided the level of a part.
enum RuleSource {
  /// A factory rule (the category's level, with the profile and the
  /// adjustments).
  factory('fabrica'),

  /// A rule of the session (`git -C` on the root from a worktree, the
  /// force push of a PR brought into the app).
  session('sessao'),

  /// An app rule ("Sempre permitir").
  app('app'),

  /// `permissoes:` of the `config.yml`.
  project('projeto'),

  /// `bloquear-comandos:` of the `config.yml`.
  blockCommands('bloquear');

  const RuleSource(this.key);

  final String key;
}

/// A part of an action and its level.
@immutable
class ClassifiedPart {
  const ClassifiedPart({
    required this.text,
    required this.category,
    required this.rule,
    required this.level,
    this.source = RuleSource.factory,
    String? action,
    this.ignored = const [],
  }) : action = action ?? rule;

  /// The part as written (`rm -rf ~`).
  final String text;
  final ActionCategory category;

  /// The rule that decided (`rm -rf na home`, `regra do projeto "x*"`).
  final String rule;
  final PermissionLevel level;
  final RuleSource source;

  /// What the agent is told the person does ("push para main").
  final String action;

  /// Patterns of project rules that matched but would loosen (R5).
  final List<String> ignored;

  /// Same shape as the hook script's answer (parity test).
  Map<String, Object?> toJson() => {
    'texto': text,
    'categoria': category.id,
    'regra': rule,
    'nivel': level.key,
    'origem': source.key,
    'acao': action,
    'ignoradas': ignored,
  };

  @override
  String toString() => '$text → ${category.id} · $rule · ${level.label}';
}

/// The answer for one action: its parts, the strictest level (D7) and,
/// for HUMAN ONLY, the message to the agent (D10).
@immutable
class PermissionDecision {
  const PermissionDecision(this.parts, {this.check});

  final List<ClassifiedPart> parts;

  /// What the conferente said about a CHECKED action (SPEC-126 R3); null
  /// before it was asked, and always for another level (R7). The card
  /// reads it from [PendingApproval.levels]: the reason and the risk when
  /// dangerous, "Conferente indisponível" when unavailable.
  final CheckResult? check;

  /// This decision with the conferente's [result].
  PermissionDecision withCheck(CheckResult result) =>
      PermissionDecision(parts, check: result);

  /// The conferente said safe: the action ran without the card, with the
  /// "conferido" seal.
  bool get conferred =>
      level == PermissionLevel.checked && check?.verdict == CheckVerdict.safe;

  PermissionLevel get level =>
      PermissionLevel.strictest(parts.map((p) => p.level));

  /// The first part with the final level (the one that decided).
  ClassifiedPart get decisive => parts.firstWhere((p) => p.level == level);

  /// "Promptorium: push para main é feito pela pessoa. Pare aqui e avise."
  String? get message => level == PermissionLevel.humanOnly
      ? humanOnlyMessage(decisive.action)
      : null;

  Map<String, Object?> toJson() => {
    'partes': [for (final p in parts) p.toJson()],
    'nivel': level.key,
    'mensagem': message,
  };

  @override
  String toString() => '${level.label} $parts';
}

/// The refusal sent to the agent (D10).
String humanOnlyMessage(String action) =>
    'Promptorium: $action é feito pela pessoa. Pare aqui e avise.';

/// A `permissoes:` or `bloquear-comandos:` rule, ready to match.
@immutable
class _ProjectRule {
  const _ProjectRule({
    required this.pattern,
    required this.levelText,
    required this.level,
    required this.regex,
    required this.source,
  });

  final String pattern;
  final String levelText;
  final PermissionLevel? level;
  final String regex;
  final RuleSource source;

  String get name => source == RuleSource.blockCommands
      ? 'bloquear-comandos "$pattern"'
      : 'regra do projeto "$pattern"';

  String get action => pattern.replaceAll(RegExp(r'\*+$'), '').trim();

  Map<String, Object?> toJson() => {
    'nome': name,
    'padrao': pattern,
    're': regex,
    'nivel': level?.key,
    'origem': source.key,
    'acao': action,
  };
}

/// How a project rule shows in Permissões (R5, screen 3).
@immutable
class ProjectRuleStatus {
  const ProjectRuleStatus({
    required this.pattern,
    required this.levelText,
    required this.level,
    required this.applied,
    required this.reason,
    required this.fromBlockCommands,
    this.category,
    this.appLevel,
  });

  final String pattern;
  final String levelText;
  final PermissionLevel? level;

  /// False = ignored (it would loosen, or its level is unknown).
  final bool applied;

  /// "aplicada · endurece Comando sem categoria",
  /// "ignorada: afrouxa git push da branch da sessão (ASK). O config.yml só
  /// endurece."
  final String reason;
  final bool fromBlockCommands;

  /// What the app says about the pattern without the project rules.
  final ActionCategory? category;
  final PermissionLevel? appLevel;
}

/// `*` = anything; the rule matches from the start of the command.
String anchoredGlobRegex(String glob) =>
    '^${glob.split('*').map(RegExp.escape).join('.*')}\$';

/// `*` = anything, anywhere (as `bloquear-comandos:` always did).
String searchGlobRegex(String glob) =>
    glob.split('*').map(RegExp.escape).join('.*');

/// Everything the classifier needs to know about a session.
@immutable
class PermissionContext {
  const PermissionContext({
    required this.sessionDir,
    required this.home,
    this.sessionBranch,
    this.mainBranch = 'main',
    this.config = const ProjectConfig(),
    this.settings = const PermissionSettings(),
    this.appRules = const [],
    this.sessionRules = const [],
  });

  /// The session's folder: the repository root or its worktree.
  final String sessionDir;
  final String home;

  /// The branch checked out in the session (a push without refspec goes
  /// there); null = unknown.
  final String? sessionBranch;
  final String mainBranch;

  /// The project's `config.yml`: its commands (`testes:`, `lint:`,
  /// `build:`, `formatar:`), `permissoes:` and `bloquear-comandos:`.
  final ProjectConfig config;
  final PermissionSettings settings;

  /// App rules of this project (D5).
  final List<AppPermissionRule> appRules;

  /// Extra HUMAN ONLY rules of the session (`blockRules(root:, cwd:)`,
  /// `prForcePushRules`), searched in each part.
  final List<BlockRule> sessionRules;
}

/// Classifies actions of the agent for one [PermissionContext].
class ActionClassifier {
  ActionClassifier(this.context)
    : _dir = resolvePath(context.sessionDir, '/', context.home),
      _home = resolvePath(context.home, '/', '/') {
    _projectCommands = _commandsOf(context.config);
    _projectRules = [
      for (final r in context.config.permissionRules)
        _ProjectRule(
          pattern: r.pattern,
          levelText: r.levelText,
          level: r.level,
          regex: anchoredGlobRegex(r.pattern),
          source: RuleSource.project,
        ),
      for (final g in context.config.blockedCommands)
        _ProjectRule(
          pattern: g,
          levelText: PermissionLevel.humanOnly.label,
          level: PermissionLevel.humanOnly,
          regex: searchGlobRegex(g),
          source: RuleSource.blockCommands,
        ),
    ];
  }

  final PermissionContext context;
  final String _dir;
  final String _home;
  late final List<(String, String)> _projectCommands;
  late final List<_ProjectRule> _projectRules;
  final _cache = <String, RegExp>{};

  RegExp _re(String p) => _cache[p] ??= RegExp(p);

  /// The command prefixes of the project: (`testes:`, `flutter test`).
  /// A compound command gives one per part; `formatar:` stops at
  /// `{arquivo}`.
  static List<(String, String)> _commandsOf(ProjectConfig c) {
    final out = <(String, String)>[];
    for (final (key, cmd) in [
      ('testes:', c.testCommand),
      ('lint:', c.lintCommand),
      ('build:', c.buildCommand),
      ('formatar:', c.formatCommand?.split('{arquivo}').first),
    ]) {
      if (cmd == null) continue;
      for (final seg in splitShell(cmd)) {
        final (w, _) = normalizeWords(shellWords(seg.text));
        final prefix = _join(w);
        if (prefix.isNotEmpty && shellScript(w) == null) {
          out.add((key, prefix));
        }
      }
    }
    return out;
  }

  static String _join(List<String> w) =>
      w.map((x) => x.replaceAll('\n', ' ')).join(' ');

  /// The data of the hook script (R4): the factory rules and this
  /// session's levels, folders, branches and rules. Goes into
  /// `hooks-config.json` under `permissoes`.
  Map<String, Object?> hookJson() => {
    ...factoryRulesJson(),
    'niveis': {
      for (final c in ActionCategory.values)
        c.id: context.settings.levelOf(c).key,
    },
    'pasta': _dir,
    'home': _home,
    'branch': context.sessionBranch,
    'principal': context.mainBranch,
    'bloquear': [for (final r in context.sessionRules) r.toJson()],
    'comandos_projeto': [
      for (final (name, prefix) in _projectCommands)
        {'nome': name, 'prefixo': prefix},
    ],
    'regras_app': [
      for (final r in context.appRules)
        if (r.projectPath.isNotEmpty)
          {
            'nome': 'regra do app "${r.pattern}"',
            'padrao': r.pattern,
            're': anchoredGlobRegex(r.pattern),
          },
    ],
    'regras_projeto': [for (final r in _projectRules) r.toJson()],
  };

  // --- commands ---------------------------------------------------------------

  /// A shell command line (R3): every simple command, the strictest wins.
  PermissionDecision classifyCommand(String command) {
    final parts = <ClassifiedPart>[];
    _segments(splitShell(command), _State(_dir), parts);
    if (parts.isEmpty) {
      parts.add(
        _levels(
          command.trim(),
          command.trim(),
          ActionCategory.semCategoria,
          'nenhum padrão casou',
        ),
      );
    }
    return PermissionDecision(parts);
  }

  void _segments(List<ShellSegment> segs, _State st, List<ClassifiedPart> out) {
    for (final seg in segs) {
      final (w, gitDir) = normalizeWords(shellWords(seg.text));
      if (w.isEmpty) continue;
      final script = shellScript(w);
      if (script != null) {
        _segments(splitShell(script), st, out);
        continue;
      }
      final norm = _join(w);
      final (category, rule) = _categorize(seg, w, norm, gitDir, st.cwd);
      out.add(_levels(seg.text, norm, category, rule));
      if (w[0] == 'cd') {
        if (w.length == 1) {
          st.cwd = _home;
        } else if (w[1] != '-') {
          st.cwd = resolvePath(w[1], st.cwd, _home);
        }
      }
    }
  }

  (ActionCategory, String) _categorize(
    ShellSegment seg,
    List<String> w,
    String norm,
    String? gitDir,
    String cwd,
  ) {
    for (final r in context.sessionRules) {
      if (_re(r.pattern).hasMatch(seg.text) || _re(r.pattern).hasMatch(norm)) {
        return (ActionCategory.soAPessoa, r.name);
      }
    }
    final (args, writes, reads) = splitRedirects(w);
    final flagless = [
      for (final a in args)
        if (!a.startsWith('-')) a,
    ];
    final paths = [w[0], ...flagless, ...writes, ...reads];
    for (final r in factoryActionRules) {
      final hit = switch (r.kind) {
        ActionRuleKind.re => _re(r.pattern!).hasMatch(norm) ? r.name : null,
        ActionRuleKind.rmRoot => w[0] == 'rm' ? _rmRoot(flagless, cwd) : null,
        ActionRuleKind.pushMain => _pushMain(w),
        ActionRuleKind.homeSecret => _homeSecret(paths, cwd),
        ActionRuleKind.pipeExec => _pipeExec(seg, w) ? r.name : null,
        ActionRuleKind.projectSecret => _projectSecret(paths, cwd),
        ActionRuleKind.outside =>
          _outside(w, flagless, writes, gitDir, norm, cwd) ? r.name : null,
        ActionRuleKind.projectCommand => _projectCommand(norm),
        ActionRuleKind.redirect =>
          writes.any((t) => !t.startsWith('/dev/')) ? r.name : null,
      };
      if (hit != null) return (r.category, hit);
    }
    return (ActionCategory.semCategoria, 'nenhum padrão casou');
  }

  String? _rmRoot(List<String> args, String cwd) {
    for (final a in args) {
      final p = a.replaceAll(RegExp(r'\*+$'), '');
      if (p.isEmpty) continue;
      final rp = resolvePath(p, cwd, _home);
      if (rp == '/') return 'rm -rf na raiz';
      if (rp == _home || _home.startsWith('$rp/')) return 'rm -rf na home';
    }
    return null;
  }

  String? _pushMain(List<String> w) {
    if (w.length < 2 || w[0] != 'git' || w[1] != 'push') return null;
    final hit = 'push para ${context.mainBranch}';
    final positional = <String>[];
    var i = 2;
    while (i < w.length) {
      final a = w[i];
      if (a == '--all' || a == '--mirror') return hit;
      if (const [
        '-o',
        '--push-option',
        '--repo',
        '--receive-pack',
        '--exec',
      ].contains(a)) {
        i += 2;
        continue;
      }
      if (!a.startsWith('-')) positional.add(a);
      i++;
    }
    final refspecs = positional.length > 1 ? positional.sublist(1) : <String>[];
    final dsts = refspecs.isEmpty
        ? [context.sessionBranch]
        : [
            for (final r in refspecs)
              () {
                final s = r.replaceAll(RegExp(r'^\++'), '');
                var d = s.contains(':')
                    ? s.substring(s.lastIndexOf(':') + 1)
                    : s;
                if (d.startsWith('refs/heads/')) d = d.substring(11);
                return d.isEmpty || d == 'HEAD' ? context.sessionBranch : d;
              }(),
          ];
    return dsts.contains(context.mainBranch) ? hit : null;
  }

  String? _homeSecret(List<String> paths, String cwd) {
    for (final t in paths) {
      final rp = resolvePath(t, cwd, _home);
      for (final pre in homeSecretPaths) {
        final full = '$_home/$pre';
        if (rp == full || rp.startsWith('$full/')) return 'ler ~/$pre';
      }
    }
    return null;
  }

  bool _pipeExec(ShellSegment seg, List<String> w) {
    if (!seg.piped || !pipeInterpreters.contains(w[0])) return false;
    for (final a in w.skip(1)) {
      if (a == '--') break;
      if (!a.startsWith('-')) return false;
    }
    return true;
  }

  String? _projectSecret(List<String> paths, String cwd) {
    for (final t in paths) {
      final rp = resolvePath(t, cwd, _home);
      final base = rp.substring(rp.lastIndexOf('/') + 1);
      for (final (name, re) in projectSecretPatterns) {
        if (_re(re).hasMatch(base)) return name;
      }
    }
    return null;
  }

  bool _outside(
    List<String> w,
    List<String> args,
    List<String> writes,
    String? gitDir,
    String norm,
    String cwd,
  ) {
    bool out(String t) {
      final rp = resolvePath(t, cwd, _home);
      return !rp.startsWith('/dev/') && !isInside(rp, _dir);
    }

    if (writes.any(out)) return true;
    if (writesAllArgs.contains(w[0]) && args.any(out)) return true;
    if (writesLastArg.contains(w[0]) && args.isNotEmpty && out(args.last)) {
      return true;
    }
    return gitDir != null && out(gitDir) && !_re(gitReadPattern).hasMatch(norm);
  }

  String? _projectCommand(String norm) {
    for (final (name, prefix) in _projectCommands) {
      if (norm == prefix || norm.startsWith('$prefix ')) return name;
    }
    return null;
  }

  /// The level of a classified part: the category's (profile and
  /// adjustments), loosened by an app rule only from ASK or CHECKED
  /// (never HUMAN ONLY), hardened by the
  /// project rules; a project rule that would loosen is ignored (R5, D7).
  ClassifiedPart _levels(
    String text,
    String norm,
    ActionCategory category,
    String rule,
  ) {
    var level = context.settings.levelOf(category);
    var name = rule;
    var action = rule;
    var source = category == ActionCategory.soAPessoa && rule != ''
        ? (context.sessionRules.any((r) => r.name == rule)
              ? RuleSource.session
              : RuleSource.factory)
        : RuleSource.factory;
    if (level == PermissionLevel.ask || level == PermissionLevel.checked) {
      for (final r in context.appRules) {
        if (_re(anchoredGlobRegex(r.pattern)).hasMatch(norm)) {
          level = PermissionLevel.auto;
          name = 'regra do app "${r.pattern}"';
          action = name;
          source = RuleSource.app;
          break;
        }
      }
    }
    final ignored = <String>[];
    for (final r in _projectRules) {
      final hit =
          _re(r.regex).hasMatch(norm) ||
          (r.source == RuleSource.blockCommands && _re(r.regex).hasMatch(text));
      if (!hit) continue;
      final l = r.level;
      if (l == null) {
        ignored.add(r.pattern);
      } else if (l.isStricterThan(level)) {
        level = l;
        name = r.name;
        action = r.action;
        source = r.source;
      } else if (level.isStricterThan(l)) {
        ignored.add(r.pattern);
      }
    }
    return ClassifiedPart(
      text: text,
      category: category,
      rule: name,
      level: level,
      source: source,
      action: action,
      ignored: ignored,
    );
  }

  // --- neutral requests -------------------------------------------------------

  /// A request as it reaches the app (`PermissionRequest.toolName` and
  /// `input`, from the Claude Code, the Codex or an ACP agent).
  PermissionDecision classifyTool(String toolName, Map<String, dynamic> input) {
    final g = permissionToolGroups;
    if (g['shell']!.contains(toolName)) {
      return classifyCommand(shellCommandOf(input));
    }
    if (g['pergunta']!.contains(toolName)) {
      return _one(toolName, ActionCategory.pergunta, 'pergunta à pessoa');
    }
    if (toolName.startsWith(appMcpToolPrefix)) {
      return _one(toolName, ActionCategory.mcpDoApp, 'MCP do Promptorium');
    }
    if (toolName.startsWith('mcp__')) {
      final server = toolName.split('__')[1];
      return _one(toolName, ActionCategory.mcpDeTerceiros, 'MCP $server');
    }
    if (g['interna']!.contains(toolName)) {
      return _one(toolName, ActionCategory.leitura, 'ferramenta do agente');
    }
    if (g['leitura']!.contains(toolName)) {
      final path =
          _str(input['file_path'] ?? input['notebook_path']) ??
          _str(input['path']);
      return PermissionDecision([_filePart(toolName, path, write: false)]);
    }
    if (g['edicao']!.contains(toolName)) {
      final files = input['files'];
      final paths = files is List && files.isNotEmpty
          ? [for (final f in files) '$f']
          : [
              _str(input['file_path'] ?? input['notebook_path']) ??
                  _str(input['path']),
            ];
      return PermissionDecision([
        for (final p in paths) _filePart(toolName, p, write: true),
      ]);
    }
    if (g['patch']!.contains(toolName)) {
      final parts = <ClassifiedPart>[
        for (final (kind, path) in patchFiles(patchTextOf(input)))
          _filePart(toolName, path, write: true, delete: kind == 'Delete File'),
      ];
      return PermissionDecision(
        parts.isEmpty ? [_filePart(toolName, null, write: true)] : parts,
      );
    }
    if (input['command'] != null || input['cmd'] != null) {
      return classifyCommand(shellCommandOf(input));
    }
    return _one(
      toolName,
      ActionCategory.semCategoria,
      'ferramenta sem categoria',
    );
  }

  static String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

  PermissionDecision _one(String text, ActionCategory c, String rule) =>
      PermissionDecision([_levels(text, text, c, rule)]);

  ClassifiedPart _filePart(
    String tool,
    String? path, {
    required bool write,
    bool delete = false,
  }) {
    final text = path == null ? tool : '$tool $path';
    (ActionCategory, String) pick() {
      if (path == null) {
        return write
            ? (ActionCategory.editarNaPasta, 'editar arquivo')
            : (ActionCategory.leitura, 'ler arquivo');
      }
      final rp = resolvePath(path, _dir, _home);
      if (_homeSecret([path], _dir) case final r?) {
        return (ActionCategory.soAPessoa, r);
      }
      if (write && !isInside(rp, _dir)) {
        return (ActionCategory.foraDaPasta, 'fora da pasta da sessão');
      }
      if (_projectSecret([path], _dir) case final r?) {
        return (ActionCategory.segredosDoProjeto, r);
      }
      if (delete) return (ActionCategory.apagarNaPasta, 'apagar arquivo');
      return write
          ? (ActionCategory.editarNaPasta, 'editar arquivo')
          : (ActionCategory.leitura, 'ler arquivo');
    }

    final (c, r) = pick();
    return _levels(text, text, c, r);
  }

  // --- project rules (screen 3) -----------------------------------------------

  /// How each `permissoes:` and `bloquear-comandos:` rule stands against
  /// the app's level for its pattern (R5): applied, hardening or ignored.
  List<ProjectRuleStatus> projectRuleStatuses() {
    final bare = ActionClassifier(
      PermissionContext(
        sessionDir: context.sessionDir,
        home: context.home,
        sessionBranch: context.sessionBranch,
        mainBranch: context.mainBranch,
        config: context.config.copyWith(
          permissionRules: const [],
          blockedCommands: const [],
        ),
        settings: context.settings,
        appRules: context.appRules,
        sessionRules: context.sessionRules,
      ),
    );
    return [
      for (final r in _projectRules)
        () {
          final probe = r.pattern.replaceAll('*', ' ').trim();
          final d = bare.classifyCommand(probe);
          final appLevel = d.level;
          final cat = d.decisive.category;
          final block = r.source == RuleSource.blockCommands;
          final l = r.level;
          final (applied, reason) = l == null
              ? (false, 'ignorada: nível desconhecido "${r.levelText}"')
              : appLevel.isStricterThan(l)
              ? (
                  false,
                  'ignorada: afrouxa ${cat.label} (${appLevel.label}). '
                      'O config.yml só endurece.',
                )
              : block
              ? (true, 'aplicada · veio de bloquear-comandos:')
              : l.isStricterThan(appLevel)
              ? (true, 'aplicada · endurece ${cat.label} (${appLevel.label})')
              : (true, 'aplicada');
          return ProjectRuleStatus(
            pattern: r.pattern,
            levelText: r.levelText,
            level: l,
            applied: applied,
            reason: reason,
            fromBlockCommands: block,
            category: cat,
            appLevel: appLevel,
          );
        }(),
    ];
  }
}

class _State {
  _State(this.cwd);

  String cwd;
}

/// The text of an `apply_patch` call (same as `patch_text` of the hook).
String patchTextOf(Map<String, dynamic> input) {
  for (final k in const ['patch', 'input', 'command']) {
    var v = input[k];
    if (v is List) v = v.map((a) => '$a').join('\n');
    if (v is String && v.contains('*** ')) return v;
  }
  return '';
}

final _patchFile = RegExp(
  r'^\*\*\* (Add File|Update File|Delete File|Move to): (.+?)\s*$',
  multiLine: true,
);

/// (kind, path) of each file header of a patch.
List<(String, String)> patchFiles(String patch) => [
  for (final m in _patchFile.allMatches(patch)) (m.group(1)!, m.group(2)!),
];
