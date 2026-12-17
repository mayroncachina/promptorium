import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/features/sessions/app_notifier.dart';

void main() {
  test('the toast escapes XML and the quotes of PowerShell (SPEC-129 R5)',
      () async {
    final scripts = <String>[];
    final n = WindowsToastNotifier(run: (s) async => scripts.add(s));
    final id = await n.show('Sessão <a>', "precisa de você & d'água");
    expect(id, 1);
    final s = scripts.single;
    expect(s, contains('Sessão &lt;a&gt;'));
    expect(s, contains('precisa de você &amp; d&apos;água'));
    expect(s, contains(r"$x.LoadXml('<toast>"));
    expect(s, isNot(contains("d'água")));
  });
}
