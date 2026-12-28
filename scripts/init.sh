#!/usr/bin/env bash
# Create .env for a NEW install from .env.example: hosts from the domain, random secrets, dashboard password.
# Usage: make init DOMAIN=example.de     (no sudo; writes only .env, mode 600)
#        scripts/init.sh runner-token        (make up / make update: adds N8N_RUNNERS_AUTH_TOKEN to an .env that has none)
# Refuses if .env exists: a new N8N_ENCRYPTION_KEY makes every credential stored in n8n unreadable.
# To rebuild a lost server use `make recover` instead.
# Conventions in .env.example, so a new service needs no change here:
#   yourdomain.de -> the domain · changeme_generate_with_openssl -> random value · other changeme -> listed at the end
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "ERROR: $*" >&2; exit 1; }

# n8n and its runner read it only at the start, so a new value never breaks anything. No .env: nothing to do, `make init` writes it.
if [ "${1:-}" = runner-token ]; then
    if [ -f "$ROOT/.env" ] && ! grep -qE '^N8N_RUNNERS_AUTH_TOKEN=.' "$ROOT/.env"; then
        token="$(openssl rand -hex 32)"
        printf '\n# added by make up / make update\nN8N_RUNNERS_AUTH_TOKEN=%s\n' "$token" >>"$ROOT/.env"   # the last line counts
        echo "✅ N8N_RUNNERS_AUTH_TOKEN added to .env"
    fi
    exit 0
fi

domain="${1:-}"
[[ "$domain" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "usage: make init DOMAIN=example.de (lower case, without https://)"
if [ -e "$ROOT/.env" ] || [ -L "$ROOT/.env" ]; then
    die "$ROOT/.env exists, nothing changed"
fi
command -v htpasswd >/dev/null || die "htpasswd is missing: sudo apt install apache2-utils"

umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

password="$(openssl rand -hex 12)"
# stdin, so the password is not in the process list. No `| head -1` for the empty line at the end: under pipefail a slow htpasswd failed the script
auth="$(htpasswd -niB admin <<<"$password")"
while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
        \#*) ;;
        TRAEFIK_DASHBOARD_AUTH=*) line="TRAEFIK_DASHBOARD_AUTH=${auth//\$/\$\$}" ;;   # Compose needs $ as $$
        *changeme_generate_with_openssl*) line="${line/changeme_generate_with_openssl/$(openssl rand -hex 32)}" ;;
    esac
    printf '%s\n' "${line//yourdomain.de/$domain}"
done <"$ROOT/.env.example" >"$work/env"

(set -C; cat "$work/env" >"$ROOT/.env") || die "$ROOT/.env appeared meanwhile, nothing changed"

echo "✅ .env written for $domain"
echo "   Traefik dashboard: user admin, password $password   (shown only now: save it)"
open="$(grep -vE '^[[:space:]]*#' "$ROOT/.env" | grep changeme | cut -d= -f1 || true)"
[ -z "$open" ] || echo "⚠️  still to fill in by hand: $(tr '\n' ' ' <<<"$open")"
echo "   Next: DNS records, then make up && make smoke"
