import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../permissions/permission_gate.dart' show humanOnlyRefusalText;
import '../fs/user_home.dart';
import '../process/platform_process.dart';
import '../permissions/permission_log.dart'
    show PermissionLogEntry, hookAutoLogEntry;

/// Hooks the app adds to every session through a temporary `--settings`
/// file (nothing goes to the user's `~/.claude/settings.json`). The hook is
/// a small Python 3 script written next to it; it reads the event on stdin
/// and answers like a user hook. What it did goes to `hooks.log` (JSON
/// lines), read by the app after each tool result (timeline cards).
///
/// Verified on CLI 2.1.302 (docs/pesquisa/hooks-settings-stream-json.md):
/// `PreToolUse` with `permissionDecision: deny` refuses the call and the
/// reason reaches the agent; `PostToolUse` and `SessionEnd` run; the user's
/// own hooks keep running.
enum ManagedHook {
  /// `PreToolUse`: "Níveis de permissão" (SPEC-118 R7). Refuses HUMAN
  /// ONLY in every mode (the old dangerous commands among them) and, in
  /// "Por níveis", lets AUTO run without asking.
  block('Níveis de permissão', 'PreToolUse'),

  /// `PostToolUse` on Edit / Write / MultiEdit: runs `formatar:`.
  format('Formatar ao editar', 'PostToolUse'),

  /// `SessionEnd`: records why the session ended.
  end('Registrar fim da sessão', 'SessionEnd'),

  /// `PreToolUse` on Bash: the Vigia de segredos (SPEC-085 R1) checks what
  /// a `git commit`, `git push` or `gh pr create` would send.
  secrets('Vigia de segredos', 'PreToolUse');

  const ManagedHook(this.label, this.event);

  final String label;
  final String event;

  /// `app_settings` key: '0' = off (default on). The Vigia de segredos
  /// follows its own switch (Configurações › Vigia de segredos, R14).
  String get settingKey =>
      this == secrets ? secretsEnabledSettingKey : 'hooks.$name';

  String get description => switch (this) {
    block =>
      'Antes de cada ação do agente: recusa o que é HUMAN ONLY em qualquer '
          'modo (push para main, push --force, rm -rf / ou ~, sudo, '
          'bloquear-comandos do config.yml…) e, no modo Por níveis, deixa o '
          'AUTO rodar sem perguntar. Os níveis ficam em Configurações › '
          'Permissões.',
    format =>
      'Depois de cada edição: roda o formatar: do config.yml com o arquivo '
          'editado.',
    end => 'Ao encerrar o processo: registra o motivo na timeline.',
    secrets =>
      'Antes de git commit, git push e gh pr create: procura chaves, tokens '
          'e arquivos .env no que vai sair e bloqueia o comando.',
  };
}

/// `app_settings` key of the Vigia de segredos (SPEC-085 R14): '0' = off.
const secretsEnabledSettingKey = 'secrets.enabled';

/// One rule of the `PreToolUse` hook: a regular expression searched in the
/// Bash command.
@immutable
class BlockRule {
  const BlockRule(this.name, this.pattern);

  final String name;
  final String pattern;

  Map<String, String> toJson() => {'nome': name, 're': pattern};
}

/// Built-in rules (see [ManagedHook.block]).
const builtinBlockRules = [
  BlockRule(
    'git push --force',
    r'\bgit\b[^;&|]*\bpush\b[^;&|]*(\s--force(?!-with-lease)\b|\s-f\b)',
  ),
  BlockRule(
    'rm -rf na raiz ou na home',
    r'\brm\s+-[A-Za-z]*\s+(/|~|\$HOME)/?\*?(\s|$|;|&)',
  ),
  BlockRule('git worktree remove', r'\bgit\b[^;&|]*\bworktree\s+remove\b'),
];

/// Extra rules of a session on a PR brought into the app (SPEC-050 R7):
/// `git push --force*`, `git push -f*` and `git push --force-with-lease*`
/// anywhere in the push, and a `+refspec` (a forced push too).
const prForcePushRules = [
  BlockRule(
    'git push --force* (PR trazido)',
    r'\bgit\b[^;&|]*\bpush\b[^;&|]*\s(--force\S*|-f\S*|-[A-Za-z]*f[A-Za-z]*)(\s|$|;|&|\|)',
  ),
  BlockRule(
    'git push +refspec (PR trazido)',
    r'\bgit\b[^;&|]*\bpush\b[^;&|]*\s\+\S',
  ),
];

/// `bloquear-comandos:` glob → [BlockRule]: `*` is anything; the pattern
/// may appear anywhere in the command.
BlockRule globRule(String glob) {
  final re = glob.split('*').map(RegExp.escape).join('.*');
  return BlockRule(glob, re);
}

/// Every rule of a session: built-in, the project's, [extra] and, for a session in a
/// worktree, `git -C <root>` / `cd <root>` (the main repository is not
/// touched from a worktree).
List<BlockRule> blockRules({
  List<String> projectGlobs = const [],
  String? root,
  String? cwd,
  List<BlockRule> extra = const [],
}) => [
  ...builtinBlockRules,
  for (final g in projectGlobs) globRule(g),
  ...extra,
  if (root != null && cwd != null && root != cwd) ...[
    BlockRule(
      'git -C na raiz do repositório',
      '\\bgit\\s+-C\\s+[\'"]?${RegExp.escape(root)}/?[\'"]?(\\s|\$)',
    ),
    BlockRule(
      'cd para a raiz do repositório',
      '\\bcd\\s+[\'"]?${RegExp.escape(root)}/?[\'"]?(\\s|\$|;|&)',
    ),
  ],
];

/// Whether [command] is refused by [rules] (same search as the script);
/// returns the rule's name.
String? blockedBy(String command, List<BlockRule> rules) {
  for (final r in rules) {
    if (RegExp(r.pattern).hasMatch(command)) return r.name;
  }
  return null;
}

/// What a hook did (a line of `hooks.log`).
@immutable
class HookActivity {
  const HookActivity({
    required this.hook,
    required this.text,
    required this.at,
    this.error = false,
    this.secrets,
    this.waived = const [],
    this.timedOut = false,
    this.provider = 'claude',
    this.released,
  });

  final ManagedHook hook;

  /// An action the levels hook released as AUTO by itself (SPEC-126 R11):
  /// it goes to the record of the decisions only, never to the timeline
  /// nor to the hook activity.
  final PermissionLogEntry? released;

  /// Who ran the hook (SPEC-103 R6): `claude` or `codex` — the `provedor`
  /// of the log line (absent in logs of older scripts = `claude`), or the
  /// Codex for its `hook/*` notifications and the app's post-turn checks.
  final String provider;

  /// A commit, push or PR of the agent blocked by the Vigia de segredos
  /// (SPEC-085 R1, R7): the log line as it came (findings already masked).
  final Map<String, Object?>? secrets;

  /// Waivers that let a command through (R12: their last use is touched).
  final List<int> waived;

  /// The check took longer than its limit; the command went unchecked
  /// (R16).
  final bool timedOut;

  /// Timeline line ("Hook bloqueou `git push --force`").
  final String text;
  final DateTime at;
  final bool error;

  static HookActivity? fromLogLine(String line) {
    Object? j;
    try {
      j = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (j is! Map) return null;
    final at = DateTime.tryParse('${j['em'] ?? ''}') ?? DateTime.now();
    final provider = j['provedor'] is String
        ? j['provedor'] as String
        : 'claude';
    return switch (j['evento']) {
      'bloqueio' => HookActivity(
        hook: ManagedHook.block,
        text: 'Hook bloqueou `${j['comando']}` (${j['regra']})',
        at: at,
        provider: provider,
        error: true,
      ),
      // SPEC-118 R12: a HUMAN ONLY refused by the hook.
      'nivel' => HookActivity(
        hook: ManagedHook.block,
        text: humanOnlyRefusalText(
          text: '${j['comando'] ?? ''}',
          categoryId: '${j['categoria'] ?? ''}',
          rule: '${j['regra'] ?? ''}',
        ),
        at: at,
        provider: provider,
        error: true,
      ),
      // SPEC-126 R11: an AUTO the levels hook answered `allow` alone.
      'auto' => switch (hookAutoLogEntry(j, at: at)) {
        final e? => HookActivity(
          hook: ManagedHook.block,
          text: '',
          at: at,
          provider: provider,
          released: e,
        ),
        null => null,
      },
      'formatado' => HookActivity(
        hook: ManagedHook.format,
        text: j['ok'] == true
            ? 'Formatado: ${j['arquivo']}'
            : 'Falha ao formatar ${j['arquivo']}: ${j['saida'] ?? ''}'.trim(),
        at: at,
        provider: provider,
        error: j['ok'] != true,
      ),
      'fim' => HookActivity(
        hook: ManagedHook.end,
        text: 'Sessão encerrada (${j['motivo'] ?? '?'})',
        at: at,
        provider: provider,
      ),
      'segredo' => HookActivity(
        hook: ManagedHook.secrets,
        text: secretBlockTitle(
          '${j['acao'] ?? 'commit'}',
          (j['achados'] is List) ? (j['achados'] as List).length : 0,
        ),
        at: at,
        provider: provider,
        error: true,
        secrets: j.cast<String, Object?>(),
      ),
      'segredo_liberado' => HookActivity(
        hook: ManagedHook.secrets,
        text: 'Vigia de segredos: commit liberado por justificativa',
        at: at,
        provider: provider,
        waived: [
          if (j['ignorados'] case final List l)
            for (final e in l)
              if (e is num) e.toInt(),
        ],
      ),
      'segredo_tempo' => HookActivity(
        hook: ManagedHook.secrets,
        text: 'Vigia de segredos: tempo esgotado, commit não conferido',
        at: at,
        provider: provider,
        error: true,
        timedOut: true,
      ),
      _ => null,
    };
  }
}

/// "Vigia de segredos bloqueou o commit · 2 achados" (R7).
String secretBlockTitle(String action, int count) {
  final what = switch (action) {
    'push' => 'o push',
    'pr' => 'o PR',
    _ => 'o commit',
  };
  return 'Vigia de segredos bloqueou $what · $count '
      '${count == 1 ? 'achado' : 'achados'}';
}

/// The hook script (Python 3, standard library only).
const hookScript = r'''
import datetime, hashlib, json, math, os, re, shlex, subprocess, sys, time

# SPEC-130: on Windows a pipe uses the ANSI code page (cp1252), and the
# agent reads the hook's answer as UTF-8.
for _stream in (sys.stdin, sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8")
    except Exception:
        pass

HERE = os.path.dirname(os.path.abspath(__file__))
# SPEC-103 R1: the same script for both providers; the Codex adapter calls
# it with `--provedor codex` (the Claude command is unchanged).
PROVIDER = sys.argv[sys.argv.index("--provedor") + 1] \
    if "--provedor" in sys.argv[:-1] else "claude"


def main():
    cfg = json.load(open(os.path.join(HERE, "hooks-config.json"), encoding="utf-8"))
    ev = json.load(sys.stdin)
    # SPEC-103 R2: the Codex names its events in camelCase.
    name = EVENTS.get(ev.get("hook_event_name"), ev.get("hook_event_name"))

    def log(obj):
        obj["em"] = datetime.datetime.now().isoformat()
        obj["provedor"] = PROVIDER
        with open(cfg["log"], "a", encoding="utf-8") as f:
            f.write(json.dumps(obj, ensure_ascii=False) + "\n")

    tool_input = ev.get("tool_input") or {}
    if not isinstance(tool_input, dict):
        tool_input = {"command": tool_input}
    tool = ev.get("tool_name")
    cwd = ev.get("cwd") or None
    if name == "PreToolUse":
        # SPEC-118 R7, D9: Níveis de permissão HUMAN ONLY → Vigia de
        # segredos → `allow` for AUTO (only in "Por níveis"); ASK and
        # CHECKED (SPEC-126 R3: the app calls the conferente) print nothing
        # and the request reaches the app.
        decision = perm_decide(cfg, tool, tool_input)
        if decision is not None and decision["nivel"] == "human-only":
            dec = next(p for p in decision["partes"] if p["nivel"] == "human-only")
            log({"evento": "nivel", "comando": dec["texto"],
                 "categoria": dec["categoria"], "regra": dec["regra"]})
            deny(decision["mensagem"])
            return
        if tool in SHELL_TOOLS:
            cmd = shell_command(tool_input)
            if decision is None:
                # No classifier data (an older config): the block rules.
                for rule in cfg.get("bloquear", []):
                    if re.search(rule["re"], cmd):
                        log({"evento": "bloqueio", "comando": cmd, "regra": rule["nome"]})
                        deny("Promptorium: comando bloqueado (%s). Não tente contornar; "
                             "se for necessário, peça ao usuário." % rule["nome"])
                        return
            reason = check_secrets(cfg, cmd, cwd or os.getcwd(), log)
            if reason:
                deny(reason)
                return
        if decision is not None and decision["nivel"] == "auto" \
                and cfg.get("niveis_allow"):
            # SPEC-126 R11: the AUTO the hook released goes to the record
            # (the app masks the command and drops the repeats).
            if PROVIDER != "codex":
                part = decision["partes"][0] if decision["partes"] else {}
                text = shell_command(tool_input) if tool in SHELL_TOOLS \
                    else part.get("texto") or tool or ""
                log({"evento": "auto", "ferramenta": tool or "",
                     "comando": text[:2000], "categoria": part.get("categoria", ""),
                     "tool_use_id": ev.get("tool_use_id")})
            allow()
    elif name == "PostToolUse" and cfg.get("formatar"):
        if tool in ("Edit", "Write", "MultiEdit"):
            paths = [tool_input.get("file_path")]
        elif tool in PATCH_TOOLS:
            paths = patch_paths(patch_text(tool_input))
        else:
            return
        for path in paths:
            if path:
                format_file(cfg, path, cwd, log)
    elif name == "SessionEnd":
        log({"evento": "fim", "motivo": ev.get("reason")})


# --- Both providers (SPEC-103 R2) --------------------------------------------

EVENTS = {"preToolUse": "PreToolUse", "postToolUse": "PostToolUse",
          "sessionEnd": "SessionEnd"}
# Claude: Bash. Codex: its shell tools (`shell`, `exec_command`, ...).
SHELL_TOOLS = ("Bash", "shell", "local_shell", "exec_command", "unified_exec",
               "container.exec", "shell_command")
PATCH_TOOLS = ("apply_patch", "ApplyPatch")
PATCH_FILE = re.compile(r"^\*\*\* (Add File|Update File|Delete File|Move to): (.+?)\s*$",
                        re.M)


def shell_command(ti):
    """The command line of a shell call: a string (Claude, Codex `cmd`) or
    an argv (Codex `shell`), where `bash -lc <script>` is the script."""
    c = ti.get("command")
    if c is None:
        c = ti.get("cmd")
    if isinstance(c, list):
        args = [str(a) for a in c]
        if len(args) >= 3 and os.path.basename(args[0]) in ("bash", "sh", "zsh") \
                and args[1] in ("-c", "-lc"):
            return args[2]
        return shlex.join(args)
    return c or ""


def patch_text(ti):
    for k in ("patch", "input", "command"):
        v = ti.get(k)
        if isinstance(v, list):
            v = "\n".join(str(a) for a in v)
        if isinstance(v, str) and "*** " in v:
            return v
    return ""


def patch_paths(patch):
    """Files an `apply_patch` left in place: added and updated, the new
    name of a moved one; a deleted file is not formatted."""
    out = []
    for kind, path in PATCH_FILE.findall(patch):
        if kind == "Delete File":
            if path in out:
                out.remove(path)
            continue
        if kind == "Move to" and out:
            out[-1] = path
            continue
        if path not in out:
            out.append(path)
    return out


def format_file(cfg, path, cwd, log):
    full = path if os.path.isabs(path) or not cwd else os.path.join(cwd, path)
    shell = cfg.get("shell")
    # Windows: the app's shell (Git Bash, else cmd), like its other project
    # commands; quoting by the rules of that shell.
    quote = subprocess.list2cmdline([full]) if shell and \
        os.path.basename(shell[0]).lower().startswith("cmd") else shlex.quote(full)
    cmd = cfg["formatar"].replace("{arquivo}", quote)
    try:
        r = subprocess.run(shell + [cmd] if shell else cmd, shell=not shell,
                           cwd=cwd, capture_output=True, text=True,
                           encoding="utf-8", errors="replace", timeout=60)
        ok, out = r.returncode == 0, (r.stdout + r.stderr)[-2000:]
    except subprocess.TimeoutExpired:
        ok, out = False, "tempo esgotado (60 s)"
    # `/` on every system: the activity shows lib/a.dart, not lib\\a.dart.
    rel = os.path.relpath(full, cwd or HERE).replace(os.sep, "/")
    log({"evento": "formatado", "arquivo": rel, "ok": ok, "saida": out.strip()})


def deny(reason):
    """Refuses the tool call in the provider's format. Claude: the
    `permissionDecision: deny` JSON. Codex: exit code 2 with the reason on
    stderr, which its hooks pass to the model."""
    if PROVIDER == "codex":
        sys.stderr.write(reason + "\n")
        sys.stderr.flush()
        sys.exit(2)
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }}, ensure_ascii=False))


def allow():
    """AUTO (SPEC-118 R7): the call runs without a request to the app.
    Claude only: the Codex hooks have no `allow` (its levels are decided
    at the approval, in the app)."""
    if PROVIDER == "codex":
        return
    print(json.dumps({"hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "allow",
        "permissionDecisionReason": "Promptorium: AUTO (Níveis de permissão)",
    }}, ensure_ascii=False))


def perm_decide(cfg, tool, ti):
    """The level of a call by the session's levels; None without them (the
    hook off, an older config) or on an error (a broken classifier never
    stops the agent: the request goes to the app)."""
    pc = cfg.get("permissoes")
    if not pc:
        return None
    try:
        return perm_classify_tool(pc, tool or "", ti)
    except Exception:
        return None


# --- Vigia de segredos (SPEC-085) -------------------------------------------
# Same algorithm as lib/core/secrets/secret_scanner.dart, over the same
# rules (secrets.json); test/core/secrets/secret_parity_test.dart compares
# both. The value of a finding never leaves scan_diff: only the mask and
# the salted fingerprint.

HUNK = re.compile(r"^@@ -\d+(,\d+)? \+(\d+)", re.ASCII)
ENV_KEY = re.compile(r"^\s*(export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=", re.ASCII)
HEX = re.compile(r"^[0-9a-fA-F]+$", re.ASCII)


def parse_diff(diff):
    files, cur, in_hunk, new_line = [], None, False, 0
    for raw in diff.split("\n"):
        if raw.startswith("diff --git "):
            cur = {"path": None, "binary": False, "deleted": False, "added": []}
            files.append(cur)
            in_hunk = False
            i = raw.rfind(" b/")
            if i >= 0:
                cur["path"] = raw[i + 3:]
            continue
        if cur is None:
            continue
        if raw.startswith("@@"):
            m = HUNK.match(raw)
            if m:
                new_line = int(m.group(2))
                in_hunk = True
            continue
        if in_hunk:
            if raw.startswith("+"):
                cur["added"].append((new_line, raw[1:]))
                new_line += 1
                continue
            if raw.startswith(" "):
                new_line += 1
                continue
            if raw.startswith("-") or raw.startswith("\\"):
                continue
            in_hunk = False
        if raw.startswith("+++ "):
            p = raw[4:]
            if p == "/dev/null":
                cur["deleted"] = True
            elif p.startswith("b/"):
                cur["path"] = p[2:]
        elif raw.startswith("deleted file mode"):
            cur["deleted"] = True
        elif raw.startswith("Binary files "):
            cur["binary"] = True
            if raw.endswith(" and /dev/null differ"):
                cur["deleted"] = True
    return files


def entropy(s):
    if not s:
        return 0.0
    counts = {}
    for c in s:
        counts[c] = counts.get(c, 0) + 1
    h = 0.0
    for c in counts.values():
        p = c / len(s)
        h -= p * (math.log(p) / math.log(2))
    return h


def thousands(n):
    return "{:,}".format(n).replace(",", ".")


def mask(value, rule, header=None):
    if rule.get("bloco"):
        return "%s •••• (%s caracteres)" % (
            header or "-----BEGIN PRIVATE KEY-----", thousands(len(value)))
    prefix = ""
    for p in rule.get("prefixos", []):
        if value.startswith(p):
            prefix = p
            break
    if not prefix and len(value) > 4:
        prefix = value[:2]
    return "%s••••••••(%d)" % (prefix, len(value))


def fingerprint(value, salt):
    return hashlib.sha256((salt + "\0" + value).encode("utf-8")).hexdigest()


def short_line(s):
    t = s.strip(" \t\r")
    return t if len(t) <= 160 else t[:160] + "…"


def scan_diff(diff, sc):
    rules = sc.get("regras", [])
    salt = sc.get("sal", "")
    partial = len(diff.encode("utf-8")) > sc.get("limite", 5242880)
    globs = [(re.compile(g["re"], re.ASCII), g["base"]) for g in sc.get("ignorar", [])]
    allow = sc.get("permitir", [])
    examples = sc.get("exemplos", [])
    waivers = sc.get("ignorados", [])
    compiled = {}
    for r in rules:
        if r.get("re"):
            fl = re.ASCII | (re.IGNORECASE if r.get("i") else 0)
            compiled[r["id"]] = re.compile(r["re"], fl)

    def ignored_path(path):
        base = path.split("/")[-1]
        return any(g.search(base if b else path) for g, b in globs)

    def waiver_of(rule, path, pr):
        for w in waivers:
            if w["alcance"] == "valor":
                if w["impressao"] and w["impressao"] == pr:
                    return w
            elif w["regra"] == rule and w["caminho"] == path:
                return w
        return None

    findings, seen, waived = [], set(), set()

    def add(f):
        key = (f["arquivo"], f["regra"], f["impressao"])
        if key not in seen:
            seen.add(key)
            findings.append(f)

    for f in parse_diff(diff):
        path = f["path"]
        if path is None or f["deleted"] or ignored_path(path):
            continue
        base = path.split("/")[-1]
        file_rule = None
        for r in rules:
            if r["tipo"] != "file":
                continue
            if not re.search(r["arquivo"], base, re.ASCII):
                continue
            if r.get("exceto") and re.search(r["exceto"], base, re.ASCII):
                continue
            if r.get("conteudo"):
                c = re.compile(r["conteudo"], re.ASCII)
                if not any(c.search(t) for _, t in f["added"]):
                    continue
            file_rule = r
            break
        if file_rule is not None:
            keys = []
            for _, t in f["added"]:
                m = ENV_KEY.search(t)
                if m and m.group(2) not in keys:
                    keys.append(m.group(2))
            n = len(f["added"])
            masked = ", ".join(keys) if keys else "•••• (%d %s)" % (
                n, "linha" if n == 1 else "linhas")
            pr = fingerprint("\n".join(t for _, t in f["added"]), salt)
            w = waiver_of(file_rule["id"], path, pr)
            if w is not None:
                waived.add(w["id"])
                continue
            add({"arquivo": path, "linha": None, "regra": file_rule["id"],
                 "nome": file_rule["nome"], "tipo": "file", "mascara": masked,
                 "impressao": pr, "linha_mascarada": None})
            continue
        if f["binary"]:
            continue
        added = f["added"]
        for i, (line_no, text) in enumerate(added):
            if any(a in text for a in allow):
                continue
            hits = []
            for r in rules:
                if r["tipo"] == "file":
                    continue
                if partial and not r.get("bloco"):
                    continue
                for m in compiled[r["id"]].finditer(text):
                    g = r.get("valor", 0)
                    value = m.group(g)
                    if not value:
                        continue
                    start = m.start() if g == 0 else m.start() + m.group(0).find(value)
                    end = start + len(value)
                    if any(start < h[1] and h[0] < end for h in hits):
                        continue
                    low = value.lower()
                    if any(e in low for e in examples):
                        continue
                    if r["tipo"] == "entropy":
                        lim = r["entropia"][1] if HEX.match(value) else r["entropia"][0]
                        if entropy(value) <= lim:
                            continue
                    full = value
                    if r.get("bloco"):
                        parts = [text[start:]]
                        for j in range(i + 1, len(added)):
                            n, t = added[j]
                            if n != added[j - 1][0] + 1:
                                break
                            parts.append(t)
                            if "-----END" in t:
                                break
                        full = "\n".join(parts)
                    pr = fingerprint(full, salt)
                    w = waiver_of(r["id"], path, pr)
                    if w is not None:
                        waived.add(w["id"])
                    hits.append((start, len(text) if r.get("bloco") else end, r,
                                 mask(full, r, m.group(0) if r.get("bloco") else None),
                                 pr, w is not None))
            if not hits:
                continue
            line = text
            for h in sorted(hits, key=lambda h: -h[0]):
                line = line[:h[0]] + h[3] + line[h[1]:]
            shown = short_line(line)
            for h in hits:
                if h[5]:
                    continue
                add({"arquivo": path, "linha": line_no, "regra": h[2]["id"],
                     "nome": h[2]["nome"], "tipo": h[2]["tipo"], "mascara": h[3],
                     "impressao": h[4], "linha_mascarada": shown})
    return {"achados": findings, "ignorados": sorted(waived), "parcial": partial}


def untracked_diff(path, data):
    head = "diff --git a/%s b/%s\nnew file mode 100644\n" % (path, path)
    if b"\0" in data[:8000]:
        return head + "Binary files /dev/null and b/%s differ\n" % path
    text = data.decode("utf-8", "replace")
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    if not lines:
        return head + "--- /dev/null\n+++ b/%s\n" % path
    out = [head, "--- /dev/null\n+++ b/%s\n@@ -0,0 +1,%d @@\n" % (path, len(lines))]
    for l in lines:
        out.append("+" + l + "\n")
    return "".join(out)


EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
DIFF_ARGS = ["-c", "core.quotePath=false"]


def git_out(cwd, args, deadline):
    left = deadline - time.monotonic()
    if left <= 0:
        raise TimeoutError()
    r = subprocess.run(["git"] + DIFF_ARGS + ["-C", cwd] + args, capture_output=True,
                       timeout=left)
    return r.returncode, r.stdout


def commit_diff(cwd, limit, deadline):
    """Everything the command may put in the commit (R1): index and working
    tree against HEAD, plus the untracked files that are not ignored."""
    code, _ = git_out(cwd, ["rev-parse", "-q", "--verify", "HEAD"], deadline)
    base = "HEAD" if code == 0 else EMPTY_TREE
    _, out = git_out(cwd, ["diff", "--no-color", "--no-ext-diff", "--no-renames",
                           "-U0", base], deadline)
    _, staged = git_out(cwd, ["diff", "--no-color", "--no-ext-diff", "--no-renames",
                              "-U0", "--cached", base], deadline)
    parts = [out.decode("utf-8", "replace")]
    if staged != out:
        parts.append(staged.decode("utf-8", "replace"))
    _, names = git_out(cwd, ["ls-files", "--others", "--exclude-standard", "-z"], deadline)
    size = len(out)
    for name in names.decode("utf-8", "replace").split("\0"):
        if not name:
            continue
        p = os.path.join(cwd, name)
        try:
            if os.path.isdir(p) or os.path.islink(p):
                continue
            with open(p, "rb") as fh:
                data = fh.read(limit + 1)
        except OSError:
            continue
        size += len(data)
        parts.append(untracked_diff(name, data))
        if time.monotonic() > deadline:
            raise TimeoutError()
    return "\n".join(parts)


def push_diff(cwd, deadline):
    """Added lines of the commits not on any remote yet (R1)."""
    _, out = git_out(cwd, ["log", "-p", "--format=", "--no-color", "--no-ext-diff",
                           "--no-renames", "-U0", "--max-count=500", "HEAD",
                           "--not", "--remotes"], deadline)
    return out.decode("utf-8", "replace")


SPLIT = re.compile(r"&&|\|\||;|\||\n")


def git_actions(cmd, cwd):
    """(kind, dir) of each `git commit`, `git push` and `gh pr create` of a
    Bash command, following `cd` and `git -C` (R1)."""
    out = []
    here = cwd
    for seg in SPLIT.split(cmd):
        try:
            toks = shlex.split(seg)
        except ValueError:
            toks = seg.split()
        while toks and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[0]):
            toks = toks[1:]
        if not toks:
            continue
        if toks[0] == "cd" and len(toks) > 1:
            here = os.path.normpath(os.path.join(here, os.path.expanduser(toks[1])))
            continue
        if toks[0] == "git":
            d = here
            i = 1
            while i < len(toks) and toks[i].startswith("-"):
                if toks[i] == "-C" and i + 1 < len(toks):
                    d = os.path.normpath(os.path.join(d, os.path.expanduser(toks[i + 1])))
                    i += 2
                elif toks[i] in ("-c", "--git-dir", "--work-tree") and i + 1 < len(toks):
                    i += 2
                else:
                    i += 1
            sub = toks[i] if i < len(toks) else ""
            if sub == "commit":
                out.append(("commit", d))
            elif sub == "push":
                out.append(("push", d))
        elif toks[0] == "gh" and len(toks) > 2 and toks[1] == "pr" and toks[2] == "create":
            out.append(("pr", here))
    return out


def check_secrets(cfg, cmd, cwd, log):
    path = cfg.get("segredos")
    if not path or not os.path.exists(path):
        return None
    actions = git_actions(cmd, cwd)
    if not actions:
        return None
    sc = json.load(open(path, encoding="utf-8"))
    if not sc.get("ligado", True):
        return None
    deadline = time.monotonic() + float(sc.get("tempo", 10))
    findings, waived, partial, kinds, done = [], set(), False, [], set()
    try:
        for kind, d in actions:
            what = "commit" if kind == "commit" else "push"
            if (what, d) in done:
                continue
            done.add((what, d))
            diff = commit_diff(d, sc.get("limite", 5242880), deadline) if what == "commit" \
                else push_diff(d, deadline)
            res = scan_diff(diff, sc)
            if sc.get("gitleaks"):
                res["achados"] = res["achados"] + run_gitleaks(sc, d, diff, deadline)
            if time.monotonic() > deadline:
                raise TimeoutError()
            waived.update(res["ignorados"])
            partial = partial or res["parcial"]
            if res["achados"]:
                kinds.append(kind)
                findings.extend(res["achados"])
    except (TimeoutError, subprocess.TimeoutExpired):
        log({"evento": "segredo_tempo"})
        return None
    if waived:
        log({"evento": "segredo_liberado", "ignorados": sorted(waived)})
    if not findings:
        return None
    kind = kinds[0]
    what = {"commit": "o commit", "push": "o push", "pr": "o PR"}[kind]
    log({"evento": "segredo", "acao": kind, "comando": mask_command(cmd, sc),
         "achados": findings, "parcial": partial})
    parts = []
    for f in findings[:5]:
        parts.append("arquivo %s" % f["arquivo"] if f["linha"] is None
                     else "%s em %s:%d" % (f["nome"], f["arquivo"], f["linha"]))
    more = "; +%d" % (len(findings) - 5) if len(findings) > 5 else ""
    n = len(findings)
    return ("Promptorium: o Vigia de segredos bloqueou %s: %d %s (%s%s). Não tente "
            "contornar nem mudar o comando; espere o usuário decidir." % (
                what, n, "achado" if n == 1 else "achados", "; ".join(parts), more))


def run_gitleaks(sc, d, diff, deadline):
    """gitleaks (always with --redact) on a copy of the changed files (R13);
    any error gives no findings: the app's own rules already ran."""
    import shutil, tempfile
    tmp = tempfile.mkdtemp(prefix="promptorium-gitleaks-")
    try:
        src = os.path.join(tmp, "src")
        for f in parse_diff(diff):
            if f["path"] is None or f["deleted"] or f["binary"]:
                continue
            p = os.path.join(d, f["path"])
            if not os.path.isfile(p):
                continue
            dst = os.path.join(src, f["path"])
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(p, dst)
        if not os.path.isdir(src):
            return []
        report = os.path.join(tmp, "report.json")
        left = max(0.1, deadline - time.monotonic())
        subprocess.run([sc["gitleaks"], "dir", "--redact", "--no-banner", "--exit-code",
                        "0", "--report-format", "json", "--report-path", report, src],
                       capture_output=True, timeout=left)
        out = []
        for e in json.load(open(report, encoding="utf-8")):
            path = e.get("File", "")
            if path.startswith(src + "/"):
                path = path[len(src) + 1:]
            rid = e.get("RuleID", "?")
            pr = fingerprint("gitleaks:%s:%s:%s" % (path, rid, e.get("StartLine")),
                             sc.get("sal", ""))
            if any((w["alcance"] == "valor" and w["impressao"] == pr) or
                   (w["alcance"] != "valor" and w["regra"] == "gitleaks:" + rid and
                    w["caminho"] == path) for w in sc.get("ignorados", [])):
                continue
            out.append({"arquivo": path, "linha": e.get("StartLine"),
                        "regra": "gitleaks:" + rid, "nome": rid + " (gitleaks)",
                        "tipo": "pattern", "mascara": "•••• (oculto pelo gitleaks)",
                        "impressao": pr, "linha_mascarada": None})
        return out
    except Exception:
        return []
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def mask_command(cmd, sc):
    res = scan_diff("diff --git a/cmd b/cmd\n+++ b/cmd\n@@ -0,0 +1,1 @@\n+" +
                    cmd.replace("\n", " ") + "\n", dict(sc, ignorados=[], ignorar=[]))
    for f in res["achados"]:
        if f["linha_mascarada"]:
            return f["linha_mascarada"]
    return cmd if len(cmd) <= 300 else cmd[:300] + "…"


# --- Níveis de permissão (SPEC-118) -----------------------------------------
# Same classification as lib/core/permissions/action_classifier.dart, over
# the data it exports (`permissoes` of hooks-config.json);
# test/core/permissions/permission_parity_test.dart compares both. `main`
# answers from it in the order HUMAN ONLY → Vigia de segredos → allow (D9).

PERM_RANK = {"auto": 0, "checked": 1, "ask": 2, "human-only": 3}
PERM_HEREDOC = re.compile(
    r"""(?<!<)<<(?!<)-?[ \t]*(?:'([^'\n]*)'|"([^"\n]*)"|\\?([A-Za-z0-9_]+))""")
PERM_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
PERM_REDIRECT = re.compile(r"^[0-9&]*(>>|>\||>|<<<|<<-?|<)(.*)$")
PERM_GIT_FLAGS = ("--no-pager", "-P", "--paginate", "-p", "--no-optional-locks",
                  "--bare")


def perm_strip_heredocs(cmd):
    out, pending = [], []
    for line in cmd.split("\n"):
        if pending:
            if line.strip() == pending[0]:
                pending.pop(0)
            continue
        out.append(line)
        for m in PERM_HEREDOC.finditer(line):
            g = m.group(1)
            if g is None:
                g = m.group(2)
            if g is None:
                g = m.group(3)
            pending.append(g)
    return "\n".join(out)


def perm_matching(s, k):
    depth, q, i = 0, None, k
    while i < len(s):
        c = s[i]
        if q is not None:
            if c == "\\" and q == '"':
                i += 2
                continue
            if c == q:
                q = None
        elif c == "\\":
            i += 2
            continue
        elif c in "'\"":
            q = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return len(s)


def perm_split(s):
    out = []
    st = {"buf": "", "subs": [], "piped": False}

    def flush(next_piped):
        t = st["buf"].strip()
        if t:
            out.append((t, st["piped"]))
        out.extend(st["subs"])
        st["buf"], st["subs"], st["piped"] = "", [], next_piped

    q, i, n = None, 0, len(s)
    while i < n:
        c = s[i]
        if q == "'":
            st["buf"] += c
            if c == "'":
                q = None
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            st["buf"] += s[i:i + 2]
            i += 2
            continue
        if c == "$" and s.startswith("$((", i):
            j = perm_matching(s, i + 1)
            st["buf"] += s[i:j + 1]
            i = j + 1
            continue
        if c == "$" and i + 1 < n and s[i + 1] == "(":
            j = perm_matching(s, i + 1)
            st["subs"].extend(perm_split(s[i + 2:j]))
            st["buf"] += "$(…)"
            i = j + 1
            continue
        if c == "`":
            j = s.find("`", i + 1)
            if j < 0:
                j = n
            st["subs"].extend(perm_split(s[i + 1:j]))
            st["buf"] += "`…`"
            i = j + 1
            continue
        if q == '"':
            st["buf"] += c
            if c == '"':
                q = None
            i += 1
            continue
        if c in "'\"":
            q = c
            st["buf"] += c
            i += 1
            continue
        if s.startswith("&&", i) or s.startswith("||", i):
            flush(False)
            i += 2
            continue
        if c in ";\n()":
            flush(False)
            i += 1
            continue
        if c == "|":
            flush(True)
            i += 1
            continue
        if c == "&":
            if st["buf"].endswith(">") or s.startswith(">", i + 1):
                st["buf"] += c
                i += 1
                continue
            flush(False)
            i += 1
            continue
        st["buf"] += c
        i += 1
    flush(False)
    return out


def perm_split_shell(cmd):
    return perm_split(perm_strip_heredocs(cmd))


def perm_words(s):
    words, cur, has, q, i, n = [], "", False, None, 0, len(s)
    while i < n:
        c = s[i]
        if q == "'":
            if c == "'":
                q = None
            else:
                cur += c
            i += 1
            continue
        if q == '"':
            if c == "\\" and i + 1 < n and s[i + 1] in '"\\$`':
                cur += s[i + 1]
                i += 2
                continue
            if c == '"':
                q = None
            else:
                cur += c
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            cur += s[i + 1]
            has = True
            i += 2
            continue
        if c in "'\"":
            q = c
            has = True
            i += 1
            continue
        if c in " \t\r\n":
            if has:
                words.append(cur)
            cur, has = "", False
            i += 1
            continue
        cur += c
        has = True
        i += 1
    if has:
        words.append(cur)
    return words


def perm_normalize(words):
    w = list(words)
    while len(w) > 1:
        if PERM_ASSIGN.match(w[0]) or w[0] in ("env", "time", "nohup"):
            w = w[1:]
            continue
        if w[0] == "timeout" and len(w) > 2:
            w = w[2:]
            continue
        break
    if w:
        base = w[0][w[0].rfind("/") + 1:]
        if base:
            w[0] = base
    git_dir = None
    if w and w[0] == "git":
        i = 1
        while i < len(w):
            a = w[i]
            if a == "-C" and i + 1 < len(w):
                git_dir = w[i + 1]
                i += 2
            elif a == "-c" and i + 1 < len(w):
                i += 2
            elif a in PERM_GIT_FLAGS or a.startswith("--git-dir=") or \
                    a.startswith("--work-tree=") or a.startswith("--namespace="):
                i += 1
            else:
                break
        w = ["git"] + w[i:]
    return w, git_dir


def perm_script(w):
    if not w or w[0] not in ("sh", "bash", "zsh", "dash"):
        return None
    i = 1
    while i < len(w) and w[i].startswith("-"):
        if not w[i].startswith("--") and "c" in w[i]:
            return w[i + 1] if i + 1 < len(w) else None
        i += 1
    return None


def perm_resolve(p, cwd, home):
    s = p
    if s == "~" or s.startswith("~/"):
        s = home + s[1:]
    elif s == "$HOME" or s.startswith("$HOME/"):
        s = home + s[5:]
    elif s == "${HOME}" or s.startswith("${HOME}/"):
        s = home + s[7:]
    if not s.startswith("/"):
        s = cwd + "/" + s
    segs = []
    for part in s.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if segs:
                segs.pop()
            continue
        segs.append(part)
    return "/" + "/".join(segs)


def perm_inside(path, d):
    return d == "/" or path == d or path.startswith(d + "/")


def perm_redirects(w):
    args, writes, reads = [], [], []
    i = 1
    while i < len(w):
        t = w[i]
        m = PERM_REDIRECT.match(t)
        if m:
            op, rest = m.group(1), m.group(2)
            if rest == "" and i + 1 < len(w):
                rest = w[i + 1]
                i += 1
            if op.startswith(">") and rest and not rest.startswith("&"):
                writes.append(rest)
            elif op == "<" and rest:
                reads.append(rest)
            i += 1
            continue
        args.append(t)
        i += 1
    return args, writes, reads


def perm_join(w):
    return " ".join(x.replace("\n", " ") for x in w)


class PermClassifier:
    def __init__(self, pc):
        self.pc = pc
        self.home = pc["home"]
        self.dir = pc["pasta"]

    def command(self, cmd):
        parts = []
        self.segments(perm_split_shell(cmd), {"cwd": self.dir}, parts)
        if not parts:
            t = cmd.strip()
            parts.append(self.levels(t, t, "sem-categoria", "nenhum padrão casou"))
        return self.decision(parts)

    def decision(self, parts):
        level = "auto"
        for p in parts:
            if PERM_RANK[p["nivel"]] > PERM_RANK[level]:
                level = p["nivel"]
        msg = None
        if level == "human-only":
            dec = next(p for p in parts if p["nivel"] == level)
            msg = "Promptorium: %s é feito pela pessoa. Pare aqui e avise." % dec["acao"]
        return {"partes": parts, "nivel": level, "mensagem": msg}

    def segments(self, segs, st, out):
        for text, piped in segs:
            w, git_dir = perm_normalize(perm_words(text))
            if not w:
                continue
            script = perm_script(w)
            if script is not None:
                self.segments(perm_split_shell(script), st, out)
                continue
            norm = perm_join(w)
            cat, rule = self.categorize(text, piped, w, norm, git_dir, st["cwd"])
            out.append(self.levels(text, norm, cat, rule))
            if w[0] == "cd":
                if len(w) == 1:
                    st["cwd"] = self.home
                elif w[1] != "-":
                    st["cwd"] = perm_resolve(w[1], st["cwd"], self.home)

    def categorize(self, text, piped, w, norm, git_dir, cwd):
        pc = self.pc
        for r in pc.get("bloquear", []):
            if re.search(r["re"], text) or re.search(r["re"], norm):
                return "so-a-pessoa", r["nome"]
        args, writes, reads = perm_redirects(w)
        flagless = [a for a in args if not a.startswith("-")]
        paths = [w[0]] + flagless + writes + reads
        for r in pc["regras"]:
            k = r["tipo"]
            hit = None
            if k == "re":
                hit = r["nome"] if re.search(r["re"], norm) else None
            elif k == "rm-raiz":
                hit = self.rm_root(flagless, cwd) if w[0] == "rm" else None
            elif k == "push-principal":
                hit = self.push_main(w)
            elif k == "segredo-home":
                hit = self.home_secret(paths, cwd)
            elif k == "pipe-exec":
                hit = r["nome"] if self.pipe_exec(piped, w) else None
            elif k == "segredo-projeto":
                hit = self.project_secret(paths, cwd)
            elif k == "fora":
                hit = r["nome"] if self.outside(w, flagless, writes, git_dir, norm,
                                                cwd) else None
            elif k == "comando-projeto":
                hit = self.project_command(norm)
            elif k == "redirecao":
                hit = r["nome"] if any(not t.startswith("/dev/") for t in writes) \
                    else None
            if hit is not None:
                return r["categoria"], hit
        return "sem-categoria", "nenhum padrão casou"

    def rm_root(self, args, cwd):
        for a in args:
            p = a.rstrip("*")
            if not p:
                continue
            rp = perm_resolve(p, cwd, self.home)
            if rp == "/":
                return "rm -rf na raiz"
            if rp == self.home or self.home.startswith(rp + "/"):
                return "rm -rf na home"
        return None

    def push_main(self, w):
        if len(w) < 2 or w[0] != "git" or w[1] != "push":
            return None
        main = self.pc["principal"]
        branch = self.pc.get("branch")
        hit = "push para " + main
        positional, i = [], 2
        while i < len(w):
            a = w[i]
            if a in ("--all", "--mirror"):
                return hit
            if a in ("-o", "--push-option", "--repo", "--receive-pack", "--exec"):
                i += 2
                continue
            if not a.startswith("-"):
                positional.append(a)
            i += 1
        refspecs = positional[1:]
        if not refspecs:
            dsts = [branch]
        else:
            dsts = []
            for r in refspecs:
                s = r.lstrip("+")
                d = s[s.rfind(":") + 1:] if ":" in s else s
                if d.startswith("refs/heads/"):
                    d = d[11:]
                dsts.append(branch if d in ("", "HEAD") else d)
        return hit if main in dsts else None

    def home_secret(self, paths, cwd):
        for t in paths:
            rp = perm_resolve(t, cwd, self.home)
            for pre in self.pc["segredos_home"]:
                full = self.home + "/" + pre
                if rp == full or rp.startswith(full + "/"):
                    return "ler ~/" + pre
        return None

    def pipe_exec(self, piped, w):
        if not piped or w[0] not in self.pc["interpretadores"]:
            return False
        for a in w[1:]:
            if a == "--":
                break
            if not a.startswith("-"):
                return False
        return True

    def project_secret(self, paths, cwd):
        for t in paths:
            rp = perm_resolve(t, cwd, self.home)
            base = rp[rp.rfind("/") + 1:]
            for s in self.pc["segredos_projeto"]:
                if re.search(s["re"], base):
                    return s["nome"]
        return None

    def outside(self, w, args, writes, git_dir, norm, cwd):
        def out(t):
            rp = perm_resolve(t, cwd, self.home)
            return not rp.startswith("/dev/") and not perm_inside(rp, self.dir)
        if any(out(t) for t in writes):
            return True
        if w[0] in self.pc["escreve_todos"] and any(out(a) for a in args):
            return True
        if w[0] in self.pc["escreve_ultimo"] and args and out(args[-1]):
            return True
        return git_dir is not None and out(git_dir) and \
            not re.search(self.pc["git_leitura"], norm)

    def project_command(self, norm):
        for c in self.pc["comandos_projeto"]:
            if norm == c["prefixo"] or norm.startswith(c["prefixo"] + " "):
                return c["nome"]
        return None

    def levels(self, text, norm, cat, rule):
        pc = self.pc
        level = pc["niveis"][cat]
        name = action = rule
        source = "fabrica"
        if cat == "so-a-pessoa" and any(r["nome"] == rule for r in pc.get("bloquear", [])):
            source = "sessao"
        if level in ("ask", "checked"):
            for r in pc["regras_app"]:
                if re.search(r["re"], norm):
                    level, name, action, source = "auto", r["nome"], r["nome"], "app"
                    break
        ignored = []
        for r in pc["regras_projeto"]:
            hit = re.search(r["re"], norm) or \
                (r["origem"] == "bloquear" and re.search(r["re"], text))
            if not hit:
                continue
            lv = r["nivel"]
            if lv is None:
                ignored.append(r["padrao"])
            elif PERM_RANK[lv] > PERM_RANK[level]:
                level, name, action, source = lv, r["nome"], r["acao"], r["origem"]
            elif PERM_RANK[level] > PERM_RANK[lv]:
                ignored.append(r["padrao"])
        return {"texto": text, "categoria": cat, "regra": name, "nivel": level,
                "origem": source, "acao": action, "ignoradas": ignored}

    def tool(self, tool, ti):
        g = self.pc["ferramentas"]
        if not isinstance(ti, dict):
            ti = {"command": ti}
        if tool in g["shell"]:
            return self.command(perm_shell_command(ti))
        if tool in g["pergunta"]:
            return self.one(tool, "pergunta", "pergunta à pessoa")
        if tool.startswith(self.pc["mcp_app"]):
            return self.one(tool, "mcp-do-app", "MCP do Promptorium")
        if tool.startswith("mcp__"):
            return self.one(tool, "mcp-terceiros", "MCP " + tool.split("__")[1])
        if tool in g["interna"]:
            return self.one(tool, "leitura", "ferramenta do agente")
        if tool in g["leitura"]:
            path = perm_str(ti.get("file_path") or ti.get("notebook_path")) or \
                perm_str(ti.get("path"))
            return self.decision([self.file_part(tool, path, False)])
        if tool in g["edicao"]:
            files = ti.get("files")
            if isinstance(files, list) and files:
                paths = ["%s" % f for f in files]
            else:
                paths = [perm_str(ti.get("file_path") or ti.get("notebook_path")) or
                         perm_str(ti.get("path"))]
            return self.decision([self.file_part(tool, p, True) for p in paths])
        if tool in g["patch"]:
            parts = [self.file_part(tool, path, True, kind == "Delete File")
                     for kind, path in PATCH_FILE.findall(patch_text(ti))]
            return self.decision(parts or [self.file_part(tool, None, True)])
        if ti.get("command") is not None or ti.get("cmd") is not None:
            return self.command(perm_shell_command(ti))
        return self.one(tool, "sem-categoria", "ferramenta sem categoria")

    def one(self, text, cat, rule):
        return self.decision([self.levels(text, text, cat, rule)])

    def file_part(self, tool, path, write, delete=False):
        text = tool if path is None else tool + " " + path
        if path is None:
            cat, rule = ("editar-na-pasta", "editar arquivo") if write \
                else ("leitura", "ler arquivo")
        else:
            rp = perm_resolve(path, self.dir, self.home)
            hs = self.home_secret([path], self.dir)
            ps = self.project_secret([path], self.dir)
            if hs is not None:
                cat, rule = "so-a-pessoa", hs
            elif write and not perm_inside(rp, self.dir):
                cat, rule = "fora-da-pasta", "fora da pasta da sessão"
            elif ps is not None:
                cat, rule = "segredos-do-projeto", ps
            elif delete:
                cat, rule = "apagar-na-pasta", "apagar arquivo"
            elif write:
                cat, rule = "editar-na-pasta", "editar arquivo"
            else:
                cat, rule = "leitura", "ler arquivo"
        return self.levels(text, text, cat, rule)


def perm_str(v):
    return v if isinstance(v, str) and v else None


def perm_shell_command(ti):
    c = shell_command(ti)
    return c if isinstance(c, str) else ("" if c is None else str(c))


def perm_classify_command(pc, cmd):
    """The level of a shell command line (SPEC-118 R3)."""
    return PermClassifier(pc).command(cmd)


def perm_classify_tool(pc, tool, ti):
    """The level of a tool call as the hook receives it."""
    return PermClassifier(pc).tool(tool, ti)


if len(sys.argv) > 2 and sys.argv[1] == "--scan":
    # Tests (secret_parity_test.dart): the findings of a diff on stdin.
    _sc = json.load(open(sys.argv[2], encoding="utf-8"))
    _diff = sys.stdin.buffer.read().decode("utf-8", "replace")
    sys.stdout.write(json.dumps(scan_diff(_diff, _sc), ensure_ascii=False))
elif len(sys.argv) > 2 and sys.argv[1] == "--classify":
    # Tests (permission_parity_test.dart): the levels of a list of requests
    # ({"comando": …} or {"ferramenta": …, "entrada": …}) on stdin.
    _pc = json.load(open(sys.argv[2], encoding="utf-8"))
    _reqs = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    sys.stdout.write(json.dumps([
        perm_classify_command(_pc, r["comando"]) if "comando" in r
        else perm_classify_tool(_pc, r["ferramenta"], r.get("entrada") or {})
        for r in _reqs], ensure_ascii=False))
else:
    try:
        main()
    except Exception:
        # A broken hook must never stop the agent.
        pass
''';

/// What the app's hooks of one session do, whatever the provider
/// (SPEC-103 R1). Each adapter translates it: the Claude Code gets a
/// `settings.json` ([ManagedHooks.prepareClaude]), the Codex session config
/// overrides (`codex_hooks.dart`). The script and its config are the same.
@immutable
class ManagedHookPlan {
  const ManagedHookPlan({
    required this.sessionId,
    required this.dir,
    required this.enabled,
    required this.rules,
    this.formatCommand,
    this.secrets,
    this.permissions,
    this.allowAuto = false,
  });

  final String sessionId;

  /// `~/.promptorium/run/<session>/`.
  final String dir;

  /// The hooks that apply (on in Automações and with what they need).
  final Set<ManagedHook> enabled;
  final List<BlockRule> rules;
  final String? formatCommand;
  final Map<String, Object?>? secrets;

  /// The classifier's data (`ActionClassifier.hookJson`, SPEC-118 R4);
  /// null = not exported (the hook falls back to [rules]).
  final Map<String, Object?>? permissions;

  /// "Por níveis" (SPEC-118 R7): the hook answers `allow` for AUTO and
  /// sees every tool, not only the shell. Off = it only refuses HUMAN ONLY
  /// (Editar, YOLO…).
  final bool allowAuto;

  bool get isEmpty => enabled.isEmpty;
  String get log => '$dir/hooks.log';
  String get script => '$dir/promptorium_hook.py';
  String get config => '$dir/hooks-config.json';
  String get secretsPath => '$dir/secrets.json';

  /// `hooks-config.json`, read by the script on every event.
  Map<String, Object?> configJson() => {
    'log': log,
    'bloquear': [
      if (enabled.contains(ManagedHook.block))
        for (final r in rules) r.toJson(),
    ],
    'formatar': enabled.contains(ManagedHook.format) ? formatCommand : null,
    // SPEC-130: the formatter runs in the app's shell on Windows.
    if (Platform.isWindows)
      'shell': [platformShell().executable, ...platformShell().args],
    if (enabled.contains(ManagedHook.secrets)) 'segredos': secretsPath,
    'permissoes': ?(enabled.contains(ManagedHook.block) ? permissions : null),
    if (allowAuto && enabled.contains(ManagedHook.block) && permissions != null)
      'niveis_allow': true,
  };
}

/// Writes and removes the per-session hook files under [runBase]
/// (`~/.promptorium/run/<session>/`).
class ManagedHooks {
  ManagedHooks({required this.runBase, this.pythonOverride});

  final String runBase;

  /// The interpreter given by the caller (tests); null = found.
  final String? pythonOverride;

  /// The interpreter of the hook script: the one given, else the one
  /// [pythonAvailable] found (an absolute path on Windows, never a fixed
  /// `python3` that is the Store stub there, SPEC-128 R9a), else `python3`.
  String get python => pythonOverride ?? foundPython ?? 'python3';

  String dirOf(String sessionId) => '$runBase/$sessionId';
  String logOf(String sessionId) => '${dirOf(sessionId)}/hooks.log';

  /// Rules, ignored paths and waivers of the Vigia de segredos (SPEC-085):
  /// rewritten when a waiver is added, read by the hook on each command.
  String secretsOf(String sessionId) => '${dirOf(sessionId)}/secrets.json';

  /// Writes [secrets] ([secretRulesJson]) atomically; nothing when the
  /// session has no hook folder.
  Future<void> writeSecrets(
    String sessionId,
    Map<String, Object?> secrets,
  ) async {
    final dir = Directory(dirOf(sessionId));
    if (!await dir.exists()) return;
    final f = File(secretsOf(sessionId));
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(secrets), flush: true);
    await tmp.rename(f.path);
  }

  /// `settings.json` with one entry per enabled hook, all calling
  /// [command] (the script).
  static Map<String, Object?> settingsJson(
    String command,
    Set<ManagedHook> enabled, {
    bool allTools = false,
  }) {
    List<Map<String, Object?>> entry(String? matcher) => [
      {
        'matcher': ?matcher,
        'hooks': [
          {'type': 'command', 'command': command, 'timeout': 90},
        ],
      },
    ];
    return {
      'hooks': {
        if (enabled.contains(ManagedHook.block) ||
            enabled.contains(ManagedHook.secrets))
          // SPEC-118 R7: in "Por níveis" every tool goes through the levels.
          'PreToolUse': entry(allTools ? '*' : 'Bash'),
        if (enabled.contains(ManagedHook.format))
          'PostToolUse': entry('Write|Edit|MultiEdit'),
        if (enabled.contains(ManagedHook.end)) 'SessionEnd': entry(null),
      },
    };
  }

  /// The provider-neutral plan of [sessionId] (SPEC-103 R1): the hooks
  /// that apply (formatting needs a `formatar:`, the Vigia its rules), the
  /// block rules, the format command, the Vigia's rules and the folder.
  ManagedHookPlan plan(
    String sessionId, {
    required Set<ManagedHook> enabled,
    required List<BlockRule> rules,
    String? formatCommand,
    Map<String, Object?>? secrets,
    Map<String, Object?>? permissions,
    bool allowAuto = false,
  }) => ManagedHookPlan(
    sessionId: sessionId,
    dir: dirOf(sessionId),
    enabled: {
      for (final h in enabled)
        if ((h != ManagedHook.format || formatCommand != null) &&
            (h != ManagedHook.secrets || secrets != null))
          h,
    },
    rules: rules,
    formatCommand: formatCommand,
    secrets: secrets,
    permissions: permissions,
    allowAuto: allowAuto,
  );

  /// Writes the plan's folder: the script, its config and the Vigia's
  /// rules, after removing the log of an earlier process. Shared by both
  /// adapters.
  Future<void> writePlan(ManagedHookPlan plan) async {
    final dir = Directory(plan.dir);
    await dir.create(recursive: true);
    // A new process reads the log from the start: a log left by a process
    // that ended without its cleanup (the app was killed) would show its
    // blocks again (SPEC-085: a resolved block coming back).
    final oldLog = File(plan.log);
    if (await oldLog.exists()) await oldLog.delete();
    if (plan.isEmpty) return;
    await File(plan.script).writeAsString(hookScript);
    await File(plan.config).writeAsString(jsonEncode(plan.configJson()));
    if (plan.enabled.contains(ManagedHook.secrets)) {
      await writeSecrets(plan.sessionId, plan.secrets!);
    }
  }

  /// The script's command line for [provider]; the Claude one stays as it
  /// was before SPEC-103 (`python3 '<script>'`).
  String commandOf(ManagedHookPlan plan, {String provider = 'claude'}) =>
      '$python ${_quote(plan.script)}'
      '${provider == 'claude' ? '' : ' --provedor $provider'}';

  /// Claude adapter (SPEC-103 R1): writes the session's files; returns the
  /// `--settings` path, or null when no hook applies.
  /// [extra] goes into the same `settings.json` (the plugins and MCP
  /// servers turned off, SPEC-017 R2).
  Future<String?> prepare(
    String sessionId, {
    required Set<ManagedHook> enabled,
    required List<BlockRule> rules,
    String? formatCommand,
    Map<String, Object?>? secrets,
    Map<String, Object?> extra = const {},
  }) async {
    final p = plan(
      sessionId,
      enabled: enabled,
      rules: rules,
      formatCommand: formatCommand,
      secrets: secrets,
    );
    return prepareClaude(p, extra: extra);
  }

  /// `settings.json` of [plan] for the Claude Code (`--settings`).
  Future<String?> prepareClaude(
    ManagedHookPlan plan, {
    Map<String, Object?> extra = const {},
  }) async {
    if (plan.isEmpty && extra.isEmpty) return null;
    await writePlan(plan);
    final settings = File('${plan.dir}/settings.json');
    await settings.writeAsString(
      jsonEncode(
        plan.isEmpty
            ? extra
            : {
                ...settingsJson(
                  commandOf(plan),
                  plan.enabled,
                  allTools: plan.configJson()['niveis_allow'] == true,
                ),
                ...extra,
              },
      ),
    );
    return settings.path;
  }

  /// New lines of the session's log after byte [offset]; returns them and
  /// the new offset.
  Future<(List<HookActivity>, int)> readLog(
    String sessionId,
    int offset,
  ) async {
    final f = File(logOf(sessionId));
    if (!await f.exists()) return (const <HookActivity>[], offset);
    final len = await f.length();
    if (len <= offset) return (const <HookActivity>[], offset);
    final raf = await f.open();
    try {
      await raf.setPosition(offset);
      final bytes = await raf.read(len - offset);
      final text = utf8.decode(bytes, allowMalformed: true);
      final end = text.lastIndexOf('\n');
      if (end < 0) return (const <HookActivity>[], offset);
      final lines = text.substring(0, end).split('\n');
      return (
        [for (final l in lines) ?HookActivity.fromLogLine(l)],
        offset + utf8.encode(text.substring(0, end + 1)).length,
      );
    } finally {
      await raf.close();
    }
  }

  Future<void> cleanup(String sessionId) async {
    try {
      final d = Directory(dirOf(sessionId));
      if (await d.exists()) await d.delete(recursive: true);
    } catch (e) {
      debugPrint('hooks de $sessionId não removidos: $e');
    }
  }

  static String _quote(String s) => "'${s.replaceAll("'", r"'\''")}'";
}

/// Whether a Python 3 runs (the hook script needs it). Checked once.
/// Linux: `python3`, as before. Windows (SPEC-128 R9): `python3`, `python`
/// and `py -3`, in this order; only one that answers `--version` with
/// Python 3 counts (the Microsoft Store stub exits 9009), and the hooks
/// then use its absolute path ([foundPython]).
Future<bool> pythonAvailable() => _pythonCheck ??= () async {
  if (!Platform.isWindows) {
    try {
      final r = await Process.run('python3', ['--version']);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
  foundPython = await findWindowsPython();
  return foundPython != null;
}();
Future<bool>? _pythonCheck;

/// The Python 3 the hooks run with on Windows (set by [pythonAvailable]),
/// with `/` so the hook command line works in the Git Bash of Claude Code.
String? foundPython;

/// The absolute path of a working Python 3 on Windows, or null.
Future<String?> findWindowsPython({
  Future<ProcessResult> Function(String exe, List<String> args)? run,
}) async {
  final exec =
      run ??
      (String e, List<String> a) => Process.run(
        e,
        a,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
  for (final (exe, pre) in const [
    ('python3', <String>[]),
    ('python', <String>[]),
    ('py', ['-3']),
  ]) {
    try {
      final v = await exec(exe, [...pre, '--version']);
      final text = '${v.stdout}${v.stderr}';
      if (v.exitCode != 0 || !text.contains('Python 3')) continue;
      final r = await exec(exe, [
        ...pre,
        '-c',
        'import sys; print(sys.executable)',
      ]);
      final path = '${r.stdout}'.trim();
      if (r.exitCode == 0 && path.isNotEmpty) {
        return path.replaceAll(r'\', '/');
      }
    } catch (_) {
      // Not installed: the next one.
    }
  }
  return null;
}

/// The app's hooks; null = off (tests, or no `python3`). Tests that need
/// them override with a temporary [ManagedHooks.runBase].
final managedHooksProvider = Provider<ManagedHooks?>((ref) {
  if (Platform.environment['FLUTTER_TEST'] == 'true') return null;
  return ManagedHooks(
    runBase: localPath().join(userHome(), '.promptorium', 'run'),
  );
});

/// Whether the hook script can run; null = the app's hooks are off (tests).
final pythonAvailableProvider = FutureProvider<bool?>(
  (ref) async =>
      ref.watch(managedHooksProvider) == null ? null : await pythonAvailable(),
);

/// Last thing each hook did in this app session (Automações screen).
class HookActivityLog extends Notifier<Map<ManagedHook, HookActivity>> {
  @override
  Map<ManagedHook, HookActivity> build() => const {};

  void add(HookActivity a) => state = {...state, a.hook: a};
}

final hookActivityProvider =
    NotifierProvider<HookActivityLog, Map<ManagedHook, HookActivity>>(
      HookActivityLog.new,
    );
