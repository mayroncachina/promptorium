// SPEC-120 T5 · "Produziu" (R15) abre o que a regra produziu: a varredura
// na aba Bugs, a crítica ou a revisão na spec, a sessão da correção de CI.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../ui/shell/navigation.dart';
import '../../bugs/widgets/bug_screen_providers.dart' show bugsOpenScanProvider;
import '../../sessions/session_manager.dart' show selectedSessionProvider;
import '../../specs/spec_service.dart' show selectedSpecProvider;
import '../automation_actions.dart' show AutomationLinks;

/// Whether [link] opens somewhere ([openAutomationLink] does something).
bool automationLinkOpens(String? link) => switch (AutomationLinks.parse(link)) {
  ('bugs:varredura', final v) => int.tryParse(v) != null,
  ('critica' || 'revisao', final v) => int.tryParse(v) != null,
  ('ci', final v) => v.isNotEmpty,
  _ => false,
};

/// Opens what [link] points to; false when it points nowhere.
bool openAutomationLink(WidgetRef ref, String? link) {
  final nav = ref.read(navigationProvider.notifier);
  switch (AutomationLinks.parse(link)) {
    case ('bugs:varredura', final v) when int.tryParse(v) != null:
      ref.read(bugsOpenScanProvider.notifier).open(int.parse(v));
      nav.go(AppSection.project);
      return true;
    case ('critica' || 'revisao', final v) when int.tryParse(v) != null:
      ref.read(selectedSpecProvider.notifier).select(int.parse(v));
      nav.go(AppSection.specs);
      return true;
    case ('ci', final v) when v.isNotEmpty:
      ref.read(selectedSessionProvider.notifier).select(v);
      nav.go(AppSection.sessions);
      return true;
    default:
      return false;
  }
}
