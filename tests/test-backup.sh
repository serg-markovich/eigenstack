#!/usr/bin/env bash
# scripts/backup.sh: run / test / recover with mocked docker, restic, curl.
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
  # PostgreSQL tools in a container; only "db" is a server
  *" exec -T db "*pg_isready*) exit "${PG_DOWN:-0}" ;;
  *" exec -T "*pg_isready*) exit 1 ;;
  *" exec "*pg_basebackup*) [ -z "${PG_NO_COPY:-}" ] || exit 1; cat "$T/base.tar" ;;
  *" exec "*--globals-only*) echo "CREATE ROLE app;" ;;
  *" exec "*datname*) printf "%s\n" "5 postgres" "16384 my app" ;;
  *" exec "*"pg_dump -Fc"*) [ "${!#}" != "${PG_BAD:-}" ] || exit 1; echo "dump of ${!#}" ;;
  *" exec "*"pg_dumpall >"*) exit "${PG_DAMAGED:-0}" ;;
  *" exec "*"psql -Xq"*) cat >/dev/null; echo "ERROR:  role \"app\" already exists" ;;
  *" exec "*pg_restore*) cat >>"$T/loaded"; exit "${PG_LOAD_RC:-0}" ;;
  *" --entrypoint pg_restore "*) cat >/dev/null; exit "${PG_DUMP_RC:-0}" ;;
  *" config --quiet "*) exit "${CONFIG_RC:-0}" ;;
  *" config --format json "*) cat "$T/cfg.json" ;;
  *" run --rm "*" tar cf "*)
    [ "${DOCKER_RUN_RC:-0}" = 0 ] || exit "$DOCKER_RUN_RC"
    dir=$(arg_after -v "$@" | grep ":/backups$"); dir=${dir%:/backups}
    name=$(printf "%s\n" "$@" | grep "^/backups/"); name=${name#/backups/}
    mkdir -p "$T/vol" && echo data >"$T/vol/f" && tar cf "$dir/$name" -C "$T/vol" . ;;
  *" ps -q "*)
    # recover: "docker compose ps -q" (stack) and "docker ps -q --filter volume=…"; UP_AFTER_DOWNLOAD: started meanwhile
    case "$args" in *" compose "*) up="${STACK_UP:-}" ;; *) up="${VOL_USED:-}" ;; esac
    [ -n "${UP_AFTER_DOWNLOAD:-}" ] && grep -q "^restic restore" "$CALLS" && up=1
    [ -z "$up" ] || echo 0123abcd ;;
  *" volume inspect "*) echo "$T/live/${!#}" ;;
  *" volume ls "*) printf "%s\n" ${VOLS_EXIST:-other} ;;
  *" ls -A /data "*)
    # FULL_AFTER_VERIFY / FULL_AFTER_FILL: VOL_FULL gets its data only after that point
    [ -n "${FULL_AFTER_VERIFY:-}" ] && [ ! -e "$T/verified" ] && exit 0
    [ -n "${FULL_AFTER_FILL:-}" ] && ! grep -q " tar xf " "$CALLS" && exit 0
    if [[ "$args" == *" ${VOL_FULL:-none}:/data:ro "* ]]; then echo db.sqlite; fi ;;
  *" sh -euc "*) [ "${DB_FILL_RC:-0}" = 0 ] || exit 1; ls "$(arg_after -v "$@" | grep ":/in:ro$" | sed "s/:.*//")" >>"$T/overlaid" ;;
  *" -v ${FILL_FAILS:-none}:/data "*" tar xf "*) exit 1 ;;
  *" -v ${ENV_DURING_FILL:-none}:/data "*" tar xf "*) echo owner >"$R/.env" ;;
  *" -v ${FILL_KILLED:-none}:/data "*" tar xf "*) kill -TERM "$PPID" ;;
  *" ps -a "*) printf "%s\n" eigenrt-20260101000000 eigenrt-20260101000000 eigenstack ;;
  *" up --no-start "*) cp "$(arg_after -f "$@")" "$T/test-compose.json" ;;
  *" ps --status running "*) seq "${RUNNING:-2}" ;;
esac'
    mock restic '
[ "$1" = -o ] && shift 2   # RESTIC_OPTION must arrive as one word
case "$1" in
  snapshots)
    root="${SNAP_ROOT:-$R}"
    [ -z "${NO_SNAP:-}" ] || { echo "[]"; exit 0; }
    full=$(printf "{\"id\":\"%s\",\"time\":\"2026-12-08T03:00:00Z\",\"hostname\":\"%s\",\"paths\":[\"%s/.env\",\"%s/${SNAP_DIR:-backups}\"]}" \
      "feedc0de$(printf "0%.0s" {1..56})" "${SNAP_HOST:-old-vps}" "$root" "$root")
    db=$(printf "{\"id\":\"%s\",\"time\":\"%s\",\"hostname\":\"%s\",\"paths\":[\"%s/backups/db\"]}" \
      "dbdbdbdb$(printf "0%.0s" {1..56})" "${DB_TIME:-}" "${DB_HOST:-old-vps}" "$root")
    case "$3" in
      dbdbdbdb) echo "[$db]" ;;
      "") echo "[$full${DB_TIME:+,$db}]" ;;
      *) echo "[$full]" ;;
    esac ;;
  backup) exit "${RESTIC_BACKUP_RC:-0}" ;;
  restore)
    [ "${RESTIC_RESTORE_RC:-0}" = 0 ] || exit "$RESTIC_RESTORE_RC"
    target="${!#}"
    if [[ "$2" = dbdbdbdb* ]]; then
      d="$target${SNAP_ROOT:-$R}/backups/db/n8n-data"; mkdir -p "$d"
      python3 -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(\"create table t(x)\"); c.commit()" "$d/db.sqlite"
      [ -z "${DB_CORRUPT:-}" ] || printf "SQLite format 3\000garbage" >"$d/db.sqlite"
      [ -z "${DB_LINK:-}" ] || ln -s /etc/passwd "$d/link"
      if [ -n "${DB_PG:-}" ]; then
        d="${d%/*}/pg-data.pg"; mkdir "$d"; echo "$DB_PG" >"$d/service"; echo "CREATE ROLE app;" >"$d/globals.sql"
        echo one >"$d/5-postgres.dump"; echo two >"$d/16384-my_app.dump"
      fi
      exit 0
    fi
    snap="$target${SNAP_ROOT:-$R}"; mkdir -p "$snap/backups" "$T/v"; echo "N8N_ENCRYPTION_KEY=test" >"$snap/.env"
    if [ -n "${OWN_FILES:-}" ]; then
      mkdir "$snap/backups/compose"
      for f in $OWN_FILES; do echo "from the backup" >"$snap/backups/compose/$f"; done
      [ -z "${OWN_LINK:-}" ] || ln -s /etc/passwd "$snap/backups/compose/compose.link.yml"
    fi
    for k in n8n-data vaultwarden-data ${WITH_PG:+pg-data}; do
      for ts in 20261201-030000 20261208-030000; do
        rm -rf "$T/v/$k"; mkdir -p "$T/v/$k"
        python3 -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(\"create table t(x)\"); c.commit()" "$T/v/$k/db.sqlite"
        # the older archive is always corrupt: the test must pick the newest one
        if [ "$ts" = 20261201-030000 ] || [ "$k" = "${CORRUPT:-}" ]; then
          printf "SQLite format 3\000garbage" >"$T/v/$k/db.sqlite"
        fi
        if [ "$k" = pg-data ]; then rm "$T/v/$k/db.sqlite"; mkdir -p "$T/v/$k/18/global"; echo x >"$T/v/$k/18/global/pg_control"; fi
        if [ -n "${FIFO:-}" ]; then mkfifo "$T/v/$k/pipe"; fi
        tar cf "$snap/backups/$k-$ts.tar" -C "$T/v/$k" .
        if [ "$k" = "${CORRUPT_TAR:-}" ]; then truncate -s "${TAR_SIZE:-700}" "$snap/backups/$k-$ts.tar"; fi
      done
    done
    if [ -n "${NO_ARCHIVE:-}" ]; then rm "$snap/backups/$NO_ARCHIVE"-*.tar; fi
    if [ -n "${EXTRA_ARCHIVE:-}" ]; then touch "$snap/backups/$EXTRA_ARCHIVE-20261208-030000.tar"; fi
    if [ -n "${NO_SNAP_ENV:-}" ]; then rm "$snap/.env"; fi
    if [ -n "${LINK_ENV_DIR:-}" ]; then mv "$snap" "$T/outside"; ln -s "$T/outside" "$snap"; fi
    if [ -n "${LINK_BACKUPS:-}" ]; then mv "$snap/backups" "$T/outside"; ln -s "$T/outside" "$snap/backups"; fi
    if [ -n "${LINK_ARCHIVE:-}" ]; then
      f="$snap/backups/$LINK_ARCHIVE-20261208-030000.tar"; mv "$f" "$T/a.tar"
      # target path over 1024 bytes: the size of the link itself must not pass as an archive
      ln -s "$(printf "/%.0s" {1..1100})$T/a.tar" "$f"
    fi
    if [ -n "${COMPOSE_LINE:-}" ]; then echo "$COMPOSE_LINE" >>"$snap/.env"; fi ;;
esac'
    mock curl
}

# a product next to the two services: db is a PostgreSQL server; "backup" mounts its volume too, but is none, and it needs a
# one-time job, which needs redis; nothing needs "other"
with_postgres() {
    export WITH_PG=1 PG_TRIES=1
    python3 - "$T/cfg.json" <<'EOF'
import json, sys
c = json.load(open(sys.argv[1]))
pg = [{"type": "volume", "source": "pg-data", "target": "/var/lib/postgresql"}]
c["services"]["db"] = {"image": "postgres:18", "volumes": pg}
c["services"]["backup"] = {"image": "tool:1", "volumes": pg, "profiles": ["x"], "depends_on": {
    "job": {"condition": "service_completed_successfully"}, "db": {"condition": "service_healthy"}}}
c["services"]["job"] = {"image": "tool:1", "container_name": "job", "depends_on": {"redis": {"condition": "service_started"}}}
c["services"]["redis"] = {"image": "redis:8", "ports": ["6379:6379"]}
c["services"]["other"] = {"image": "other:1"}
c["volumes"]["pg-data"] = {}
json.dump(c, open(sys.argv[1], "w"))
EOF
}

case_run_compose_files() {
    setup
    echo mine >"$R/compose.app.yml"; echo base >"$R/docker-compose.yml"; echo no >"$R/notes.yml"
    mkdir -p "$R/backups/compose"; touch "$R/backups/compose/compose.gone.yml"
    echo "COMPOSE_FILE='docker-compose.yml:./compose.app.yml:/srv/other.yml'" >"$R/.env"
    local rc=0; bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "exactly the compose files" [ "$(cd "$R/backups/compose" && echo *)" = "compose.app.yml docker-compose.yml" ]
    expect "content" [ "$(cat "$R/backups/compose/compose.app.yml")" = mine ]
    expect "a file from elsewhere is reported" has "$T/out" 'WARN: compose file is not in the backup.*: /srv/other.yml$'
    expect "only that one" [ "$(grep -c 'not in the backup' "$T/out")" -eq 1 ]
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
    expect "restic gets backups + .env, not the hourly copies" has "$CALLS" "^restic backup --exclude $R/backups/db $R/backups $R/.env$"
    expect "retention applied" has "$CALLS" '^restic forget .*--prune'
    expect "old archive pruned" test ! -e "$R/backups/n8n-data-20261101-030000.tar"
    expect "non-archive kept" test -e "$R/backups/backup.log"
    expect "success ping" has "$CALLS" '^curl .* https://hc.test/backup$'
    expect "no fail ping" has_not "$CALLS" '/fail'
}

# the volume of a running server: its data directory in 18/docker, and a file next to it
live_postgres() {
    with_postgres
    local vol="$T/live/eigenstack_pg-data"
    mkdir -p "$vol/18/docker/global" "$T/base/global"
    echo half-written >"$vol/18/docker/global/pg_control"; echo note >"$vol/note"
    echo consistent >"$T/base/global/pg_control"; echo label >"$T/base/backup_label"
    tar cf "$T/base.tar" --owner=postgres:70 --group=postgres:70 -C "$T/base" backup_label global
}

case_run_postgres() {
    setup; live_postgres
    local rc=0 f; bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "server not stopped, the others are" has "$CALLS" '^docker compose stop n8n vaultwarden$'
    expect "copied before the others stop" before "$CALLS" 'pg_basebackup' 'compose stop'
    f="$(echo "$R"/backups/pg-data-*.tar)"
    expect "content of the server, not of the disk" [ "$(tar xOf "$f" ./18/docker/global/pg_control)" = consistent ]
    expect "each file once" [ "$(tar tf "$f" | sort | tr '\n' ' ')" = "./ ./18/ ./18/docker/ ./18/docker/backup_label ./18/docker/global/ ./18/docker/global/pg_control ./note " ]
    expect "owner as a number" [ "$(tar tvf "$f" ./18/docker/backup_label | cut -d' ' -f2)" = 70/70 ]
}

case_run_postgres_stopped() {
    setup; live_postgres
    local rc=0; PG_NO_COPY=1 bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "says so" has "$T/out" 'WARN: not possible while it runs'
    expect "stopped with the others" has "$CALLS" '^docker compose stop n8n backup db vaultwarden$'
    expect "archived from the disk" has "$CALLS" 'docker run .* -v eigenstack_pg-data:/data:ro'
    expect "started again" has "$CALLS" '^docker compose start n8n backup db vaultwarden$'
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
    expect "stale locks removed before retention" before "$CALLS" '^restic unlock' '^restic forget'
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

case_append_only() {
    setup; echo RESTIC_APPEND_ONLY=1 >>"$RESTIC_ENV"
    local rc=0; bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "uploaded" has "$CALLS" '^restic backup'
    expect "never deletes" has_not "$CALLS" '^restic (forget|prune|unlock)'
    expect "success ping" has "$CALLS" '^curl .* https://hc.test/backup$'
}

# live volumes: n8n-data with a WAL database whose last row is only in the -wal file, vaultwarden-data with a plain one
live_volumes() {
    mkdir -p "$T/live/eigenstack_n8n-data/sub dir" "$T/live/vw-custom"
    echo text >"$T/live/vw-custom/config.json"
    ln -s /etc/passwd "$T/live/vw-custom/link"
    python3 - "$T/live/eigenstack_n8n-data/sub dir/db.sqlite" "$T/live/vw-custom/db.sqlite3" <<'EOF'
import os, sqlite3, sys
for p in sys.argv[1:]:
    c = sqlite3.connect(p)
    if "sub dir" in p:
        c.execute("pragma journal_mode=wal")
    c.execute("create table t(x)"); c.execute("insert into t values (42)"); c.commit()
os._exit(0)   # like a running service: no checkpoint, the -wal file stays
EOF
}

case_db_ok() {
    setup; live_volumes
    echo HEALTHCHECKS_DB_URL=https://hc.test/db >>"$RESTIC_ENV"
    mkdir -p "$R/backups/db/gone"
    expect "fixture: data is in the WAL" test -s "$T/live/eigenstack_n8n-data/sub dir/db.sqlite-wal"
    local rc=0; bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "both databases" has "$T/out" 'database copy OK \(2\)'
    expect "nothing stopped" has_not "$CALLS" 'compose (stop|start)'
    expect "row from the WAL is in the copy" [ "$(python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("select x from t").fetchone()[0])' "$R/backups/db/n8n-data/sub dir/db.sqlite")" = 42 ]
    expect "only databases, old copies gone" [ "$(cd "$R/backups/db" && find . -type f | sort | tr '\n' ,)" = "./n8n-data/sub dir/db.sqlite,./vaultwarden-data/db.sqlite3," ]
    expect "not readable for others" [ "$(stat -c %a "$R/backups/db")" = 700 ]
    expect "uploaded with a tag" has "$CALLS" "^restic backup --quiet --tag db $R/backups/db$"
    expect "own ping" has "$CALLS" '^curl .* https://hc.test/db$'
    expect "daily check not touched" has_not "$CALLS" 'hc.test/backup'
}

case_db_fails() {
    setup; live_volumes
    echo HEALTHCHECKS_DB_URL=https://hc.test/db >>"$RESTIC_ENV"
    printf 'SQLite format 3\000garbage' >"$T/live/vw-custom/db.sqlite3"
    local rc=0; bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "names the volume" has "$T/out" 'cannot copy the databases of volume vw-custom'
    expect "no upload" has_not "$CALLS" '^restic backup'
    expect "fail ping" has "$CALLS" 'https://hc.test/db/fail$'
    expect "work dir removed" [ -z "$(find "$R/backups" -name '.db-*')" ]
}

case_db_postgres() {
    setup; live_volumes; with_postgres
    mkdir -p "$T/live/eigenstack_pg-data/18/docker/global"; touch "$T/live/eigenstack_pg-data/18/docker/global/pg_control"
    local rc=0; bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "two SQLite, two PostgreSQL" has "$T/out" 'database copy OK \(4\)'
    expect "files" [ "$(cd "$R/backups/db/pg-data.pg" && echo *)" = "16384-my_app.dump 5-postgres.dump globals.sql service" ]
    expect "each database by its real name" [ "$(cat "$R/backups/db/pg-data.pg/16384-my_app.dump")" = "dump of my app" ]
    expect "knows which service is the server" [ "$(cat "$R/backups/db/pg-data.pg/service")" = db ]
    expect "nothing stopped" has_not "$CALLS" 'compose (stop|start)'
    : >"$CALLS"; rc=0; PG_BAD="my app" bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "unreadable table: exit" [ "$rc" -ne 0 ]
    expect "unreadable table: named" has "$T/out" 'cannot copy the PostgreSQL databases of volume eigenstack_pg-data'
    expect "unreadable table: no upload" has_not "$CALLS" '^restic backup'
    rc=0; PG_DOWN=1 bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "server down: exit" [ "$rc" -ne 0 ]
    expect "server down: says so" has "$T/out" 'no running PostgreSQL in: backup,db'
}

case_db_hangs() {
    setup; live_volumes
    echo HEALTHCHECKS_DB_URL=https://hc.test/db >>"$RESTIC_ENV"
    expect "fixture: limit" has "$R/scripts/backup.sh" 'RESTIC_LIMIT=25m'
    sed -i 's/RESTIC_LIMIT=25m/RESTIC_LIMIT=1s/' "$R/scripts/backup.sh"
    # like a helper process of restic (ssh, rclone) that outlives it
    mock restic 'sleep 20 >/dev/null 2>&1 & exec sleep 20'
    local rc=0; timeout 10 bash "$R/scripts/backup.sh" db >"$T/out" 2>&1 || rc=$?
    expect "stopped by its own limit" [ "$rc" -eq 124 ]
    expect "says why" has "$T/out" 'ERROR: restic backup stopped, not finished after 1s'
    expect "logged as failed" has "$T/out" 'database copy FAILED'
    expect "fail ping" has "$CALLS" 'https://hc.test/db/fail$'
    expect "lock is free for the next run" flock -n "$R/backups/.lock" true
}

case_run_waits() {
    setup; mkdir -p "$R/backups"
    local rc=0 holder
    flock "$R/backups/.lock" sleep 2 & holder=$!
    until ! flock -n "$R/backups/.lock" true; do sleep 0.1; done
    bash "$R/scripts/backup.sh" >"$T/out" 2>&1 || rc=$?
    wait "$holder"
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "says that it waits" has "$T/out" 'another backup is running, waiting'
    expect "then backs up" has "$T/out" 'backup OK'
    sed -i 's/^LOCK_WAIT=1800/LOCK_WAIT=1/' "$R/scripts/backup.sh"; : >"$CALLS"
    (flock 7; bash "$R/scripts/backup.sh" >"$T/out" 2>&1) 7>"$R/backups/.lock" || rc=$?
    expect "still locked: fails" [ "$rc" -ne 0 ]
    expect "still locked: says so" has "$T/out" 'ERROR: another backup/test is still running'
    expect "still locked: nothing stopped" has_not "$CALLS" 'compose stop'
}

case_db_locked() {
    setup; live_volumes; mkdir -p "$R/backups"
    local rc=0
    (flock 7; bash "$R/scripts/backup.sh" db >"$T/out" 2>&1) 7>"$R/backups/.lock" || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "skipped" has "$T/out" 'database copy skipped'
    expect "no upload" has_not "$CALLS" '^restic'
}

case_recover_db() {
    setup
    DB_TIME=2026-12-08T09:30:00Z recover
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "newer copy used" has "$T/out" 'database copy dbdbdbdb of 2026-12-08T09:30:00Z'
    expect "after the archive" before "$CALLS" 'eigenstack_n8n-data:/data .*tar xf' 'eigenstack_n8n-data:/data .*sh -euc'
    expect "only volumes that have one" has_not "$CALLS" 'vw-custom:/data .*sh -euc'
    rm "$R/.env" "$T/overlaid"
    DB_TIME=2026-12-08T03:30:00+01:00 recover
    expect "older copy (other time zone) ignored" [ ! -e "$T/overlaid" ]
    expect "still recovers" [ "$rc" -eq 0 ]
    rm "$R/.env"
    DB_TIME=2026-12-08T09:30:00Z recover feedc0de
    expect "hand-picked snapshot: no automatic copy" [ ! -e "$T/overlaid" ]
    rm "$R/.env"
    DB_TIME=2026-12-08T09:30:00Z DB_SNAPSHOT=dbdbdbdb recover feedc0de
    expect "both hand-picked" [ -e "$T/overlaid" ]
    rm "$R/.env" "$T/overlaid"
    DB_TIME=2026-12-08T09:30:00Z DB_HOST=other recover
    expect "copy of another server ignored" [ ! -e "$T/overlaid" ]
    rm "$R/.env"
}

case_recover_db_bad() {
    setup; export DB_TIME=2026-12-08T09:30:00Z
    DB_CORRUPT=1 recover
    expect "corrupt" has "$T/out" 'integrity check failed for the database copy'
    nothing_changed
    DB_LINK=1 recover
    expect "symlink" has "$T/out" 'something else than files'
    nothing_changed
    DB_FILL_RC=1 recover
    expect "fails while copying: exit" [ "$rc" -ne 0 ]
    expect "no .env" test ! -e "$R/.env"
    expect "says what to clean up" has "$T/out" 'docker volume rm eigenstack_n8n-data$'
}

case_restore_test_ok() {
    setup
    mkdir -p "$R/restore-test/run-old"
    local rc=0; TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "leftover project removed once" [ "$(grep -c 'compose -p eigenrt-20260101000000 down -v' "$CALLS")" -eq 1 ]
    expect "live project untouched" has_not "$CALLS" 'compose -p eigenstack '
    expect "restored .env used" has "$CALLS" "compose --env-file $R/restore-test/run-[^/]+/snap$R/.env config"
    expect "choice of services never from the live .env" has_not "$CALLS" '^docker compose config'
    expect "test config isolated" python3 -I - "$T/test-compose.json" <<'EOF'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["name"].startswith("eigenrt-"), c["name"]
assert sorted(c["services"]) == ["n8n", "vaultwarden"], c["services"]
assert c["networks"] == {"rt": {"internal": True}}
assert sorted(c["volumes"]) == ["n8n-data", "vaultwarden-data"]
for s in c["services"].values():
    for k in ("container_name", "ports", "labels"):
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

case_restore_test_postgres() {
    setup; with_postgres
    local rc=0; RUNNING=5 OWN_FILES=compose.app.yml TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "with what they depend on, without the rest" python3 -I - "$T/test-compose.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))["services"]
assert sorted(s) == ["backup", "db", "job", "n8n", "redis", "vaultwarden"], sorted(s)
assert s["backup"]["depends_on"]["db"] == {"condition": "service_healthy"}
assert "ports" not in s["redis"] and "container_name" not in s["job"] and "profiles" not in s["backup"]
EOF
    expect "tables were read" has "$CALLS" 'pg_dumpall >/dev/null'
    expect "the report can see it" has "$T/out" 'restore test OK .*databases checked: 3$'
    rc=0; PG_DAMAGED=1 RUNNING=5 TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "damaged table: exit" [ "$rc" -ne 0 ]
    expect "damaged table: named" has "$T/out" "PostgreSQL in 'db' has data that cannot be read"
    expect "damaged table: fail ping" has "$CALLS" 'https://hc.test/restore/fail$'
    rc=0; CONFIG_RC=1 OWN_FILES=compose.app.yml bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "incomplete compose files: exit" [ "$rc" -ne 0 ]
    expect "incomplete compose files: says so" has "$T/out" 'compose files in the snapshot are not complete'
}

case_restore_test_crashloop() {
    setup
    local rc=0; RUNNING=1 TEST_SETTLE=0 bash "$R/scripts/backup.sh" test >"$T/out" 2>&1 || rc=$?
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "reports it" has "$T/out" 'only 1 of 2 test containers are running'
    expect "fail ping" has "$CALLS" 'https://hc.test/restore/fail$'
}

# recover <args...>: fresh install, output in $T/out, exit code in $rc
recover() { rc=0; bash "$R/scripts/backup.sh" recover "$@" >"$T/out" 2>&1 || rc=$?; }
SNAP_ID='feedc0de0{56}'
# nothing_changed: refused or failed before the first write
nothing_changed() {
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "no volume created or written" has_not "$CALLS" 'volume (create|rm)|tar xf'
    expect "staging removed" [ -z "$(ls -A "$R/restore-test" 2>/dev/null)" ]
    expect "says so" has "$T/out" 'changed neither .env nor any volume'
}

case_recover_ok() {
    setup
    SNAP_ROOT=/srv/old/place EXTRA_ARCHIVE=gone recover
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "shows ID, time, host, old path" has "$T/out" 'snapshot feedc0de of 2026-12-08T03:00:00Z, host old-vps, path /srv/old/place$'
    expect "warns about latest" has "$T/out" "WARN: using 'latest'"
    expect "resolves latest once" has "$CALLS" "^restic snapshots --json$"
    expect "then uses the ID" has "$CALLS" "^restic restore $SNAP_ID --target "
    expect "volume names from the restored .env" has "$CALLS" 'compose --env-file .*/snap/srv/old/place/.env config'
    expect "default volume, Compose labels" has "$CALLS" \
        'volume create --label com.docker.compose.project=eigenstack --label com.docker.compose.volume=n8n-data eigenstack_n8n-data$'
    expect "newest archive" has "$CALLS" 'run --rm -v eigenstack_n8n-data:/data .* tar xf /in/n8n-data-20261208-030000.tar'
    expect "custom volume name" has "$CALLS" 'run --rm -v vw-custom:/data .* tar xf /in/vaultwarden-data-20261208-030000.tar'
    expect "external + opted-out skipped" has_not "$CALLS" '(ext|cache)(:/data|$)'
    expect "unknown archive reported" has "$T/out" 'WARN: not restored.*gone-20261208'
    expect ".env content" [ "$(cat "$R/.env")" = "N8N_ENCRYPTION_KEY=test" ]
    expect ".env mode 600" [ "$(stat -c %a "$R/.env")" = 600 ]
    expect "nothing started, stopped or removed" has_not "$CALLS" 'compose .*(up|start|stop|down)|volume rm|^restic forget'
    expect "no pings" has_not "$CALLS" '^curl'
    expect "staging removed" [ -z "$(ls -A "$R/restore-test")" ]
    recover
    expect "second run refuses" [ "$rc" -eq 1 ]
    expect "because of .env" has "$T/out" 'refusing: .*/.env exists'
}

case_recover_compose_files() {
    setup
    echo here >"$R/docker-compose.yml"
    OWN_FILES="compose.app.yml docker-compose.yml" recover
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "missing file is back" [ "$(cat "$R/compose.app.yml")" = "from the backup" ]
    expect "and named" has "$T/out" 'own compose file from the backup: compose.app.yml'
    expect "existing file kept" [ "$(cat "$R/docker-compose.yml")" = here ]
    expect "difference reported" has "$T/out" 'WARN: docker-compose.yml differs'
    rm "$R/.env" "$R/compose.app.yml"; : >"$CALLS"
    OWN_FILES=compose.app.yml CORRUPT=n8n-data recover
    nothing_changed
    expect "removed again after a failure" test ! -e "$R/compose.app.yml"
    OWN_FILES=compose.app.yml OWN_LINK=1 recover
    expect "link refused" has "$T/out" 'unsafe compose file in the snapshot: compose.link.yml'
    nothing_changed
    OWN_FILES=evil.sh recover
    expect "other file refused" has "$T/out" 'unsafe compose file in the snapshot: evil.sh'
    nothing_changed
    expect "not written" test ! -e "$R/evil.sh"
}

case_recover_postgres() {
    setup; with_postgres; export DB_TIME=2026-12-08T09:30:00Z
    DB_PG=db recover
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "both dumps loaded" [ "$(sort "$T/loaded" | xargs)" = "one two" ]
    expect "dumps read before the first write" before "$CALLS" 'entrypoint pg_restore postgres:18' 'volume create'
    expect "after the archive" before "$CALLS" 'eigenstack_pg-data:/data .*tar xf' 'eigenstack-recover .* up -d'
    expect "server removed again" has "$CALLS" 'compose -p eigenstack-recover .* down -v$'
    expect "roles that exist are no news" has_not "$T/out" 'already exists'
    rm "$R/.env"; : >"$CALLS"
    DB_PG=db PG_DUMP_RC=1 recover
    expect "damaged dump" has "$T/out" 'dump is damaged'
    nothing_changed
    DB_PG=n8n recover
    expect "dump of a service without that volume" has "$T/out" "from service 'n8n', which does not use volume 'pg-data'"
    nothing_changed
    DB_PG=db PG_LOAD_RC=1 recover
    expect "load fails: exit" [ "$rc" -ne 0 ]
    expect "load fails: no .env" test ! -e "$R/.env"
    expect "load fails: server removed" has "$CALLS" 'compose -p eigenstack-recover .* down -v$'
    expect "load fails: what to clean up" has "$T/out" 'docker volume rm eigenstack_n8n-data eigenstack_pg-data$'
}

case_recover_id() {
    setup
    recover feedc0de
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "asks for that ID" has "$CALLS" '^restic snapshots --json feedc0de$'
    expect "latest never used" has_not "$CALLS" 'latest'
    expect "no latest warning" has_not "$T/out" 'latest'
}

case_recover_bad_id() {
    setup
    recover --no-lock
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "no calls" [ ! -s "$CALLS" ]
    NO_SNAP=1 recover deadbeef
    expect "unknown snapshot reported" has "$T/out" "cannot use snapshot 'deadbeef'"
    nothing_changed
    SNAP_DIR=photos recover
    expect "foreign snapshot reported" has "$T/out" 'no full snapshot made by backup.sh'
    nothing_changed
}

case_recover_env_exists() {
    setup
    echo keep >"$R/.env"
    recover
    expect "reason" has "$T/out" 'refusing: .*/.env exists'
    expect "no calls" [ ! -s "$CALLS" ]
    expect ".env untouched" [ "$(cat "$R/.env")" = keep ]
    rm "$R/.env"; ln -s /nowhere "$R/.env"
    recover
    expect "dangling symlink refused too" has "$T/out" 'refusing: .*/.env exists'
    nothing_changed
}

case_recover_stack_runs() {
    setup
    STACK_UP=1 recover
    expect "reason" has "$T/out" 'refusing: containers of this stack are running'
    expect "before any download" has_not "$CALLS" '^restic'
    nothing_changed
    VOLS_EXIST=vw-custom VOL_USED=1 recover
    expect "foreign container" has "$T/out" 'refusing: a running container uses volume vw-custom'
    nothing_changed
    UP_AFTER_DOWNLOAD=1 recover
    expect "started during the download" has "$T/out" 'refusing: containers of this stack are running'
    expect "it was downloaded" has "$CALLS" '^restic restore'
    nothing_changed
}

case_recover_volume_full() {
    setup
    # the second volume in order: the first one must stay untouched as well
    VOLS_EXIST="eigenstack_n8n-data vw-custom" VOL_FULL=vw-custom recover
    expect "reason" has "$T/out" 'refusing: volume vw-custom is not empty'
    expect "before any download" has_not "$CALLS" '^restic'
    expect "no .env" test ! -e "$R/.env"
    nothing_changed
    VOLS_EXIST="eigenstack_n8n-data vw-custom" recover
    expect "empty volumes are fine" [ "$rc" -eq 0 ]
}

case_recover_bad_snapshot() {
    setup
    CORRUPT_TAR=vaultwarden-data recover
    expect "truncated tar" has "$T/out" 'vaultwarden-data-20261208-030000.tar is truncated'
    nothing_changed
    CORRUPT_TAR=vaultwarden-data TAR_SIZE=4608 recover   # cut inside a zero page of the database
    expect "cut in zeros" has "$T/out" 'vaultwarden-data-20261208-030000.tar is not a valid tar'
    nothing_changed
    CORRUPT=vaultwarden-data recover
    expect "corrupt SQLite" has "$T/out" "SQLite integrity check failed for 'vaultwarden-data'"
    nothing_changed
    NO_ARCHIVE=vaultwarden-data recover
    expect "missing archive" has "$T/out" "no archive for volume 'vaultwarden-data'"
    nothing_changed
    NO_SNAP_ENV=1 recover
    expect "missing .env" has "$T/out" 'snapshot has no usable .env'
    nothing_changed
    RESTIC_RESTORE_RC=1 recover
    nothing_changed
    expect "no .env" test ! -e "$R/.env"
}

case_recover_race() {
    setup
    # `tail` runs once per archive while they are verified
    mock tail 'touch "$T/verified"; exec /usr/bin/tail "$@"'
    VOLS_EXIST="eigenstack_n8n-data vw-custom" VOL_FULL=vw-custom FULL_AFTER_VERIFY=1 recover
    expect "data written during the verification" has "$T/out" 'refusing: volume vw-custom is not empty'
    expect "archives were verified" test -e "$T/verified"
    nothing_changed
    : >"$CALLS"
    VOLS_EXIST="eigenstack_n8n-data vw-custom" VOL_FULL=vw-custom FULL_AFTER_FILL=1 recover
    expect "data written while the first volume is filled" has "$T/out" 'refusing: volume vw-custom is not empty'
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "second volume not touched" has_not "$CALLS" 'volume create .*vw-custom|vw-custom:/data .*tar xf'
    expect "names only the first" has "$T/out" 'docker volume rm eigenstack_n8n-data$'
    expect "no .env" test ! -e "$R/.env"
    ENV_DURING_FILL=vw-custom recover
    expect ".env written meanwhile: exit 1" [ "$rc" -eq 1 ]
    expect "and kept" [ "$(cat "$R/.env")" = owner ]
}

case_recover_hostile() {
    setup
    # <staging>/run-X/snap + /../../../../outside = $T/outside: exists on this host, not in the snapshot
    mkdir -p "$T/outside/backups"; echo host >"$T/outside/.env"
    SNAP_ROOT=/../../../../outside recover
    expect "dot-dot in the path" has "$T/out" 'unsafe path in the snapshot'
    nothing_changed
    rm -r "$T/outside"
    LINK_ENV_DIR=1 recover
    expect "symlink in the path" has "$T/out" 'unsafe path in the snapshot'
    nothing_changed
    rm -r "$T/outside"
    LINK_BACKUPS=1 recover
    expect "backups/ is a symlink" has "$T/out" 'unsafe path in the snapshot'
    nothing_changed
    LINK_ARCHIVE=n8n-data recover
    expect "archive is a symlink" has "$T/out" 'n8n-data-20261208-030000.tar is truncated or not a regular file'
    nothing_changed
    COMPOSE_LINE='COMPOSE_FILE=secret-value' recover
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "COMPOSE_* in .env reported by name" has "$T/out" "WARN: the restored .env changes what Compose runs.*: COMPOSE_FILE $"
    expect "value not printed" has_not "$T/out" 'secret-value'
    local line
    for line in COMPOSE_FILE=compose.core.yml:../other/compose.n8n.yml COMPOSE_FILE=/srv/compose.core.yml COMPOSE_PROJECT_NAME=x; do
        rm "$R/.env"; COMPOSE_LINE="$line" recover
        expect "reported: $line" has "$T/out" 'WARN: the restored .env changes what Compose runs'
    done
    rm "$R/.env"; COMPOSE_LINE=COMPOSE_FILE=compose.core.yml:compose.vaultwarden.yml:docker-compose.override.yml recover
    expect "a choice of services is no warning" has_not "$T/out" 'changes what Compose runs'
}

case_recover_fifo() {
    setup
    rc=0; FIFO=1 timeout 60 bash "$R/scripts/backup.sh" recover >"$T/out" 2>&1 || rc=$?
    expect "does not hang on a FIFO in a volume" [ "$rc" -eq 0 ]
}

case_recover_half_way() {
    setup
    FILL_FAILS=vw-custom recover
    expect "exit non-zero" [ "$rc" -ne 0 ]
    expect "no .env" test ! -e "$R/.env"
    expect "names what it wrote" has "$T/out" 'remove them by hand first: docker volume rm eigenstack_n8n-data vw-custom$'
    expect "removes nothing itself" has_not "$CALLS" 'volume rm'
    expect "staging removed" [ -z "$(ls -A "$R/restore-test")" ]
    VOLS_EXIST="eigenstack_n8n-data vw-custom" VOL_FULL=eigenstack_n8n-data recover
    expect "refuses until cleaned up" has "$T/out" 'refusing: volume eigenstack_n8n-data is not empty'
    recover
    expect "works after the clean-up" [ "$rc" -eq 0 ]
    rm "$R/.env"
    FILL_KILLED=vw-custom recover
    expect "killed: no .env" test ! -e "$R/.env"
    expect "killed: names what it wrote" has "$T/out" 'docker volume rm eigenstack_n8n-data vw-custom$'
}

case_restic_option() {
    setup
    echo "RESTIC_OPTION='rclone.program=ssh -p 23 box'" >>"$RESTIC_ENV"
    recover
    expect "recover exit 0" [ "$rc" -eq 0 ]
    bash "$R/scripts/backup.sh" offsite >"$T/out" 2>&1
    expect "every restic call has it" has_not "$CALLS" '^restic [^-]'
    expect "backup too" has "$CALLS" '^restic -o rclone.program=ssh -p 23 box backup '
}

case_bad_arg() {
    setup
    local rc=0; bash "$R/scripts/backup.sh" nope >"$T/out" 2>&1 || rc=$?
    expect "exit 2" [ "$rc" -eq 2 ]
    expect "no calls" [ ! -s "$CALLS" ]
}

run_case "run: stop → archive → start → upload → ping" case_run_ok
run_case "run: PostgreSQL keeps running" case_run_postgres
run_case "run: PostgreSQL that cannot be copied online is stopped" case_run_postgres_stopped
run_case "run: compose files are in the backup" case_run_compose_files
run_case "run: archive fails → services restarted, /fail" case_run_archive_fails
run_case "run: restic fails → /fail, no success ping" case_run_restic_fails
run_case "run: no restic.env → nothing stopped" case_run_no_env
run_case "offsite: upload → retention → ping" case_offsite_ok
run_case "offsite: restic fails → /fail, no prune" case_offsite_fails
run_case "append-only storage: upload, never forget" case_append_only
run_case "run: other backup running → waits, gives up after the limit" case_run_waits
run_case "db: online copy of live databases (WAL), tagged upload" case_db_ok
run_case "db: corrupt database → /fail, no upload" case_db_fails
run_case "db: PostgreSQL dumps; damaged or stopped → fails" case_db_postgres
run_case "db: restic hangs → stopped, /fail, lock free" case_db_hangs
run_case "db: other backup running → skipped" case_db_locked
run_case "recover: newer database copy on top of the archive" case_recover_db
run_case "recover: bad database copy → nothing changed / says what to clean up" case_recover_db_bad
run_case "test: isolated copies, newest archives, cleanup" case_restore_test_ok
run_case "test: corrupt SQLite → /fail, cleanup" case_restore_test_corrupt
run_case "test: PostgreSQL is read, dependencies start too" case_restore_test_postgres
run_case "test: container not running → /fail" case_restore_test_crashloop
run_case "recover: other host and path → volumes, then .env; second run refuses" case_recover_ok
run_case "recover: own compose files back, nothing overwritten, removed after a failure" case_recover_compose_files
run_case "recover: newer PostgreSQL dumps on top; bad ones → nothing changed / says what to clean up" case_recover_postgres
run_case "recover: explicit snapshot ID" case_recover_id
run_case "recover: bad, unknown or foreign snapshot" case_recover_bad_id
run_case "recover: .env exists → refused" case_recover_env_exists
run_case "recover: running containers → refused" case_recover_stack_runs
run_case "recover: volume with data → refused" case_recover_volume_full
run_case "recover: corrupt or incomplete snapshot → nothing changed" case_recover_bad_snapshot
run_case "recover: volume gets data meanwhile → refused before the write" case_recover_race
run_case "recover: paths and links out of the snapshot → refused; COMPOSE_* → warning" case_recover_hostile
run_case "recover: FIFO in a volume" case_recover_fifo
run_case "recover: fails half way → says what to clean up" case_recover_half_way
run_case "RESTIC_OPTION reaches every restic call" case_restic_option
run_case "unknown command → exit 2" case_bad_arg
summary
