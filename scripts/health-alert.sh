#!/usr/bin/env bash
# Health check: Docker, every compose service, disk, memory, TLS expiry, age of the hourly database copy.
# Run as root from cron (needs to write logs/state and read alert.env):
#   */10 * * * * /bin/bash /path/to/eigenstack/scripts/health-alert.sh >> /path/to/eigenstack/logs/alert.log 2>&1
# (docs/host-setup.md §7 installs this line with the real path)
# Credentials: /etc/eigenstack/alert.env (chmod 600):
#   TG_BOT_TOKEN, TG_CHAT_ID   - Telegram alerts (optional)
#   HEALTHCHECKS_URL           - healthchecks.io heartbeat (optional): pinged on EVERY run
#                                (/fail when issues exist). Missing pings = host/cron is dead.
# Telegram fires only when the set of issues changes (plus a reminder every
# REMIND_HOURS while unresolved, and a "resolved" message).
set -uo pipefail

ENV_FILE="${ALERT_ENV:-/etc/eigenstack/alert.env}"
ROOT="${STACK_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
STATE_FILE="${STATE_FILE:-/var/lib/eigenstack/health.state}"
DISK_MAX=80
MEM_MAX=85
CERT_DAYS=14
REMIND_HOURS=24
BACKUP_GRACE_MIN=30   # a backup older than this is stuck: check the services again
DB_COPY_HOURS=3       # the copy runs hourly
issues=()

if [ -r "$ENV_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
fi

mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || STATE_FILE="$ROOT/logs/.health.state"

send() {
    [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ] || return 0
    local resp
    # no `curl -f`: Telegram explains 4xx errors in the JSON body ("chat not found", ...)
    resp=$(curl -sS -m 10 "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TG_CHAT_ID}" \
        --data-urlencode "text=$1") || { echo "WARN: Telegram unreachable"; return 1; }
    case "$resp" in
        *'"ok":true'*) return 0 ;;
        *) echo "WARN: Telegram send failed: $(printf '%s' "$resp" | grep -o '"description":"[^"]*"')"; return 1 ;;
    esac
}

ping_hc() { # $1 = "" | "/fail", $2 = optional body
    [ -n "${HEALTHCHECKS_URL:-}" ] || return 0
    curl -fsS -m 10 --retry 2 --data-raw "${2:-}" "${HEALTHCHECKS_URL}${1}" >/dev/null 2>&1 \
        || echo "WARN: healthchecks ping failed"
}

# age of the oldest running backup.sh in minutes; a huge number if none runs
backup_minutes() {
    local pid secs=""
    pid=$(pgrep -o -f "scripts/backup.sh" 2>/dev/null) && secs=$(ps -o etimes= -p "$pid" 2>/dev/null | tr -d ' ')
    echo $(( ${secs:-999999} / 60 ))
}

# --- disk usage ---
disk_pct=$(df -P / | awk 'NR==2 {gsub(/%/,""); print $5}')
if [ "$disk_pct" -gt "$DISK_MAX" ]; then
    issues+=("Disk / usage: ${disk_pct}% (threshold ${DISK_MAX}%)")
fi

# --- memory (available, not "free": cache is reclaimable) ---
mem_pct=$(awk '/MemTotal/ {t=$2} /MemAvailable/ {a=$2} END {printf "%d", (t-a)/t*100}' /proc/meminfo)
if [ "$mem_pct" -gt "$MEM_MAX" ]; then
    issues+=("Memory usage: ${mem_pct}% (threshold ${MEM_MAX}%)")
fi

# --- docker daemon + every compose service ---
if ! docker info >/dev/null 2>&1; then
    issues+=("Docker daemon not responding")
elif [ "$(backup_minutes)" -lt "$BACKUP_GRACE_MIN" ]; then
    : # backup in progress: vaultwarden/n8n are stopped on purpose for a few seconds
else
    cd "$ROOT" || exit 1
    expected=$(docker compose config --services 2>/dev/null)
    if [ -z "$expected" ]; then
        issues+=("Cannot read compose services in $ROOT")
    else
        ps_out=$(docker compose ps -a --format '{{.Service}}|{{.State}}|{{.Health}}' 2>/dev/null)
        for svc in $expected; do
            line=$(printf '%s\n' "$ps_out" | awk -F'|' -v s="$svc" '$1==s {print; exit}')
            if [ -z "$line" ]; then
                issues+=("Service $svc: container missing")
                continue
            fi
            IFS='|' read -r _ state health <<< "$line"
            if [ "$state" != "running" ]; then
                issues+=("Service $svc not running: $state")
            elif [ "$health" = "unhealthy" ]; then
                issues+=("Service $svc: unhealthy")
            fi
        done
    fi
fi

# --- TLS cert expiry for every Traefik Host() of the chosen services ---
# shellcheck disable=SC2016  # backticks are literal Traefik rule syntax
hosts="$(cd "$ROOT" && docker compose config 2>/dev/null | grep -oE 'Host\(`[^`]+`\)' | sed -E 's/Host\(`([^`]+)`\)/\1/' | sort -u)"
for host in $hosts; do
    end_date=$(echo | timeout 15 openssl s_client -connect "${host}:443" -servername "$host" 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    if [ -z "$end_date" ]; then
        issues+=("TLS check failed for $host (no cert answer)")
        continue
    fi
    days=$(( ($(date -d "$end_date" +%s) - $(date +%s)) / 86400 ))
    if [ "$days" -lt "$CERT_DAYS" ]; then
        issues+=("TLS cert for $host expires in ${days} days")
    fi
done

# --- hourly database copy: a run that is skipped because another one hangs reports no error itself ---
# No copy in the log yet (new install, job not set up) is no issue. backup.log.1: the log was just rotated
last_copy=$(grep -ahE '^[^ ]+ database copy OK' "$ROOT/backups/backup.log.1" "$ROOT/backups/backup.log" 2>/dev/null | tail -n1 | cut -d' ' -f1)
if [ -n "$last_copy" ] && [ $(( $(date +%s) - $(date -d "$last_copy" +%s) )) -gt $(( DB_COPY_HOURS * 3600 )) ]; then
    issues+=("No database copy for more than ${DB_COPY_HOURS} hours, last one: $last_copy (see backups/backup.log)")
fi

# --- report: alert on change, remind, announce recovery ---
now=$(date +%s)
prev_ts=0; prev_issues=""
if [ -r "$STATE_FILE" ]; then
    prev_ts=$(head -n1 "$STATE_FILE")
    prev_issues=$(tail -n +2 "$STATE_FILE")
fi

if [ "${#issues[@]}" -eq 0 ]; then
    echo "$(date -Is) all checks OK"
    if [ -n "$prev_issues" ]; then
        send "eigenstack on $(hostname): all checks OK again (resolved)." && rm -f "$STATE_FILE"
    fi
    ping_hc ""
    exit 0
fi

cur_issues=$(printf '%s\n' "${issues[@]}")
msg="eigenstack alert on $(hostname):"$'\n'"$(printf -- '- %s\n' "${issues[@]}")"
echo "$(date -Is)" "$msg"

if [ "$cur_issues" != "$prev_issues" ] || [ $(( now - prev_ts )) -ge $(( REMIND_HOURS * 3600 )) ]; then
    if send "$msg"; then
        printf '%s\n%s\n' "$now" "$cur_issues" > "$STATE_FILE"
    fi
fi
ping_hc "/fail" "$msg"
exit 1
