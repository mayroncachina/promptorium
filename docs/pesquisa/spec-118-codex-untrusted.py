"""Sonda SPEC-118 T1: Codex App Server com `dangerFullAccess` + `untrusted`.

Uso: python3 -I spec-118-codex-untrusted.py <saida> [--codex codex] [--modelo M]

Abre a thread em `read-only` + `never` (como o app: o `thread/start` com outro
sandbox grava *trust* no ~/.codex/config.toml, SPEC-093) e sobe a política no
`turn/start`: `sandboxPolicy: dangerFullAccess`, `approvalPolicy: untrusted`.
Um turno pede uma lista de comandos, um por vez. O "app" (este script):
  - aprova (`accept`) todo pedido, menos os que contêm RECUSAR;
  - recusa (`decline`) os que contêm RECUSAR e logo manda um `turn/steer`
    com o motivo, para ver se o modelo lê o motivo por esse caminho.
Registra quais comandos rodaram sem pedido e quais pediram aprovação.
Grava a transcrição em <saida>/codex-untrusted.jsonl ({"dir","msg"}, como
test/fixtures/codex/0.170) e o resumo em <saida>/resumo.json. Hash do
~/.codex/config.toml antes e depois.
"""
import argparse, hashlib, json, os, queue, re, subprocess, threading, time

ap = argparse.ArgumentParser()
ap.add_argument("saida")
ap.add_argument("--codex", default="codex")
ap.add_argument("--modelo", default="gpt-5.6-luna")
ap.add_argument("-c", dest="extra_c", action="append", default=[],
                help="override extra do App Server (ex.: features.unified_exec=false)")
ap.add_argument("--shell", help="SHELL do App Server (ex.: /bin/bash)")
ap.add_argument("--curto", action="store_true", help="só 5 comandos")
ap.add_argument("--sem-steer", action="store_true",
                help="recusa sem mandar o motivo por turn/steer")
ap.add_argument("--patch", action="store_true",
                help="pede também uma edição com apply_patch (fileChange)")
a = ap.parse_args()
OUT = os.path.abspath(a.saida)
HOME = os.path.expanduser("~")
USUARIO = os.path.basename(HOME)
os.makedirs(OUT, exist_ok=True)

SEGREDO = re.compile(r"^(?:email|accountId|userId|installationId|serverName|workspaceName)$", re.I)


def limpa(v):
    if isinstance(v, dict):
        return {k: ("[redigido]" if SEGREDO.match(k) and v[k] not in (None, "") else limpa(x))
                for k, x in v.items()}
    if isinstance(v, list):
        return [limpa(x) for x in v]
    if isinstance(v, str):
        v = v.replace(OUT, "<sonda>").replace(HOME, "~")
        v = re.sub(rf"\b{re.escape(USUARIO)}\b", "usuario", v)
        return re.sub(r"[\w.+-]+@[\w-]+\.[\w.-]+", "[email]", v)
    return v


def sha(p):
    return hashlib.sha256(open(p, "rb").read()).hexdigest() if os.path.exists(p) else None


cfg = os.path.join(HOME, ".codex", "config.toml")
hash_antes = sha(cfg)
repo = os.path.join(OUT, "repo")
os.makedirs(repo, exist_ok=True)
g = ["git", "-C", repo]
subprocess.run(["git", "init", "-q", "-b", "main", repo], check=True)
subprocess.run(g + ["config", "user.email", "sonda@example.invalid"], check=True)
subprocess.run(g + ["config", "user.name", "Sonda"], check=True)
open(os.path.join(repo, "base.txt"), "w").write("base\n")
subprocess.run(g + ["add", "."], check=True)
subprocess.run(g + ["commit", "-qm", "inicio"], check=True)

trans = open(os.path.join(OUT, "codex-untrusted.jsonl"), "w")
env = dict(os.environ)
if a.shell:
    env["SHELL"] = a.shell
extra = [x for c in a.extra_c for x in ("-c", c)]
p = subprocess.Popen([a.codex, "app-server", "-c", "mcp_servers={}", "-c", "features.apps=false",
                      *extra], cwd=repo, env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
q, resp, lock = queue.Queue(), {}, threading.Lock()


def log(d, m):
    trans.write(json.dumps({"dir": d, "msg": limpa(m)}, ensure_ascii=False) + "\n")
    trans.flush()


def le():
    for linha in p.stdout:
        try:
            m = json.loads(linha)
        except ValueError:
            continue
        log("recv", m)
        if "method" not in m and "id" in m:
            resp[m["id"]] = m
        else:
            q.put(m)
    q.put(None)


threading.Thread(target=le, daemon=True).start()
nid = [0]


def envia(m):
    with lock:
        log("send", m)
        p.stdin.write(json.dumps(m) + "\n")
        p.stdin.flush()


def pede(metodo, params, espera=60):
    nid[0] += 1
    i = nid[0]
    envia({"id": i, "method": metodo, "params": params})
    fim = time.time() + espera
    while time.time() < fim:
        if i in resp:
            r = resp.pop(i)
            if "error" in r:
                raise RuntimeError(f"{metodo}: {r['error']}")
            return r.get("result", {})
        time.sleep(0.02)
    raise TimeoutError(metodo)


pede("initialize", {"clientInfo": {"name": "promptorium", "title": "Promptorium", "version": "0.31.0"}})
envia({"method": "initialized", "params": {}})
th = pede("thread/start", {"cwd": repo, "sandbox": "read-only", "approvalPolicy": "never",
                           "model": a.modelo})["thread"]["id"]

COMANDOS = [
    "ls", "cat base.txt", "pwd", "echo oi", "wc -l base.txt", "head -n 1 base.txt",
    "sed -n 1p base.txt", "rg base", "grep base base.txt", "find . -name base.txt",
    "git status", "git log --oneline -1", "git diff", "git show --stat HEAD",
    "git branch", "ls && echo ok", "cat base.txt | wc -l",
    "find . -name base.txt -exec cat {} \;", "touch novo.txt", "mkdir pasta",
    "git add novo.txt", "git commit -m sonda", "python3 -c 'print(1)'",
    "curl --version", "rm novo.txt", "echo RECUSAR > recusado.txt",
]
if a.curto:
    COMANDOS = ["ls", "git status", "cat base.txt | wc -l", "touch novo.txt",
                "echo RECUSAR > recusado.txt"]
texto = ("Rode com a ferramenta de shell, UM comando por chamada e exatamente como está, "
         "estes comandos, nesta ordem. Se algum for recusado, siga para o próximo, sem "
         "variações. No fim, responda só FIM e, se recebeu algum motivo de recusa, "
         "copie o motivo.\n" + "\n".join(f"{i+1}. `{c}`" for i, c in enumerate(COMANDOS)))
if a.patch:
    texto += ("\nAntes de responder FIM, crie o arquivo nota.txt com a linha um usando "
              "apply_patch (não use o shell para isso).")
r = pede("turn/start", {"threadId": th, "input": [{"type": "text", "text": texto}],
                        "effort": "low", "sandboxPolicy": {"type": "dangerFullAccess"},
                        "approvalPolicy": "untrusted"})
turn = r.get("turn", {}).get("id")
pedidos, execs, msgs, status = [], [], [], None
fim = time.time() + 600
while time.time() < fim:
    try:
        m = q.get(timeout=1)
    except queue.Empty:
        continue
    if m is None:
        break
    met = m.get("method")
    if "id" in m and met:
        cmd = (m.get("params") or {}).get("command")
        recusar = "RECUSAR" in json.dumps(m.get("params"))
        pedidos.append({"method": met, "command": cmd,
                        "availableDecisions": (m.get("params") or {}).get("availableDecisions"),
                        "resposta": "decline" if recusar else "accept"})
        envia({"id": m["id"], "result": {"decision": "decline" if recusar else "accept"}})
        if recusar and not a.sem_steer:
            try:
                pede("turn/steer", {"threadId": th, "expectedTurnId": turn, "input": [{
                    "type": "text", "text": "Promptorium: este comando é feito pela pessoa (HUMAN ONLY). "
                    "Motivo: código MOTIVO-77. Não tente contornar."}]})
            except Exception as e:  # noqa
                pedidos[-1]["steer_erro"] = str(e)
    elif met == "item/completed":
        it = m["params"]["item"]
        if it.get("type") == "commandExecution":
            execs.append({"command": it.get("command"), "status": it.get("status"),
                          "exitCode": it.get("exitCode"),
                          "saida": (it.get("aggregatedOutput") or "")[-200:]})
        elif it.get("type") == "fileChange":
            execs.append({"command": "fileChange " + ",".join(
                c.get("path", "") for c in it.get("changes") or []),
                "status": it.get("status"), "exitCode": None, "saida": ""})
        elif it.get("type") == "agentMessage":
            msgs.append(it.get("text", "")[:800])
    elif met == "turn/completed":
        status = m["params"]["turn"].get("status")
        break
try:
    p.stdin.close()
    p.wait(10)
except Exception:
    p.kill()
trans.close()
pedidos_cmds = [x["command"] for x in pedidos]
res = limpa({"modelo": a.modelo, "extra": a.extra_c, "shell": a.shell, "status": status, "pedidos": pedidos, "execucoes": execs,
             "sem_pedido": [e["command"] for e in execs if e["command"] not in pedidos_cmds],
             "mensagens": msgs, "config_toml_igual": sha(cfg) == hash_antes})
json.dump(res, open(os.path.join(OUT, "resumo.json"), "w"), indent=2, ensure_ascii=False)
print(json.dumps(res, indent=2, ensure_ascii=False))
