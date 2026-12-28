#!/usr/bin/env bash
# scripts/release.sh with a mocked docker and smoke.sh.
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

setup() {
    R="$T/repo"
    printf '%s\n' 'APP_HOST=app.example.test' 'APP_VERSION=1' 'OTHER_VERSION=1' >"$R/.env"
    chmod 600 "$R/.env"
    mock docker '
version="${APP_VERSION:-$(sed -n "s/^APP_VERSION=//p" .env)}"
case "$*" in
  "compose config --format json")
    echo "{\"services\": {\"app\": {\"image\": \"app:$version\"}, \"app-worker\": {\"image\": \"app:$version\"}, \"db\": {\"image\": \"postgres:18\"}}}" ;;
  "image inspect "*) [ "${!#}" != app:new ] ;;
  "pull "*) exit "${PULL_RC:-0}" ;;
  "compose up "*)
    echo "Container app" || exit 1
    echo "$version" >>"$T/started"
    [ -z "${KILLED:-}" ] || [ "$version" != 2 ] || kill -TERM "$PPID"
    [[ " ${BAD:-} " != *" $version "* ]] ;;
esac'
    printf '%s\n' 'echo "smoke $* WAIT=$WAIT" >>"$CALLS"' \
        '[[ " ${BAD_PAGE:-} " != *" $(sed -n "s/^APP_VERSION=//p" "$(dirname "$0")/../.env") "* ]]' >"$R/scripts/smoke.sh"
}
release() { rc=0; : >"$T/started"; bash "$R/scripts/release.sh" "$@" >"$T/out" 2>&1 || rc=$?; }
version() { sed -n 's/^APP_VERSION=//p' "$R/.env"; }
started() { xargs <"$T/started"; }

case_ok() {
    setup; release app 2
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "version in .env" [ "$(version)" = 2 ]
    expect "nothing else changed" [ "$(xargs <"$R/.env") $(stat -c %a "$R/.env")" = "APP_HOST=app.example.test APP_VERSION=2 OTHER_VERSION=1 600" ]
    expect "only the services with this image" has "$CALLS" '^docker compose up -d --wait --wait-timeout 180 app app-worker$'
    expect "then checked" has "$CALLS" '^smoke app app-worker WAIT=30$'
    expect "an image that is there is not pulled" has_not "$CALLS" '^docker pull'
    expect "way back" has "$T/out" 'make release NAME=app VERSION=1'
    release app new
    expect "pulled once, before the start" [ "$(grep -c '^docker pull -q app:new$' "$CALLS")" -eq 1 ]
}

case_back() {
    setup; BAD=2 release app 2
    expect "does not start: exit 1" [ "$rc" -eq 1 ]
    expect "old version again" [ "$(version) $(started)" = "1 2 1" ]
    expect "logs shown" has "$CALLS" '^docker compose logs --tail 20 app app-worker$'
    expect "says it" has "$T/out" 'app 2 was not released, 1 runs again'
    BAD_PAGE=2 release app 2
    expect "page fails: exit 1" [ "$rc" -eq 1 ]
    expect "page fails: old version again" [ "$(version) $(started)" = "1 2 1" ]
    KILLED=1 release app 2
    expect "interrupted: exit" [ "$rc" -ne 0 ]
    expect "interrupted: old version again" [ "$(version) $(started)" = "1 2 1" ]
    # the reader is gone, as after a lost connection without a terminal
    : >"$T/started"; { BAD=2 bash "$R/scripts/release.sh" app 2 2>&1 || true; } | head -n 1 >"$T/out"
    expect "nobody reads: old version again" [ "$(version) $(tail -n 1 "$T/started")" = "1 1" ]
    BAD="1 2" release app 2
    expect "both broken: says it" has "$T/out" '1 does not work either'
}

case_refuses() {
    setup
    local args
    for args in "" "app" "App 2" "app 2;id" "app 1" "missing 2" "other 2"; do
        # shellcheck disable=SC2086  # several arguments
        release $args
        expect "'$args': exit" [ "$rc" -ne 0 ]
    done
    expect "no image uses it" has "$T/out" 'no service has \$\{OTHER_VERSION\} in its image'
    PULL_RC=1 release app new
    expect "no such image" has "$T/out" 'cannot get app:new; nothing was changed'
    mkdir "$R/backups"
    rc=0; (flock 7; bash "$R/scripts/release.sh" app 2 >"$T/out" 2>&1) 7>"$R/backups/.lock" || rc=$?
    expect "during a backup" has "$T/out" 'a backup is running'
    expect "nothing started" has_not "$CALLS" 'compose up'
    expect "nothing changed" [ "$(version)" = 1 ]
}

run_case "new version runs → .env, only its services" case_ok
run_case "new version fails → back to the old one" case_back
run_case "wrong input, no image, running backup → nothing changed" case_refuses
summary
