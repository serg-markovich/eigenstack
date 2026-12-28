#!/usr/bin/env bash
# scripts/smoke.sh with mocked docker, curl, openssl.
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

ok_line='{"ClientHost":"192.0.2.1","DownstreamStatus":200,"RequestMethod":"GET","RequestPath":"/","RouterName":"n8n@docker","StartUTC":"2026-12-09T11:00:00.1Z"}'

# two services, both healthy and on the compose tag; two hosts answering 200 with a 60-day cert and a 301 redirect
setup() {
    export STACK_DIR="$T/repo" WAIT=10
    mkdir -p "$T/state"
    cat >"$T/cfg.yml" <<'EOF'
name: eigenstack
services:
  n8n:
    environment:
      image: decoy
    image: n8nio/n8n:3.6.0
    labels:
      traefik.http.routers.n8n.rule: Host(`n8n.example.test`)
  traefik:
    image: traefik:v3.8.0
    labels:
      traefik.http.routers.dash.rule: Host(`traefik.example.test`)
volumes:
  n8n-data:
    name: eigenstack_n8n-data
EOF
    echo "n8nio/n8n:3.6.0 healthy 0" >"$T/state/n8n"
    echo "traefik:v3.8.0 healthy 0" >"$T/state/traefik"
    echo "$ok_line" >"$T/access.log"
    mock docker '
case "$*" in
  "compose config") cat "$T/cfg.yml" ;;
  "compose config --services") printf "%s\n" n8n traefik ;;
  "compose ps -q") ls "$T/state" ;;
  "compose ps -q "*) [ -f "$T/state/$4" ] && echo "$4" ;;
  inspect*Config.Image*) cat "$T/state/$4" ;;
  inspect*State.Health*) shift 3; for c in "$@"; do cut -d" " -f2 "$T/state/$c"; done ;;
  inspect*StartedAt*) echo "2026-12-09T10:00:00.123456789Z" ;;
  "compose logs "*) cat "$T/logs.${!#}" 2>/dev/null ;;
  "exec eigenstack-traefik "*) cat "$T/access.log" ;;
esac'
    mock curl '
url="${!#}"; host="${url#*://}"; host="${host%/}"
case "$url" in
  https://*)
    code=$(cat "$T/code.$host" 2>/dev/null || echo 200)
    if [ "$code" = 404 ]; then
        echo x >>"$T/n404"; [ "$(wc -l <"$T/n404")" -le "${GONE_FOR:-99}" ] || code=200
    fi
    echo -n "$code" ;;
  http://*)  cat "$T/redirect.$host" 2>/dev/null || echo -n "301 https://$host/" ;;
esac'
    mock openssl '
case "$1" in
  s_client) cat >/dev/null ;;
  x509) cat >/dev/null
    echo x >>"$T/x509"; [ "$(wc -l <"$T/x509")" -gt "${NO_CERT_FOR:-0}" ] || exit 1
    echo "notAfter=$(date -u -d "+${CERT_DAYS_LEFT:-60} days" "+%b %e %H:%M:%S %Y GMT")" ;;
esac'
    mock sleep
}

smoke() { rc=0; bash "$T/repo/scripts/smoke.sh" >"$T/out" 2>&1 || rc=$?; }

case_all_good() {
    setup; smoke
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "no ❌" has_not "$T/out" '❌'
    expect "image of the service itself" has "$T/out" '✅ n8n: n8nio/n8n:3.6.0, healthy, restarts=0'
    expect "both hosts checked" has "$T/out" '✅ traefik.example.test: HTTP 200, cert (59|60)d, http→ 301 https://traefik.example.test/'
    expect "5xx check ok" has "$T/out" '✅ no 5xx since Traefik start \(2026-12-09T10:00:00 UTC, 1 requests\)'
    expect "fail2ban format ok" has "$T/out" '✅ log format still matches'
}

case_image_drift() {
    setup; echo "n8nio/n8n:3.5.3 healthy 0" >"$T/state/n8n"; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "names the drift" has "$T/out" '❌ n8n: n8nio/n8n:3.5.3, .* compose wants n8nio/n8n:3.6.0'
}

case_container_problems() {
    setup; echo "traefik:v3.8.0 healthy 2" >"$T/state/traefik"; rm "$T/state/n8n"; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "restarts flagged" has "$T/out" '❌ traefik: .*restarts=2'
    expect "missing flagged" has "$T/out" '❌ n8n: not running'
}

case_log_errors_warn_only() {
    # Traefik colours the level without spaces inside the escape codes: only matches once ANSI is stripped
    setup; printf 'ok\n2026-12-09T10:00:00Z \033[31mERR\033[0m router failed\n' >"$T/logs.traefik"; smoke
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "warned (ANSI stripped)" has "$T/out" '⚠️  traefik: 1 error line'
    expect "other service clean" has "$T/out" '✅ n8n: no errors'
}

case_https_502() {
    setup; echo 502 >"$T/code.n8n.example.test"; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "flagged" has "$T/out" '❌ n8n.example.test: HTTP 502'
}

case_https_404() {
    setup; echo 404 >"$T/code.n8n.example.test"; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    rm "$T/n404"; export GONE_FOR=2; smoke
    expect "404 only while starting → exit 0" [ "$rc" -eq 0 ]
}

case_cert_expiring() {
    setup; export CERT_DAYS_LEFT=5; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "flagged" has "$T/out" '❌ n8n.example.test: .*\(cert expires soon\)'
}

case_cert_missing() {
    setup; export NO_CERT_FOR=2; smoke
    expect "issued while waiting → exit 0" [ "$rc" -eq 0 ]
    export NO_CERT_FOR=99; smoke
    expect "never issued → exit 1" [ "$rc" -eq 1 ]
    expect "flagged" has "$T/out" '❌ n8n.example.test: no valid certificate'
}

case_no_redirect() {
    local r
    for r in "200 " "301 http://n8n.example.test/" "302 https://n8n.example.test/" "301 https://other.test/"; do
        setup; echo -n "$r" >"$T/redirect.n8n.example.test"; smoke
        expect "'$r' → exit 1" [ "$rc" -eq 1 ]
        expect "'$r' flagged" has "$T/out" '❌ n8n.example.test: .*\(no HTTPS redirect\)'
    done
}

case_5xx_since_start() {
    setup
    local early="${ok_line/200/502}"
    { echo "${early/2026-12-09T11/2026-12-09T09}"   # before Traefik start: ignored
      echo "${ok_line/200/503}"; echo "$ok_line"; } >"$T/access.log"
    smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "counts only after start" has "$T/out" '❌ 1 5xx response\(s\) since Traefik start'
}

case_log_format_changed() {
    setup; echo '{"DownstreamStatus":200,"ClientHost":"192.0.2.1","RequestMethod":"GET","RequestPath":"/","RouterName":"x","StartUTC":"2026-12-09T11:00:00Z"}' >"$T/access.log"; smoke
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "flagged" has "$T/out" '❌ log format changed'
}

run_case "all good → exit 0" case_all_good
run_case "image tag differs from compose → ❌" case_image_drift
run_case "restarts / not running → ❌" case_container_problems
run_case "error lines in logs → ⚠️ only" case_log_errors_warn_only
run_case "HTTPS 502 → ❌" case_https_502
run_case "HTTPS 404 → ❌" case_https_404
run_case "cert expires in 5 days → ❌" case_cert_expiring
run_case "no certificate yet → waits, then ❌" case_cert_missing
run_case "missing / wrong HTTP→HTTPS redirect → ❌" case_no_redirect
run_case "5xx after Traefik start → ❌ (older ones ignored)" case_5xx_since_start
run_case "access log key order changed → ❌" case_log_format_changed
summary
