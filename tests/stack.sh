#!/usr/bin/env bash
# The real stack, started for real, with a local certificate authority (Pebble) instead of Let's Encrypt.
# It takes ports 80/443, writes to /etc/hosts and DELETES the containers and volumes of the stack: only for a throw-away
# machine (test VM: docs/test-vm.md, or a CI runner). It refuses without EIGEN_STACK_TEST=1 or where a stack is installed.
# Usage: EIGEN_STACK_TEST=1 tests/stack.sh [full | single | product | upgrade [git-ref]]
#   full     new install, users, backup, restore test, loss of everything, recovery (default)
#   single   the same with Vaultwarden alone (COMPOSE_FILE in .env), then n8n is added and removed again
#   product  an example product of one's own (tests/stack-product: API, worker, Redis, PostgreSQL, uploaded files):
#            made from docs/product-template.yml: releases, backup, hourly copy, restore test, a damaged table, loss of
#            everything, recovery
#   upgrade  start an older version (default: the newest tag) with data and a workflow, back it up, switch to this tree,
#            check both, then go back to the old version with that backup (docs/updating.md §3)
# KEEP=1 leaves the stack and its folder for a look afterwards.
# Needs: docker, python3, openssl, curl, sudo, restic; htpasswd for `full` and `single`; git with tags for `upgrade`.
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
CLIENT="$SRC/tests/stack-client.py"
PEBBLE=ghcr.io/letsencrypt/pebble:2.10.3@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef
DOMAIN=eigen.test
HOSTS_LINE="127.0.0.1 vault.$DOMAIN n8n.$DOMAIN app.$DOMAIN # eigenstack-test"
WORK=""

die()  { echo "❌ $*" >&2; exit 1; }
ok()   { echo "✅ $*"; }
step() { echo; echo "=== [${SECONDS}s] $*"; }
# quiet <command...>: the output matters only when the command fails
quiet() { "$@" >"$WORK/out" 2>&1 || { tail -40 "$WORK/out"; die "failed: $*"; }; }
status() { curl -s -o /dev/null -m 10 -w '%{http_code}' "$@" || true; }

guard() {
    [ "${EIGEN_STACK_TEST:-}" = 1 ] || die "this deletes the stack of the machine it runs on; throw-away machines only: EIGEN_STACK_TEST=1 $0"
    local found
    for found in "$SRC/.env" "$SRC/docker-compose.override.yml" /etc/eigenstack; do
        [ ! -e "$found" ] || die "refusing: $found exists, this looks like a real server"
    done
    found="$(docker ps -aq --filter label=com.docker.compose.project=eigenstack; docker ps -aq --filter name=eigenstack-
             docker volume ls -q --filter name=eigenstack_)"
    [ -z "$found" ] || die "refusing: containers or volumes of eigenstack exist here"
    found="$(ports_in_use -l)"
    [ -z "$found" ] || die "ports 80/443 are taken: $found"
}

# ports_in_use <-l listening programs | -a connections too>
ports_in_use() { sudo ss -Htnp "$1" '( sport = :80 or sport = :443 )'; }

finish() {
    local rc=$?
    set +e
    if [ "$rc" -ne 0 ] && [ -f "$WORK/stack/.env" ]; then
        echo; echo "=== state at the failure"
        echo "ports 80/443:"; ports_in_use -a
        docker compose ps -a
        docker compose logs --tail 15 2>&1 | cut -c1-250
    fi
    if [ "${KEEP:-}" = 1 ]; then
        echo "kept: $WORK/stack (SSL_CERT_FILE=$WORK/ca.pem)"
    else
        [ ! -f "$WORK/stack/docker-compose.yml" ] || COMPOSE_FILE=docker-compose.yml:docker-compose.override.yml docker compose down -v --remove-orphans >/dev/null 2>&1
        # volumes of the example product, which the default set does not know; the guard made sure that there were none before
        docker volume ls -q --filter name=eigenstack_ | xargs -r docker volume rm >/dev/null
        sudo sed -i '/# eigenstack-test$/d' /etc/hosts 2>/dev/null || true   # not possible where /etc/hosts is a mount
        sudo rm -rf "$WORK"
    fi
    # shellcheck disable=SC2015  # echo does not fail
    [ "$rc" -eq 0 ] && echo "✅ passed in ${SECONDS}s" || echo "❌ failed after ${SECONDS}s"
}

# The stack runs from a copy, so nothing is written into the repo. Uncommitted changes of tracked files are included.
use_this_tree() { (cd "$SRC" && git ls-files -z | tar -c --null -T -) | tar -x -C "$WORK/stack"; }
remove_tree()   { git -C "$SRC" ls-tree -r -z --name-only "$1" | xargs -0 rm -f; }   # not .env, backups, logs
use_old_tree()  { git -C "$SRC" archive "$1" | tar -x -C "$WORK/stack"; }

# Pebble validates for real: it opens http://<host>/.well-known/... through Traefik. One profile, because with several
# Pebble picks one at random, and smoke.sh refuses its 6-day certificates.
test_ca() {
    mkdir -p "$WORK/pebble"
    cat >"$WORK/pebble/config.json" <<'JSON'
{"pebble": {"listenAddress": "0.0.0.0:14000", "managementListenAddress": "0.0.0.0:15000",
  "certificate": "test/certs/localhost/cert.pem", "privateKey": "test/certs/localhost/key.pem",
  "httpPort": 80, "tlsPort": 443,
  "profiles": {"default": {"description": "90 days", "validityPeriod": 7776000}}}}
JSON
    local id
    id="$(docker create "$PEBBLE")"
    docker cp -q "$id:/test/certs/pebble.minica.pem" "$WORK/pebble/minica.pem"
    docker rm "$id" >/dev/null
    chmod -R a+rX "$WORK/pebble"
    cat >"$WORK/stack/docker-compose.override.yml" <<YAML
networks:
  eigen-test:
    name: eigen-test
services:
  traefik:
    depends_on:
      pebble: {condition: service_healthy}
    environment: [LEGO_CA_CERTIFICATES=/pebble.pem]
    networks:
      eigen-test:
        aliases: [vault.$DOMAIN, n8n.$DOMAIN, app.$DOMAIN]
    volumes: ["$WORK/pebble/traefik.yml:/traefik.yml:ro", "$WORK/pebble/minica.pem:/pebble.pem:ro"]
  pebble:
    image: $PEBBLE
    networks: [eigen-test]
    environment: [PEBBLE_VA_NOSLEEP=1, PEBBLE_WFE_NONCEREJECT=0]
    volumes: ["$WORK/pebble/config.json:/test/config/pebble-config.json:ro"]
    ports: ["127.0.0.1:15000:15000"]
    healthcheck: {test: [CMD, /app, -help], interval: 5s}
YAML
}

# the static Traefik config of the tree in use, with the address of the test CA
point_to_test_ca() {
    sed 's#https://acme-v02.api.letsencrypt.org/directory#https://pebble:14000/dir#' traefik/traefik.yml >"$WORK/pebble/traefik.yml"
    grep -q 'pebble:14000' "$WORK/pebble/traefik.yml" || die "caServer not found in traefik/traefik.yml"
}

# Every new Pebble container is a new authority. Only this test trusts them: curl, openssl and python read SSL_CERT_FILE.
# The earlier ones stay trusted, because Traefik keeps their certificates in acme.json.
trust_test_ca() {
    curl -sk --retry 20 --retry-delay 1 --retry-connrefused -m 10 https://127.0.0.1:15000/roots/0 >"$WORK/root.pem"
    openssl x509 -in "$WORK/root.pem" -noout || die "no root certificate from Pebble"
    cat "$WORK/root.pem" >>"$WORK/ca.pem"
    export SSL_CERT_FILE="$WORK/ca.pem"
}

smoke() { make smoke | grep -vE '^bash|waiting for' || die "make smoke is red"; }

n8n_secret_readable() {
    grep -q "$1" <<<"$(docker compose exec -T n8n n8n export:credentials --all --decrypted 2>/dev/null </dev/null)" \
        || die "n8n cannot decrypt '$1': wrong N8N_ENCRYPTION_KEY or lost data"
}

isolation() {
    step "isolation"
    local vault_ip code
    vault_ip="$(docker inspect -f '{{(index .NetworkSettings.Networks "eigen-vaultwarden").IPAddress}}' eigenstack-vaultwarden)"
    docker exec eigenstack-traefik wget -q -T 5 -O /dev/null "http://$vault_ip/alive" || die "Traefik cannot reach Vaultwarden (check of the check)"
    ! docker exec eigenstack-n8n wget -q -T 4 -O /dev/null "http://$vault_ip/alive" 2>/dev/null || die "n8n can reach Vaultwarden by address"
    ! docker exec eigenstack-n8n wget -q -T 4 -O /dev/null http://vaultwarden/alive 2>/dev/null || die "n8n can reach Vaultwarden by name"
    ok "n8n cannot reach Vaultwarden, Traefik can"

    # the dashboard rule matches every host, so on 443 it would answer 401 or 200 to this one
    code="$(status -H 'Host: other.test' "https://vault.$DOMAIN/dashboard/")"
    [ "$code" = 404 ] || die "443 answers $code for an unknown host, dashboard public?"
    [ "$(docker port eigenstack-traefik 8081)" = 127.0.0.1:8081 ] || die "dashboard is not on the loopback only"
    [ "$(status http://127.0.0.1:8081/dashboard/)" = 401 ] || die "dashboard without a password"
    [ "$(status -u "admin:$1" http://127.0.0.1:8081/dashboard/)" = 200 ] || die "dashboard password from make init does not work"
    ok "dashboard only on the loopback, with the password of make init"
}

admin_page_off() {
    python3 "$CLIENT" admin-off || die "Vaultwarden /admin is on"
}

# restic commands of this test itself, with the credentials backup.sh uses
repo() { sudo env RESTIC_REPOSITORY="$WORK/repo" RESTIC_PASSWORD=stack-test restic "$@"; }
new_repo() { # [more lines for restic.env]
    printf '%s\n' "RESTIC_REPOSITORY=$WORK/repo" RESTIC_PASSWORD=stack-test "$@" >"$WORK/restic.env"
    repo init -q
}
snapshots() { repo snapshots --json | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))'; }
as_root() { sudo env RESTIC_ENV="$WORK/restic.env" "$@"; }

# shellcheck disable=SC2024  # both files belong to the user who runs the test
log_like_cron() { sudo tee -a backups/backup.log <"$WORK/out" >/dev/null; }

# the report reads what the cron jobs write into backups/backup.log
report() { # <host...>
    local host certificates=()
    for host in "$@"; do certificates+=("Zertifikat für $host.$DOMAIN gültig"); done
    step "report for the client"
    # shellcheck disable=SC2024
    sudo env SSL_CERT_FILE="$WORK/ca.pem" make -s report >"$WORK/report"
    local want secret
    for want in 'Wiederherstellungstest: zuletzt' 'Tägliche Sicherung: zuletzt' 'Stündliche Kopie der Datenbanken: zuletzt' \
        'Alle [0-9]+ Dienste laufen' "${certificates[@]}"; do
        grep -qE "in Ordnung: $want" "$WORK/report" || { cat "$WORK/report"; die "report: '$want' is missing"; }
    done
    for secret in N8N_ENCRYPTION_KEY TRAEFIK_DASHBOARD_AUTH; do
        secret="$(sed -n "s/^$secret=//p" .env)"
        ! grep -qF -- "$secret" "$WORK/report" || die "the report contains a secret"
    done
    ! grep -E '([0-9]{1,3}\.){3}[0-9]{1,3}' "$WORK/report" || die "the report contains an IP address"
    ok "report matches the server"
}

first_users() {
    local admin_password
    step "first users"
    admin_page_off
    make vault-admin-on >"$WORK/admin.out" 2>&1 || { cat "$WORK/admin.out"; die "vault-admin-on"; }
    admin_password="$(sed -n 's/.*is on, password: //p' "$WORK/admin.out")"
    python3 "$CLIENT" users "$admin_password"
    quiet make vault-admin-off
    admin_page_off
}

lose_and_recover() { # needs two entries of the client
    step "loss of volumes, .env and local backups, then recovery"
    python3 "$CLIENT" check 2
    quiet as_root make db-backup       # newer than the last daily snapshot
    mv .env "$WORK/env.lost"
    docker compose --env-file "$WORK/env.lost" down -v >/dev/null 2>&1
    sudo rm -rf backups traefik/certs
    local start=$SECONDS
    quiet as_root make recover
    cp "$WORK/out" "$WORK/recover.out"
    grep -E 'recover OK|on top|WARN' "$WORK/out"
    sudo cmp .env "$WORK/env.lost" || die ".env differs after the recovery"
    [ "$(stat -c '%a %U' .env)" = "600 $(id -un)" ] || die ".env has the wrong mode or owner"
    quiet make up
    trust_test_ca; smoke
    ok "back after $((SECONDS - start))s"
    python3 "$CLIENT" check 2
}

cmd_full() {
    step "new install"
    use_this_tree; test_ca; point_to_test_ca
    make init "DOMAIN=$DOMAIN" >"$WORK/init.out"
    local dashboard_password before
    dashboard_password="$(sed -n 's/.*user admin, password \([^ ]*\).*/\1/p' "$WORK/init.out")"
    quiet make up
    trust_test_ca; smoke

    isolation "$dashboard_password"

    first_users

    step "n8n runner"
    before="$(docker compose config --format json | python3 -c 'import json, sys
print(*{s["image"].split(":")[1].split("-")[0] for s in json.load(sys.stdin)["services"].values() if s["image"].startswith("n8nio/")})')"
    [[ "$before" != *" "* ]] || die "n8n and its runner have different versions: $before"
    [ "$(docker network inspect -f '{{.Internal}} {{range .Containers}}{{.Name}} {{end}}' eigen-n8n-runner | tr ' ' '\n' | sort | xargs)" \
        = "eigenstack-n8n eigenstack-n8n-runner true" ] || die "eigen-n8n-runner is not a network of n8n and its runner only"
    ! grep -qF "$(sed -n 's/^N8N_ENCRYPTION_KEY=//p' .env)" <<<"$(docker inspect -f '{{.Config.Env}}' eigenstack-n8n-runner)" \
        || die "the runner container has the encryption key"
    python3 "$CLIENT" workflow
    python3 "$CLIENT" run
    python3 "$CLIENT" runner "$(sed -n 's/^N8N_ENCRYPTION_KEY=//p' .env)"

    step "backup, append-only: nothing in the repository may disappear"
    new_repo RESTIC_APPEND_ONLY=1
    python3 "$CLIENT" add 1
    quiet as_root make backup; log_like_cron
    python3 "$CLIENT" run              # the backup stopped n8n: the runner must find it again
    sudo find "$WORK/repo" -type f ! -path '*/locks/*' | sort >"$WORK/before"
    python3 "$CLIENT" add 2            # only in the hourly database copy
    quiet as_root make db-backup; log_like_cron
    quiet as_root make offsite
    before="$(sudo find "$WORK/repo" -type f ! -path '*/locks/*' | sort | comm -13 - "$WORK/before")"
    [ -z "$before" ] || die "append-only, but deleted: $before"
    [ "$(snapshots)" = 3 ] || die "want 3 snapshots, got $(snapshots)"
    ok "3 snapshots, all files still there"

    step "restore test"
    quiet as_root make restore-test; log_like_cron
    grep -E 'sqlite .*: ok|restore test OK' "$WORK/out"
    [ -z "$(docker ps -aq --filter name=eigenrt-)" ] || die "restore test left containers"
    report vault n8n

    lose_and_recover
    n8n_secret_readable stack-secret-1; n8n_secret_readable stack-secret-2
    ok "n8n decrypts both credentials"
    python3 "$CLIENT" run
    admin_page_off

    step "without append-only old snapshots are deleted"
    sed -i /APPEND_ONLY/d "$WORK/restic.env"
    before="$(snapshots)"
    quiet as_root make offsite
    # one was added: without a deletion there would be one more than before
    [ "$(snapshots)" -le "$before" ] || die "retention deleted nothing: the append-only check above proves nothing"
    ok "retention deletes old snapshots"
}

choose() { # <compose files, separated by colons>: the choice of services in .env
    sed -i /^COMPOSE_FILE=/d .env
    echo "COMPOSE_FILE=$1:docker-compose.override.yml" >>.env
}

running() { # <service...>: exactly these containers of the stack run, next to the base and the test CA
    local want got
    want="$(printf '%s\n' pebble socket-proxy traefik "$@" | sort | xargs)"
    got="$(docker ps --filter label=com.docker.compose.project=eigenstack --format '{{.Label "com.docker.compose.service"}}' | sort | xargs)"
    [ "$got" = "$want" ] || die "want these containers: $want; got: $got"
    ok "running: $got"
}

# only services and certificates: disk and memory of the test machine do not matter
alert_quiet() {
    as_root ALERT_ENV=/nonexistent STATE_FILE="$WORK/health.state" bash scripts/health-alert.sh >"$WORK/out" 2>&1 || true
    ! grep -E 'Service|TLS|Docker|Cannot' "$WORK/out" || die "health-alert.sh reports a problem"
    grep -qE 'all checks OK|usage' "$WORK/out" || { cat "$WORK/out"; die "health-alert.sh did not run"; }
    ok "health alert: nothing about services or certificates"
}

cmd_single() {
    export N8N=0   # for the client
    local base=compose.core.yml:compose.vaultwarden.yml
    step "new install, Vaultwarden alone"
    use_this_tree; test_ca; point_to_test_ca
    quiet make init "DOMAIN=$DOMAIN"
    choose "$base"
    quiet make up
    trust_test_ca; smoke
    running vaultwarden
    alert_quiet
    first_users

    step "backup and restore test"
    new_repo
    python3 "$CLIENT" add 1
    quiet as_root make backup; log_like_cron
    python3 "$CLIENT" add 2
    quiet as_root make db-backup; log_like_cron
    quiet as_root make restore-test; log_like_cron
    grep -E 'sqlite .*: ok|restore test OK' "$WORK/out"
    report vault
    lose_and_recover
    ! grep -q 'changes what Compose runs' "$WORK/recover.out" || die "recover warns about a normal choice of services"
    running vaultwarden

    step "n8n added"
    choose "$base:compose.n8n.yml"
    quiet make up; smoke
    running vaultwarden n8n n8n-runner
    quiet as_root make restore-test     # the newest backup is from before n8n: its own choice counts
    python3 "$CLIENT" check 2

    step "n8n removed"
    choose "$base"
    quiet make up; smoke
    running vaultwarden
    docker volume inspect eigenstack_n8n-data >/dev/null || die "the data of n8n is gone"
    alert_quiet
    python3 "$CLIENT" check 2
}

app_add() { # <name>: a row in PostgreSQL, a job for the worker through Redis, an uploaded file
    for _ in $(seq 30); do      # the daily backup stopped it: Traefik needs a moment to see that it is healthy again
        [ "$(status "https://app.$DOMAIN/healthz")" != 200 ] || break
        sleep 1
    done
    curl -sf -m 10 -X POST --data-binary "$1" "https://app.$DOMAIN/items" >/dev/null || die "the product does not accept '$1'"
}
app_check() { # <rows> <files>
    local got=""
    for _ in $(seq 30); do
        got="$(curl -s -m 10 "https://app.$DOMAIN/items" || true)"
        [ "$got" != "rows=$1 done=$1 files=$2" ] || { ok "product: $got"; return; }
        sleep 1
    done
    die "product: want rows=$1 done=$1 files=$2, got $got"
}
app_version() { # <tag>: in .env and in both containers
    local got
    got="$(sed -n 's/^APP_VERSION=//p' .env) $(docker inspect -f '{{.Config.Image}}' eigenstack-app eigenstack-app-worker | sed 's/.*://' | xargs)"
    [ "$got" = "$1 $1 $1" ] || die "want version $1 in .env, API and worker; got $got"
    ok "version $1 runs"
}
db() { docker compose exec -T app-db psql -XAt -v ON_ERROR_STOP=1 -U app -d "${2:-app}" -c "$1" </dev/null; }
# fails <text that explains it> <command...>
fails() {
    local want="$1"; shift
    ! "$@" >"$WORK/out" 2>&1 || die "should fail: $*"
    grep -q -- "$want" "$WORK/out" || { tail -20 "$WORK/out"; die "failed, but not because of '$want': $*"; }
    ok "fails as it should: $(grep -m1 -- "$want" "$WORK/out" | cut -d' ' -f2-)"
}
newest_snapshot() { # <path in it>
    repo snapshots --json | python3 -c 'import json, sys
print([s["id"][:12] for s in json.load(sys.stdin) if sys.argv[1] in s["paths"]][-1])' "$1"
}

cmd_product() {
    step "new install, the product alone"
    use_this_tree; test_ca; point_to_test_ca
    # the report asks git which files are not part of the repo
    (git init -q . && git add -A && git -c user.name=test -c user.email=test@example.test commit -qm test) || die "git"
    sed 's/<name>/app/g; s/<NAME>/APP/g; s/<image>/eigenstack-test-app/; s/<port>/8000/g; s#<health path>#/healthz#g
        s#<worker command>#"python", "-u", "/app.py", "worker"#' "$SRC/docs/product-template.yml" >compose.app.yml
    ! grep -vE '^ *#' compose.app.yml | grep '<[a-zA-Z ]*>' || die "placeholders are left in compose.app.yml"
    cp compose.app.yml "$WORK/compose.app.yml"
    quiet docker build -t eigenstack-test-app:1 "$SRC/tests/stack-product"
    docker tag eigenstack-test-app:1 eigenstack-test-app:2
    printf 'FROM eigenstack-test-app:1\nENV BROKEN=1\n' | quiet docker build -t eigenstack-test-app:broken -
    quiet make init "DOMAIN=$DOMAIN"
    printf '%s\n' "APP_HOST=app.$DOMAIN" APP_VERSION=1 "APP_DB_PASSWORD=stack-test'quote" >>.env
    choose compose.core.yml:compose.app.yml
    quiet make up
    trust_test_ca; smoke
    running app app-worker app-db app-redis

    step "releases"
    local db_start
    db_start="$(docker inspect -f '{{.State.StartedAt}}' eigenstack-app-db)"
    quiet make release NAME=app VERSION=2
    app_version 2
    fails 'broken was not released, 2 runs again' make release NAME=app VERSION=broken
    grep -q 'migration failed' "$WORK/out" || die "release does not show why the new version failed"
    app_version 2
    fails 'nothing was changed' make release NAME=app VERSION=missing
    app_version 2
    quiet make release NAME=app VERSION=1
    app_version 1

    step "backup, hourly copy, restore test"
    new_repo
    db "create table ledger as select i, repeat(md5(i::text), 20) as line from generate_series(1, 2000) i" >/dev/null
    app_add first; app_check 1 1
    quiet as_root make backup; log_like_cron
    [ "$(docker inspect -f '{{.State.StartedAt}}' eigenstack-app-db)" = "$db_start" ] || die "the release or the backup stopped PostgreSQL"
    ok "PostgreSQL ran through all of it"
    app_add second; app_check 2 2      # the row is only in the hourly copy, the file is in none
    # new since the daily archive: a role and a database that belongs to it
    db "create role reader login password 'x'" >/dev/null
    db "create database \"Second db\" owner reader" >/dev/null
    db "create table t as select 7 as x" "Second db" >/dev/null
    quiet as_root make db-backup; log_like_cron
    grep -q 'database copy OK (3)' "$WORK/out" || { cat "$WORK/out"; die "want app, postgres and 'Second db' in the hourly copy"; }
    quiet as_root make restore-test; log_like_cron
    grep -E 'every table is readable|restore test OK' "$WORK/out" || die "PostgreSQL was not read"
    [ -z "$(docker ps -aq --filter name=eigenrt-)" ] || die "restore test left containers"
    report app
    grep -q 'PostgreSQL ließen sich vollständig lesen' "$WORK/report" || die "report: nothing about the databases"
    grep 'compose.app.yml' "$WORK/report" || die "report does not name the own compose file"
    local good good_db
    good="$(newest_snapshot "$PWD/.env")"; good_db="$(newest_snapshot "$PWD/backups/db")"

    step "a damaged table"
    local file
    file="$(db "select current_setting('data_directory') || '/' || pg_relation_filepath('ledger')")"
    quiet docker compose stop app-db
    docker run --rm --volumes-from eigenstack-app-db alpine:3 sh -c \
        "head -c 4096 /dev/urandom | dd of='$file' bs=8192 seek=3 conv=notrunc 2>/dev/null"
    quiet docker compose start app-db
    app_check 2 2                      # nobody notices: the product does not read this table
    fails 'cannot copy the PostgreSQL databases' as_root make db-backup; log_like_cron
    quiet as_root make backup; log_like_cron
    fails 'has data that cannot be read' as_root make restore-test; log_like_cron
    # shellcheck disable=SC2024
    sudo make -s report >"$WORK/report"
    grep 'handeln: Wiederherstellungstest ist zuletzt fehlgeschlagen' "$WORK/report" || die "report: the damage is missing"
    grep 'handeln: Stündliche Kopie der Datenbanken ist zuletzt fehlgeschlagen' "$WORK/report" || die "report: the failed copy is missing"

    step "loss of everything, recovery from before the damage"
    mv .env "$WORK/env.lost"
    docker compose --env-file "$WORK/env.lost" down -v >/dev/null 2>&1
    sudo rm -rf backups traefik/certs compose.app.yml
    quiet as_root env "DB_SNAPSHOT=$good_db" make recover "SNAPSHOT=$good"
    grep -E 'recover OK|on top|own compose|WARN' "$WORK/out"
    [ -z "$(docker ps -aq --filter name=eigenstack-recover)" ] || die "recover left a container"
    cmp compose.app.yml "$WORK/compose.app.yml" || die "compose.app.yml is not back"
    quiet make up
    trust_test_ca; smoke
    running app app-worker app-db app-redis
    app_check 2 1
    [ "$(db "select count(*), sum(length(line)) from ledger")" = "2000|1280000" ] || die "ledger is not complete"
    [ "$(db "select x from t" "Second db")" = 7 ] || die "the database from the hourly copy is missing"
    [ "$(db "select rolcanlogin from pg_roles where rolname = 'reader'")" = t ] || die "the new role is missing"
    app_add third; app_check 3 2
    quiet as_root make backup
    quiet as_root make restore-test
    ok "backup and restore test work again"
}

cmd_upgrade() {
    local old="${1:-}"
    [ -n "$old" ] || old="$(git -C "$SRC" describe --tags --abbrev=0 --match 'v*')"
    step "old version: $old"
    use_old_tree "$old"; test_ca; point_to_test_ca
    # the last three are only for v1.2.0
    (umask 077; cat >.env) <<ENV
VAULTWARDEN_HOST=vault.$DOMAIN
N8N_HOST=n8n.$DOMAIN
VAULTWARDEN_ADMIN_TOKEN=stack-test-admin
N8N_ENCRYPTION_KEY=stack-test-key-0123456789
TRAEFIK_DASHBOARD_AUTH=admin:\$\$2y\$\$05\$\$abc
TZ=Europe/Berlin
BASE_DOMAIN=$DOMAIN
TRAEFIK_DASHBOARD_HOST=traefik.$DOMAIN
ACME_EMAIL=admin@$DOMAIN
ENV
    # as `make up` does since v2.1.0: without the token the n8n runner never becomes healthy
    if grep -q '^runner-token:' Makefile; then quiet make runner-token; fi
    mkdir -p logs/traefik; touch logs/traefik/access.log
    quiet docker compose up -d --wait --wait-timeout 180
    trust_test_ca
    python3 "$CLIENT" users stack-test-admin
    python3 "$CLIENT" add 1
    python3 "$CLIENT" workflow
    python3 "$CLIENT" run

    step "backup with the old version"
    new_repo
    quiet as_root make backup
    cp -p .env .env.old

    step "upgrade to this tree"
    remove_tree "$old"
    use_this_tree; point_to_test_ca
    # docs/updating.md §2: the new images on a copy of the data, before the update. v1.2.0 named its archives differently
    [ "$old" = v1.2.0 ] || quiet as_root make restore-test
    quiet make update
    quiet make vault-admin-off
    # the config is mounted as a file: a container that Compose did not recreate still has the old one
    quiet docker compose restart traefik
    smoke
    python3 "$CLIENT" check 1
    n8n_secret_readable stack-secret-1
    ok "n8n decrypts the credential"
    python3 "$CLIENT" run
    admin_page_off

    step "back to $old with the backup"
    python3 "$CLIENT" add 2            # newer than the backup, so it must be gone afterwards
    quiet docker compose down
    git -C "$SRC" ls-files -z | xargs -0 rm -f
    use_old_tree "$old"; point_to_test_ca
    cp -p .env.old .env
    local service archive
    for service in vaultwarden n8n; do
        archive="$(find backups -maxdepth 1 -name "$service-*.tar" -printf '%f\n' | sort | tail -1)"
        [ -n "$archive" ] || die "no archive of $service"
        quiet docker volume rm "eigenstack_$service-data"
        quiet docker compose create "$service"      # makes the empty volume
        quiet docker run --rm -v "eigenstack_$service-data:/data" -v "$PWD/backups:/in:ro" alpine:3 tar xf "/in/$archive" -C /data
    done
    quiet docker compose up -d --wait --wait-timeout 180
    trust_test_ca
    python3 "$CLIENT" check 1
    n8n_secret_readable stack-secret-1
    python3 "$CLIENT" run
    ok "$old runs again with the data of the backup"
}

main() {
    guard
    local mode="${1:-full}"
    case "$mode" in full|single|product|upgrade) ;; *) sed -n '5,12s/^# //p' "$0" >&2; exit 2 ;; esac
    WORK="$(mktemp -d)"; chmod 755 "$WORK"; mkdir "$WORK/stack"; cd "$WORK/stack"
    trap finish EXIT
    echo "$HOSTS_LINE" | sudo tee -a /etc/hosts >/dev/null
    "cmd_$mode" "${@:2}"
}

main "$@"
