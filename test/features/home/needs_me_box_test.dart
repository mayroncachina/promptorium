import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promptorium/data/providers.dart';
import 'package:promptorium/data/repos/debt_links_repo.dart';
import 'package:promptorium/features/bugs/widgets/bug_screen_providers.dart';
import 'package:promptorium/features/debts/debt_table.dart';
import 'package:promptorium/features/debts/widgets/debts_screen.dart';
import 'package:promptorium/features/home/home_screen.dart';
import 'package:promptorium/features/home/need_actions.dart';
import 'package:promptorium/features/home/needs_me.dart';
import 'package:promptorium/features/specs/spec_service.dart';
import 'package:promptorium/ui/shell/command_palette.dart';
import 'package:promptorium/ui/shell/navigation.dart';
import 'package:promptorium/ui/shell/shell_intents.dart';
import 'package:promptorium/ui/shell/shortcut_sheet.dart';

import 'needs_me_box_fixture.dart';

/// SPEC-123 T3 · the box "Para você" on the Início (R6–R9, R12): a row and
/// a detail for each kind, the filter, the keys, snooze and dismiss through
/// the screen, the tabs, the empty box and the palette.

ValueKey<String> _k(String s) => ValueKey(s);

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

/// The tabs scroll sideways when the window (or the test font) is narrow.
Future<void> _tab(WidgetTester tester, String name) async {
  final tab = find.byKey(_k('need-tab-$name'));
  await tester.ensureVisible(tab);
  await tester.tap(tab);
}

ProviderContainer _c(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(HomeScreen)));

String _detailTitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(_k('need-detail-title'))).data!;

void main() {
  final items = canvasItems();
  NeedItem item(NeedKind kind) => items.firstWhere((i) => i.kind == kind);

  group('R8 · each kind', () {
    boxTest('has its row, its badges and its detail with the actions of '
        'its source', (tester) async {
      await pumpBox(tester);
      // Four bands, in the order of R3.
      for (final b in NeedBand.values) {
        expect(find.byKey(_k('need-band-title-${b.name}')), findsOneWidget);
      }
      expect(find.text('crítica grave'), findsWidgets);
      expect(find.text('duelo'), findsWidgets);
      expect(find.text('cancelada'), findsWidgets);
      expect(find.text('crítico'), findsWidgets);
      // The workspace shows on the row: two workspaces, scope "all".
      expect(find.byKey(_k('need-ws-${items.first.key}')), findsOneWidget);

      for (final it in items) {
        await tester.ensureVisible(find.byKey(_k('need-item-${it.key}')));
        await tester.tap(find.byKey(_k('need-item-${it.key}')));
        await settle(tester, 2);
        expect(_detailTitle(tester), it.title, reason: it.key);
        // Dismiss only in the bands 3 and 4 (R11).
        expect(
          find.byKey(_k('need-detail-dismiss')),
          it.dismissible ? findsOneWidget : findsNothing,
          reason: it.key,
        );
        if (it.approvable) {
          // The card of the session, and Aprovar / Recusar on the row.
          expect(find.byKey(_k('need-approve-${it.key}')), findsOneWidget);
          expect(find.byKey(_k('need-refuse-${it.key}')), findsOneWidget);
          expect(
            find.byKey(_k('need-approval-card-${it.approval!.requestId}')),
            findsOneWidget,
          );
          expect(find.text('Abrir na VIBE-002'), findsOneWidget);
        } else {
          expect(find.byKey(_k('need-open-${it.key}')), findsOneWidget);
          expect(find.text(needOpenLabel(it)), findsOneWidget, reason: it.key);
        }
        // The band 1 snoozes for one hour at most.
        expect(
          find.text(it.band == NeedBand.agent ? 'Adiar 1 h' : 'Adiar'),
          findsOneWidget,
        );
      }
    });

    boxTest('the gate shows its report and the severe critique', (
      tester,
    ) async {
      await pumpBox(tester);
      expect(_detailTitle(tester), 'Teto com falha variável');
      expect(find.text('RELATÓRIO DO GATE'), findsOneWidget);
      expect(find.textContaining('flutter test · 3 de 42'), findsOneWidget);
      expect(find.byKey(_k('need-detail-critique')), findsOneWidget);
      expect(find.text('Abrir decisão do gate'), findsOneWidget);
    });

    boxTest('a finding, a debt suggestion and a question each say what the '
        'source says', (tester) async {
      final c = await pumpBox(tester);
      void select(NeedKind k) => c.read(needSelectionProvider.notifier).set((
        key: item(k).key,
        index: 0,
      ));
      select(NeedKind.bug);
      await settle(tester, 2);
      expect(find.byKey(_k('need-detail-bug')), findsOneWidget);
      expect(find.textContaining('lib/calc/parser.dart:88'), findsWidgets);
      select(NeedKind.debtSuggestion);
      await settle(tester, 2);
      expect(find.byKey(_k('need-detail-debt')), findsOneWidget);
      expect(find.text('Recusar sugestão'), findsOneWidget);
      select(NeedKind.issue);
      await settle(tester, 2);
      expect(find.text('Abrir no Quadro'), findsOneWidget);
      select(NeedKind.pr);
      await settle(tester, 2);
      expect(find.text('Abrir review'), findsOneWidget);
    });
  });

  group('D6, D10 · Só este workspace', () {
    boxTest('keeps the items of the active workspace, says where the others '
        'are, and "Agora" follows', (tester) async {
      await pumpBox(tester);
      expect(
        find.text(
          '9 itens esperam uma decisão sua em 2 workspaces. O resto está '
          'andando sozinho.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(_k('home-now-scope')), findsNothing);
      await tester.tap(find.byKey(_k('need-scope-active')));
      await settle(tester);
      final calc = items.where((i) => i.workspaceId == wsCalc);
      for (final it in items) {
        expect(
          find.byKey(_k('need-item-${it.key}')),
          it.workspaceId == wsCalc ? findsOneWidget : findsNothing,
        );
      }
      expect(find.byKey(_k('need-tab-count-open')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(_k('need-tab-count-open'))).data,
        '${calc.length}',
      );
      expect(
        find.text(
          '5 de 9 itens · só calculadora. Os outros 4 estão em e2e118.',
        ),
        findsOneWidget,
      );
      // One workspace: no name on the row.
      expect(find.byKey(_k('need-ws-${calc.first.key}')), findsNothing);
      expect(find.byKey(_k('home-now-scope')), findsOneWidget);
      expect(find.text('só calculadora'), findsOneWidget);
      expect(find.text('Fora deste workspace'), findsOneWidget);
      // The detail follows: the first item of this workspace.
      expect(_detailTitle(tester), calc.first.title);
    });
  });

  group('R9 · keys', () {
    boxTest('J / K and the arrows walk, 1–4 filter and 0 clears', (
      tester,
    ) async {
      await pumpBox(tester);
      expect(_detailTitle(tester), items[0].title);
      await _press(tester, LogicalKeyboardKey.keyJ);
      expect(_detailTitle(tester), items[1].title);
      await _press(tester, LogicalKeyboardKey.arrowDown);
      expect(_detailTitle(tester), items[2].title);
      await _press(tester, LogicalKeyboardKey.keyK);
      expect(_detailTitle(tester), items[1].title);
      await _press(tester, LogicalKeyboardKey.arrowUp);
      expect(_detailTitle(tester), items[0].title);

      await _press(tester, LogicalKeyboardKey.digit3);
      expect(find.byKey(_k('need-band-title-decide')), findsOneWidget);
      expect(find.byKey(_k('need-band-title-agent')), findsNothing);
      // The detail takes the first item of the band.
      expect(_detailTitle(tester), item(NeedKind.bug).title);
      await _press(tester, LogicalKeyboardKey.digit0);
      expect(find.byKey(_k('need-band-title-agent')), findsOneWidget);
    });

    boxTest('R on what is not an approval does nothing; Enter opens the '
        'destination with its selection', (tester) async {
      final c = await pumpBox(tester);
      await _press(tester, LogicalKeyboardKey.keyR);
      expect(find.byKey(_k('need-dismiss-dialog')), findsNothing);
      expect(find.byKey(_k('need-toast')), findsNothing);

      Future<void> enter(NeedKind k) async {
        c.read(needSelectionProvider.notifier).set((
          key: item(k).key,
          index: 0,
        ));
        c.read(navigationProvider.notifier).go(AppSection.home);
        await settle(tester, 2);
        await _press(tester, LogicalKeyboardKey.enter);
        await settle(tester);
      }

      await enter(NeedKind.questions);
      expect(c.read(navigationProvider), AppSection.specs);
      expect(c.read(selectedSpecProvider), 9);
      expect(c.read(pendingQuestionsProvider), 9);
      expect(c.read(activeWorkspaceProvider)?.id, wsE2e);
    });

    boxTest('Enter on a finding opens it in Bugs; on a DP, its line in '
        'Débitos', (tester) async {
      final c = await pumpBox(tester);
      await tester.runAsync(
        () => openNeed(
          tester.element(find.byType(HomeScreen)),
          tester.element(find.byType(HomeScreen)) as WidgetRef,
          item(NeedKind.bug),
        ),
      );
      expect(c.read(navigationProvider), AppSection.project);
      expect(c.read(bugFocusProvider), (
        workspaceId: wsCalc,
        fingerprint: 'a1b2c3d4e5',
      ));
      c.read(navigationProvider.notifier).go(AppSection.home);
      await settle(tester);
      await tester.runAsync(
        () => openNeed(
          tester.element(find.byType(HomeScreen)),
          tester.element(find.byType(HomeScreen)) as WidgetRef,
          item(NeedKind.decision),
        ),
      );
      expect(c.read(navigationProvider), AppSection.debts);
      expect(c.read(debtsTabProvider), DebtKind.decision);
      expect(c.read(selectedDecisionProvider), 'DP-03');
      expect(c.read(debtsWorkspaceProvider), wsCalc);
    });
  });

  group('R10 · Adiar', () {
    boxTest('S opens the menu with the times; the item goes to Adiados, U '
        'undoes and "Trazer de volta" brings it back', (tester) async {
      final c = await pumpBox(tester);
      final q = item(NeedKind.questions);
      c.read(needSelectionProvider.notifier).set((key: q.key, index: 0));
      await settle(tester, 2);
      await _press(tester, LogicalKeyboardKey.keyS);
      expect(find.byKey(_k('need-snooze-menu')), findsOneWidget);
      expect(find.text('ADIAR SPEC-009'), findsOneWidget);
      expect(find.text('até 17:10'), findsOneWidget);
      expect(find.text('dom 9:00'), findsOneWidget);
      await tester.tap(find.byKey(_k('need-snooze-tomorrow')));
      await settle(tester);
      expect(find.byKey(_k('need-item-${q.key}')), findsNothing);
      expect(c.read(needsMeCountsProvider).total, items.length - 1);
      expect(
        tester.widget<Text>(find.byKey(_k('need-tab-count-snoozed'))).data,
        '1',
      );
      expect(find.textContaining('Adiado'), findsWidgets);

      // U undoes the snooze.
      await _press(tester, LogicalKeyboardKey.keyU);
      expect(find.byKey(_k('need-item-${q.key}')), findsOneWidget);
      expect(c.read(needsMeCountsProvider).total, items.length);

      // Again, then the tab and "Trazer de volta".
      await _press(tester, LogicalKeyboardKey.keyS);
      await tester.tap(find.byKey(_k('need-snooze-change')));
      await settle(tester);
      await _tab(tester, 'snoozed');
      await settle(tester);
      expect(find.byKey(_k('need-snoozed-${q.key}')), findsOneWidget);
      expect(find.text('Trazer de volta'), findsOneWidget);
      expect(find.textContaining('volta quando o item mudar'), findsOneWidget);
      await tester.tap(find.byKey(_k('need-stored-action-${q.key}')));
      await settle(tester);
      expect(find.byKey(_k('need-snoozed-${q.key}')), findsNothing);
      await _tab(tester, 'open');
      await settle(tester);
      expect(find.byKey(_k('need-item-${q.key}')), findsOneWidget);
    });

    boxTest('in the band 1 every option ends within the hour, and the menu '
        'says so', (tester) async {
      await pumpBox(tester);
      await _press(tester, LogicalKeyboardKey.keyS);
      expect(find.text('ADIAR SPEC-002 · ETAPA 3'), findsOneWidget);
      // The three options, all cut at 17:10.
      expect(find.text('até 17:10'), findsNWidgets(3));
      expect(
        find.textContaining('Agente parado: adiar vai até 1 hora'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_k('need-snooze-tomorrow')));
      await settle(tester);
      final rows = await tester.runAsync(
        () => _c(tester).read(needSnoozesRepoProvider).all(),
      );
      expect(rows!.single.until, boxNow.add(const Duration(hours: 1)));
    });
  });

  group('R11 · Dispensar', () {
    boxTest('the band 1 cannot be dismissed: no dialog, a toast', (
      tester,
    ) async {
      await pumpBox(tester);
      await _press(tester, LogicalKeyboardKey.keyD);
      expect(find.byKey(_k('need-dismiss-dialog')), findsNothing);
      expect(find.textContaining('Não dá para dispensar'), findsOneWidget);
      expect(find.byKey(_k('need-item-${items.first.key}')), findsOneWidget);
    });

    boxTest('a debt suggestion asks, is refused in Débitos, goes to '
        'Dispensados and "Desfazer" makes it pending again', (tester) async {
      final c = await pumpBox(tester);
      final d = item(NeedKind.debtSuggestion);
      c.read(needSelectionProvider.notifier).set((key: d.key, index: 0));
      await settle(tester, 2);
      await _press(tester, LogicalKeyboardKey.keyD);
      expect(find.byKey(_k('need-dismiss-dialog')), findsOneWidget);
      expect(find.text('Dispensar a sugestão de débito?'), findsOneWidget);
      // Cancel keeps it.
      await tester.tap(find.byKey(_k('need-dismiss-cancel')));
      await settle(tester);
      expect(find.byKey(_k('need-item-${d.key}')), findsOneWidget);

      await _press(tester, LogicalKeyboardKey.keyD);
      await tester.tap(find.byKey(_k('need-dismiss-confirm')));
      await settle(tester);
      expect(find.byKey(_k('need-item-${d.key}')), findsNothing);
      expect(find.textContaining('Sugestão recusada'), findsOneWidget);
      Future<String?> state() async =>
          (await tester.runAsync(() => c.read(debtLinksRepoProvider).byId(1)))
              ?.suggestionState;
      expect(await state(), DebtSuggestionState.discarded);

      await _tab(tester, 'dismissed');
      await settle(tester);
      expect(find.byKey(_k('need-dismissed-${d.key}')), findsOneWidget);
      expect(find.text('recusada'), findsOneWidget);
      expect(
        find.textContaining('a sugestão foi recusada em Débitos e decisões'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_k('need-stored-action-${d.key}')));
      await settle(tester);
      expect(find.byKey(_k('need-dismissed-${d.key}')), findsNothing);
      expect(await state(), DebtSuggestionState.pending);
    });

    boxTest('a finding only leaves the box; U undoes the dismissal', (
      tester,
    ) async {
      final c = await pumpBox(tester);
      final b = item(NeedKind.bug);
      c.read(needSelectionProvider.notifier).set((key: b.key, index: 0));
      await settle(tester, 2);
      await _press(tester, LogicalKeyboardKey.keyD);
      expect(find.text('Dispensar o achado?'), findsOneWidget);
      expect(find.textContaining('continua novo na aba Bugs'), findsWidgets);
      // Enter confirms.
      await _press(tester, LogicalKeyboardKey.enter);
      expect(find.byKey(_k('need-item-${b.key}')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(_k('need-tab-count-dismissed'))).data,
        '1',
      );
      await _press(tester, LogicalKeyboardKey.keyU);
      expect(find.byKey(_k('need-item-${b.key}')), findsOneWidget);
    });
  });

  group('E2E M4 · confirmação só onde a spec pede', () {
    test('sugestão de débito e achado pedem; o resto das faixas 3 e 4 não', () {
      expect(needsDismissConfirm(item(NeedKind.debtSuggestion)), isTrue);
      expect(needsDismissConfirm(item(NeedKind.bug)), isTrue);
      expect(needsDismissConfirm(item(NeedKind.questions)), isFalse);
    });

    boxTest('D numa pergunta em aberto dispensa direto, com U', (tester) async {
      final c = await pumpBox(tester);
      final q = item(NeedKind.questions);
      c.read(needSelectionProvider.notifier).set((key: q.key, index: 0));
      await settle(tester, 2);
      await _press(tester, LogicalKeyboardKey.keyD);
      expect(find.byKey(_k('need-dismiss-dialog')), findsNothing);
      expect(find.byKey(_k('need-item-${q.key}')), findsNothing);
      expect(find.byKey(_k('need-toast')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(_k('need-tab-count-dismissed'))).data,
        '1',
      );
      // Move away, then U: the item comes back selected (E2E M5).
      c.read(needSelectionProvider.notifier).set((
        key: items.first.key,
        index: 0,
      ));
      await _press(tester, LogicalKeyboardKey.keyU);
      expect(find.byKey(_k('need-item-${q.key}')), findsOneWidget);
      expect(c.read(needSelectionProvider).key, q.key);
      // A band filter pins the selection by key: the item shown stays the
      // one `A` / `R` act on.
      await _press(tester, LogicalKeyboardKey.digit1);
      final shown = c.read(needsMeShownProvider);
      expect(c.read(needSelectionProvider).key, shown.first.key);
      await _press(tester, LogicalKeyboardKey.digit0);
    });
  });

  group('R12 · empty', () {
    boxTest('"Nada esperando por você" with the next snoozed to come back', (
      tester,
    ) async {
      final q = item(NeedKind.questions);
      final c = await pumpBox(tester, items: [q]);
      await tester.runAsync(
        () => c
            .read(needSnoozeActionsProvider)
            .snooze(q, NeedSnoozeOption.tomorrow),
      );
      await settle(tester);
      expect(find.byKey(_k('need-empty')), findsOneWidget);
      expect(find.text('Nada esperando por você'), findsOneWidget);
      expect(
        find.text('1 adiado · o próximo volta amanhã às 9h (SPEC-009, e2e118)'),
        findsOneWidget,
      );
      expect(
        find.text('Nada espera uma decisão sua. O resto está andando sozinho.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_k('need-empty-snoozed')));
      await settle(tester);
      expect(c.read(needTabProvider), NeedTab.snoozed);
      expect(find.byKey(_k('need-snoozed-${q.key}')), findsOneWidget);
    });

    boxTest('with nothing snoozed, only the title and the shortcut', (
      tester,
    ) async {
      await pumpBox(tester, items: const []);
      expect(find.text('Nada esperando por você'), findsOneWidget);
      expect(find.byKey(_k('need-empty-next')), findsNothing);
      expect(find.text('abre esta caixa de qualquer tela'), findsOneWidget);
    });
  });

  group('R7 · palette, Ctrl+J and the sheet', () {
    boxTest('"o que precisa de mim" finds "Para você", which opens the box '
        'with the first item', (tester) async {
      final c = await pumpBox(tester);
      c.read(needTabProvider.notifier).set(NeedTab.dismissed);
      c.read(navigationProvider.notifier).go(AppSection.tasks);
      await settle(tester);
      final element = tester.element(find.byType(HomeScreen));
      showCommandPalette(
        element,
        ref: element as WidgetRef,
        onNavigate: c.read(navigationProvider.notifier).go,
      );
      await settle(tester);
      await tester.enterText(
        find.byType(TextField).last,
        'o que precisa de mim',
      );
      await settle(tester);
      expect(find.text('Para você'), findsWidgets);
      expect(
        find.textContaining('também: o que precisa de mim'),
        findsOneWidget,
      );
      expect(find.text('Ctrl J'), findsOneWidget);
      // The count of the box.
      expect(find.text('${items.length}'), findsWidgets);
      await tester.tap(find.textContaining('também: o que precisa de mim'));
      await settle(tester);
      expect(c.read(navigationProvider), AppSection.home);
      expect(c.read(needTabProvider), NeedTab.open);
      expect(c.read(needSelectionProvider).key, items.first.key);
    });

    test('Ctrl+J is a shell shortcut and the sheet lists the keys of the '
        'box', () {
      expect(
        shellShortcuts[const SingleActivator(
          LogicalKeyboardKey.keyJ,
          control: true,
        )],
        isA<OpenNeedsMeIntent>(),
      );
      final box = shortcutGroups.firstWhere(
        (g) => g.title == 'Caixa · Para você',
      );
      final keys = [for (final e in box.entries) e.keys];
      for (final k in [
        'Ctrl+J',
        'J · K · ↓↑',
        'Enter',
        'A · R',
        'S',
        'D',
        'U',
      ]) {
        expect(keys, contains(k));
      }
      expect(filterShortcuts('adiar').single.title, 'Caixa · Para você');
    });
  });
}
