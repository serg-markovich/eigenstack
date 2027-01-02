#!/usr/bin/env bash
# Backups: compose volumes -> backups/*.tar -> restic offsite storage, plus restore tests and recovery.
#
#   backup.sh [run]   archive every volume, prune, offsite, ping. The services that use a volume are stopped meanwhile;
#                     a PostgreSQL server keeps running
#   backup.sh db      copy the SQLite and PostgreSQL databases of the RUNNING services and push them offsite (hourly
#                     cron): nothing is stopped; `recover` puts the newest copy on top of the daily archive
#   backup.sh offsite push backups/ (with a copy of the compose files) + .env to restic and apply retention
#   backup.sh restore unpack the latest snapshot into restore-test/ (never touches live volumes)
#   backup.sh test    restore the latest snapshot into isolated throw-away containers,
#                     check health, SQLite integrity and every PostgreSQL table, tear down, ping HEALTHCHECKS_RESTORE_URL
#   backup.sh recover [snapshot-id]
#                     fill a FRESH install (.env, own compose files, live volumes) from a snapshot, default `latest`;
#                     refuses if .env exists, the stack runs or a volume has data.
#                     DB_SNAPSHOT=<id> picks the database copy; without it only `latest` uses one
#
# Run as root (cron): reads /etc/eigenstack/restic.env, talks to Docker.
#   0 3 * * *  /bin/bash /path/to/eigenstack/scripts/backup.sh >> /path/to/eigenstack/backups/backup.log 2>&1
#   0 4 1 * *  /bin/bash /path/to/eigenstack/scripts/backup.sh test >> /path/to/eigenstack/backups/backup.log 2>&1
# (docs/host-setup.md §7 installs these lines with the real path)
#
# Volumes are discovered from `docker compose config`: every non-external named volume is
# backed up together with the services that mount it. Opt out with a label on the volume:
#   volumes:
#     cache-data:
#       labels: { eigenstack.backup: "false" }
# Safety: services are stopped only while the archives are written, and the EXIT trap
# ALWAYS starts them again, even if tar/restic fails.
# Healthchecks (URLs in the restic env file): HEALTHCHECKS_URL is pinged on success of the
# WHOLE `run` chain (/fail otherwise); HEALTHCHECKS_RESTORE_URL the same for `test`, HEALTHCHECKS_DB_URL for `db`.
# RESTIC_APPEND_ONLY=1 (optional, same file): never delete snapshots from here, for storage where this server's key
# may only add data. Prune from another machine then (docs/offsite-storage.md).
# RESTIC_OPTION (optional, same file): one `-o` value for every restic call, e.g. 'rclone.program=ssh user@host'
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="${RESTIC_ENV:-/etc/eigenstack/restic.env}"
BACKUP_DIR="$ROOT/backups"
DB_DIR="$BACKUP_DIR/db"            # <volume-key>/ holds SQLite files, <volume-key>.pg/ the dumps of a PostgreSQL server
COMPOSE_DIR="$BACKUP_DIR/compose"
COMPOSE_NAME='(compose\.[A-Za-z0-9_-]+|docker-compose(\.override)?)\.ya?ml'   # compose files in the main folder
KEEP_DAYS=7
ARCHIVE_RE='-[0-9]{8}-[0-9]{6}\.tar'   # <volume-key>-<ts>.tar

log() { echo "$(date -Is) $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

load_env() {
    [ -r "$ENV_FILE" ] || die "cannot read $ENV_FILE — see README 'Offsite backup' setup."
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
}

# ping_hc <base-url> <suffix>   (no URL configured -> warning on success pings, never fails the caller)
ping_hc() {
    if [ -z "${1:-}" ]; then
        # success pings only: a silently unset URL means the check never turns green
        [ -z "${2:-}" ] && log "WARN: healthchecks URL not set — success ping skipped"
        return 0
    fi
    curl -fsS -m 10 "${1}${2:-}" >/dev/null 2>&1 || true
}

# Every call below goes through this. restic can wait forever for a dead connection, and the lock would then block all
# later backups: after RESTIC_LIMIT it is stopped (0 = no limit). 9>&-: a process that survives must not keep the lock
RESTIC_LIMIT=6h
restic() {
    local rc=0
    timeout --foreground -k 1m "$RESTIC_LIMIT" restic ${RESTIC_OPTION:+-o "$RESTIC_OPTION"} "$@" 9>&- || rc=$?
    case "$rc" in 124|137) log "ERROR: restic $1 stopped, not finished after $RESTIC_LIMIT" >&2 ;; esac
    return "$rc"
}

LOCK_WAIT=1800
lock() {
    mkdir -p "$BACKUP_DIR"
    exec 9>"$BACKUP_DIR/.lock"
    flock -n 9 && return
    # longer than the hourly copy can take (RESTIC_LIMIT in cmd_db)
    log "another backup is running, waiting up to $LOCK_WAIT seconds for it"
    flock -w "$LOCK_WAIT" 9 || die "another backup/test is still running"
}

# --- discovery ---------------------------------------------------------------
# stdin: `docker compose config --format json`
# stdout: one line per volume to back up: "<key> <docker-volume-name> <svc1,svc2|->"
discover() {
    python3 -I -c '
import json, sys
cfg = json.load(sys.stdin)
services = cfg.get("services") or {}
for key, vol in sorted((cfg.get("volumes") or {}).items()):
    vol = vol or {}
    if vol.get("external"):
        continue
    if str((vol.get("labels") or {}).get("eigenstack.backup", "")).lower() == "false":
        continue
    owners = sorted(
        name for name, svc in services.items()
        if any(m.get("type") == "volume" and m.get("source") == key for m in svc.get("volumes") or [])
    )
    print(key, vol.get("name") or "%s_%s" % (cfg["name"], key), ",".join(owners) or "-")
'
}

# --- run ---------------------------------------------------------------------
SERVICES=()
cmd_run() {
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    cd "$ROOT"
    lock

    local -a keys=() vols=() vol_owners=()
    local key vol owners
    while read -r key vol owners; do
        keys+=("$key"); vols+=("$vol"); vol_owners+=("$owners")
    done < <(docker compose config --format json | discover)
    [ "${#keys[@]}" -gt 0 ] || die "no named volumes found in the compose files"

    # Always bring services back; report failure to healthchecks.
    on_exit() {
        local rc=$?
        if [ "${#SERVICES[@]}" -gt 0 ]; then
            log "restoring services"
            docker compose start "${SERVICES[@]}" || log "ERROR: could not start services!"
        fi
        if [ "$rc" -ne 0 ]; then
            log "backup FAILED (exit $rc)"
            ping_hc "${HEALTHCHECKS_URL:-}" "/fail"
        fi
    }
    trap on_exit EXIT

    local ts i s out dir online=" "
    ts=$(date +%Y%m%d-%H%M%S)

    # databases first: a file that is newer than its row does no harm, a row without its file does
    for i in "${!keys[@]}"; do
        owners="${vol_owners[$i]}"
        [ "$owners" != "-" ] || continue
        dir=$(docker volume inspect -f '{{.Mountpoint}}' "${vols[$i]}" 2>/dev/null || true)   # not there before the first start
        if [ -n "$dir" ] && has_postgres "$dir"; then
            out="$BACKUP_DIR/${keys[$i]}-${ts}.tar"
            log "archiving volume ${vols[$i]} -> $(basename "$out"), PostgreSQL keeps running"
            if archive_postgres "$owners" "$dir" "$out"; then online+="$i "; continue; fi
            rm -f "$out"
            log "WARN: not possible while it runs, so it is stopped"
        fi
        for s in ${owners//,/ }; do
            [[ " ${SERVICES[*]:-} " == *" $s "* ]] || SERVICES+=("$s")
        done
    done
    log "volumes: ${keys[*]}; services stopped meanwhile: ${SERVICES[*]:-none}"

    if [ "${#SERVICES[@]}" -gt 0 ]; then
        log "stopping ${SERVICES[*]}"
        docker compose stop "${SERVICES[@]}"
    fi

    for i in "${!keys[@]}"; do
        out="$BACKUP_DIR/${keys[$i]}-${ts}.tar"
        if [[ "$online" != *" $i "* ]]; then
            log "archiving volume ${vols[$i]} -> $(basename "$out")"
            docker run --rm -v "${vols[$i]}":/data:ro -v "$BACKUP_DIR":/backups alpine:3 \
                tar cf "/backups/$(basename "$out")" -C /data .
        fi
        # sanity: readable archive with content
        [ -s "$out" ] || die "$out is empty"
        tar tf "$out" >/dev/null || die "$out is not a valid tar"
    done

    # services back up before the (slow) upload
    if [ "${#SERVICES[@]}" -gt 0 ]; then
        docker compose start "${SERVICES[@]}"
    fi

    log "removing local archives older than ${KEEP_DAYS} days"
    find "$BACKUP_DIR" -maxdepth 1 -type f -regextype posix-extended \
        -regex ".*${ARCHIVE_RE}(\\.gz)?" -mtime +"$KEEP_DAYS" -delete

    log "offsite upload (restic)"
    restic_push

    ping_hc "${HEALTHCHECKS_URL:-}" ""
    log "backup OK"
}

# --- compose files -----------------------------------------------------------
# Copies all compose files of the main folder, so that `recover` can bring back those that are not part of this repo.
# Explicit `|| return`: set -e is off when the caller uses `||`
save_compose_files() {
    local f name chosen
    rm -rf "$COMPOSE_DIR" && mkdir -p "$BACKUP_DIR" && mkdir -m 700 "$COMPOSE_DIR" || return
    for f in "$ROOT"/*; do
        name=$(basename "$f")
        [[ "$name" =~ ^${COMPOSE_NAME}$ ]] && [ -f "$f" ] || continue
        cp "$f" "$COMPOSE_DIR/$name" || return
    done
    chosen=$(sed -n 's/^COMPOSE_FILE=//p' "$ROOT/.env" 2>/dev/null | tail -1 | tr -d "\"'[:space:]" || true)
    for name in ${chosen//:/ }; do
        [ -f "$COMPOSE_DIR/${name#./}" ] || log "WARN: compose file is not in the backup, recover will stop without it: $name"
    done
}

# --- offsite -----------------------------------------------------------------
# `&&`, not two lines: callers may use `restic_push || …`, which turns off set -e inside the function
restic_push() {
    save_compose_files || return
    restic backup --exclude "$DB_DIR" "$BACKUP_DIR" "$ROOT/.env" || return
    if [ "${RESTIC_APPEND_ONLY:-}" = 1 ]; then
        log "append-only storage: old snapshots are pruned from another machine"
    else
        # a restic that was killed leaves its lock in the repository, and forget refuses to run; only stale locks are removed
        restic unlock || return
        # restic applies this per set of paths, so the hourly database copies are thinned out separately
        restic forget --keep-daily 7 --keep-weekly 5 --keep-monthly 6 --prune
    fi
}

cmd_offsite() {
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    restic_push || { ping_hc "${HEALTHCHECKS_URL:-}" "/fail"; die "offsite upload failed"; }
    ping_hc "${HEALTHCHECKS_URL:-}" ""
    log "Offsite backup done."
}

# --- databases ---------------------------------------------------------------
# args: volume directory, target directory. Copies every SQLite database with the online backup API: consistent while
# the service writes (WAL included), and read-only on the source. Prints the copied paths.
copy_databases() {
    python3 -I -c '
import os, sqlite3, sys, urllib.parse
src, dst = sys.argv[1:]
for base, _, files in os.walk(src):
    for f in files:
        p = os.path.join(base, f)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        with open(p, "rb") as fh:
            if fh.read(16) != b"SQLite format 3\x00":
                continue
        rel = os.path.relpath(p, src)
        out = os.path.join(dst, rel)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        live = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(p), uri=True, timeout=30)
        copy = sqlite3.connect(out)
        live.backup(copy)
        res = copy.execute("PRAGMA integrity_check").fetchone()[0]
        copy.execute("PRAGMA journal_mode=DELETE")   # one self-contained file, no -wal next to it
        copy.close(); live.close()
        if res != "ok":
            sys.exit("%s: %s" % (rel, res))
        print(rel)
' "$1" "$2"
}

# PostgreSQL files cannot be copied while the server runs: its own tools read the data, inside its container.
PG_PROJECT=()   # arguments of `docker compose` for the project the server runs in; empty = the live stack
has_postgres() { [ -n "$(find "$1" -path '*/global/pg_control' -print -quit 2>/dev/null)" ]; }   # <volume directory>

# pg <service> <shell script> [args]: runs in that container as the superuser of the server; stdin is passed on
pg() {
    # shellcheck disable=SC2016  # expands in the container, so no password passes through this script
    docker compose "${PG_PROJECT[@]}" exec -T "$1" sh -euc '
        PGUSER="${POSTGRES_USER:-$(cat "${POSTGRES_USER_FILE:-/dev/null}")}"
        PGPASSWORD="${POSTGRES_PASSWORD:-$(cat "${POSTGRES_PASSWORD_FILE:-/dev/null}")}"
        export PGUSER="${PGUSER:-postgres}" PGPASSWORD
        '"$2" sh "${@:3}"
}

# find_postgres <svc1,svc2>: which of the services that mount the volume is the server; waits until it answers
find_postgres() {
    local s
    for _ in $(seq "${PG_TRIES:-15}"); do
        for s in ${1//,/ }; do
            if pg "$s" 'command -v pg_dump >/dev/null && pg_isready -q' </dev/null >/dev/null 2>&1; then echo "$s"; return; fi
        done
        sleep 2
    done
    log "no running PostgreSQL in: $1" >&2
    return 1
}

# copy_postgres <svc1,svc2> <target dir>: roles and one dump per database; prints how many databases.
# -Z0: restic compresses, and finds the unchanged parts only in uncompressed dumps
copy_postgres() {
    local svc list oid name n=0
    svc=$(find_postgres "$1") || return
    mkdir -p "$2" || return
    echo "$svc" >"$2/service"
    pg "$svc" 'pg_dumpall --globals-only' </dev/null >"$2/globals.sql" || return
    list=$(pg "$svc" 'psql -XAt -F " " -d template1 -c "select oid, datname from pg_database where datallowconn and not datistemplate order by oid"' </dev/null) || return
    while read -r oid name; do
        # shellcheck disable=SC2016  # $1 is the name of the database, in the container
        pg "$svc" 'PGDATABASE="$1" pg_dump -Fc -Z0' "$name" </dev/null >"$2/$oid-${name//[^A-Za-z0-9_-]/_}.dump" || return
        n=$((n + 1))
    done <<<"$list"
    echo "$n"
}

# archive_postgres <svc1,svc2> <volume directory> <archive>: the same archive as of a stopped server, made by the running one.
# pg_basebackup adds the write-ahead log, with which the server makes its files consistent at the next start. It does not check
# the checksums: a damaged table must not cost the backup of everything else, the hourly copy and the restore test report it.
archive_postgres() {
    local svc control
    control=$(find "$2" -path '*/global/pg_control')
    [ "$(wc -l <<<"$control")" -eq 1 ] || { log "more than one PostgreSQL data directory in $2"; return 1; }
    svc=$(find_postgres "$1") || return
    pg "$svc" 'pg_basebackup -D - -Ft -X fetch -c fast --no-verify-checksums' </dev/null | python3 -I -c '
import os, sys, tarfile
volume, data, out = sys.argv[1:]
rel = os.path.relpath(data, volume)
inside = "./" if rel == "." else "./" + rel + "/"
def numeric(m):   # names of users mean other numbers in the container that unpacks it
    m.uname = m.gname = ""
    return m
with tarfile.open(out, "w", format=tarfile.GNU_FORMAT) as new:
    new.add(volume, ".", filter=lambda m: None if m.name.startswith(inside) else numeric(m))
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as base:
        for m in base:
            content = base.extractfile(m) if m.isreg() else None
            m.name = inside + os.path.normpath(m.name)
            new.addfile(numeric(m), content)
' "$2" "${control%/global/pg_control}" "$3"
}

DB_WORK=""
db_exit() {
    local rc=$?
    [ -n "$DB_WORK" ] && rm -rf "$DB_WORK"
    [ "$rc" -eq 0 ] && return
    log "database copy FAILED (exit $rc)"
    ping_hc "${HEALTHCHECKS_DB_URL:-}" "/fail"
}

cmd_db() {
    RESTIC_LIMIT=25m   # the copy of 02:30 must be over before the daily backup at 03:00
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    cd "$ROOT"
    umask 077
    mkdir -p "$BACKUP_DIR"
    exec 9>"$BACKUP_DIR/.lock"
    flock -n 9 || { log "another backup is running, database copy skipped"; return 0; }
    trap db_exit EXIT

    DB_WORK="$(mktemp -d "$BACKUP_DIR/.db-XXXXXX")"
    local config key vol owners dir found n=0
    config=$(docker compose config --format json)
    while read -r key vol owners; do
        dir=$(docker volume inspect -f '{{.Mountpoint}}' "$vol")
        if has_postgres "$dir"; then
            found=$(copy_postgres "$owners" "$DB_WORK/$key.pg") || die "cannot copy the PostgreSQL databases of volume $vol"
            n=$((n + found))
            continue
        fi
        found=$(copy_databases "$dir" "$DB_WORK/$key") || die "cannot copy the databases of volume $vol"
        [ -z "$found" ] || n=$((n + $(wc -l <<<"$found")))
    done < <(discover <<<"$config")
    [ "$n" -gt 0 ] || die "no SQLite or PostgreSQL database found"

    # same path every time: restic then compares with the previous copy
    rm -rf "$DB_DIR"
    mv "$DB_WORK" "$DB_DIR"
    restic backup --quiet --tag db "$DB_DIR"
    [ -z "${HEALTHCHECKS_DB_URL:-}" ] || ping_hc "$HEALTHCHECKS_DB_URL" ""
    log "database copy OK ($n)"
}

# --- restore -----------------------------------------------------------------
cmd_restore() {
    RESTIC_LIMIT=0   # started by hand, and a large download takes its time
    load_env
    local dest="$ROOT/restore-test"
    mkdir -p "$dest"
    restic restore latest --path "$ROOT/.env" --target "$dest"   # --path: not a database-only snapshot
    log "Restored to $dest — verify contents, then delete the folder."
}

# newest_archive <dir> <volume-key>: path of the newest archive of that volume, empty if there is none
newest_archive() {
    local f newest=""
    for f in "$1"/*.tar; do
        [[ "$(basename "$f")" =~ ^${2}${ARCHIVE_RE}$ ]] && newest="$f"   # glob is sorted -> last = newest
    done
    echo "$newest"
}

# --- restore test ------------------------------------------------------------
# Builds a standalone compose file from the config (restored .env) for the services that own
# backed-up volumes and for everything they depend on: no labels (not routed by Traefik), no ports, no container_name,
# only an internal network, restart off, only named volumes (fresh copies owned by the test project).
# args: project  owner-services(csv)  volume-keys(csv)  [name of an existing volume]; stdin: compose config JSON
# With the fourth argument: only the one service, without its dependencies, on that volume (for `recover`).
build_test_config() {
    python3 -I -c '
import json, sys
project, names, keys = sys.argv[1], sys.argv[2].split(","), set(sys.argv[3].split(","))
existing = sys.argv[4] if len(sys.argv) > 4 else None
cfg = json.load(sys.stdin)
volume = {"external": True, "name": existing} if existing else {}
out = {"name": project, "services": {}, "networks": {"rt": {"internal": True}},
       "volumes": {k: volume for k in sorted(keys)}}
for name in names:   # grows while it runs
    svc = dict(cfg["services"][name])
    needs = {} if existing else {k: v for k, v in (svc.get("depends_on") or {}).items() if k in cfg["services"]}
    for drop in ("container_name", "ports", "expose", "labels", "depends_on", "links", "networks", "restart", "profiles"):
        svc.pop(drop, None)
    if needs:
        svc["depends_on"] = needs
        names += [n for n in needs if n not in names]
    svc["networks"] = {"rt": None}
    svc["restart"] = "no"
    svc["volumes"] = [m for m in svc.get("volumes") or [] if m.get("type") == "volume" and m.get("source") in keys]
    out["services"][name] = svc
json.dump(out, sys.stdout)
' "$@"
}

# stdin: a file of build_test_config; the services that must keep running: all but one-time jobs others wait for
long_running() {
    python3 -I -c '
import json, sys
services = json.load(sys.stdin)["services"]
jobs = {n for s in services.values() for n, d in (s.get("depends_on") or {}).items()
        if d.get("condition") == "service_completed_successfully"}
print(*sorted(set(services) - jobs), sep="\n")
'
}

# args: directory with extracted volume contents; prints one line per SQLite db, exit 1 on corruption
sqlite_check() {
    python3 -I -c '
import os, sqlite3, sys
bad = 0
for base, _, files in os.walk(sys.argv[1]):
    for f in files:
        p = os.path.join(base, f)
        if os.path.islink(p) or not os.path.isfile(p):
            continue   # a FIFO would block forever, a symlink may point outside
        try:
            with open(p, "rb") as fh:
                if fh.read(16) != b"SQLite format 3\x00":
                    continue
        except OSError:
            continue
        try:
            res = sqlite3.connect(p).execute("PRAGMA integrity_check").fetchone()[0]
        except sqlite3.Error as e:
            res = "error: %s" % e
        print("sqlite %s: %s" % (os.path.relpath(p, sys.argv[1]), res))
        bad += res != "ok"
sys.exit(1 if bad else 0)
' "$1"
}

TEST_WORK="" TEST_PROJECT="" TEST_FILE=""
test_cleanup() {
    local rc=$?
    set +e
    if [ -n "$TEST_FILE" ] && [ -f "$TEST_FILE" ]; then
        docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" down -v --remove-orphans >/dev/null 2>&1
    fi
    [ -n "$TEST_WORK" ] && rm -rf "$TEST_WORK"
    if [ "$rc" -ne 0 ]; then
        log "restore test FAILED (exit $rc)"
        ping_hc "${HEALTHCHECKS_RESTORE_URL:-}" "/fail"
    fi
}

cmd_test() {
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    cd "$ROOT"
    lock
    trap test_cleanup EXIT

    # leftovers of a run that died without its EXIT trap (SIGKILL, lost session): safe to remove, the lock excludes a parallel run
    local stale
    for stale in $(docker ps -a --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}}' | grep '^eigenrt-' | sort -u); do
        log "removing leftover restore-test project $stale"
        docker compose -p "$stale" down -v --remove-orphans >/dev/null 2>&1 || true
    done
    rm -rf "$ROOT"/restore-test/run-*

    TEST_PROJECT="eigenrt-$(date +%Y%m%d%H%M%S)"
    mkdir -p "$ROOT/restore-test"
    TEST_WORK="$(mktemp -d "$ROOT/restore-test/run-XXXXXX")"
    TEST_FILE="$TEST_WORK/compose.json"

    log "restoring latest snapshot into $TEST_WORK"
    restic restore latest --path "$ROOT/.env" --target "$TEST_WORK/snap" >/dev/null
    local snap_backups="$TEST_WORK/snap$BACKUP_DIR" snap_env="$TEST_WORK/snap$ROOT/.env"
    [ -d "$snap_backups" ] || die "snapshot has no $BACKUP_DIR"
    [ -r "$snap_env" ] || die "snapshot has no .env (needed for N8N_ENCRYPTION_KEY etc.)"

    # restored .env = the secrets and the choice of services (COMPOSE_FILE) as they were at backup time
    local -a keys=() key_owners=() owners=()
    local key vol own s
    while read -r key vol own; do
        keys+=("$key"); key_owners+=("$own")
        [ "$own" = "-" ] && continue
        for s in ${own//,/ }; do
            [[ " ${owners[*]:-} " == *" $s "* ]] || owners+=("$s")
        done
    done < <(docker compose --env-file "$snap_env" config --format json | discover)
    [ "${#keys[@]}" -gt 0 ] || die "no named volumes found in the compose files"
    [ "${#owners[@]}" -gt 0 ] || die "no services use the backed-up volumes"

    # this test uses the compose files of this folder (after an update: the new images on the old data), `recover` those of the backup
    if [ -d "$snap_backups/compose" ]; then
        (cd "$snap_backups/compose" && docker compose --env-file "$snap_env" config --quiet) \
            || die "the compose files in the snapshot are not complete, recover would stop (does one need another file of this folder?)"
    else log "WARN: the snapshot has no compose files yet; run a new backup"; fi

    local keys_csv owners_csv
    keys_csv=$(IFS=,; echo "${keys[*]}")
    owners_csv=$(IFS=,; echo "${owners[*]}")
    docker compose --env-file "$snap_env" config --format json \
        | build_test_config "$TEST_PROJECT" "$owners_csv" "$keys_csv" >"$TEST_FILE"

    local -a services
    mapfile -t services < <(long_running <"$TEST_FILE")
    log "creating isolated copies: services ${services[*]}"
    docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" up --no-start >/dev/null

    local latest checked i databases=0
    local -a postgres=()   # one entry per volume with a PostgreSQL server: the services that mount it
    for i in "${!keys[@]}"; do
        key="${keys[$i]}"
        latest=$(newest_archive "$snap_backups" "$key")
        [ -n "$latest" ] || die "no archive for volume '$key' in the latest snapshot"
        log "restoring $(basename "$latest") -> ${TEST_PROJECT}_${key}"
        docker run --rm -v "${TEST_PROJECT}_${key}":/data -v "$snap_backups":/in:ro alpine:3 \
            tar xf "/in/$(basename "$latest")" -C /data
        mkdir -p "$TEST_WORK/x/$key"
        tar xf "$latest" -C "$TEST_WORK/x/$key"
        checked=$(sqlite_check "$TEST_WORK/x/$key") || { echo "$checked"; die "SQLite integrity check failed for '$key'"; }
        [ -z "$checked" ] || { echo "$checked"; databases=$((databases + $(wc -l <<<"$checked"))); }
        ! has_postgres "$TEST_WORK/x/$key" || postgres+=("${key_owners[$i]}")
    done

    log "starting isolated copies (waiting for health)"
    docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" up -d --wait --wait-timeout 180
    sleep "${TEST_SETTLE:-10}"   # services without a healthcheck only count as "running": catch crash loops
    local running
    running=$(docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" ps --status running -q | wc -l)
    [ "$running" -eq "${#services[@]}" ] || die "only $running of ${#services[@]} test containers are running"

    PG_PROJECT=(-p "$TEST_PROJECT" -f "$TEST_FILE")
    for own in "${postgres[@]}"; do
        s=$(find_postgres "$own") || die "PostgreSQL does not answer"
        # a dump reads every row of every table and fails on a damaged one
        pg "$s" 'pg_dumpall >/dev/null' </dev/null || die "PostgreSQL in '$s' has data that cannot be read"
        log "PostgreSQL in $s: every table is readable"
        databases=$((databases + 1))
    done

    ping_hc "${HEALTHCHECKS_RESTORE_URL:-}" ""
    log "restore test OK (${keys[*]}), databases checked: $databases"   # report.sh reads this line
}

# --- recover -----------------------------------------------------------------
# stdin: `restic snapshots --json [id]`; stdout, one per line: id, time, repo path on the old host, old hostname
# arg: full = newest daily snapshot (backups/ + .env), db = newest database copy
snapshot_info() {
    python3 -I -c '
import json, sys
def root(snap):
    paths = snap.get("paths") or []
    for p in paths:
        if sys.argv[1] == "db" and paths == [p] and p.endswith("/backups/db"):
            return p[:-len("/backups/db")]
        if sys.argv[1] == "full" and p.endswith("/.env") and p[:-len("/.env")] + "/backups" in paths:
            return p[:-len("/.env")]
    return None
snaps = json.load(sys.stdin) or []
good = [s for s in snaps if root(s) is not None]
if not good:
    sys.exit("no %s snapshot made by backup.sh among %d" % (sys.argv[1], len(snaps)))
snap = good[-1]   # restic sorts by time
print(snap["id"], snap["time"], root(snap), snap.get("hostname", "?"), sep="\n")
' "$1"
}

# find_snapshot <latest|id> <full|db>
find_snapshot() {
    if [ "$1" = latest ]; then restic snapshots --json; else restic snapshots --json "$1"; fi | snapshot_info "$2"
}

RECOVER_KEYS=() RECOVER_VOLS=() RECOVER_OWNERS=() RECOVER_FILLED=() RECOVER_PLACED=() RECOVER_WORK="" RECOVER_DONE=""
# dies if the volume exists and is in use or has data
recover_check_volume() {
    local vol="$1" existing running content
    existing=$(docker volume ls -q)
    grep -Fxq -- "$vol" <<<"$existing" || return 0
    running=$(docker ps -q --filter "volume=$vol")
    [ -z "$running" ] || die "refusing: a running container uses volume $vol"
    content=$(docker run --rm -v "$vol":/data:ro alpine:3 ls -A /data)
    [ -z "$content" ] || die "refusing: volume $vol is not empty"
}

# recover_check <env-file>: sets RECOVER_KEYS/RECOVER_VOLS/RECOVER_OWNERS, dies unless this is a fresh install. Changes nothing.
recover_check() {
    local key vol owners running
    if [ -e "$ROOT/.env" ] || [ -L "$ROOT/.env" ]; then
        die "refusing: $ROOT/.env exists — recover only fills a fresh install"
    fi
    running=$(docker compose --env-file "$1" ps -q)
    [ -z "$running" ] || die "refusing: containers of this stack are running (see: docker compose ls)"

    RECOVER_KEYS=() RECOVER_VOLS=() RECOVER_OWNERS=()
    while read -r key vol owners; do
        RECOVER_KEYS+=("$key"); RECOVER_VOLS+=("$vol"); RECOVER_OWNERS+=("$owners")
    done < <(docker compose --env-file "$1" config --format json | discover)
    [ "${#RECOVER_KEYS[@]}" -gt 0 ] || die "no named volumes found in the compose files"

    for vol in "${RECOVER_VOLS[@]}"; do recover_check_volume "$vol"; done
}

recover_exit() {
    local rc=$?
    set +e
    [ "${#PG_PROJECT[@]}" -gt 0 ] && docker compose "${PG_PROJECT[@]}" down -v >/dev/null 2>&1
    [ -n "$RECOVER_WORK" ] && rm -rf "$RECOVER_WORK"
    [ -n "$RECOVER_DONE" ] && return   # not $rc: it is 0 after SIGTERM or a lost SSH session (SIGHUP)
    [ "${#RECOVER_PLACED[@]}" -gt 0 ] && (cd "$ROOT" && rm -f "${RECOVER_PLACED[@]}")
    if [ "${#RECOVER_FILLED[@]}" -eq 0 ]; then
        log "recover FAILED (exit $rc): this run changed neither .env nor any volume"
    else
        log "recover FAILED (exit $rc) half way: .env was not written, do not start the stack."
        log "These volumes were empty before and now hold restored, maybe partial data: ${RECOVER_FILLED[*]}"
        log "To try again, remove them by hand first: docker volume rm ${RECOVER_FILLED[*]}"
    fi
}

# place_compose_files <dir in the snapshot>: puts back the compose files that are missing here, never overwrites one
place_compose_files() {
    local f name
    [ -d "$1" ] || { log "no compose files in this snapshot (made by an older version)"; return 0; }
    for f in "$1"/*; do
        name=$(basename "$f")
        [ ! -L "$1" ] && [ ! -L "$f" ] && [ -f "$f" ] && [[ "$name" =~ ^${COMPOSE_NAME}$ ]] || die "unsafe compose file in the snapshot: $name"
        if [ -e "$ROOT/$name" ] || [ -L "$ROOT/$name" ]; then
            cmp -s "$f" "$ROOT/$name" || log "WARN: $name differs from the one in the backup; the one in this folder is used"
            continue
        fi
        RECOVER_PLACED+=("$name")
        install -m 644 "$f" "$ROOT/$name"
        chown --reference="$ROOT" "$ROOT/$name"
        log "own compose file from the backup: $name (look through it before 'make up')"
    done
}

# postgres_dumps <index in RECOVER_KEYS>: folder with the dumps to put on top of that volume, empty if there is none
postgres_dumps() {
    local dir="$RECOVER_DB/${RECOVER_KEYS[$1]}.pg"
    [ -z "$RECOVER_DB" ] || [ ! -d "$dir" ] || echo "$dir"
}

# check_postgres_dumps <index> <compose config JSON>: reads every dump to its end, changes nothing
check_postgres_dumps() {
    local dir svc image f
    dir=$(postgres_dumps "$1")
    [ -n "$dir" ] || return 0
    [ -s "$dir/service" ] && [ -s "$dir/globals.sql" ] || die "the PostgreSQL copy of '${RECOVER_KEYS[$1]}' is not complete"
    svc=$(cat "$dir/service")
    [[ ",${RECOVER_OWNERS[$1]}," == *",$svc,"* ]] || die "the PostgreSQL copy is from service '$svc', which does not use volume '${RECOVER_KEYS[$1]}'"
    image=$(python3 -I -c 'import json, sys; print(json.load(sys.stdin)["services"][sys.argv[1]]["image"])' "$svc" <<<"$2")
    for f in "$dir"/*.dump; do
        log "checking $(basename "$f")"
        docker run --rm -i --network none --entrypoint pg_restore "$image" -f /dev/null <"$f" || die "$(basename "$f") is damaged"
    done
}

# load_postgres_dumps <index> <compose config JSON>: starts only the database server, on the restored volume and without a
# way to it from outside, and replaces its databases by the newer dumps
load_postgres_dumps() {
    local dir svc f
    dir=$(postgres_dumps "$1")
    [ -n "$dir" ] || return 0
    log "putting the newer PostgreSQL databases on top"
    svc=$(cat "$dir/service")
    build_test_config eigenstack-recover "$svc" "${RECOVER_KEYS[$1]}" "${RECOVER_VOLS[$1]}" <<<"$2" >"$RECOVER_WORK/postgres.json"
    PG_PROJECT=(-p eigenstack-recover -f "$RECOVER_WORK/postgres.json")
    docker compose "${PG_PROJECT[@]}" up -d --wait --wait-timeout 180
    find_postgres "$svc" >/dev/null || die "PostgreSQL does not start on the restored volume"
    # most roles exist already; the file sets their passwords and rights anyway. A role that is really missing fails below
    pg "$svc" 'psql -Xq -d template1 2>&1 >/dev/null' <"$dir/globals.sql" | { grep -v 'already exists' || true; }
    for f in "$dir"/*.dump; do
        pg "$svc" 'pg_restore --exit-on-error --clean --if-exists --create -d template1' <"$f" || die "cannot load $(basename "$f")"
    done
    docker compose "${PG_PROJECT[@]}" down -v
    PG_PROJECT=()
}

# recover_databases <time> <root> <host> <latest|id>  (of the daily snapshot): downloads the database copy to put on top of the archives.
# Sets RECOVER_DB to its folder (one subfolder per volume), empty if there is none to use.
RECOVER_DB=""
recover_databases() {
    local info want="${DB_SNAPSHOT:-latest}"
    local -a db
    if [ -z "${DB_SNAPSHOT:-}" ]; then
        # a hand-picked snapshot means the newer ones are not trusted
        [ "$4" = latest ] || { log "no database copy used (DB_SNAPSHOT=<id> picks one)"; return 0; }
        info=$(find_snapshot latest db 2>/dev/null) || { log "no database copies in the repository"; return 0; }
    else
        [[ "$want" =~ ^[0-9a-f]{8,64}$ ]] || die "DB_SNAPSHOT '$want' is not a snapshot ID"
        info=$(find_snapshot "$want" db) || die "cannot use database snapshot '$want'"
    fi
    mapfile -t db <<<"$info"
    if [ "${db[2]}" != "$2" ] || [ "${db[3]}" != "$3" ]; then
        [ -z "${DB_SNAPSHOT:-}" ] || die "database snapshot ${db[0]:0:8} is from another server: ${db[3]}:${db[2]}"
        log "WARN: the newest database copy is from another server, not used"; return 0
    fi
    if [ -z "${DB_SNAPSHOT:-}" ] && [ "$(date -d "${db[1]}" +%s)" -le "$(date -d "$1" +%s)" ]; then
        log "the daily snapshot is newer than the last database copy"; return 0
    fi
    log "database copy ${db[0]:0:8} of ${db[1]}"
    restic restore "${db[0]}" --target "$RECOVER_WORK/dbsnap" >/dev/null
    RECOVER_DB="$RECOVER_WORK/dbsnap${db[2]}/backups/db"
    [ -d "$RECOVER_DB" ] && [ "$(realpath "$RECOVER_DB")" = "$(realpath "$RECOVER_WORK")/dbsnap${db[2]}/backups/db" ] \
        || die "unsafe path in the snapshot: ${db[2]}"
    [ -z "$(find "$RECOVER_DB" ! -type f ! -type d)" ] || die "the database copy holds something else than files"
    sqlite_check "$RECOVER_DB" || die "SQLite integrity check failed for the database copy"
}

# Order: check -> download -> check again with the restored .env -> verify every archive -> check again -> volumes -> .env last,
# so an existing .env always means a complete restore.
cmd_recover() {
    local want="${1:-latest}"
    [[ "$want" =~ ^(latest|[0-9a-f]{8,64})$ ]] || die "'$want' is not a snapshot ID (8-64 hex digits) or 'latest'"
    RESTIC_LIMIT=0   # as in cmd_restore
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    cd "$ROOT"
    trap recover_exit EXIT
    recover_check .env.example   # cheap refusal before the download
    lock

    local info
    local -a snap
    info=$(find_snapshot "$want" full) || die "cannot use snapshot '$want'"
    mapfile -t snap <<<"$info"
    log "snapshot ${snap[0]:0:8} of ${snap[1]}, host ${snap[3]}, path ${snap[2]}"
    [ "$want" != latest ] || log "WARN: using 'latest'; after a break-in pass the ID of a snapshot you trust"

    mkdir -p "$ROOT/restore-test"
    rm -rf "$ROOT"/restore-test/run-*   # leftovers of a killed run; the lock excludes a parallel one
    RECOVER_WORK="$(mktemp -d "$ROOT/restore-test/run-XXXXXX")"
    log "downloading it into $RECOVER_WORK"
    restic restore "${snap[0]}" --target "$RECOVER_WORK/snap" >/dev/null
    local snap_backups="$RECOVER_WORK/snap${snap[2]}/backups" snap_env="$RECOVER_WORK/snap${snap[2]}/.env"
    [ -d "$snap_backups" ] || die "snapshot has no backups/"
    [ -f "$snap_env" ] && [ ! -L "$snap_env" ] && [ -s "$snap_env" ] || die "snapshot has no usable .env"
    # the path comes from the snapshot: `..` or a symlink in it must not lead to files of this host
    [ "$(realpath "$snap_backups")" = "$(realpath "$RECOVER_WORK")/snap${snap[2]}/backups" ] \
        || die "unsafe path in the snapshot: ${snap[2]}"
    # COMPOSE_FILE can point to any stack, even a remote one. A choice among the compose files of this folder is normal.
    local compose_vars own_file="$COMPOSE_NAME"
    compose_vars=$(grep -aE '^[[:space:]]*(export[[:space:]]+)?COMPOSE_[A-Z_]+' "$snap_env" \
        | grep -avE "^COMPOSE_FILE=$own_file(:$own_file)*[[:space:]]*\$" \
        | grep -aoE '^[[:space:]]*(export[[:space:]]+)?COMPOSE_[A-Z_]+' | tr -s '[:space:]' ' ' || true)
    [ -z "$compose_vars" ] || log "WARN: the restored .env changes what Compose runs; check it before 'make up': $compose_vars"

    recover_databases "${snap[1]}" "${snap[2]}" "${snap[3]}" "$want"

    place_compose_files "$snap_backups/compose"
    recover_check "$snap_env"   # the restored .env may change volume names, and the download took time

    local i f key config
    local -a archives=()
    for key in "${RECOVER_KEYS[@]}"; do
        f=$(newest_archive "$snap_backups" "$key")
        [ -n "$f" ] || die "no archive for volume '$key' in the snapshot (new volume? label it eigenstack.backup=false for the recovery)"
        log "checking $(basename "$f")"
        # a complete tar ends with two zero blocks; GNU tar accepts some truncated ones without an error
        [ ! -L "$f" ] && [ "$(stat -c %s "$f")" -ge 1024 ] && [ "$(tail -c 1024 "$f" | tr -d '\0' | wc -c)" -eq 0 ] \
            || die "$(basename "$f") is truncated or not a regular file"
        mkdir -p "$RECOVER_WORK/x"
        tar xf "$f" -C "$RECOVER_WORK/x" || die "$(basename "$f") is not a valid tar"
        sqlite_check "$RECOVER_WORK/x" || die "SQLite integrity check failed for '$key'"
        rm -rf "$RECOVER_WORK/x"
        archives+=("$f")
    done
    for f in "$snap_backups"/*.tar; do
        key=$(basename "$f" | sed -E "s/${ARCHIVE_RE}\$//")
        [[ " ${RECOVER_KEYS[*]} " == *" $key "* ]] || log "WARN: not restored, no such volume in the chosen compose files: $(basename "$f")"
    done

    config=$(docker compose --env-file "$snap_env" config --format json)
    for i in "${!RECOVER_KEYS[@]}"; do check_postgres_dumps "$i" "$config"; done

    recover_check "$snap_env"   # verifying took time as well
    local project
    project=$(python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])' <<<"$config")
    for i in "${!RECOVER_KEYS[@]}"; do
        log "restoring $(basename "${archives[$i]}") -> volume ${RECOVER_VOLS[$i]}"
        recover_check_volume "${RECOVER_VOLS[$i]}"   # filling the previous one took time
        # labels as Compose sets them, so `make up` adopts the volume without a warning
        docker volume create --label "com.docker.compose.project=$project" \
            --label "com.docker.compose.volume=${RECOVER_KEYS[$i]}" "${RECOVER_VOLS[$i]}" >/dev/null
        RECOVER_FILLED+=("${RECOVER_VOLS[$i]}")
        docker run --rm -v "${RECOVER_VOLS[$i]}":/data -v "$snap_backups":/in:ro alpine:3 \
            tar xf "/in/$(basename "${archives[$i]}")" -C /data
        load_postgres_dumps "$i" "$config"
        [ -n "$RECOVER_DB" ] && [ -d "$RECOVER_DB/${RECOVER_KEYS[$i]}" ] || continue
        log "putting the newer databases on top"
        # `cat >` keeps owner and mode of the file from the archive; an old -wal must not be replayed into the new file
        # shellcheck disable=SC2016  # expands in the container
        docker run --rm -v "${RECOVER_VOLS[$i]}":/data -v "$RECOVER_DB/${RECOVER_KEYS[$i]}":/in:ro alpine:3 sh -euc '
            cd /in; find . -type f >/tmp/list
            while IFS= read -r f; do
                [ -f "/data/$f" ] && [ ! -L "/data/$f" ] || { echo "WARN: not in the archive, skipped: $f"; continue; }
                cat "$f" >"/data/$f"; rm -f "/data/$f-wal" "/data/$f-shm" "/data/$f-journal"
            done </tmp/list'
    done

    chmod 600 "$snap_env"
    chown --reference="$ROOT" "$snap_env"   # not the old host's uid
    ln "$snap_env" "$ROOT/.env"             # atomic, fails if .env appeared meanwhile
    RECOVER_DONE=1
    log "recover OK (${RECOVER_KEYS[*]}) — next: make up, make smoke"
}

case "${1:-run}" in
    run)     cmd_run ;;
    offsite) cmd_offsite ;;
    db)      cmd_db ;;
    restore) cmd_restore ;;
    test)    cmd_test ;;
    recover) cmd_recover "${2:-}" ;;
    *)       echo "usage: $0 [run|db|offsite|restore|test|recover [snapshot-id]]" >&2; exit 2 ;;
esac
