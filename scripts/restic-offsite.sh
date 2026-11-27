#!/usr/bin/env bash
# Offsite backup: push backups/ + .env to a restic repository (Backblaze B2).
# Credentials live in /etc/eigenstack/restic.env (chmod 600, root-only) —
# see README "Offsite backup". Restic encrypts everything client-side.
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

restic backup "$ROOT/backups" "$ROOT/.env"
restic forget --keep-daily 7 --keep-weekly 5 --keep-monthly 6 --prune
echo "Offsite backup done."
