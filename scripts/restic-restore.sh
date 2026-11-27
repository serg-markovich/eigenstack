#!/usr/bin/env bash
# Restore drill: unpack the latest offsite snapshot into restore-test/.
# Never touches live volumes — run monthly and verify the contents.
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

DEST="$ROOT/restore-test"
mkdir -p "$DEST"
restic restore latest --target "$DEST"
echo "Restored to $DEST — verify contents, then delete the folder."
