// SPEC-117 T2 · Provar com teste (R7, P5).
//
// Para um achado, cria uma worktree descartável (destacada, sem branch) a
// partir do HEAD da varredura numa pasta temporária, pede ao agente UM
// arquivo de teste que reproduz o bug, roda o comando de teste do projeto
// restrito a esse arquivo (espera falhar), aplica a correção sugerida e roda
// de novo (espera passar). A worktree é sempre apagada no fim.
//
// O agente roda somente leitura, com a worktree como pasta de trabalho: ele
// devolve o caminho e o conteúdo do teste (saída estruturada) e quem grava o
// arquivo é o app, dentro da worktree. Nada toca o checkout do usuário.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/claude/run_prefs.dart';
import '../../core/git/git_service.dart';
import '../../core/git/worktree_setup.dart';
import '../../core/process/shell_runner.dart';
import '../../core/providers/structured_run.dart';
import '../../data/db/app_database.dart' show Workspace;
import '../board/step_gate.dart' show tailLines;
import '../project/project_config.dart';
import 'bug_contract.dart';

/// Limite de cada execução do comando de teste (antes e depois).
const bugProveTestTimeout = Duration(minutes: 5);

/// Limite da execução do agente que escreve o teste.
const bugProveAgentTimeout = Duration(minutes: 5);

/// Linhas da saída do teste guardadas por execução em [BugProof.output].
const bugProveOutputLines = 15;

/// Turnos e US$ máximos no Claude Code para escrever um teste.
const bugProveMaxTurns = 30;
const bugProveMaxBudgetUsd = 1.0;

/// O teste que o agente escreveu.
typedef BugTestDraft = ({String testPath, String testSource});

/// O que o agente recebe para escrever o teste.
@immutable
class BugTestWriteRequest {
  const BugTestWriteRequest({
    required this.workspace,
    required this.worktree,
    required this.finding,
    required this.prompt,
    required this.instructions,
    required this.schema,
    required this.timeout,
  });

  final Workspace workspace;

  /// Pasta da worktree descartável: a pasta de trabalho do agente.
  final String worktree;
  final BugFinding finding;
  final String prompt;
  final String instructions;
  final Map<String, Object?> schema;
  final Duration timeout;
}

/// Escreve o teste (o agente). Null = não conseguiu.
typedef BugTestWriter = Future<BugTestDraft?> Function(BugTestWriteRequest r);

/// A execução real: `runStructured`, somente leitura, com a worktree como
/// pasta de trabalho. Os testes trocam por um escritor falso.
///
/// Integração: quando a T1 criar o fluxo/linha "Bug finder" em Provedores,
/// trocar [AppFlow.structured] e [RunKind.planner] pelos dela.
final bugTestWriterProvider = Provider<BugTestWriter>(
  (ref) => (r) async {
    final result = await runStructured(
      ref,
      StructuredIntent(
        cwd: r.worktree,
        workspaceId: r.workspace.id,
        prompt: r.prompt,
        instructions: r.instructions,
        schema: r.schema,
        kind: RunKind.planner,
        flow: AppFlow.structured,
        timeout: r.timeout,
        usageStep: 'bugs-provar',
        denyMessage:
            'O "Provar com teste" é somente leitura: devolva o teste na '
            'resposta, o app grava o arquivo.',
        label: 'o "Provar com teste"',
        claude: const ClaudeStructuredExtras(
          maxTurns: bugProveMaxTurns,
          maxBudgetUsd: bugProveMaxBudgetUsd,
        ),
      ),
    );
    final data = result.data;
    if (data is! Map) return null;
    final path = '${data['testPath'] ?? ''}'.trim();
    final source = '${data['testSource'] ?? ''}';
    if (path.isEmpty || source.trim().isEmpty) return null;
    return (testPath: path, testSource: source);
  },
);

/// Schema da resposta (subconjunto estrito de SPEC-100 R3).
const bugTestSchema = <String, Object?>{
  'type': 'object',
  'additionalProperties': false,
  'required': ['testPath', 'testSource'],
  'properties': {
    'testPath': {
      'type': 'string',
      'description':
          'Caminho relativo à raiz do repositório do NOVO arquivo de teste. '
          'Vazio se não for possível escrever o teste.',
    },
    'testSource': {
      'type': 'string',
      'description':
          'Conteúdo completo do arquivo de teste. Vazio se não for possível.',
    },
  },
};

const _instructions =
    'Você escreve UM teste automatizado que reproduz um bug relatado. '
    'Leia o código do repositório (a pasta atual) para seguir as convenções '
    'de teste do projeto (framework, imports, pastas). Não edite nenhum '
    'arquivo: devolva o caminho e o conteúdo do teste na resposta. O teste '
    'precisa FALHAR com o código atual e PASSAR depois de aplicada a '
    'correção sugerida. Ele deve rodar sozinho, sem rede, sem serviços '
    'externos e em poucos segundos. Se não for possível, devolva os dois '
    'campos vazios.';

/// O prompt do agente para [f].
String bugTestPrompt(BugFinding f, {String? testCommand}) {
  final b = StringBuffer()
    ..writeln('Escreva um teste que prove este bug.')
    ..writeln()
    ..writeln('## ${f.title}')
    ..writeln()
    ..writeln(
      '- Arquivo: `${f.file}`, linhas ${f.startLine}–${f.endLine}'
      '${f.symbol == null ? '' : ' (em `${f.symbol}`)'}',
    )
    ..writeln('- Foco: ${f.focus.label} · severidade ${f.severity.label}')
    ..writeln()
    ..writeln('### Trecho (a partir da linha ${f.snippetStart})')
    ..writeln('```')
    ..writeln(f.snippet)
    ..writeln('```')
    ..writeln()
    ..writeln('### O que acontece')
    ..writeln(f.whatHappens);
  if (f.howToReproduce.isNotEmpty) {
    b
      ..writeln()
      ..writeln('### Como reproduzir');
    for (final (i, s) in f.howToReproduce.indexed) {
      b.writeln('${i + 1}. $s');
    }
  }
  if (f.suggestedFix case final fix? when fix.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln('### Correção sugerida (será aplicada com `git apply`)')
      ..writeln('```diff')
      ..writeln(fix.trimRight())
      ..writeln('```');
  }
  b
    ..writeln()
    ..writeln('### Regras')
    ..writeln('- Um único arquivo NOVO de teste; não altere outros arquivos.')
    ..writeln(
      '- O teste falha hoje e passa com a correção acima; não dependa de '
      'detalhes que a correção não muda.',
    );
  if (testCommand != null) {
    b.writeln(
      '- Ele será rodado com o comando de teste do projeto restrito ao '
      'arquivo: `${bugTestCommandFor(testCommand, '<arquivo>') ?? testCommand}`.',
    );
  }
  return b.toString();
}

// --- comando de teste restrito a um arquivo ---------------------------------

/// Executores conhecidos que aceitam o caminho do arquivo no fim.
final _appendRunners = RegExp(
  r'^(?:\S+=\S*\s+)*(?:'
  r'(?:fvm\s+)?flutter\s+test|'
  r'dart\s+(?:run\s+)?test|'
  r'(?:python3?\s+-m\s+)?pytest|py\.test|'
  r'(?:uv\s+run\s+|poetry\s+run\s+)pytest|'
  r'(?:npx\s+|bunx\s+|pnpm\s+(?:exec\s+)?|yarn\s+)?(?:jest|vitest(?:\s+run)?)|'
  r'(?:yarn|pnpm|bun)\s+(?:run\s+)?test|'
  r'(?:bundle\s+exec\s+)?rspec|'
  r'(?:vendor/bin/)?phpunit|'
  r'mix\s+test'
  r')(?:\s|$)',
);

/// `npm test` / `npm run test`: os argumentos vão depois de `--`.
final _npmRunner = RegExp(r'^(?:\S+=\S*\s+)*npm\s+(?:run\s+)?test(?:\s|$)');

/// O comando de teste do projeto restrito ao arquivo [file] (relativo), ou
/// null quando não há como restringir.
///
/// Regra:
/// 1. O comando tem `{arquivo}` ou `{file}`: troca pelo caminho (com aspas).
/// 2. O último comando da linha (depois de `&&`, `;` ou `||`; sem `|`) é um
///    executor conhecido (`flutter test`, `dart test`, `pytest`, `jest`,
///    `vitest`, `yarn|pnpm|bun test`, `rspec`, `phpunit`, `mix test`):
///    acrescenta o caminho no fim. `npm test` / `npm run test`: acrescenta
///    `-- <arquivo>` (ou só o caminho se o comando já tem ` -- `).
/// 3. Senão: null (quem chama roda o comando inteiro, com
///    `PROMPTORIUM_TEST_FILE` no ambiente).
String? bugTestCommandFor(String command, String file) {
  final quoted = _shellQuote(file);
  if (command.contains('{arquivo}') || command.contains('{file}')) {
    return command.replaceAll('{arquivo}', quoted).replaceAll('{file}', quoted);
  }
  final cmd = command.trimRight();
  final last = cmd.split(RegExp(r'&&|\|\||;')).last.trim();
  if (last.contains('|')) return null;
  if (_npmRunner.hasMatch(last)) {
    return last.contains(' -- ') || last.endsWith(' --')
        ? '$cmd $quoted'
        : '$cmd -- $quoted';
  }
  if (_appendRunners.hasMatch(last)) return '$cmd $quoted';
  return null;
}

String _shellQuote(String s) => RegExp(r'^[A-Za-z0-9_./@%+=:,-]+$').hasMatch(s)
    ? s
    : "'${s.replaceAll("'", r"'\''")}'";

/// [path] é relativo, sem `..` e sem sair da raiz.
@visibleForTesting
bool safeRelativeTestPath(String path) {
  final p = path.replaceAll('\\', '/');
  if (p.isEmpty || p.startsWith('/') || p.startsWith('~')) return false;
  if (RegExp(r'^[A-Za-z]:').hasMatch(p)) return false;
  final parts = p.split('/');
  if (parts.any((s) => s == '..')) return false;
  if (parts.first == '.git' || parts.contains('.git')) return false;
  return !p.endsWith('/');
}

// --- o provador ----------------------------------------------------------------

/// [BugProver] com worktree descartável (R7, P5).
class WorktreeBugProver implements BugProver {
  WorktreeBugProver({
    required this.shell,
    required this.writer,
    ProjectConfig Function(String workspacePath)? loadConfig,
    GitService Function(String repoRoot)? git,
    this.testTimeout = bugProveTestTimeout,
    this.agentTimeout = bugProveAgentTimeout,
    Future<Directory> Function()? tempDir,
  }) : _loadConfig = loadConfig ?? ProjectConfig.loadSync,
       _git = git ?? GitService.new,
       _tempDir =
           tempDir ??
           (() => Directory.systemTemp.createTemp('promptorium-bug-'));

  final ShellRunner shell;
  final BugTestWriter writer;
  final Duration testTimeout;
  final Duration agentTimeout;
  final ProjectConfig Function(String) _loadConfig;
  final GitService Function(String) _git;
  final Future<Directory> Function() _tempDir;

  String? _testCommand(Workspace ws) {
    final c = _loadConfig(ws.path).testCommand?.trim();
    return c == null || c.isEmpty ? null : c;
  }

  @override
  Future<bool> available(Workspace ws) async => _testCommand(ws) != null;

  @override
  Future<BugProof?> prove(
    Workspace ws,
    BugFinding finding, {
    String? headSha,
  }) async {
    final testCommand = _testCommand(ws);
    if (testCommand == null) return null;
    final config = _loadConfig(ws.path);
    final root = _git(ws.path);
    final tmp = await _tempDir();
    final wt = '${tmp.path}/worktree';
    var added = false;
    try {
      // 1. Worktree destacada (sem branch) no commit da varredura.
      final ref = (headSha == null || headSha.trim().isEmpty)
          ? 'HEAD'
          : headSha.trim();
      if (ref.startsWith('-')) return null;
      await root.git(['worktree', 'add', '--detach', wt, ref]);
      added = true;
      final env = {
        ...worktreeEnvironment(root: ws.path, worktree: wt),
        'CI': 'true',
      };
      final setup = await WorktreeSetup(root: root, shell: shell).run(
        wt,
        copy: config.worktree.copy,
        prepare: config.worktree.prepare,
        timeout: config.gate.timeout,
        environment: env,
      );
      if (!setup.ok) {
        debugPrint('bugs: preparar a worktree falhou');
        return null;
      }

      // 2. O agente escreve o teste; o app grava dentro da worktree.
      final BugTestDraft? draft;
      try {
        draft = await writer(
          BugTestWriteRequest(
            workspace: ws,
            worktree: wt,
            finding: finding,
            prompt: bugTestPrompt(finding, testCommand: testCommand),
            instructions: _instructions,
            schema: bugTestSchema,
            timeout: agentTimeout,
          ),
        );
      } catch (e) {
        debugPrint('bugs: o agente não escreveu o teste — $e');
        return null;
      }
      if (draft == null || !safeRelativeTestPath(draft.testPath)) return null;
      final testPath = draft.testPath.replaceAll('\\', '/');
      final file = File('$wt/$testPath');
      await file.parent.create(recursive: true);
      await file.writeAsString(draft.testSource, flush: true);

      // 3. Roda restrito ao arquivo: precisa falhar.
      final command = bugTestCommandFor(testCommand, testPath) ?? testCommand;
      final runEnv = {...env, 'PROMPTORIUM_TEST_FILE': testPath};
      final before = await shell(
        command,
        cwd: wt,
        timeout: testTimeout,
        environment: runEnv,
      );
      // Passou, estourou o tempo ou nem rodou: não reproduziu.
      if (before.ok || before.timedOut || before.exitCode < 0) return null;

      // 4. Aplica a correção sugerida e roda de novo: precisa passar.
      ShellOutcome? after;
      String? applyError;
      final fix = finding.suggestedFix;
      if (fix == null || fix.trim().isEmpty) {
        applyError = 'Sem correção sugerida.';
      } else {
        applyError = await _applyFix(root, wt, '${tmp.path}/fix.diff', fix);
        if (applyError == null) {
          after = await shell(
            command,
            cwd: wt,
            timeout: testTimeout,
            environment: runEnv,
          );
        }
      }

      return BugProof(
        testPath: testPath,
        testSource: draft.testSource,
        failsBefore: true,
        passesAfter: after?.ok ?? false,
        output: _output(before, after, applyError),
      );
    } catch (e) {
      debugPrint('bugs: provar com teste falhou — $e');
      return null;
    } finally {
      // 5. Sempre: a worktree e a pasta temporária somem.
      await _cleanup(root, wt, tmp, added: added);
    }
  }

  /// `git apply` do diff; null = aplicou, senão o motivo.
  Future<String?> _applyFix(
    GitService root,
    String wt,
    String diffPath,
    String fix,
  ) async {
    await File(diffPath).writeAsString(fix.endsWith('\n') ? fix : '$fix\n');
    final g = _git(wt);
    GitException? last;
    for (final extra in const [
      <String>[],
      ['--recount'],
      ['-p0'],
    ]) {
      try {
        await g.git(['apply', '--whitespace=nowarn', ...extra, diffPath]);
        return null;
      } on GitException catch (e) {
        last = e;
      }
    }
    final why = (last?.stderr ?? '').trim();
    return 'A correção sugerida não se aplica'
        '${why.isEmpty ? '' : ': ${tailLines(why, 3)}'}';
  }

  Future<void> _cleanup(
    GitService root,
    String wt,
    Directory tmp, {
    required bool added,
  }) async {
    if (added) {
      try {
        await root.removeWorktree(wt, force: true);
      } catch (e) {
        debugPrint('bugs: remover a worktree $wt — $e');
      }
    }
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    } catch (e) {
      debugPrint('bugs: apagar $tmp — $e');
    }
    try {
      await root.git(['worktree', 'prune']);
    } catch (_) {}
  }

  String _output(ShellOutcome before, ShellOutcome? after, String? error) {
    final b = StringBuffer()
      ..writeln('Antes da correção (falhou):')
      ..writeln(tailLines(before.output.trimRight(), bugProveOutputLines));
    if (error != null) {
      b
        ..writeln()
        ..writeln(error);
    } else if (after != null) {
      b
        ..writeln()
        ..writeln(
          after.ok
              ? 'Depois da correção (passou):'
              : after.timedOut
              ? 'Depois da correção (estourou o tempo):'
              : 'Depois da correção (ainda falha):',
        )
        ..writeln(tailLines(after.output.trimRight(), bugProveOutputLines));
    }
    return b.toString().trimRight();
  }
}

/// O [WorktreeBugProver] do app (lido por `bugProverProvider`).
final worktreeBugProverProvider = Provider<WorktreeBugProver>(
  (ref) => WorktreeBugProver(
    shell: ref.read(shellRunnerProvider),
    writer: ref.read(bugTestWriterProvider),
  ),
);
