#!/usr/bin/env bash
# Interactive removal of a Compose service from this stack.
# Removes the service block from docker-compose.yml, its volume declaration
# (if unused elsewhere) and the env hint from .env.example. Never touches
# .env, scripts/backup.sh, or live data — volume deletion is manual.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE="$ROOT/docker-compose.yml"
ENV_EXAMPLE="$ROOT/.env.example"
PROTECTED="socket-proxy traefik"

read -r -p "Service name to remove (e.g. jellyfin): " name
[ -n "$name" ] || { echo "Aborted: empty name"; exit 1; }
for p in $PROTECTED; do
    if [ "$name" = "$p" ]; then
        echo "ERROR: '$p' is a core service and cannot be removed" >&2
        exit 1
    fi
done
grep -q "^  $name:" "$COMPOSE" || { echo "ERROR: service '$name' not found"; exit 1; }

# --- locate the service block: comment separator above header, up to the
# --- next block separator (or EOF)
start=$(grep -n "^  $name:" "$COMPOSE" | cut -d: -f1 | head -1)
sstart=$start
while [ $((sstart - 1)) -ge 1 ]; do
    prev=$(sed -n "$((sstart - 1))p" "$COMPOSE")
    case "$prev" in
        "  # ---"*) sstart=$((sstart - 1)) ;;
        "  # "*)    sstart=$((sstart - 1)) ;;
        "")         sstart=$((sstart - 1)) ;;
        *)          break ;;
    esac
done
end=$(awk -v s="$start" 'NR > s && /^  # ---/ {print NR - 1; exit}' "$COMPOSE")
[ -n "$end" ] || end=$(wc -l < "$COMPOSE")

# --- collect referenced volumes before deleting
vol_refs=$(sed -n "${sstart},${end}p" "$COMPOSE" | grep -oE '^\s+- [A-Za-z0-9_-]+:' | awk '{print $2}' | tr -d ':' || true)

sed -i "${sstart},${end}d" "$COMPOSE"

# --- drop volume declarations that are no longer used anywhere
if [ -n "$vol_refs" ]; then
    while IFS= read -r v; do
        [ -n "$v" ] || continue
        if ! grep -q -- "- $v:" "$COMPOSE"; then
            sed -i "/^  $v:$/d" "$COMPOSE"
            echo "NOTE: volume '$v' unused — delete its data manually when sure:"
            echo "      docker volume rm eigenstack_$v"
        fi
    done <<< "$vol_refs"
fi

# --- drop env hint from .env.example
env_var="$(echo "$name" | tr '[:lower:]-' '[:upper:]_')_HOST"
sed -i "\|^# $env_var=|d" "$ENV_EXAMPLE"

# --- reminders for the operator
if grep -q "$name" "$ROOT/scripts/backup.sh" 2>/dev/null; then
    echo "NOTE: '$name' is still referenced in scripts/backup.sh (SERVICES/VOLUMES) — clean it up."
fi
echo "NOTE: remove '$env_var' from .env on the server manually."

docker compose -f "$COMPOSE" config --quiet
echo "Removed service '$name' from docker-compose.yml."
