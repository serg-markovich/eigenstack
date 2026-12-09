#!/usr/bin/env bash
# Offsite backup: push backups/ + .env to a restic repository (Backblaze B2).
# Credentials live in /etc/eigenstack/restic.env (chmod 600, root-only) —
# see README "Offsite backup". Restic encrypts everything client-side.
# Optional dead-man switch: set HEALTHCHECKS_URL in the same env file and the
# script pings it on success / /fail on error (healthchecks.io emails you
# when pings stop).
set -euo pipefail

ENV_FILE="${RESTIC_ENV:-/etc/eigenstack/restic.env}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ ! -r "$ENV_FILE" ]; then
    echo "ERROR: cannot read $ENV_FILE — see README 'Offsite backup' setup." >&2
    exit 1
fi

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

ping_hc() {
    # NO_HC_PING=1: called from backup.sh, which pings after the whole chain
    [ -n "${NO_HC_PING:-}" ] && return 0
    [ -z "${HEALTHCHECKS_URL:-}" ] && return 0
    curl -fsS -m 10 "${HEALTHCHECKS_URL}${1}" >/dev/null 2>&1 || true
}
trap 'ping_hc "/fail"' ERR

restic backup "$ROOT/backups" "$ROOT/.env"
restic forget --keep-daily 7 --keep-weekly 5 --keep-monthly 6 --prune
ping_hc ""
echo "Offsite backup done."
