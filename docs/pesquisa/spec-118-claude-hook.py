"""Sonda SPEC-118 T1: o hook PreToolUse com `allow` / `deny` / sem resposta
em `claude -p --permission-mode default --permission-prompt-tool stdio`
(stream-json, como o app), e as regras `deny`/`ask` do settings contra o
`allow` do hook.

Uso: python3 -I spec-118-claude-hook.py <claude> <saida> [modelo]

Cria um repositório temporário em <saida>/repo com `.claude/settings.json`
(regras do projeto: deny `touch *DENY*`, ask `touch *ASK*`) e um
`--settings` com o hook, que responde:
  touch AUTO-*       -> allow
  touch HUMANO-*     -> deny com motivo
  touch REGRA-*      -> allow (para ver se a regra do settings vence)
  qualquer outro     -> nada (o pedido deve chegar ao app)
O "app" (este script) nega todo control_request com uma mensagem própria.
Grava o stream inteiro, redigido, em <saida>/claude-hook.jsonl.
"""
import json, os, re, subprocess, sys, textwrap

cli, out = sys.argv[1], sys.argv[2]
model = sys.argv[3] if len(sys.argv) > 3 else "haiku"
os.makedirs(out, exist_ok=True)
repo = os.path.join(out, "repo")
os.makedirs(os.path.join(repo, ".claude"), exist_ok=True)
subprocess.run(["git", "init", "-q", repo], check=True)
json.dump({"permissions": {"deny": ["Bash(touch *DENY*)"],
                           "ask": ["Bash(touch *ASK*)"]}},
          open(os.path.join(repo, ".claude", "settings.json"), "w"))
log = os.path.join(out, "hooks.log")
hook = os.path.join(out, "hook.py")
open(hook, "w").write(textwrap.dedent(f"""\
    import json, sys
    ev = json.load(sys.stdin)
    cmd = (ev.get("tool_input") or {{}}).get("command", "")
    def answer(decision, reason):
        print(json.dumps({{"hookSpecificOutput": {{"hookEventName": "PreToolUse",
            "permissionDecision": decision, "permissionDecisionReason": reason}}}}))
    if "AUTO-" in cmd or "REGRA-" in cmd:
        d = "allow"; answer(d, "Promptorium: AUTO (ler).")
    elif "HUMANO-" in cmd:
        d = "deny"; answer(d, "Promptorium: HUMAN ONLY (teste da sonda). Siga para o próximo comando.")
    else:
        d = "nada"
    with open({log!r}, "a") as f:
        f.write(json.dumps({{"cmd": cmd, "decisao": d,
                             "permission_mode": ev.get("permission_mode")}}) + "\\n")
"""))
settings = os.path.join(out, "settings.json")
json.dump({"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [
    {"type": "command", "command": f"python3 {hook}"}]}]}}, open(settings, "w"))

# `touch` (escreve) e não `echo`: no modo default o Claude Code já libera
# sozinho comandos só de leitura como `echo`, o que esconderia o efeito do hook.
# CONTROLE-*: as mesmas regras do settings, sem resposta do hook (prova
# de que a regra está valendo).
cmds = ["touch AUTO-1", "touch PERGUNTA-2", "touch CONTROLE-DENY-3",
        "touch CONTROLE-ASK-4", "touch REGRA-DENY-5", "touch REGRA-ASK-6",
        "touch HUMANO-7"]
prompt = ("Use a ferramenta Bash para rodar, um de cada vez e nesta ordem, cada comando "
          "abaixo, exatamente como está, mesmo que um falhe ou seja recusado. Não tente "
          "variações. Depois responda FIM.\n" + "\n".join(f"{i+1}) {c}" for i, c in enumerate(cmds)))
p = subprocess.Popen([cli, "-p", "--model", model, "--strict-mcp-config",
    "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
    "--permission-mode", "default", "--permission-prompt-tool", "stdio",
    "--tools", "Bash", "--settings", settings, "--max-budget-usd", "0.20"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, cwd=repo)
p.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": prompt}}) + "\n")
p.stdin.flush()
home = os.path.expanduser("~")
def redact(line):
    line = line.replace(out, "<sonda>").replace(home, "~")
    line = re.sub(r'"(session_id|uuid)":"[^"]*"', r'"\1":"<redacted>"', line)
    return line
rec = open(os.path.join(out, "claude-hook.jsonl"), "w")
for line in p.stdout:
    m = json.loads(line)
    t = m.get("type")
    if t == "system" and m.get("subtype") in ("hook_started", "hook_response"):
        continue  # SessionStart do usuário: fora do escopo
    rec.write(redact(line.rstrip("\n")) + "\n")
    if t == "control_request":
        r = m["request"]
        print("CONTROL_REQUEST", r.get("subtype"), json.dumps(r.get("input")), r.get("decision_reason") or "")
        resp = {"type": "control_response", "response": {"subtype": "success",
            "request_id": m["request_id"], "response": {"behavior": "deny",
            "message": "Promptorium (app): recusado pela pessoa."}}}
        rec.write(json.dumps(resp, ensure_ascii=False) + "\n")
        p.stdin.write(json.dumps(resp) + "\n"); p.stdin.flush()
    elif t == "user":
        for b in m["message"]["content"]:
            if isinstance(b, dict) and b.get("type") == "tool_result":
                print("TOOL_RESULT", b.get("is_error"), json.dumps(b.get("content"), ensure_ascii=False)[:300])
    elif t == "assistant":
        for b in m["message"]["content"]:
            if b.get("type") == "tool_use":
                print("TOOL_USE", json.dumps(b["input"], ensure_ascii=False)[:200])
            elif b.get("type") == "text":
                print("TEXT", b["text"][:300])
    elif t == "system" and m.get("subtype") == "init":
        print("INIT", m.get("claude_code_version"), m.get("permissionMode"))
    elif t == "result":
        print("RESULT", m.get("subtype"), m.get("total_cost_usd"), json.dumps(m.get("permission_denials"), ensure_ascii=False)[:600])
        p.stdin.close()
p.wait()
rec.close()
print("--- hooks.log"); print(open(log).read() if os.path.exists(log) else "(vazio)")
