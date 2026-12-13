// SPEC-120 T5 · "por regra" na spec (R16): a crítica ou a revisão que uma
// regra rodou nela, lido do que a ação gravou ao começar.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/theme/tokens.dart';
import '../automation_actions.dart' show AutomationLinks;
import '../automations_backend.dart' show automationOriginsProvider;
import 'automation_style.dart';

/// "revisão por regra · Revisar após comentário" on the path line of the
/// spec; nothing when no rule ran on it.
class AutomationSpecOrigin extends ConsumerWidget {
  const AutomationSpecOrigin({
    super.key,
    required this.workspaceId,
    required this.specId,
  });

  final int workspaceId;
  final int specId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final origins =
        ref.watch(automationOriginsProvider(workspaceId)).value ??
        const <String, String>{};
    final review = origins[AutomationLinks.review(specId)];
    final critique = origins[AutomationLinks.critique(specId)];
    final (what, rule) = review != null
        ? ('revisão', review)
        : critique != null
        ? ('crítica', critique)
        : (null, null);
    if (what == null) return const SizedBox.shrink();
    return Tooltip(
      message: 'A $what desta spec foi rodada pela regra "$rule".',
      child: AutomationTag(
        '$what por regra · $rule',
        key: const ValueKey('spec-automation-origin'),
        color: AppColors.amber,
      ),
    );
  }
}
