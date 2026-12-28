#!/usr/bin/env bash
# Another version of a product of your own: get the image, start it, check it, go back by itself if it does not work.
# Usage: make release NAME=app VERSION=1.4.0      (on the server; no sudo; also the way back: VERSION=<old>)
# Needs `image: <image>:${APP_VERSION}` in the compose file and APP_VERSION=… in .env (docs/own-product.md).
# Only the containers with this image are replaced. The data is never rolled back.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
die() { echo "❌ $*" >&2; exit 1; }

name="${1:-}" new="${2:-}"
[[ "$name" =~ ^[a-z][a-z0-9_-]*$ ]] && [[ "$new" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*(@sha256:[0-9a-f]{64})?$ ]] \
    || die "usage: make release NAME=<name> VERSION=<image tag>"
var="$(tr 'a-z-' 'A-Z_' <<<"$name")_VERSION"
unset "$var"   # a value in the shell would win over .env
[ "$(grep -c "^$var=" .env 2>/dev/null)" = 1 ] || die "want exactly one line $var=<image tag> in .env"
old="$(sed -n "s/^$var=//p" .env)"
[ "$old" != "$new" ] || die "$name is already set to $new"

images() {   # one line per service: "<service> <image>"
    docker compose config --format json | python3 -I -c '
import json, sys
for name, service in json.load(sys.stdin)["services"].items():
    print(name, service.get("image", "-"))' | sort
}
now="$(images)"
next="$(export "$var=$new"; images)"
changed="$(comm -13 <(echo "$now") <(echo "$next"))"
[ -n "$changed" ] || die "no service has \${$var} in its image"
mapfile -t services < <(cut -d' ' -f1 <<<"$changed")

# a backup would start the services again in the middle of the change, and archive half of it
[ ! -r backups/.lock ] || flock -n backups/.lock true || die "a backup is running, try again when it is done"

mapfile -t wanted < <(cut -d' ' -f2 <<<"$changed" | sort -u)
for image in "${wanted[@]}"; do
    docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image" || die "cannot get $image; nothing was changed"
done

set_version() { sed -i "s#^$var=.*#$var=$1#" .env; }
start_and_check() {
    docker compose up -d --wait --wait-timeout 180 "${services[@]}" && WAIT="${WAIT:-30}" bash scripts/smoke.sh "${services[@]}"
}

# also after Ctrl-C or a lost SSH session
go_back() {
    trap '' HUP INT TERM PIPE
    set +e
    # nobody listens any more: Compose stops half way if it cannot write
    echo "❌ $name $new does not work, its last lines:" 2>/dev/null || exec >/dev/null 2>&1
    docker compose logs --tail 20 "${services[@]}"
    echo "== back to $old"
    set_version "$old"
    if start_and_check; then echo "❌ $name $new was not released, $old runs again. Changes that $new made to the data stay."
    else echo "❌ $name $new was not released, and $old does not work either: docker compose logs ${services[*]}"; fi
    exit 1
}

echo "== $name $old → $new (${services[*]})"
trap go_back EXIT
set_version "$new"
start_and_check
trap - EXIT
echo "✅ $name $new is released. Back: make release NAME=$name VERSION=$old"
