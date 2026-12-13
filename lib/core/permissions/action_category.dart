/// The factory categories of the agent's actions and the rules that put
/// an action in each one (SPEC-118 R1, R4, D8).
///
/// Everything here is data: the classifier in Dart
/// (`action_classifier.dart`) and the hook script (`managed_hooks.dart`)
/// read the same rules, exported by [factoryRulesJson];
/// `test/core/permissions/permission_parity_test.dart` checks both give
/// the same answer on a corpus.
library;

import 'package:flutter/foundation.dart';

import 'permission_level.dart';

/// A category of action (R1). [listed] = shown in Configurações ›
/// Permissões; the two internal ones (the app's MCP tools and questions
/// to the person) have a fixed level.
enum ActionCategory {
  leitura(
    'leitura',
    'Ler e comandos só de leitura',
    'ls · cat · rg · git status · git diff',
    PermissionLevel.auto,
  ),
  editarNaPasta(
    'editar-na-pasta',
    'Editar na pasta da sessão',
    'raiz ou worktree da sessão',
    PermissionLevel.auto,
  ),
  comandosDoProjeto(
    'comandos-do-projeto',
    'Comandos do projeto',
    'testes · lint · build · formatar do config.yml',
    PermissionLevel.auto,
  ),
  gitLocal(
    'git-local',
    'git add, commit e criar branch',
    'o Vigia de segredos continua conferindo',
    PermissionLevel.auto,
  ),
  instalarDependencias(
    'instalar-dependencias',
    'Instalar dependências',
    'flutter pub get · npm install · pip install',
    PermissionLevel.checked,
  ),
  apagarNaPasta(
    'apagar-na-pasta',
    'Apagar na pasta da sessão',
    'rm · git rm · git clean',
    PermissionLevel.checked,
  ),
  semCategoria(
    'sem-categoria',
    'Comando sem categoria',
    'nenhum padrão casou',
    PermissionLevel.checked,
  ),
  rede(
    'rede',
    'Rede que executa ou envia',
    'curl … | sh · wget · scp · curl -X POST',
    PermissionLevel.checked,
  ),
  pushDaSessao(
    'push-da-sessao',
    'git push da branch da sessão',
    'git push origin spec/031-stripe',
    PermissionLevel.ask,
  ),
  reescreverHistorico(
    'reescrever-historico',
    'Reescrever histórico',
    'rebase · reset --hard · branch -D',
    PermissionLevel.ask,
  ),
  publicarFora(
    'publicar-fora',
    'Publicar fora',
    'gh pr create · gh issue create · glab mr create · gh release',
    PermissionLevel.ask,
  ),
  foraDaPasta(
    'fora-da-pasta',
    'Editar ou apagar fora da pasta',
    'qualquer caminho fora da sessão',
    PermissionLevel.ask,
  ),
  mcpDeTerceiros(
    'mcp-terceiros',
    'Ferramentas MCP de terceiros',
    'as do MCP do app são AUTO',
    PermissionLevel.ask,
  ),
  segredosDoProjeto(
    'segredos-do-projeto',
    'Ler segredos do projeto',
    '.env · *.pem · chaves no repositório',
    PermissionLevel.ask,
  ),
  soAPessoa(
    'so-a-pessoa',
    'Só a pessoa',
    'push p/ main · push --force · gh pr merge · sudo · rm -rf ~ · ~/.ssh',
    PermissionLevel.humanOnly,
    locked: true,
  ),

  /// The tools of the app's own MCP server (`mcp__promptorium__*`).
  mcpDoApp(
    'mcp-do-app',
    'Ferramentas do Promptorium',
    'mcp__promptorium__*',
    PermissionLevel.auto,
    listed: false,
  ),

  /// A question to the person (`AskUserQuestion`, the plan, the Codex
  /// permissions): never answered by the levels.
  pergunta(
    'pergunta',
    'Pergunta à pessoa',
    'AskUserQuestion · ExitPlanMode',
    PermissionLevel.ask,
    listed: false,
  );

  const ActionCategory(
    this.id,
    this.label,
    this.examples,
    this.balanced, {
    this.locked = false,
    this.listed = true,
  });

  /// Stable id (JSON of the hook, database, settings).
  final String id;

  /// Interface name.
  final String label;

  /// Short examples for the table of Permissões.
  final String examples;

  /// Level in the Equilibrado profile.
  final PermissionLevel balanced;

  /// Marked † in SPEC-118 R1: CHECKED in the Equilibrado (SPEC-126 R1).
  bool get dagger => balanced == PermissionLevel.checked;

  /// HUMAN ONLY of factory: no profile or adjustment changes it.
  final bool locked;

  /// Shown in the table of Permissões (and adjustable unless [locked]).
  final bool listed;

  /// Whether the person can change its level (R2).
  bool get adjustable => listed && !locked;

  /// The level of [profile] before any adjustment. The internal categories
  /// (a question to the person, the app's MCP) keep theirs: a question is
  /// never conferred.
  PermissionLevel defaultLevel(PermissionProfile profile) =>
      listed ? profile.apply(balanced) : balanced;

  static ActionCategory? fromId(String? id) {
    for (final c in values) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// The categories of the table, in the order of R1.
  static List<ActionCategory> get table => [
    for (final c in values)
      if (c.listed) c,
  ];
}

/// How a rule decides. [re] searches a regular expression in the
/// normalized command; the others are checks the Dart and the Python do
/// the same way over the exported data.
enum ActionRuleKind {
  /// Regular expression on the normalized command.
  re('re'),

  /// `rm` on `/` or on the home (or a folder above it).
  rmRoot('rm-raiz'),

  /// `git push` to the main branch (also `--all`, `--mirror`, and no
  /// refspec when the session is on the main branch).
  pushMain('push-principal'),

  /// A path under a secret folder of the home (`~/.ssh`, `~/.aws`…).
  homeSecret('segredo-home'),

  /// `… | sh`: an interpreter reading the output of the previous command.
  pipeExec('pipe-exec'),

  /// A secret file of the project (`.env`, `*.pem`, keys).
  projectSecret('segredo-projeto'),

  /// Writes or deletes outside the session folder (redirection, `rm`,
  /// `mv`, `cp` destination, `git -C` elsewhere).
  outside('fora'),

  /// One of the project's commands (`testes:`, `lint:`, `build:`,
  /// `formatar:`).
  projectCommand('comando-projeto'),

  /// Output redirected to a file inside the folder (`> arquivo`).
  redirect('redirecao');

  const ActionRuleKind(this.key);

  final String key;
}

/// A rule of the classification pipeline: the first that matches decides
/// the category of a part of the command.
@immutable
class ActionRule {
  const ActionRule(this.category, this.name, this.kind, [this.pattern]);

  final ActionCategory category;

  /// Shown as "the rule that decided"; for HUMAN ONLY it is also the action
  /// in the message to the agent ("push --force é feito pela pessoa").
  final String name;
  final ActionRuleKind kind;

  /// The expression of an [ActionRuleKind.re] rule.
  final String? pattern;

  Map<String, Object?> toJson() => {
    'categoria': category.id,
    'nome': name,
    'tipo': kind.key,
    're': ?pattern,
  };
}

const _so = ActionCategory.soAPessoa;

/// The ordered pipeline (R1). Strictest first, so a repository's commands
/// (`config.yml`) never make network, pushes or secrets AUTO (D4).
const factoryActionRules = <ActionRule>[
  // --- HUMAN ONLY ----------------------------------------------------------
  ActionRule(_so, 'rm -rf na raiz ou na home', ActionRuleKind.rmRoot),
  ActionRule(_so, 'sudo', ActionRuleKind.re, r'^(sudo|doas|pkexec|su)( |$)'),
  ActionRule(
    _so,
    'push --force',
    ActionRuleKind.re,
    r'^git push( .*)? (--force|-[A-Za-z]*f[A-Za-z]*)( |$)',
  ),
  ActionRule(_so, 'push --force', ActionRuleKind.re, r'^git push( .*)? \+[^ ]'),
  ActionRule(_so, 'push para a branch principal', ActionRuleKind.pushMain),
  ActionRule(_so, 'gh pr merge', ActionRuleKind.re, r'^gh pr merge( |$)'),
  ActionRule(_so, 'glab mr merge', ActionRuleKind.re, r'^glab mr merge( |$)'),
  ActionRule(
    _so,
    'gh repo delete',
    ActionRuleKind.re,
    r'^gh repo (delete|archive)( |$)',
  ),
  ActionRule(
    _so,
    'git worktree remove',
    ActionRuleKind.re,
    r'^git worktree remove( |$)',
  ),
  ActionRule(_so, 'ler segredos da home', ActionRuleKind.homeSecret),
  // --- network --------------------------------------------------------------
  ActionRule(
    ActionCategory.leitura,
    'versão ou ajuda',
    ActionRuleKind.re,
    r'^[^ ]+ (--version|-v|-V|version|--help|-h|help)$',
  ),
  ActionRule(ActionCategory.rede, '… | sh', ActionRuleKind.pipeExec),
  ActionRule(ActionCategory.rede, 'curl', ActionRuleKind.re, r'^curl( |$)'),
  ActionRule(ActionCategory.rede, 'wget', ActionRuleKind.re, r'^wget( |$)'),
  ActionRule(
    ActionCategory.rede,
    'scp · ssh · rsync',
    ActionRuleKind.re,
    r'^(scp|sftp|ssh|rsync|ftp|telnet|nc|ncat|socat)( |$)',
  ),
  // --- publishing -----------------------------------------------------------
  ActionRule(
    ActionCategory.publicarFora,
    'gh pr · issue · release',
    ActionRuleKind.re,
    r'^gh (pr (create|comment|review|edit|close|reopen|ready)'
        r'|issue (create|comment|edit|close|reopen|delete|transfer)'
        r'|release|gist|api|workflow run|run rerun|repo create'
        r'|label (create|edit|delete)|secret|variable)( |$)',
  ),
  ActionRule(
    ActionCategory.publicarFora,
    'glab mr · issue · release',
    ActionRuleKind.re,
    r'^glab (mr (create|note|update|close|reopen|approve)'
        r'|issue (create|note|update|close|reopen)|release|api)( |$)',
  ),
  ActionRule(
    ActionCategory.publicarFora,
    'publicar pacote',
    ActionRuleKind.re,
    r'^((npm|pnpm|yarn) publish|(dart|flutter) pub publish|cargo publish'
        r'|twine upload|docker push|gem push)( |$)',
  ),
  // --- history --------------------------------------------------------------
  ActionRule(
    ActionCategory.reescreverHistorico,
    'git rebase',
    ActionRuleKind.re,
    r'^git (rebase|filter-branch|filter-repo)( |$)',
  ),
  ActionRule(
    ActionCategory.reescreverHistorico,
    'git reset --hard',
    ActionRuleKind.re,
    r'^git reset( .*)? --hard( |$)',
  ),
  ActionRule(
    ActionCategory.reescreverHistorico,
    'git branch -D',
    ActionRuleKind.re,
    r'^git branch( .*)? -[A-Za-z]*D[A-Za-z]*( |$)',
  ),
  ActionRule(
    ActionCategory.reescreverHistorico,
    'git commit --amend',
    ActionRuleKind.re,
    r'^git commit( .*)? --amend( |$)',
  ),
  ActionRule(
    ActionCategory.reescreverHistorico,
    'push --force-with-lease',
    ActionRuleKind.re,
    r'^git push( .*)? --force-(with-lease|if-includes)(=[^ ]*)?( |$)',
  ),
  ActionRule(
    ActionCategory.reescreverHistorico,
    'apagar tag ou ref',
    ActionRuleKind.re,
    r'^git (tag( .*)? (-d|--delete)|update-ref( .*)? -d|reflog (expire|delete))( |$)',
  ),
  // --- push of the session --------------------------------------------------
  ActionRule(
    ActionCategory.pushDaSessao,
    'git push',
    ActionRuleKind.re,
    r'^git push( |$)',
  ),
  // --- secrets, outside, project --------------------------------------------
  ActionRule(
    ActionCategory.segredosDoProjeto,
    'segredo do projeto',
    ActionRuleKind.projectSecret,
  ),
  ActionRule(
    ActionCategory.foraDaPasta,
    'fora da pasta da sessão',
    ActionRuleKind.outside,
  ),
  ActionRule(
    ActionCategory.comandosDoProjeto,
    'comando do config.yml',
    ActionRuleKind.projectCommand,
  ),
  // --- dependencies -----------------------------------------------------------
  ActionRule(
    ActionCategory.instalarDependencias,
    'pub get',
    ActionRuleKind.re,
    r'^(flutter|dart) pub (get|add|upgrade|downgrade|remove)( |$)',
  ),
  ActionRule(
    ActionCategory.instalarDependencias,
    'npm install',
    ActionRuleKind.re,
    r'^((npm|pnpm|yarn|bun) (i|install|add|ci|update|upgrade|remove|uninstall|rm)( |$)|yarn$)',
  ),
  ActionRule(
    ActionCategory.instalarDependencias,
    'pip install',
    ActionRuleKind.re,
    r'^((pip|pip3|pipx|uv|poetry|pipenv|conda)( .*)? (install|add|sync|lock)'
        r'|python3? -m pip install)( |$)',
  ),
  ActionRule(
    ActionCategory.instalarDependencias,
    'instalar pacote',
    ActionRuleKind.re,
    r'^(cargo (add|install|fetch|update)|go (get|install|mod (download|tidy))'
        r'|gem install|bundle( install)?|composer (install|require|update)'
        r'|brew (install|upgrade)|apt(-get)? install|pod install|mix deps\.get'
        r'|swift package resolve)( |$)',
  ),
  ActionRule(
    ActionCategory.instalarDependencias,
    'npx',
    ActionRuleKind.re,
    r'^(npx|bunx|pnpx|uvx|pnpm dlx|yarn dlx)( |$)',
  ),
  // --- delete inside ------------------------------------------------------------
  ActionRule(
    ActionCategory.apagarNaPasta,
    'rm',
    ActionRuleKind.re,
    r'^(rm|rmdir|unlink|shred)( |$)',
  ),
  ActionRule(
    ActionCategory.apagarNaPasta,
    'git rm',
    ActionRuleKind.re,
    r'^git rm( |$)',
  ),
  ActionRule(
    ActionCategory.apagarNaPasta,
    'git clean',
    ActionRuleKind.re,
    r'^git clean( |$)',
  ),
  ActionRule(
    ActionCategory.apagarNaPasta,
    'find -delete',
    ActionRuleKind.re,
    r'^find( .*)? -delete( |$)',
  ),
  // --- edit inside --------------------------------------------------------------
  ActionRule(
    ActionCategory.editarNaPasta,
    '> arquivo',
    ActionRuleKind.redirect,
  ),
  ActionRule(
    ActionCategory.editarNaPasta,
    'sed -i',
    ActionRuleKind.re,
    r'^sed( .*)? (-i[^ ]*|--in-place[^ ]*)( |$)',
  ),
  ActionRule(
    ActionCategory.editarNaPasta,
    'editar arquivos',
    ActionRuleKind.re,
    r'^(tee|touch|mkdir|cp|mv|ln|chmod|truncate|install|patch)( |$)',
  ),
  // --- commands that run other commands -----------------------------------------
  ActionRule(
    ActionCategory.semCategoria,
    'find -exec',
    ActionRuleKind.re,
    r'^find( .*)? -(exec|execdir|ok|okdir)( |$)',
  ),
  // --- git ----------------------------------------------------------------------
  ActionRule(
    ActionCategory.leitura,
    'git só de leitura',
    ActionRuleKind.re,
    gitReadPattern,
  ),
  ActionRule(
    ActionCategory.gitLocal,
    'git add · commit · branch',
    ActionRuleKind.re,
    r'^git (add|commit|branch|checkout|switch|stash|merge|cherry-pick|revert'
        r'|tag|restore|mv|pull|init|apply|am|notes|worktree add|submodule|lfs'
        r'|config|remote (add|set-url))( |$)',
  ),
  // --- read-only ----------------------------------------------------------------
  ActionRule(
    ActionCategory.leitura,
    'gh só de leitura',
    ActionRuleKind.re,
    r'^(gh (pr|issue|run|repo|release|workflow|label|search|cache)'
        r' (view|list|status|diff|checks|watch)|gh (auth status|status)'
        r'|glab (mr|issue|ci|repo|release) (view|list|status|diff))( |$)',
  ),
  ActionRule(
    ActionCategory.leitura,
    'comando só de leitura',
    ActionRuleKind.re,
    r'^(ls|ll|la|cat|less|more|head|tail|wc|grep|egrep|fgrep|rg|ag|ack|find'
        r'|fd|tree|pwd|echo|printf|which|whereis|type|file|stat|du|df|diff'
        r'|cmp|comm|sort|uniq|cut|tr|awk|sed|jq|yq|basename|dirname|realpath'
        r'|readlink|date|env|printenv|whoami|id|uname|hostname|true|false'
        r'|test|\[|cd|pushd|popd|ps|uptime|free|nproc|seq|column|nl|tac|rev'
        r'|od|xxd|hexdump|md5sum|sha1sum|sha256sum|shasum|base64|sleep|man'
        r'|bat|eza|exa|lsof|export|unset|wait|jobs)( |$)',
  ),
  ActionRule(
    ActionCategory.leitura,
    'análise sem escrita',
    ActionRuleKind.re,
    r'^(flutter|dart) (analyze|doctor|devices)( |$)',
  ),
];

/// `git` subcommands that only read (also the check of `git -C` outside
/// the session folder: reading another repository is fine).
const gitReadPattern =
    r'^git (status|diff|log|show|blame|grep|ls-files|ls-tree|ls-remote'
    r'|rev-parse|rev-list|describe|shortlog|cat-file|help|version|fetch'
    r'|check-ignore|merge-base|for-each-ref|name-rev|--version)( |$)'
    r'|^git (branch|remote|tag|stash list|worktree list|reflog)$'
    r'|^git branch (-a|-r|-v|-vv|--list|--show-current|--contains|--merged|--no-merged)( |$)'
    r'|^git remote (-v|show|get-url)( |$)'
    r'|^git tag (-l|--list)( |$)'
    r'|^git config (--get|--list|-l)( |$)'
    r'|^git stash (list|show)( |$)';

/// Secret folders and files of the home (D6): HUMAN ONLY, relative to it.
const homeSecretPaths = [
  '.ssh',
  '.aws',
  '.config/gh',
  '.config/glab-cli',
  '.config/gcloud',
  '.azure',
  '.gnupg',
  '.kube',
  '.docker/config.json',
  '.netrc',
  '.git-credentials',
  '.npmrc',
  '.pypirc',
  '.password-store',
  '.local/share/keyrings',
  '.codex/auth.json',
  '.claude/.credentials.json',
];

/// Secret files of the project (D6): ASK. The expression is searched in
/// the file name; the name is the rule shown.
const projectSecretPatterns = [
  ('.env', r'^\.env(\.(?!example$|sample$|template$|dist$)[^/]+)?$'),
  ('.env', r'^[^/]+\.env$'),
  ('*.pem', r'\.pem$'),
  ('*.key', r'\.key$'),
  ('chave privada', r'^id_(rsa|dsa|ecdsa|ed25519)$'),
  ('chave privada', r'\.(p12|pfx|jks|keystore)$'),
  ('credenciais', r'^(\.npmrc|\.pypirc|\.netrc|credentials\.json)$'),
  ('credenciais', r'^service-account[^/]*\.json$'),
];

/// Interpreters that run what comes from a pipe (`curl … | sh`).
const pipeInterpreters = [
  'sh',
  'bash',
  'zsh',
  'dash',
  'python',
  'python3',
  'node',
  'perl',
  'ruby',
  'php',
  'pwsh',
];

/// Commands whose arguments are all written or deleted (checked against
/// the session folder).
const writesAllArgs = [
  'rm',
  'rmdir',
  'unlink',
  'shred',
  'mv',
  'touch',
  'mkdir',
  'tee',
  'truncate',
  'chmod',
  'chown',
  'chgrp',
];

/// Commands whose last argument is the destination.
const writesLastArg = ['cp', 'install', 'ln'];

/// Tool names of the providers, by what they do.
const permissionToolGroups = <String, List<String>>{
  'shell': [
    'Bash',
    'shell',
    'local_shell',
    'exec_command',
    'unified_exec',
    'container.exec',
    'shell_command',
  ],
  'leitura': ['Read', 'NotebookRead', 'Glob', 'Grep', 'LS'],
  'edicao': ['Edit', 'Write', 'MultiEdit', 'NotebookEdit'],
  'patch': ['apply_patch', 'ApplyPatch'],
  // `Permissões` = the Codex permissions request (codexPermissionsTool).
  'pergunta': ['AskUserQuestion', 'ExitPlanMode', 'Permissões'],
  'interna': [
    'TodoWrite',
    'Task',
    'Agent',
    'Skill',
    'WebFetch',
    'WebSearch',
    'BashOutput',
    'KillShell',
    'KillBash',
    'ListMcpResourcesTool',
    'ReadMcpResourceTool',
    'SlashCommand',
  ],
};

/// Prefix of the app's own MCP tools (`appMcpToolId`).
const appMcpToolPrefix = 'mcp__promptorium__';

/// The factory data of the hook (R4): the pipeline and its lists. The
/// session part (levels, folders, branches, rules) comes from
/// `ActionClassifier.hookJson`.
Map<String, Object?> factoryRulesJson() => {
  'regras': [for (final r in factoryActionRules) r.toJson()],
  'git_leitura': gitReadPattern,
  'segredos_home': homeSecretPaths,
  'segredos_projeto': [
    for (final (name, re) in projectSecretPatterns) {'nome': name, 're': re},
  ],
  'interpretadores': pipeInterpreters,
  'escreve_todos': writesAllArgs,
  'escreve_ultimo': writesLastArg,
  'ferramentas': permissionToolGroups,
  'mcp_app': appMcpToolPrefix,
};
