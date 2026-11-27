#!/usr/bin/env bash
# Health alert: disk, memory, container status, TLS cert expiry.
# Alerts go to Telegram if configured, always printed to stdout.
# Credentials: /etc/eigenstack/alert.env (chmod 600): TG_BOT_TOKEN, TG_CHAT_ID.
# Cron (user): 0 */4 * * * /bin/bash /home/serg/eigenstack/scripts/health-alert.sh
set -uo pipefail

ENV_FILE="${ALERT_ENV:-/etc/eigenstack/alert.env}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DISK_MAX=80
MEM_MAX=85
CERT_DAYS=14
issues=()

if [ -r "$ENV_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
fi

send() {
    [ -n "${TG_BOT_TOKEN:-}" ] && [ -n "${TG_CHAT_ID:-}" ] || return 0
    curl -fsS -m 10 "https://api.telegram.org/bot${TG_BOT_TOKEN}/sendMessage" \
        --data-urlencode "chat_id=${TG_CHAT_ID}" \
        --data-urlencode "text=$1" >/dev/null \
        || echo "WARN: Telegram send failed"
}

# --- disk usage ---
disk_pct=$(df -P / | awk 'NR==2 {gsub(/%/,""); print $5}')
if [ "$disk_pct" -gt "$DISK_MAX" ]; then
    issues+=("Disk / usage: ${disk_pct}% (threshold ${DISK_MAX}%)")
fi

# --- memory ---
mem_pct=$(free | awk '/Mem:/ {printf "%d", $3/$2*100}')
if [ "$mem_pct" -gt "$MEM_MAX" ]; then
    issues+=("Memory usage: ${mem_pct}% (threshold ${MEM_MAX}%)")
fi

# --- containers: not Up, or unhealthy ---
while IFS='|' read -r cname status; do
    case "$status" in
        *unhealthy*) issues+=("Container $cname: unhealthy") ;;
        Up*) : ;;
        *) issues+=("Container $cname not running: $status") ;;
    esac
done < <(docker ps -a --filter "name=eigenstack-" --format '{{.Names}}|{{.Status}}')

# --- TLS cert expiry for every *_HOST in .env ---
while IFS='=' read -r var host; do
    case "$var" in *_HOST) ;; *) continue ;; esac
    [ -n "$host" ] || continue
    end_date=$(echo | openssl s_client -connect "${host}:443" -servername "$host" 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
    if [ -z "$end_date" ]; then
        issues+=("TLS check failed for $host (no cert answer)")
        continue
    fi
    days=$(( ($(date -d "$end_date" +%s) - $(date +%s)) / 86400 ))
    if [ "$days" -lt "$CERT_DAYS" ]; then
        issues+=("TLS cert for $host expires in ${days} days")
    fi
done < <(grep -E '^[A-Z0-9_]+_HOST=' "$ROOT/.env" || true)

# --- report ---
if [ "${#issues[@]}" -eq 0 ]; then
    echo "$(date -Is) all checks OK"
    exit 0
fi

msg="eigenstack alert on $(hostname):"
for i in "${issues[@]}"; do msg+=$'\n'"- $i"; done
echo "$(date -Is)" "$msg"
send "$msg"
exit 1
