#!/usr/bin/env bash
# scripts/health-alert.sh with mocked docker, curl, openssl, df, pgrep, ps.
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

# two services up, one TLS host, Telegram and healthchecks configured, no backup running
setup() {
    export STACK_DIR="$T/repo" STATE_FILE="$T/state/health.state" ALERT_ENV="$T/alert.env"
    printf 'TG_BOT_TOKEN=tok\nTG_CHAT_ID=1\nHEALTHCHECKS_URL=https://hc.test/id\n' >"$ALERT_ENV"
    # hosts come from the chosen services, not from .env: n8n may be there with its host, but not chosen; SMTP_HOST is no web host
    printf 'N8N_HOST=other.example.test\nSMTP_HOST=smtp.example.test\nTZ=UTC\n' >"$T/repo/.env"
    printf 'n8n|running|healthy\ntraefik|running|healthy\n' >"$T/ps"
    mock docker '
case "$*" in
  info) exit "${DOCKER_RC:-0}" ;;
  "compose config") echo "      traefik.http.routers.n8n.rule: Host(\`n8n.example.test\`)" ;;
  "compose config --services") printf "%s\n" n8n traefik ;;
  "compose ps -a "*) cat "$T/ps" ;;
  *) exit 99 ;;
esac'
    mock curl '
case "$*" in
  *api.telegram.org*) echo "${TG_REPLY:-{\"ok\":true\}}" ;;
  *hc.test*) ;;
  *) exit 99 ;;
esac'
    mock openssl '
case "$1" in
  s_client) cat >/dev/null ;;
  x509) cat >/dev/null; [ -n "${NO_CERT:-}" ] || echo "notAfter=$(date -u -d "+${CERT_DAYS_LEFT:-60} days" "+%b %e %H:%M:%S %Y GMT")" ;;
esac'
    mock df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/x 100 1 99 %s%% /\n" "${DISK:-10}"'
    # the real memory of the test machine must not matter
    mock awk 'case "$*" in */proc/meminfo) echo "${MEM:-10}" ;; *) exec /usr/bin/awk "$@" ;; esac'
    mock pgrep '[ -n "${BACKUP_SECS:-}" ] && echo 42'
    mock ps 'echo "  ${BACKUP_SECS:-}"'
}

alert() { : >"$CALLS"; rc=0; bash "$T/repo/scripts/health-alert.sh" >"$T/out" 2>&1 || rc=$?; }
tg='^curl .*api\.telegram\.org'

case_ok() {
    setup; alert
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "heartbeat" has "$CALLS" '^curl .*https://hc.test/id$'
    expect "no Telegram" has_not "$CALLS" "$tg"
    expect "certificate of the chosen host" has "$CALLS" '^openssl s_client .*n8n.example.test'
    expect "no other host" has_not "$CALLS" '(other|smtp).example.test'
}

case_services() {
    setup; printf 'n8n|exited|\n' >"$T/ps"; alert
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "stopped" has "$T/out" 'Service n8n not running: exited'
    expect "missing" has "$T/out" 'Service traefik: container missing'
    expect "Telegram" has "$CALLS" "$tg"
    expect "/fail ping" has "$CALLS" 'https://hc.test/id/fail'
    printf 'n8n|running|unhealthy\ntraefik|running|healthy\n' >"$T/ps"; alert
    expect "unhealthy" has "$T/out" 'Service n8n: unhealthy'
}

case_docker_down() {
    setup; export DOCKER_RC=1; alert
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "flagged" has "$T/out" 'Docker daemon not responding'
}

case_limits() {
    setup; export DISK=91 MEM=95; alert
    expect "disk" has "$T/out" 'Disk / usage: 91%'
    expect "memory" has "$T/out" 'Memory usage: 95%'
}

case_tls() {
    setup; export CERT_DAYS_LEFT=5; alert
    expect "expiring" has "$T/out" 'TLS cert for n8n.example.test expires in [45] days'
    export NO_CERT=1; alert
    expect "no answer" has "$T/out" 'TLS check failed for n8n.example.test'
}

case_state() {
    setup; echo 'n8n|exited|' >"$T/ps"; alert
    expect "first alert sent" has "$CALLS" "$tg"
    alert
    expect "same issues → silent" has_not "$CALLS" "$tg"
    expect "same issues → still /fail" has "$CALLS" '/fail'
    sed -i "1s/.*/$(( $(date +%s) - 25 * 3600 ))/" "$STATE_FILE"; alert
    expect "reminder after 24 h" has "$CALLS" "$tg"
    printf 'n8n|running|healthy\ntraefik|running|healthy\n' >"$T/ps"; alert
    expect "resolved sent" has "$CALLS" 'resolved'
    expect "state cleared" [ ! -e "$STATE_FILE" ]
}

case_telegram_fails() {
    setup; export TG_REPLY='{"ok":false,"description":"chat not found"}'; echo 'n8n|exited|' >"$T/ps"; alert
    expect "reason logged" has "$T/out" 'Telegram send failed: .*chat not found'
    expect "not recorded as sent" [ ! -e "$STATE_FILE" ]
}

case_backup() {
    setup; echo 'n8n|exited|' >"$T/ps"
    export BACKUP_SECS=60; alert
    expect "running backup → services not checked" [ "$rc" -eq 0 ]
    export BACKUP_SECS=7200; alert
    expect "stuck backup → checked again" [ "$rc" -eq 1 ]
    expect "stopped service named" has "$T/out" 'Service n8n not running'
}

case_db_copy() {
    setup; mkdir -p "$T/repo/backups"
    local log="$T/repo/backups/backup.log" old
    echo "$(date -Is -d '30 minutes ago') database copy OK (2)" >"$log.1"
    echo "$(date -Is) another backup is running, database copy skipped" >"$log"; alert
    expect "recent copy in the rotated log" [ "$rc" -eq 0 ]
    old=$(date -Is -d '5 hours ago'); echo "$old database copy OK (2)" >"$log.1"; alert
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "names the last copy" has "$T/out" "No database copy for more than 3 hours, last one: ${old/+/\\+}"
    expect "Telegram" has "$CALLS" "$tg"
    alert
    expect "same text → no second message" has_not "$CALLS" "$tg"
    echo "$(date -Is) database copy OK (2)" >>"$log"; alert
    expect "new copy → resolved" has "$CALLS" 'resolved'
}

run_case "all good → heartbeat only" case_ok
run_case "service stopped / missing / unhealthy → alert" case_services
run_case "Docker down → alert" case_docker_down
run_case "disk / memory over the limit → alert" case_limits
run_case "TLS expiring / no answer → alert" case_tls
run_case "alert once, remind, resolve" case_state
run_case "Telegram refuses → retried next run" case_telegram_fails
run_case "hourly database copy too old → alert" case_db_copy
run_case "backup pauses the service check, a stuck one does not" case_backup
summary
