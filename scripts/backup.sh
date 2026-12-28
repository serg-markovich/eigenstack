#!/usr/bin/env bash
# Backups: compose volumes -> backups/*.tar -> restic offsite storage, plus restore tests and recovery.
#
#   backup.sh [run]   stop volume owners, archive every volume, restart, prune, offsite, ping
#   backup.sh offsite push backups/ + .env to restic and apply retention
#   backup.sh restore unpack the latest snapshot into restore-test/ (never touches live volumes)
#   backup.sh test    restore the latest snapshot into isolated throw-away containers,
#                     check health + SQLite integrity, tear down, ping HEALTHCHECKS_RESTORE_URL
#   backup.sh recover [snapshot-id]
#                     fill a FRESH install (.env + live volumes) from a snapshot, default `latest`;
#                     refuses if .env exists, the stack runs or a volume has data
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
# WHOLE `run` chain (/fail otherwise); HEALTHCHECKS_RESTORE_URL the same for `test`.
# RESTIC_OPTION (optional, same file): one `-o` value for every restic call, e.g. 'rclone.program=ssh user@host'
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="${RESTIC_ENV:-/etc/eigenstack/restic.env}"
BACKUP_DIR="$ROOT/backups"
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

# every call below goes through this; without RESTIC_OPTION it is plain restic
restic() { command restic ${RESTIC_OPTION:+-o "$RESTIC_OPTION"} "$@"; }

lock() {
    mkdir -p "$BACKUP_DIR"
    exec 9>"$BACKUP_DIR/.lock"
    flock -n 9 || die "another backup/test is already running"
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

    local -a keys=() vols=()
    local key vol owners
    while read -r key vol owners; do
        keys+=("$key"); vols+=("$vol")
        [ "$owners" = "-" ] && continue
        local s
        for s in ${owners//,/ }; do
            [[ " ${SERVICES[*]:-} " == *" $s "* ]] || SERVICES+=("$s")
        done
    done < <(docker compose config --format json | discover)
    [ "${#keys[@]}" -gt 0 ] || die "no named volumes found in docker-compose.yml"
    log "volumes: ${keys[*]}; services stopped meanwhile: ${SERVICES[*]:-none}"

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

    local ts i out
    ts=$(date +%Y%m%d-%H%M%S)

    if [ "${#SERVICES[@]}" -gt 0 ]; then
        log "stopping ${SERVICES[*]}"
        docker compose stop "${SERVICES[@]}"
    fi

    for i in "${!keys[@]}"; do
        out="$BACKUP_DIR/${keys[$i]}-${ts}.tar"
        log "archiving volume ${vols[$i]} -> $(basename "$out")"
        docker run --rm -v "${vols[$i]}":/data:ro -v "$BACKUP_DIR":/backups alpine:3 \
            tar cf "/backups/$(basename "$out")" -C /data .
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

# --- offsite -----------------------------------------------------------------
# `&&`, not two lines: callers may use `restic_push || …`, which turns off set -e inside the function
restic_push() {
    restic backup "$BACKUP_DIR" "$ROOT/.env" \
        && restic forget --keep-daily 7 --keep-weekly 5 --keep-monthly 6 --prune
}

cmd_offsite() {
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    restic_push || { ping_hc "${HEALTHCHECKS_URL:-}" "/fail"; die "offsite upload failed"; }
    ping_hc "${HEALTHCHECKS_URL:-}" ""
    log "Offsite backup done."
}

# --- restore -----------------------------------------------------------------
cmd_restore() {
    load_env
    local dest="$ROOT/restore-test"
    mkdir -p "$dest"
    restic restore latest --target "$dest"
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
# backed-up volumes: no labels (not routed by Traefik), no ports, no container_name, only an
# internal network, restart off, only named volumes (fresh copies owned by the test project).
# args: project  owner-services(csv)  volume-keys(csv); stdin: compose config JSON
build_test_config() {
    python3 -I -c '
import json, sys
project, owners, keys = sys.argv[1], sys.argv[2].split(","), set(sys.argv[3].split(","))
cfg = json.load(sys.stdin)
out = {"name": project, "services": {}, "networks": {"rt": {"internal": True}},
       "volumes": {k: {} for k in sorted(keys)}}
for name in owners:
    svc = dict(cfg["services"][name])
    for drop in ("container_name", "ports", "expose", "labels", "depends_on", "links", "networks", "restart"):
        svc.pop(drop, None)
    svc["networks"] = {"rt": None}
    svc["restart"] = "no"
    svc["volumes"] = [m for m in svc.get("volumes") or [] if m.get("type") == "volume" and m.get("source") in keys]
    out["services"][name] = svc
json.dump(out, sys.stdout)
' "$@"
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
    restic restore latest --target "$TEST_WORK/snap" >/dev/null
    local snap_backups="$TEST_WORK/snap$BACKUP_DIR" snap_env="$TEST_WORK/snap$ROOT/.env"
    [ -d "$snap_backups" ] || die "snapshot has no $BACKUP_DIR"
    [ -r "$snap_env" ] || die "snapshot has no .env (needed for N8N_ENCRYPTION_KEY etc.)"

    local -a keys=() owners=()
    local key vol own s
    while read -r key vol own; do
        keys+=("$key")
        [ "$own" = "-" ] && continue
        for s in ${own//,/ }; do
            [[ " ${owners[*]:-} " == *" $s "* ]] || owners+=("$s")
        done
    done < <(docker compose config --format json | discover)
    [ "${#keys[@]}" -gt 0 ] || die "no named volumes found in docker-compose.yml"
    [ "${#owners[@]}" -gt 0 ] || die "no services use the backed-up volumes"

    local keys_csv owners_csv
    keys_csv=$(IFS=,; echo "${keys[*]}")
    owners_csv=$(IFS=,; echo "${owners[*]}")
    # restored .env = the secrets as they were at backup time
    docker compose --env-file "$snap_env" config --format json \
        | build_test_config "$TEST_PROJECT" "$owners_csv" "$keys_csv" >"$TEST_FILE"

    log "creating isolated copies: services ${owners[*]}"
    docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" up --no-start >/dev/null

    local latest
    for key in "${keys[@]}"; do
        latest=$(newest_archive "$snap_backups" "$key")
        [ -n "$latest" ] || die "no archive for volume '$key' in the latest snapshot"
        log "restoring $(basename "$latest") -> ${TEST_PROJECT}_${key}"
        docker run --rm -v "${TEST_PROJECT}_${key}":/data -v "$snap_backups":/in:ro alpine:3 \
            tar xf "/in/$(basename "$latest")" -C /data
        mkdir -p "$TEST_WORK/x/$key"
        tar xf "$latest" -C "$TEST_WORK/x/$key"
        sqlite_check "$TEST_WORK/x/$key" || die "SQLite integrity check failed for '$key'"
    done

    log "starting isolated copies (waiting for health)"
    docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" up -d --wait --wait-timeout 180
    sleep "${TEST_SETTLE:-10}"   # services without a healthcheck only count as "running": catch crash loops
    local running
    running=$(docker compose -p "$TEST_PROJECT" -f "$TEST_FILE" ps --status running -q | wc -l)
    [ "$running" -eq "${#owners[@]}" ] || die "only $running of ${#owners[@]} test containers are running"

    ping_hc "${HEALTHCHECKS_RESTORE_URL:-}" ""
    log "restore test OK (${keys[*]})"
}

# --- recover -----------------------------------------------------------------
# stdin: `restic snapshots --json <id>`; stdout, one per line: id, time, repo path on the old host, old hostname
snapshot_info() {
    python3 -I -c '
import json, sys
snaps = json.load(sys.stdin) or []
if len(snaps) != 1:
    sys.exit("expected exactly one snapshot, found %d" % len(snaps))
snap = snaps[0]
paths = snap.get("paths") or []
roots = [p[:-len("/.env")] for p in paths if p.endswith("/.env") and p[:-len("/.env")] + "/backups" in paths]
if not roots:
    sys.exit("the snapshot was not made by backup.sh (no backups/ + .env): %s" % paths)
print(snap["id"], snap["time"], roots[0], snap.get("hostname", "?"), sep="\n")
'
}

RECOVER_KEYS=() RECOVER_VOLS=() RECOVER_FILLED=() RECOVER_WORK="" RECOVER_DONE=""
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

# recover_check <env-file>: sets RECOVER_KEYS/RECOVER_VOLS, dies unless this is a fresh install. Changes nothing.
recover_check() {
    local key vol running
    if [ -e "$ROOT/.env" ] || [ -L "$ROOT/.env" ]; then
        die "refusing: $ROOT/.env exists — recover only fills a fresh install"
    fi
    running=$(docker compose --env-file "$1" ps -q)
    [ -z "$running" ] || die "refusing: containers of this stack are running (see: docker compose ls)"

    RECOVER_KEYS=() RECOVER_VOLS=()
    while read -r key vol _; do
        RECOVER_KEYS+=("$key"); RECOVER_VOLS+=("$vol")
    done < <(docker compose --env-file "$1" config --format json | discover)
    [ "${#RECOVER_KEYS[@]}" -gt 0 ] || die "no named volumes found in docker-compose.yml"

    for vol in "${RECOVER_VOLS[@]}"; do recover_check_volume "$vol"; done
}

recover_exit() {
    local rc=$?
    set +e
    [ -n "$RECOVER_WORK" ] && rm -rf "$RECOVER_WORK"
    [ -n "$RECOVER_DONE" ] && return   # not $rc: it is 0 after SIGTERM or a lost SSH session (SIGHUP)
    if [ "${#RECOVER_FILLED[@]}" -eq 0 ]; then
        log "recover FAILED (exit $rc): this run changed neither .env nor any volume"
    else
        log "recover FAILED (exit $rc) half way: .env was not written, do not start the stack."
        log "These volumes were empty before and now hold restored, maybe partial data: ${RECOVER_FILLED[*]}"
        log "To try again, remove them by hand first: docker volume rm ${RECOVER_FILLED[*]}"
    fi
}

# Order: check -> download -> check again with the restored .env -> verify every archive -> check again -> volumes -> .env last,
# so an existing .env always means a complete restore.
cmd_recover() {
    local want="${1:-latest}"
    [[ "$want" =~ ^(latest|[0-9a-f]{8,64})$ ]] || die "'$want' is not a snapshot ID (8-64 hex digits) or 'latest'"
    load_env
    type -P restic >/dev/null || die "restic is not installed"
    cd "$ROOT"
    trap recover_exit EXIT
    recover_check .env.example   # cheap refusal before the download
    lock

    local info
    local -a snap
    info=$(restic snapshots --json "$want" | snapshot_info) || die "cannot use snapshot '$want'"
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
    # COMPOSE_FILE can point to any stack, even a remote one
    local compose_vars
    compose_vars=$(grep -aoE '^[[:space:]]*(export[[:space:]]+)?COMPOSE_[A-Z_]+' "$snap_env" | tr -s '[:space:]' ' ' || true)
    [ -z "$compose_vars" ] || log "WARN: the restored .env changes what Compose runs; check it before 'make up': $compose_vars"

    recover_check "$snap_env"   # the restored .env may change volume names, and the download took time

    local i f key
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
        [[ " ${RECOVER_KEYS[*]} " == *" $key "* ]] || log "WARN: not restored, no such volume in docker-compose.yml: $(basename "$f")"
    done

    recover_check "$snap_env"   # verifying took time as well
    local project
    project=$(docker compose --env-file "$snap_env" config --format json \
        | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["name"])')
    for i in "${!RECOVER_KEYS[@]}"; do
        log "restoring $(basename "${archives[$i]}") -> volume ${RECOVER_VOLS[$i]}"
        recover_check_volume "${RECOVER_VOLS[$i]}"   # filling the previous one took time
        # labels as Compose sets them, so `make up` adopts the volume without a warning
        docker volume create --label "com.docker.compose.project=$project" \
            --label "com.docker.compose.volume=${RECOVER_KEYS[$i]}" "${RECOVER_VOLS[$i]}" >/dev/null
        RECOVER_FILLED+=("${RECOVER_VOLS[$i]}")
        docker run --rm -v "${RECOVER_VOLS[$i]}":/data -v "$snap_backups":/in:ro alpine:3 \
            tar xf "/in/$(basename "${archives[$i]}")" -C /data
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
    restore) cmd_restore ;;
    test)    cmd_test ;;
    recover) cmd_recover "${2:-}" ;;
    *)       echo "usage: $0 [run|offsite|restore|test|recover [snapshot-id]]" >&2; exit 2 ;;
esac
