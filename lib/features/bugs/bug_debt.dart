// SPEC-117 T4 · R18: "Virar débito" abre o registro da SPEC-112 preenchido.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/app_database.dart' show Workspace;
import '../debts/debt_actions.dart';
import 'bug_actions.dart';
import 'bug_contract.dart';

/// Opens the debt form of the SPEC-112 filled from [finding] (title, file
/// and line, motive and the finding as context). The row goes to the main
/// checkout and the dialog offers its own commit, as for any debt. Returns
/// the code (`DT-12`) or null when cancelled or failed (a toast says why).
Future<String?> openBugDebtForm(
  BuildContext context,
  WidgetRef ref,
  Workspace ws,
  BugFinding finding,
) async {
  final written = await openDebtForm(
    context,
    ref,
    repoRoot: ws.path,
    initial: bugDebtDraft(finding),
  );
  return written?.code;
}

/// What the screens call for "Virar débito" (R18): [openBugDebtForm]; the
/// widget tests swap it for a fake form.
typedef BugDebtForm = Future<String?> Function(
  BuildContext context,
  WidgetRef ref,
  Workspace ws,
  BugFinding finding,
);

final bugDebtFormProvider = Provider<BugDebtForm>((ref) => openBugDebtForm);
