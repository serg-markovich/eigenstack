#!/usr/bin/env bash
# Vaultwarden admin page (/admin) on or off. It is needed only to invite users, so it stays off otherwise.
# Usage: make vault-admin-on | make vault-admin-off     (changes VAULTWARDEN_ADMIN_TOKEN in .env, recreates Vaultwarden)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
die() { echo "ERROR: $*" >&2; exit 1; }
[ -f .env ] || die "no .env here"

set_token() {
    python3 -I -c '
import re, sys
s = open(".env").read()
line = "VAULTWARDEN_ADMIN_TOKEN=" + sys.stdin.read().strip()
s, n = re.subn(r"(?m)^VAULTWARDEN_ADMIN_TOKEN=.*$", lambda m: line, s)
if n > 1:
    sys.exit("VAULTWARDEN_ADMIN_TOKEN is in .env more than once")
if n == 0:
    s = s.rstrip("\n") + "\n" + line + "\n"
open(".env", "w").write(s)   # in place: keeps owner and mode
'
}

# `vaultwarden hash` reads the password only from a terminal
# shellcheck disable=SC2016  # python code, nothing to expand
hash_password() {
    python3 -I -c '
import os, pty, re, sys
password = sys.stdin.readline().strip().encode()
pid, fd = pty.fork()
if pid == 0:
    os.execvp("docker", ["docker", "compose", "run", "--rm", "--no-deps", "vaultwarden", "/vaultwarden", "hash"])
out, asked = b"", 0
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    prompts = len(re.findall(rb"assword[^\n]*:", out))
    if prompts > asked:
        asked = prompts
        os.write(fd, password + b"\n")
found = re.search(rb"\$argon2id\$[A-Za-z0-9+/=,$]+", out)
if not found:
    sys.exit("vaultwarden hash gave no result")
print(found.group().decode())
'
}

case "${1:-}" in
    on)
        password="$(openssl rand -hex 16)"
        hash="$(hash_password <<<"$password")"
        set_token <<<"'$hash'"   # single quotes: Compose must not expand the $ signs
        docker compose up -d --wait vaultwarden
        host="$(docker compose config --format json | python3 -I -c '
import json, sys
print(json.load(sys.stdin)["services"]["vaultwarden"]["environment"]["DOMAIN"])')"
        echo "✅ $host/admin is on, password: $password"
        echo "   Invite the users there, then: make vault-admin-off"
        ;;
    off)
        set_token <<<""
        docker compose up -d --wait vaultwarden
        # settings saved on the admin page win over .env, a token among them would keep the page open
        # </dev/null: `exec` would swallow the rest of a pasted block of commands
        if docker compose exec -T vaultwarden grep -q '"admin_token"' /data/config.json </dev/null 2>/dev/null; then
            die "/admin is still on: /data/config.json sets admin_token. Turn it on again, clear 'Admin token' there and save"
        fi
        echo "✅ /admin is off"
        ;;
    *) echo "usage: $0 on|off" >&2; exit 2 ;;
esac
