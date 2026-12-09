#!/usr/bin/env bash
# Nightly backup: Vaultwarden + n8n volumes -> backups/*.tar -> restic offsite.
# Run as root (cron): reads /etc/eigenstack/restic.env, talks to Docker.
#   0 3 * * * /bin/bash /path/to/eigenstack/scripts/backup.sh >> /path/to/eigenstack/backups/backup.log 2>&1
# (docs/host-setup.md §7 installs this line with the real path)
# Safety: services are stopped only while the archives are written, and the
# EXIT trap ALWAYS starts them again, even if tar/restic fails.
# Healthchecks: pinged on success of the WHOLE chain, /fail otherwise
# (HEALTHCHECKS_URL from the restic env file).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_FILE="${RESTIC_ENV:-/etc/eigenstack/restic.env}"
BACKUP_DIR="$ROOT/backups"
SERVICES=(vaultwarden n8n)       # compose services that own a data volume
VOLUMES=(vaultwarden-data n8n-data)
PROJECT=eigenstack               # compose `name:` — volumes are <project>_<volume>
KEEP_DAYS=7

cd "$ROOT"
mkdir -p "$BACKUP_DIR"

if [ -r "$ENV_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . "$ENV_FILE"
    set +a
fi

log() { echo "$(date -Is) $*"; }

ping_hc() {
    [ -z "${HEALTHCHECKS_URL:-}" ] && return 0
    curl -fsS -m 10 "${HEALTHCHECKS_URL}${1}" >/dev/null 2>&1 || true
}

# Always bring services back; report failure to healthchecks.
on_exit() {
    local rc=$?
    log "restoring services"
    docker compose start "${SERVICES[@]}" || log "ERROR: could not start services!"
    if [ "$rc" -ne 0 ]; then
        log "backup FAILED (exit $rc)"
        ping_hc "/fail"
    fi
}
trap on_exit EXIT

ts=$(date +%Y%m%d-%H%M%S)

log "stopping ${SERVICES[*]}"
docker compose stop "${SERVICES[@]}"

for i in "${!SERVICES[@]}"; do
    name="${SERVICES[$i]}"
    vol="${PROJECT}_${VOLUMES[$i]}"
    out="$BACKUP_DIR/${name}-${ts}.tar"
    log "archiving volume $vol -> $(basename "$out")"
    docker run --rm -v "$vol":/data:ro -v "$BACKUP_DIR":/backups alpine:3 \
        tar cf "/backups/$(basename "$out")" -C /data .
    # sanity: readable archive with content
    [ -s "$out" ] || { log "ERROR: $out is empty"; exit 1; }
    tar tf "$out" >/dev/null || { log "ERROR: $out is not a valid tar"; exit 1; }
done

# services back up before the (slow) upload
docker compose start "${SERVICES[@]}"

log "removing local archives older than ${KEEP_DAYS} days"
find "$BACKUP_DIR" -maxdepth 1 -type f \( -name 'vaultwarden-*.tar*' -o -name 'n8n-*.tar*' -o -name 'vaultwarden-*.sqlite3' \) \
    -mtime +"$KEEP_DAYS" -delete

log "offsite upload (restic)"
NO_HC_PING=1 bash "$ROOT/scripts/restic-offsite.sh"

ping_hc ""
log "backup OK"
