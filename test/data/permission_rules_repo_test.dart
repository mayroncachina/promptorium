import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/core/permissions/action_category.dart';
import 'package:promptorium/core/permissions/permission_level.dart';
import 'package:promptorium/core/permissions/permission_rules_store.dart';
import 'package:promptorium/data/repos/app_settings_repo.dart';
import 'package:promptorium/data/repos/permission_rules_repo.dart';

import '../helpers/test_db.dart';

void main() {
  test('the profile and the adjustments go to app_settings as JSON and come '
      'back; none or a broken value is the default (SPEC-118 R2)', () async {
    final db = memoryDatabase();
    addTearDown(db.close);
    final store = DbPermissionRulesStore(db);
    expect(await store.loadSettings(), const PermissionSettings());
    final s = const PermissionSettings()
        .withProfile(PermissionProfile.livre)
        .withLevel(ActionCategory.pushDaSessao, PermissionLevel.auto);
    final fired = store.changes.first;
    await store.saveSettings(s);
    await fired;
    expect(await store.loadSettings(), s);
    expect(
      await AppSettingsRepo(db).get(PermissionSettingKeys.settings),
      contains('"perfil":"livre"'),
    );
    await AppSettingsRepo(db).set(PermissionSettingKeys.settings, '{x');
    expect(await store.loadSettings(), const PermissionSettings());
  });

  test('app rules per project: saved with id, origin, where and before; the '
      'same pattern is replaced; Desfazer removes (R11, D5)', () async {
    final db = memoryDatabase();
    addTearDown(db.close);
    final store = DbPermissionRulesStore(db);
    final at = DateTime(2026, 12, 10, 9, 31);
    final a = await store.addRule(
      AppPermissionRule(
        projectPath: '/p/vitrine',
        pattern: 'flutter build apk*',
        createdAt: at,
        where: 'SPEC-031',
        before: 'ASK (Comando sem categoria)',
      ),
    );
    expect(a.id, isNotNull);
    final b = await store.addRule(
      AppPermissionRule(
        projectPath: '/p/vitrine',
        pattern: 'docker compose up*',
        createdAt: at.add(const Duration(hours: 1)),
        where: 'sessão “subir banco”',
      ),
    );
    await store.addRule(
      AppPermissionRule(
        projectPath: '/p/outro',
        pattern: 'make*',
        createdAt: at,
      ),
    );
    final rules = await store.rulesFor('/p/vitrine');
    expect(
      [for (final r in rules) r.pattern],
      ['flutter build apk*', 'docker compose up*'],
    );
    expect(rules.first, a);
    expect(rules.first.origin, AppRuleOrigin.alwaysAllow);
    expect(rules.first.level, PermissionLevel.auto);

    final again = await store.addRule(
      AppPermissionRule(
        projectPath: '/p/vitrine',
        pattern: 'flutter build apk*',
        createdAt: at.add(const Duration(days: 1)),
        where: 'SPEC-040',
      ),
    );
    expect(again.id, a.id);
    expect((await store.rulesFor('/p/vitrine')).length, 2);

    await store.removeRule(b.id!);
    expect(
      [for (final r in await store.rulesFor('/p/vitrine')) r.pattern],
      ['flutter build apk*'],
    );
    expect((await store.rulesFor('/p/outro')).single.pattern, 'make*');
  });
}
