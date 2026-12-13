// SPEC-120 T5 · As regras em Atividades (R11, R16): os pedidos do modo
// perguntar em "Precisa de você" e, depois de "Retomar automáticos", os
// eventos que esperaram a pausa.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/providers.dart';
import '../../home/need_key.dart' show NeedKey;
import '../../home/need_snoozes.dart' show needHiddenKeysProvider;
import '../automations_backend.dart';
import 'automation_request_card.dart';
import 'automations_tab.dart' show AutomationWaitingCard;

class AutomationActivitiesStrip extends ConsumerWidget {
  const AutomationActivitiesStrip({super.key, this.maxHeight = 380, this.now});

  final double maxHeight;

  /// Fixed in tests and prints.
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final views =
        ref.watch(automationAllViewsProvider).value ??
        const <(Workspace, AutomationsView)>[];
    final paused = ref.watch(automationsPausedViewProvider);
    // SPEC-123 R10: a request snoozed in "Para você" leaves the list too.
    final hidden = views.any((v) => v.$2.requests.isNotEmpty)
        ? ref.watch(needHiddenKeysProvider)
        : const <String>{};
    final children = <Widget>[];
    for (final (ws, view) in views) {
      final caps = {for (final r in view.rules) r.id: r.tokenCap};
      for (final r in view.requests) {
        if (hidden.contains(NeedKey.automation(ws.id, r.id))) continue;
        children.add(
          AutomationRequestCard(
            workspace: ws,
            request: r,
            tokenCap: caps[r.ruleId],
            quotaUsed: view.quotaUsed,
            now: now,
          ),
        );
      }
      final waiting = view.waiting.where((w) => w.events > 0).toList();
      // R11: what waited shows during the pause too; "Rodar agora" after
      // "Retomar automáticos".
      if (waiting.isNotEmpty) {
        children.add(
          AutomationWaitingCard(
            workspace: ws,
            waiting: waiting,
            rules: view.rules,
            paused: paused,
            onChanged: () => ref.invalidate(automationAllViewsProvider),
          ),
        );
      }
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      key: const ValueKey('automation-activities'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, c) in children.indexed) ...[
              if (i > 0) const SizedBox(height: 10),
              c,
            ],
          ],
        ),
      ),
    );
  }
}
