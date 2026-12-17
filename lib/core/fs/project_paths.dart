import 'dart:io';

import 'user_home.dart';

/// `~/workspace` when it exists, else the home folder (where "Novo projeto"
/// creates the folder by default).
String defaultProjectParent({String? home}) {
  final h = home ?? homeDirOrNull() ?? Directory.systemTemp.path;
  final ws = localPath().join(h, 'workspace');
  return Directory(ws).existsSync() ? ws : h;
}

/// `/home/x/workspace` → `~/workspace`; on Windows
/// `C:\Users\x\workspace` → `~\workspace` (SPEC-127 R7). Accepts either
/// separator and, on Windows, any letter case.
String tildePath(String path, {String? home, bool? windows}) {
  final h = home ?? homeDirOrNull(windows: windows);
  if (h == null || h.isEmpty) return path;
  if (samePath(path, h, windows: windows)) return '~';
  final rel = relativeWithin(h, path, windows: windows);
  if (rel == null) return path;
  final sep = localPath(windows: windows).separator;
  return '~$sep${rel.replaceAll('/', sep)}';
}
