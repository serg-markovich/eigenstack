"""What the users of the stack do, over the public HTTPS addresses. Used by tests/stack.sh; fake data only.

users <admin password>  invite and register the Vaultwarden user, create the n8n owner
add <n>                 folder n in the vault, credential n in n8n
check <n>               log in to both and count: exactly n folders and n credentials
workflow                create and publish a workflow: webhook -> Code node -> answer
run                     call that webhook from outside and check what the Code node made of it
runner <secret>         Python runs (only the runner has it), and JavaScript that looks for the environment does not find the secret of n8n
admin-off               Vaultwarden /admin is switched off
N8N=0 in the environment: `users`, `add` and `check` leave n8n out (a server with Vaultwarden alone)
"""
import base64
import http.cookiejar
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

VAULT, N8N = "https://vault.eigen.test", "https://n8n.eigen.test"
WITH_N8N = os.environ.get("N8N") != "0"
MAIL, N8N_PASSWORD = "first@eigen.test", "StackTest123"

opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))


def b64(size):
    return base64.b64encode(b"x" * size).decode()


PASSWORD_HASH = b64(32)                                      # clients send only a hash of the master password
CIPHER = "2.%s|%s|%s" % (b64(16), b64(64), b64(32))          # looks like a string encrypted by the client


def send(url, data, form, headers, method):
    body = None
    # Vaultwarden refuses logins without a client version
    head = {"Bitwarden-Client-Version": "2026.12.0", "Bitwarden-Client-Name": "web", "browser-id": "stack-test", **(headers or {})}
    if data is not None:
        body = (urllib.parse.urlencode(data) if form else json.dumps(data)).encode()
        head["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
    try:
        with opener.open(urllib.request.Request(url, body, head, method=method), timeout=30) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()
    except urllib.error.URLError as e:      # no certificate for this host yet
        return 0, str(e.reason)


def request(url, data=None, form=False, headers=None, method=None):
    """Waits for the certificate and the route: Traefik needs a moment to see that a restarted container is healthy."""
    for _ in range(30):
        status, text = send(url, data, form, headers, method)
        if status not in (0, 502, 503) and text.strip() != "404 page not found":
            break
        time.sleep(1)
    else:
        sys.exit("❌ no answer from %s for 30 s: %s %s" % (url, status, text[:200]))
    return status, text


def need(what, answer):
    status, text = answer
    if status != 200:
        sys.exit("❌ %s: HTTP %s %s" % (what, status, text[:300]))
    print("✅ " + what)
    return text


def register(mail):
    status, text = request(VAULT + "/identity/accounts/register/send-verification-email",
                           {"email": mail, "name": "Test", "receiveMarketingEmails": False}, headers={"Accept": "application/json"})
    if status != 200:
        return status, text
    return request(VAULT + "/identity/accounts/register/finish", {
        "email": mail, "emailVerificationToken": json.loads(text), "masterPasswordHash": PASSWORD_HASH, "userSymmetricKey": CIPHER,
        "kdf": 0, "kdfIterations": 600000, "userAsymmetricKeys": {"publicKey": b64(294), "encryptedPrivateKey": CIPHER}})


def vault_login():
    text = need("Vaultwarden login", request(VAULT + "/identity/connect/token", {
        "grant_type": "password", "username": MAIL, "password": PASSWORD_HASH, "scope": "api offline_access", "client_id": "web",
        "deviceType": "9", "deviceIdentifier": "11111111-1111-1111-1111-111111111111", "deviceName": "stack-test"}, form=True))
    return {"Authorization": "Bearer " + json.loads(text)["access_token"]}


def n8n(what, path, data=None):
    """n8n is healthy a few seconds before its API answers."""
    for _ in range(30):
        answer = request(N8N + path, data)
        if answer[0] != 404:
            break
        time.sleep(1)
    return need(what, answer)


def n8n_login():
    n8n("n8n login", "/rest/login", {"emailOrLdapLoginId": MAIL, "password": N8N_PASSWORD})


def users(admin_password):
    if register("stranger@eigen.test")[0] == 200:
        sys.exit("❌ a stranger can register in Vaultwarden")
    print("✅ no registration without an invitation")
    need("Vaultwarden admin login", request(VAULT + "/admin", {"token": admin_password}, form=True))
    need("invitation", request(VAULT + "/admin/invite", {"email": MAIL}))
    need("registration with the invitation", register(MAIL))
    if WITH_N8N:
        n8n("n8n owner", "/rest/owner/setup", {"email": MAIL, "firstName": "Stack", "lastName": "Test", "password": N8N_PASSWORD})


def add(number):
    auth = vault_login()
    need("vault folder " + number, request(VAULT + "/api/folders", {"name": CIPHER}, headers=auth))
    if not WITH_N8N:
        return
    n8n_login()
    n8n("n8n credential " + number, "/rest/credentials", {
        "name": "stack-" + number, "type": "httpBasicAuth", "data": {"user": "u", "password": "stack-secret-" + number}})


def check(number):
    auth = vault_login()
    folders = len(json.loads(need("vault sync", request(VAULT + "/api/sync", headers=auth)))["folders"])
    if not WITH_N8N:
        if folders != int(number):
            sys.exit("❌ want %s, got %d vault folders" % (number, folders))
        print("✅ all data there: %s vault folder(s)" % number)
        return
    n8n_login()
    credentials = len(json.loads(n8n("n8n credentials", "/rest/credentials"))["data"])
    if (folders, credentials) != (int(number), int(number)):
        sys.exit("❌ want %s, got %d vault folders and %d n8n credentials" % (number, folders, credentials))
    print("✅ all data there: %s vault folder(s), %s n8n credential(s)" % (number, number))


def publish(name, *code):
    """Webhook /webhook/<name> -> one Code node per item of `code` -> answer."""
    n8n_login()
    nodes = [{"id": "0", "name": "Webhook", "type": "n8n-nodes-base.webhook", "typeVersion": 2, "position": [0, 0], "webhookId": name,
              "parameters": {"httpMethod": "POST", "path": name, "responseMode": "lastNode"}}]
    for i, parameters in enumerate(code, 1):
        nodes.append({"id": str(i), "name": "Code %d" % i, "type": "n8n-nodes-base.code", "typeVersion": 2, "position": [200 * i, 0],
                      "parameters": parameters})
    flow = json.loads(n8n("n8n workflow", "/rest/workflows", {
        "name": name, "active": False, "settings": {"executionOrder": "v1"}, "nodes": nodes,
        "connections": {a["name"]: {"main": [[{"node": b["name"], "type": "main", "index": 0}]]} for a, b in zip(nodes, nodes[1:])}}))["data"]
    path = "/rest/workflows/" + flow["id"]
    answer = request(N8N + path + "/activate", {"versionId": flow["versionId"]})
    if answer[0] == 404:        # n8n 1.x
        answer = request(N8N + path, {"active": True, "versionId": flow["versionId"]}, method="PATCH")
    if not json.loads(need("workflow published", answer))["data"]["active"]:
        sys.exit("❌ the workflow is not active")


def workflow():
    publish("stack", {"jsCode": "return [{json: {answer: $json.body.number * 2}}]"})


def run():
    # as an outside service calls it: without a login
    answer = json.loads(n8n("webhook", "/webhook/stack", {"number": 21}))
    if answer != {"answer": 42}:
        sys.exit("❌ the Code node answers %s" % answer)
    print("✅ the workflow runs: webhook and Code node")


SEARCH = """
const ways = {
  env: () => $env.N8N_ENCRYPTION_KEY,
  process: () => JSON.stringify(process.env),
  escape: () => [].constructor.constructor('return JSON.stringify(process.env)')(),
  file: () => require('fs').readFileSync('/proc/self/environ', 'latin1'),
  parent: () => require('fs').readFileSync('/proc/1/environ', 'latin1'),
}
const found = {}
for (const [name, way] of Object.entries(ways)) {
  try { found[name] = String(way()) } catch (e) { found[name] = 'blocked: ' + e.message }
}
return [{json: {found}}]
"""


def runner(secret):
    publish("search", {"jsCode": SEARCH},
            {"language": "pythonNative", "pythonCode": 'return [{"json": {"python": 6 * 7, "found": _items[0]["json"]["found"]}}]'})
    answer = json.loads(n8n("webhook", "/webhook/search", {}))
    if answer.get("python") != 42 or len(answer.get("found", {})) != 5:
        sys.exit("❌ Python in a Code node: %s" % answer)
    print("✅ Python runs in a Code node")
    if secret in json.dumps(answer):
        sys.exit("❌ a Code node can read the encryption key of n8n")
    for name, text in answer["found"].items():
        print("   %s: %s" % (name, text[:100]))
    print("✅ a Code node does not find the encryption key of n8n")


def admin_off():
    status, _ = request(VAULT + "/admin")
    if status != 404:       # switched on it answers with a login form
        sys.exit("❌ /admin answers HTTP %s" % status)
    print("✅ /admin is off (HTTP %s)" % status)


{"users": users, "add": add, "check": check, "workflow": workflow, "run": run, "runner": runner, "admin-off": admin_off}[sys.argv[1]](*sys.argv[2:])
