#!/usr/bin/env bash
# scripts/backup.sh: run / test with mocked docker, restic, curl.
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

# compose config: two backed-up volumes, one external, one opted out; traefik owns none
setup() {
    R="$T/repo"
    export R RESTIC_ENV="$T/restic.env"
    printf '%s\n' 'RESTIC_REPOSITORY=s3:example.test/repo' 'RESTIC_PASSWORD=test' \
        'HEALTHCHECKS_URL=https://hc.test/backup' 'HEALTHCHECKS_RESTORE_URL=https://hc.test/restore' >"$RESTIC_ENV"
    cat >"$T/cfg.json" <<'EOF'
{"name": "eigenstack",
 "services": {
  "traefik": {"image": "traefik:v3", "volumes": [{"type": "bind", "source": "/x", "target": "/y"}]},
  "vaultwarden": {"image": "vw:1", "volumes": [{"type": "volume", "source": "vaultwarden-data", "target": "/data"}]},
  "n8n": {"image": "n8n:3", "container_name": "eigenstack-n8n", "ports": ["5678:5678"],
          "labels": {"traefik.enable": "true"}, "networks": {"eigen-web": null}, "restart": "unless-stopped",
          "depends_on": {"vaultwarden": {"condition": "service_started"}},
          "volumes": [{"type": "volume", "source": "n8n-data", "target": "/home/node"},
                      {"type": "volume", "source": "cache", "target": "/cache"},
                      {"type": "bind", "source": "/etc/localtime", "target": "/etc/localtime"}]}},
 "volumes": {"n8n-data": {}, "vaultwarden-data": {"name": "vw-custom"},
             "ext": {"external": true}, "cache": {"labels": {"eigenstack.backup": "false"}}}}
EOF
    mock docker '
args=" $* "
arg_after() { local prev="" a; for a in "${@:2}"; do [ "$prev" = "$1" ] && echo "$a"; prev="$a"; done; }
case "$args" in
  *" config --format json "*) cat "$T/cfg.json" ;;
  *" run --rm "*" tar cf "*)
    [ "${DOCKER_RUN_RC:-0}" = 0 ] || exit "$DOCKER_RUN_RC"
    dir=$(arg_after -v "$@" | grep ":/backups$"); dir=${dir%:/backups}
    name=$(printf "%s\n" "$@" | grep "^/backups/"); name=${name#/backups/}
    mkdir -p "$T/vol" && echo data >"$T/vol/f" && tar cf "$dir/$name" -C "$T/vol" . ;;
  *" ps -a "*) printf "%s\n" eigenrt-20260101000000 eigenrt-20260101000000 eigenstack ;;
  *" up --no-start "*) cp "$(arg_after -f "$@")" "$T/test-compose.json" ;;
  *" ps --status running "*) seq "${RUNNING:-2}" ;;
esac'
    mock restic '
case "$1" in
  backup) exit "${RESTIC_BACKUP_RC:-0}" ;;
  restore)
    snap="$4$R"; mkdir -p "$snap/backups" "$T/v"; echo "N8N_ENCRYPTION_KEY=test" >"$snap/.env"
    for k in n8n-data vaultwarden-data; do
      for ts in 20261201-030000 20261208-030000; do
        rm -rf "$T/v/$k"; mkdir -p "$T/v/$k"
        python3 -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(\"create table t(x)\"); c.commit()" "$T/v/$k/db.sqlite"
        # the older archive is always corrupt: the test must pick the newest one
        if [ "$ts" = 20261201-030000 ] || [ "$k" = "${CORRUPT:-}" ]; then
          printf "SQLite format 3\000garbage" >"$T/v/$k/db.sqlite"
        fi
        tar cf "$snap/backups/$k-$ts.tar" -C "$T/v/$k" .
      done
    done ;;
esac'
    mock curl
}

case_run_ok() {
    setup
    mkdir -p "$R/backups"
    touch -d '10 days ago' "$R/backups/n8n-data-20261101-030000.tar" "$R/backups/backup.log"
    local rc=0; bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "owners stopped" has "$CALLS" '^docker compose stop n8n vaultwarden$'
    expect "traefik never stopped" has_not "$CALLS" 'compose (stop|start).*traefik'
    expect "stop before archive" before "$CALLS" 'compose stop' 'docker run'
    expect "archive before start" before "$CALLS" 'docker run' 'compose start'
    expect "start before upload" before "$CALLS" 'compose start' '^restic backup'
    expect "default volume name" has "$CALLS" 'docker run .* -v eigenstack_n8n-data:/data:ro'
    expect "custom volume name" has "$CALLS" 'docker run .* -v vw-custom:/data:ro'
    expect "external + opted-out skipped" has_not "$CALLS" 'docker run .*(ext|cache):/data'
    expect "archives written" test -s "$(echo "$R"/backups/vaultwarden-data-*-*.tar)"
    expect "restic gets backups + .env" has "$CALLS" "^restic backup $R/backups $R/.env$"
    expect "retention applied" has "$CALLS" '^restic forget .*--prune'
    expect "old archive pruned" test ! -e "$R/backups/n8n-data-20261101-030000.tar"
    expect "non-archive kept" test -e "$R/backups/backup.log"
    expect "success ping" has "$CALLS" '^curl .* https://hc.test/backup$'
    expect "no fail ping" has_not "$CALLS" '/fail'
}

case_run_archive_fails() {
    setup
    local rc=0; DOCKER_RUN_RC=1 bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "services started again" before "$CALLS" 'compose stop n8n vaultwarden' 'compose start n8n vaultwarden'
    expect "no upload" has_not "$CALLS" '^restic backup'
    expect "fail ping" has "$CALLS" '^curl .* https://hc.test/backup/fail$'
}

case_run_restic_fails() {
    setup
    local rc=0; RESTIC_BACKUP_RC=1 bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "services started" has "$CALLS" 'compose start n8n vaultwarden'
    expect "fail ping" has "$CALLS" '^curl .* https://hc.test/backup/fail$'
    expect "no success ping" has_not "$CALLS" 'https://hc.test/backup$'
}

case_run_no_env() {
    setup
    local rc=0; RESTIC_ENV="$T/missing" bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "nothing stopped or uploaded" [ ! -s "$CALLS" ]
}

case_offsite_ok() {
    setup
    local rc=0; bash "$R/scripts/backup.sh" offsite >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "upload then retention" before "$CALLS" '^restic backup' '^restic forget'
    expect "nothing stopped" has_not "$CALLS" '^docker'
    expect "success ping" has "$CALLS" '^curl .* https://hc.test/backup$'
}

case_offsite_fails() {
    setup
    local rc=0; RESTIC_BACKUP_RC=1 bash "$R/scripts/backup.sh" offsite >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "no prune after a failed upload" has_not "$CALLS" '^restic forget'
    expect "fail ping" has "$CALLS" '^curl .* https://hc.test/backup/fail$'
    expect "no success ping" has_not "$CALLS" 'https://hc.test/backup$'
}

case_restore_test_ok() {
    setup
    mkdir -p "$R/restore-test/run-old"
    local rc=0; TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "leftover project removed once" [ "$(grep -c 'compose -p eigenrt-20260101000000 down -v' "$CALLS")" -eq 1 ]
    expect "live project untouched" has_not "$CALLS" 'compose -p eigenstack '
    expect "restored .env used" has "$CALLS" "compose --env-file $R/restore-test/run-[^/]+/snap$R/.env config"
    expect "test config isolated" python3 -I - "$T/test-compose.json" <<'EOF'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["name"].startswith("eigenrt-"), c["name"]
assert sorted(c["services"]) == ["n8n", "vaultwarden"], c["services"]
assert c["networks"] == {"rt": {"internal": True}}
assert sorted(c["volumes"]) == ["n8n-data", "vaultwarden-data"]
for s in c["services"].values():
    for k in ("container_name", "ports", "labels", "depends_on"):
        assert k not in s, k
    assert s["networks"] == {"rt": None} and s["restart"] == "no"
    assert all(m["type"] == "volume" for m in s["volumes"])
assert [m["source"] for m in c["services"]["n8n"]["volumes"]] == ["n8n-data"]
EOF
    expect "newest archives restored" has "$CALLS" 'tar xf /in/n8n-data-20261208-030000.tar'
    expect "torn down" has "$CALLS" 'compose -p eigenrt-[0-9]+ -f .* down -v'
    expect "work dirs removed" [ -z "$(ls -A "$R/restore-test")" ]
    expect "success ping" has "$CALLS" '^curl .* https://hc.test/restore$'
}

case_restore_test_corrupt() {
    setup
    local rc=0; CORRUPT=n8n-data TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "reports the volume" has "$T/out" "SQLite integrity check failed for 'n8n-data'"
    expect "never started" has_not "$CALLS" ' up -d '
    expect "torn down" has "$CALLS" 'compose -p eigenrt-[0-9]+ -f .* down -v'
    expect "work dirs removed" [ -z "$(ls -A "$R/restore-test")" ]
    expect "fail ping" has "$CALLS" '^curl .* https://hc.test/restore/fail$'
}

case_restore_test_crashloop() {
    setup
    local rc=0; RUNNING=1 TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "reports it" has "$T/out" 'only 1 of 2 test containers are running'
    expect "fail ping" has "$CALLS" 'https://hc.test/restore/fail$'
}

case_bad_arg() {
    setup
    local rc=0; bash "$R/scripts/backup.sh" nope >"$T/out" 2>&1 || rc=$?
    expect "exit 2" [ "$rc" -eq 2 ]
    expect "no calls" [ ! -s "$CALLS" ]
}

run_case "run: stop → archive → start → upload → ping" case_run_ok
run_case "run: archive fails → services restarted, /fail" case_run_archive_fails
run_case "run: restic fails → /fail, no success ping" case_run_restic_fails
run_case "run: no restic.env → nothing stopped" case_run_no_env
run_case "offsite: upload → retention → ping" case_offsite_ok
run_case "offsite: restic fails → /fail, no prune" case_offsite_fails
run_case "test: isolated copies, newest archives, cleanup" case_restore_test_ok
run_case "test: corrupt SQLite → /fail, cleanup" case_restore_test_corrupt
run_case "test: container not running → /fail" case_restore_test_crashloop
run_case "unknown command → exit 2" case_bad_arg
summary
