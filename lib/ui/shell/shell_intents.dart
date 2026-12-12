import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'navigation.dart';

class OpenPaletteIntent extends Intent {
  const OpenPaletteIntent();
}

enum ZoomOp { zoomIn, zoomOut, reset }

class ZoomIntent extends Intent {
  const ZoomIntent(this.op);

  final ZoomOp op;
}

/// Ctrl+N: "Nova sessão".
class NewSessionIntent extends Intent {
  const NewSessionIntent();
}

/// Ctrl+/: the shortcut sheet.
class OpenShortcutsIntent extends Intent {
  const OpenShortcutsIntent();
}

/// F1: the "Sobre" dialog.
class OpenAboutIntent extends Intent {
  const OpenAboutIntent();
}

/// Ctrl+Shift+A / Ctrl+Shift+D: answer the oldest pending approval.
class AnswerOldestApprovalIntent extends Intent {
  const AnswerOldestApprovalIntent({required this.approve});

  final bool approve;
}

/// Ctrl+J: the box "Para você" with the first item selected (SPEC-123 R7).
class OpenNeedsMeIntent extends Intent {
  const OpenNeedsMeIntent();
}

/// Ctrl+\: Sessões side by side (second pane on / off).
class ToggleSplitIntent extends Intent {
  const ToggleSplitIntent();
}

class GoToSectionIntent extends Intent {
  const GoToSectionIntent(this.section);

  final AppSection section;
}

const _digits = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8,
  LogicalKeyboardKey.digit9,
  // The tenth item (SPEC-044): Ctrl+0, which was the zoom reset.
  LogicalKeyboardKey.digit0,
];

/// Global shortcuts of the shell.
final Map<ShortcutActivator, Intent> shellShortcuts = {
  const SingleActivator(LogicalKeyboardKey.keyK, control: true):
      const OpenPaletteIntent(),
  const SingleActivator(LogicalKeyboardKey.keyN, control: true):
      const NewSessionIntent(),
  const SingleActivator(LogicalKeyboardKey.slash, control: true):
      const OpenShortcutsIntent(),
  const SingleActivator(LogicalKeyboardKey.f1): const OpenAboutIntent(),
  const SingleActivator(LogicalKeyboardKey.keyJ, control: true):
      const OpenNeedsMeIntent(),
  const SingleActivator(LogicalKeyboardKey.backslash, control: true):
      const ToggleSplitIntent(),
  const SingleActivator(LogicalKeyboardKey.keyA, control: true, shift: true):
      const AnswerOldestApprovalIntent(approve: true),
  const SingleActivator(LogicalKeyboardKey.keyD, control: true, shift: true):
      const AnswerOldestApprovalIntent(approve: false),
  // Ctrl+= / Ctrl++ (with or without Shift, main row or numpad).
  const SingleActivator(LogicalKeyboardKey.equal, control: true):
      const ZoomIntent(ZoomOp.zoomIn),
  const SingleActivator(LogicalKeyboardKey.equal, control: true, shift: true):
      const ZoomIntent(ZoomOp.zoomIn),
  const SingleActivator(LogicalKeyboardKey.add, control: true):
      const ZoomIntent(ZoomOp.zoomIn),
  const SingleActivator(LogicalKeyboardKey.add, control: true, shift: true):
      const ZoomIntent(ZoomOp.zoomIn),
  const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
      const ZoomIntent(ZoomOp.zoomIn),
  const SingleActivator(LogicalKeyboardKey.minus, control: true):
      const ZoomIntent(ZoomOp.zoomOut),
  const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true):
      const ZoomIntent(ZoomOp.zoomOut),
  // Ctrl+0 is the tenth sidebar item (SPEC-044): the zoom goes back to
  // 100% with the numpad 0 or Ctrl+Shift+0.
  const SingleActivator(LogicalKeyboardKey.digit0, control: true, shift: true):
      const ZoomIntent(ZoomOp.reset),
  const SingleActivator(LogicalKeyboardKey.numpad0, control: true):
      const ZoomIntent(ZoomOp.reset),
  for (var i = 0; i < AppSection.shortcutItems.length && i < 10; i++)
    SingleActivator(_digits[i], control: true): GoToSectionIntent(
      AppSection.shortcutItems[i],
    ),
};
