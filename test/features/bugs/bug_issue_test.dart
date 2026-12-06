import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/git/issue_host.dart';
import 'package:promptorium/features/bugs/bug_contract.dart';
import 'package:promptorium/features/bugs/bug_issue.dart';

import '../issues/fake_issue_client.dart';
import 'fake_bug_store.dart';

void main() {
  final github = FakeIssueClient();
  final gitlab = FakeIssueClient(kind: IssueHostKind.gitlab);

  test('título [bug] e labels: labels-bug + gravidade + bug-finder (R14)', () {
    final f = testFinding();
    expect(
      bugIssueTitle(f),
      '[bug] Dois cliques em "Criar issue" criam duas issues',
    );
    expect(bugIssueLabels(['bug'], [f]), ['bug', 'crítico', 'bug-finder']);
    expect(
      bugIssueLabels(
        ['defeito', 'bug-finder'],
        [testFinding(severity: BugSeverity.medium)],
      ),
      ['defeito', 'bug-finder', 'médio'],
    );
    // Grouped: the worst severity.
    expect(
      bugIssueLabels(const [], [
        testFinding(severity: BugSeverity.low),
        testFinding(severity: BugSeverity.high),
      ]),
      ['alto', 'bug-finder'],
    );
  });

  test('âncora das linhas: GitHub #L141-L144, GitLab #L141-144, uma linha '
      '#L141', () {
    expect(bugLineAnchor(IssueHostKind.github, 141, 144), '#L141-L144');
    expect(bugLineAnchor(IssueHostKind.gitlab, 141, 144), '#L141-144');
    expect(bugLineAnchor(IssueHostKind.github, 141, 141), '#L141');
    expect(bugLineAnchor(IssueHostKind.gitlab, 141, 141), '#L141');
  });

  test('corpo no GitHub: cabeçalho, seções, link fixado no SHA, diff, teste '
      'recolhido, contexto e marcador', () {
    final body = bugIssueBody(github, testFinding(), scan: testScan());
    expect(
      body,
      startsWith(
        '**Achado pelo bug finder** em 05/12 · foco Concorrência e async · '
        'gravidade **crítico** · confiança **alta**\n',
      ),
    );
    expect(body, contains('### O que acontece\n\nA trava olha o estado'));
    expect(
      body,
      contains(
        '### Como reproduzir\n\n- Nova spec no modo perguntar, com a rede '
        'caída.\n- Clicar duas vezes',
      ),
    );
    expect(
      body,
      contains(
        '[lib/features/issues/issue_new_spec.dart#L141-L144]'
        '(https://github.com/ana/calc/blob/8f6e0d0a1b2c3d4e/'
        'lib/features/issues/issue_new_spec.dart#L141-L144)'
        ', em `IssueCreationController.start` (fixado no SHA 8f6e0d0)',
      ),
    );
    expect(body, contains('### Correção sugerida\n\n```diff\n-    final'));
    expect(
      body,
      contains(
        '<details>\n<summary><b>Teste que prova</b> · '
        '<code>issue_new_spec_race_test.dart</code>, falha hoje e passa com '
        'a correção</summary>',
      ),
    );
    expect(body, contains('```dart\ntest('));
    expect(body, contains('</details>'));
    expect(
      body,
      contains(
        'Varredura de `lib/features/issues/` · outros 6 achados ficaram no '
        'Promptorium.',
      ),
    );
    expect(body, endsWith('<!-- promptorium:bug fp=3f9a1c0d5e6b7a81 -->'));
    expect(
      RegExp('promptorium:bug fp=').allMatches(body).length,
      1,
      reason: 'one marker',
    );
  });

  test('corpo no GitLab: /-/blob/ e #L141-144', () {
    final body = bugIssueBody(gitlab, testFinding(), scan: testScan());
    expect(
      body,
      contains(
        '(https://gitlab.com/ana/calc/-/blob/8f6e0d0a1b2c3d4e/'
        'lib/features/issues/issue_new_spec.dart#L141-144)',
      ),
    );
  });

  test('sem correção, sem teste, ou caixas desmarcadas: as seções somem', () {
    final none = bugIssueBody(
      github,
      testFinding(proof: null, suggestedFix: null),
    );
    expect(none, isNot(contains('Correção sugerida')));
    expect(none, isNot(contains('<details>')));
    expect(none, isNot(contains('fixado no SHA')), reason: 'no scan');
    expect(none, contains('/blob/HEAD/'));
    final off = bugIssueBody(
      github,
      testFinding(),
      scan: testScan(),
      options: const BugIssueOptions(includeFix: false, includeProof: false),
    );
    expect(off, isNot(contains('Correção sugerida')));
    expect(off, isNot(contains('Teste que prova')));
  });

  test('issue com todos: uma seção por achado, do pior ao mais leve, e todos '
      'os marcadores', () {
    final a = testFinding(
      id: 1,
      fingerprint: 'aaaa000000000000',
      title: 'Timer sobrevive ao dispose',
      severity: BugSeverity.high,
    );
    final b = testFinding(id: 2, fingerprint: 'bbbb000000000000');
    final body = bugGroupedIssueBody(github, [a, b], scans: {7: testScan()});
    expect(body, startsWith('**2 achados do bug finder**'));
    expect(
      body.indexOf('## 1 · Dois cliques'),
      lessThan(body.indexOf('## 2 · Timer sobrevive')),
    );
    expect(body, contains('#### O que acontece'));
    expect(body, contains(bugIssueMarker('aaaa000000000000')));
    expect(body, contains(bugIssueMarker('bbbb000000000000')));
    expect(
      bugGroupedIssueTitle([a, b], scan: testScan()),
      '[bug] 2 bugs achados pelo bug finder em lib/features/issues/',
    );
  });

  test('comentário (R15): o achado no mesmo formato, com o marcador', () {
    final c = bugIssueComment(github, [testFinding()], scans: {7: testScan()});
    expect(c, startsWith('O bug finder do Promptorium achou'));
    expect(c, contains('### [bug] Dois cliques'));
    expect(c, contains('**Achado pelo bug finder** em 05/12'));
    expect(c, contains('#L141-L144'));
    expect(c, contains(bugIssueMarker('3f9a1c0d5e6b7a81')));
  });

  test('palavras-chave e parecença do título', () {
    expect(
      bugTitleKeywords(
        '[bug] Qualquer falha do glab vira "glab não está logado"',
      ),
      ['qualquer', 'falha', 'glab', 'logado'],
    );
    expect(
      bugTitleSimilarity(
        'Qualquer falha do glab vira "glab não está logado"',
        'Erro do glab mostra login: não está logado',
      ),
      greaterThanOrEqualTo(.5),
    );
    expect(bugTitleSimilarity('Timer do debounce', 'Cor do botão'), 0);
  });
}
