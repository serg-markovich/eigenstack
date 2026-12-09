#!/usr/bin/env bash
# Interactive scaffolder for a new Compose service behind Traefik.
# Appends a service block to docker-compose.yml, hints the env var in
# .env.example, and validates the compose file. Never touches .env or git.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE="$ROOT/docker-compose.yml"
ENV_EXAMPLE="$ROOT/.env.example"

ask() {
    read -r -p "$1" ans
    echo "$ans"
}

name=$(ask "Service name (e.g. jellyfin): ")
[ -n "$name" ] || { echo "Aborted: empty name"; exit 1; }
if grep -q "^  $name:" "$COMPOSE"; then
    echo "ERROR: service '$name' already exists in docker-compose.yml" >&2
    exit 1
fi

image=$(ask "Image[:tag] (pin a version, e.g. nginx:1.27): ")
[ -n "$image" ] || { echo "Aborted: empty image"; exit 1; }
port=$(ask "Internal container port (e.g. 8080): ")
[ -n "$port" ] || { echo "Aborted: empty port"; exit 1; }
domain=$(grep -E '^BASE_DOMAIN=' "$ENV_EXAMPLE" | head -1 | cut -d= -f2)
host=$(ask "Public host [${name}.${domain}]: ")
host=${host:-${name}.${domain}}
vol=$(ask "Data volume <name>:<path-in-container> (Enter to skip): ")

env_var="$(echo "$name" | tr '[:lower:]-' '[:upper:]_')_HOST"

{
    echo ""
    echo "  # ---------------------------------------------------------------------------"
    echo "  # $name — added by scripts/add-service.sh"
    echo "  # ---------------------------------------------------------------------------"
    echo "  $name:"
    echo "    image: $image"
    echo "    container_name: eigenstack-$name"
    echo "    restart: unless-stopped"
    echo "    logging: *default-logging"
    echo "    networks:"
    echo "      - eigen-web"
    if [ -n "$vol" ]; then
        echo "    volumes:"
        echo "      - $vol"
    fi
    echo "    environment:"
    echo "      - TZ=\${TZ}"
    echo "    labels:"
    echo "      - \"traefik.enable=true\""
    # shellcheck disable=SC2016  # literal ${VAR} is intended: Compose expands it
    printf '      - "traefik.http.routers.%s.rule=Host(`${%s}`)"\n' "$name" "$env_var"
    echo "      - \"traefik.http.routers.$name.tls=true\""
    echo "      - \"traefik.http.routers.$name.tls.certresolver=le\""
    echo "      - \"traefik.http.routers.$name.entrypoints=websecure\""
    echo "      - \"traefik.http.routers.$name.service=$name\""
    echo "      - \"traefik.http.services.$name.loadbalancer.server.port=$port\""
    echo "    security_opt:"
    echo "      - no-new-privileges:true"
} >> "$COMPOSE"

if [ -n "$vol" ] && [[ "$vol" != /* && "$vol" != .* ]]; then
    sed -i "/^volumes:/a\\  ${vol%%:*}:" "$COMPOSE"
fi

echo "# $env_var=$host  # set the real value in .env (added by add-service.sh)" >> "$ENV_EXAMPLE"

docker compose -f "$COMPOSE" config --quiet

echo ""
echo "Added service '$name' to docker-compose.yml."
echo "Next steps:"
echo "  1. Add '$env_var=$host' to .env (server) — it is NOT set automatically."
echo "  2. DNS: wildcard *.${domain} already resolves — nothing to do if so."
echo "  3. make up"
