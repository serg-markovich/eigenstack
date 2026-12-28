#!/usr/bin/env bash
# scripts/init.sh and scripts/vault-admin.sh with mocked docker, openssl, htpasswd.
# shellcheck disable=SC2016  # mock bodies are single-quoted on purpose: they expand when the mock runs
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

setup() {
    R="$T/repo"
    cp "$REPO/.env.example" "$R/"
    mock openssl 'echo x >>"$T/rand"; echo "random$(wc -l <"$T/rand" | tr -d " ")"'
    mock htpasswd 'echo "admin:\$2y\$05\$hash/of.$(cat)"; sleep 0.05; echo'   # the real one ends with an empty line
    # shellcheck disable=SC2317
    mock docker '
case "$*" in
  *"vaultwarden hash") read -r -p "Password: " a; read -r -p "Confirm Password: " b; [ "$a" = "$b" ] || exit 1
     echo "ADMIN_TOKEN='"'"'\$argon2id\$v=19\$m=65540,t=3,p=4\$salt+/\$hash+/'"'"'" ;;
  *"config --format json") echo "{\"services\":{\"vaultwarden\":{\"environment\":{\"DOMAIN\":\"https://vault.x.test\"}}}}" ;;
  *"exec -T"*) cat >/dev/null; [ -n "${SAVED_TOKEN:-}" ] ;;
esac'
}
init() { rc=0; bash "$R/scripts/init.sh" "$@" >"$T/out" 2>&1 || rc=$?; }
value() { sed -n "s/^$1=//p" "$R/.env"; }

case_init_ok() {
    setup; init cloud.example.de
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "mode 600" [ "$(stat -c %a "$R/.env")" = 600 ]
    expect "hosts" [ "$(value VAULTWARDEN_HOST) $(value N8N_HOST)" = "vault.cloud.example.de n8n.cloud.example.de" ]
    expect "random key" has "$R/.env" '^N8N_ENCRYPTION_KEY=random[0-9]+$'
    expect "dollar signs doubled" [ "$(value TRAEFIK_DASHBOARD_AUTH)" = 'admin:$$2y$$05$$hash/of.random1' ]
    expect "password shown once" has "$T/out" 'password random1 '
    expect "password not in the process list" has_not "$CALLS" 'htpasswd.*random'
    expect "admin page off" [ -z "$(value VAULTWARDEN_ADMIN_TOKEN)" ]
    expect "nothing left to fill in" has_not "$T/out" 'by hand'
    expect "no container touched" has_not "$CALLS" '^docker'
}

case_init_new_placeholder() {
    setup; printf 'APP_HOST=app.yourdomain.de\nAPP_KEY=changeme_generate_with_openssl\nAPP_LICENSE=changeme' >>"$R/.env.example"
    init example.de
    expect "host" [ "$(value APP_HOST)" = app.example.de ]
    expect "own random value" [ "$(value APP_KEY)" != "$(value N8N_ENCRYPTION_KEY)" ]
    expect "last line without newline kept" [ "$(value APP_LICENSE)" = changeme ]
    expect "names what is left" has "$T/out" 'by hand: APP_LICENSE'
}

case_init_refuses() {
    setup; echo keep >"$R/.env"; init example.de
    expect "exit 1" [ "$rc" -eq 1 ]
    expect "untouched" [ "$(cat "$R/.env")" = keep ]
    rm "$R/.env"
    local d
    for d in "" https://example.de example 'a b.de' 'x.de;id' yourdomain; do
        init "$d"
        expect "'$d' refused" [ "$rc" -eq 1 ]
        expect "'$d' wrote nothing" [ ! -e "$R/.env" ]
    done
}

case_runner_token() {
    setup; init runner-token
    expect "no .env: exit 0" [ "$rc" -eq 0 ]
    expect "no .env: none written" [ ! -e "$R/.env" ]
    printf 'N8N_ENCRYPTION_KEY=keep\nTZ=x' >"$R/.env"; chmod 600 "$R/.env"      # no newline at the end
    init runner-token
    expect "added" has "$R/.env" '^N8N_RUNNERS_AUTH_TOKEN=random[0-9]+$'
    expect "other lines kept" [ "$(value N8N_ENCRYPTION_KEY) $(value TZ)" = "keep x" ]
    expect "mode kept" [ "$(stat -c %a "$R/.env")" = 600 ]
    expect "token not shown" has_not "$T/out" random
    cp "$R/.env" "$T/before"; init runner-token
    expect "an existing token stays" cmp "$R/.env" "$T/before"
    echo 'N8N_RUNNERS_AUTH_TOKEN=' >"$R/.env"; init runner-token
    expect "an empty one is filled" has "$R/.env" '^N8N_RUNNERS_AUTH_TOKEN=random[0-9]+$'
}

admin() { rc=0; bash "$R/scripts/vault-admin.sh" "$@" >"$T/out" 2>&1 || rc=$?; }

case_admin() {
    setup; init example.de; admin on
    expect "exit 0" [ "$rc" -eq 0 ]
    expect "quoted hash" [ "$(value VAULTWARDEN_ADMIN_TOKEN)" = "'\$argon2id\$v=19\$m=65540,t=3,p=4\$salt+/\$hash+/'" ]
    expect "only Vaultwarden recreated" has "$CALLS" '^docker compose up -d --wait vaultwarden$'
    expect "address and password" has "$T/out" 'https://vault.x.test/admin is on, password: random'
    expect "mode kept" [ "$(stat -c %a "$R/.env")" = 600 ]
    expect "other lines kept" [ "$(value N8N_HOST)" = n8n.example.de ]
    admin off
    expect "off: exit 0" [ "$rc" -eq 0 ]
    expect "off: token empty" has "$R/.env" '^VAULTWARDEN_ADMIN_TOKEN=$'
    expect "leaves stdin alone" [ "$(printf 'next\n' | { bash "$R/scripts/vault-admin.sh" off >/dev/null 2>&1; cat; })" = next ]
    SAVED_TOKEN=1 admin off
    expect "token saved in config.json → error" [ "$rc" -eq 1 ]
    expect "says why" has "$T/out" 'still on: /data/config.json'
}

run_case "init: hosts, secrets, mode 600" case_init_ok
run_case "init: placeholders of a new service" case_init_new_placeholder
run_case "init: .env exists or bad domain → refused" case_init_refuses
run_case "init runner-token: adds only a missing one" case_runner_token
run_case "vault-admin: on → hash in .env, off → empty" case_admin
summary
