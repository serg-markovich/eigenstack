#!/usr/bin/env bash
# Post-update smoke test: is the running stack really what compose says, and does it work from outside?
# Usage: make smoke [SINCE=30m]   (no sudo; read-only; run on the VPS after `make update` / a service bump)
#   1. every compose service running the image tag from docker-compose.yml, healthy (waits up to WAIT=120s), 0 restarts
#   2. no error/panic/fatal lines in container logs since $SINCE
#   3. every Traefik Host(): HTTPS answers (<500, not 404), valid cert, days left; HTTP redirects to HTTPS
#      (waits up to WAIT for a certificate or a page that is not there yet)
#   4. Traefik access log: 5xx count since Traefik started; fail2ban regexes still match the log format
# Exit 1 on any ❌.
set -uo pipefail

ROOT="${STACK_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT" || exit 1
SINCE="${SINCE:-30m}"
CERT_DAYS=14
fail=0
ok()   { echo "✅ $*"; }
bad()  { echo "❌ $*"; fail=1; }
warn() { echo "⚠️  $*"; }

cfg="$(docker compose config 2>/dev/null)" || { bad "docker compose config failed"; exit 1; }

echo "== containers"
# a freshly recreated container stays "starting" until its first healthcheck (interval 30s): wait up to WAIT seconds
WAIT="${WAIT:-120}"
for _ in $(seq "$((WAIT / 5))"); do
    states="$(docker compose ps -q 2>/dev/null | xargs -r docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}')"
    grep -qx starting <<<"$states" || break
    echo "   … waiting for healthchecks"; sleep 5
done
for svc in $(docker compose config --services 2>/dev/null); do
    # image of this service only (`config --images svc` also lists its depends_on images)
    want="$(awk -v s="  $svc:" '/^[a-z]/ { in_s = ($0 == "services:") } in_s && /^  [^ ]/ { cur = $0 }
        in_s && cur == s && /^    image: / { print $2; exit }' <<<"$cfg")"
    cid="$(docker compose ps -q "$svc" 2>/dev/null)"
    if [ -z "$cid" ]; then bad "$svc: not running"; continue; fi
    read -r image health restarts < <(docker inspect -f '{{.Config.Image}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{.RestartCount}}' "$cid")
    msg="$svc: $image, $health, restarts=$restarts"
    if [ "$image" != "$want" ]; then bad "$msg — compose wants $want (run make update)"
    elif [ "$health" != "healthy" ] || [ "$restarts" != 0 ]; then bad "$msg"
    else ok "$msg"; fi
done

echo "== logs since $SINCE"
# ANSI colours stripped first: Traefik's console log prints levels as coloured " ERR " / " FTL "
err_re='level=(error|fatal)|\[error\]| (ERR|FTL|PNC) |panic|fatal|exception'
for svc in $(docker compose config --services 2>/dev/null); do
    errs="$(docker compose logs --since "$SINCE" --no-log-prefix "$svc" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -iE "$err_re" || true)"
    if [ -n "$errs" ]; then
        warn "$svc: $(grep -c . <<<"$errs") error line(s) (one-off errors during a restart are normal; repeating ones are not):"
        tail -3 <<<"$errs" | cut -c1-200 | sed 's/^/     /'
    else ok "$svc: no errors"; fi
done

echo "== HTTPS"
# shellcheck disable=SC2016  # backticks are literal Traefik rule syntax
hosts="$(grep -oE 'Host\(`[^`]+`\)' <<<"$cfg" | sed -E 's/Host\(`([^`]+)`\)/\1/' | sort -u)"
cert_end() {   # expiry date of the valid certificate of host $1, empty if there is none
    echo | timeout 10 openssl s_client -connect "$1:443" -servername "$1" -verify_return_error 2>/dev/null \
        | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2
}
http_code() { curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$1/"; }
# Wait up to WAIT seconds in total: after the first start Traefik requests a certificate only once the service is healthy,
# and n8n is healthy a few seconds before its pages stop answering 404
tries=$((WAIT / 5))
while read -r host; do
    [ -n "$host" ] || continue
    end="$(cert_end "$host")"
    while [ -z "$end" ] && [ "$tries" -gt 0 ]; do
        echo "   … waiting for the certificate of $host"; sleep 5
        tries=$((tries - 1)); end="$(cert_end "$host")"
    done
    code="$(http_code "$host")"
    while [ -n "$end" ] && [ "$code" = 404 ] && [ "$tries" -gt 0 ]; do
        echo "   … $host answers 404, maybe still starting"; sleep 5
        tries=$((tries - 1)); code="$(http_code "$host")"
    done
    if [ -z "$end" ]; then bad "$host: no valid certificate"; continue; fi
    days=$(( ($(date -d "$end" +%s) - $(date +%s)) / 86400 ))
    redir="$(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "http://$host/")"
    msg="$host: HTTP $code, cert ${days}d, http→ ${redir}"
    if [ "$code" = 000 ] || [ "$code" -ge 500 ] || [ "$code" = 404 ]; then bad "$msg"
    elif [ "$days" -lt "$CERT_DAYS" ]; then bad "$msg (cert expires soon)"
    elif [[ "$redir" != 30[18]" https://$host/"* ]]; then bad "$msg (no HTTPS redirect)"
    else ok "$msg"; fi
done <<<"$hosts"

echo "== Traefik access log"
started="$(docker inspect -f '{{.State.StartedAt}}' eigenstack-traefik 2>/dev/null | cut -c1-19)"
log="$(docker exec eigenstack-traefik tail -n 5000 /var/log/traefik/access.log 2>/dev/null)"
if [ -z "$log" ]; then
    warn "access log empty or unreadable"
else
    recent="$(awk -v s="$started" 'match($0, /"StartUTC":"[^"]+"/) { if (substr($0, RSTART+12, 19) >= s) print }' <<<"$log")"
    n5xx="$(grep -c '"DownstreamStatus":5[0-9][0-9]' <<<"$recent" || true)"
    if [ "$n5xx" -gt 0 ]; then bad "$n5xx 5xx response(s) since Traefik start ($started UTC)"
    else ok "no 5xx since Traefik start ($started UTC, $(grep -c . <<<"$recent") requests)"; fi
    # fail2ban regexes depend on the JSON key order; a sample line must still contain the keys in that order
    if grep -qE '"ClientHost":"[^"]+".*"DownstreamStatus":[0-9]+.*"RequestMethod":"[A-Z]+","RequestPath":".*"RouterName":"' <<<"$(tail -n 1 <<<"$log")"; then
        ok "log format still matches the fail2ban filters"
    else bad "log format changed — fail2ban filters (fail2ban/filter.d/) may no longer match"; fi
fi

exit "$fail"
