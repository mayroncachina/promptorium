import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/claude/claude_args.dart';

void main() {
  test('a short prompt stays an argument', () {
    expect(ClaudeOptions.appendSystemPromptArgs('Seja breve.'), [
      '--append-system-prompt',
      'Seja breve.',
    ]);
  });

  test('a long prompt goes by a file named by its hash (SPEC-137)', () async {
    final dir = await Directory.systemTemp.createTemp('args-');
    addTearDown(() => dir.delete(recursive: true));
    final text = 'á' * 40000;
    final a = ClaudeOptions.appendSystemPromptArgs(text, dir: dir.path);
    final b = ClaudeOptions.appendSystemPromptArgs(text, dir: dir.path);
    expect(a.first, '--append-system-prompt-file');
    expect(a, b);
    expect(File(a.last).readAsStringSync(), text);
    expect(a.join(' ').length, lessThan(1000));
  });
}
