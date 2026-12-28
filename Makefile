# eigenstack Makefile
# Usage: make <target>

.PHONY: init runner-token vault-admin-on vault-admin-off db-backup verify lint test release up down restart logs status smoke backup offsite restore restore-test recover host-audit report update

## New install: write .env from .env.example with random secrets. Refuses if .env exists
init:
	@bash scripts/init.sh "$(DOMAIN)"

## Add the secret of the n8n runner to an .env from before it existed (part of up, restart and update)
runner-token:
	@bash scripts/init.sh runner-token

## Vaultwarden /admin page, needed only to invite users
vault-admin-on:
	@bash scripts/vault-admin.sh on
vault-admin-off:
	@bash scripts/vault-admin.sh off

## Validate the stack config (the agent/CI check; does not touch running services)
## the chosen set, the base with each single service file, and the templates for new services
verify:
	docker compose config --quiet
	@set -e; for f in $(filter-out compose.core.yml,$(wildcard compose.*.yml)); do \
		COMPOSE_FILE=compose.core.yml:$$f docker compose config --quiet; echo "✅ $$f works alone"; done
	@set -e; for f in docs/service-template.yml docs/product-template.yml; do \
		sed 's/<name>/example/g; s/<NAME>/EXAMPLE/g; s/<version>/1/; s/<image>/example/; s/<port>/80/g; s#<health path>#/#g; s/<worker command>/"true"/' $$f \
		| EXAMPLE_HOST=example.test EXAMPLE_VERSION=1 EXAMPLE_DB_PASSWORD=x docker compose -f compose.core.yml -f - config --quiet; \
		echo "✅ $$f"; done
	@echo "✅ compose config OK"

## Shellcheck all scripts with the pinned version (same image locally and in CI; bump tag + digest together)
SHELLCHECK_IMAGE := koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149
lint:
	docker run --rm --network none -v "$(CURDIR):/mnt:ro" -w /mnt $(SHELLCHECK_IMAGE) scripts/*.sh tests/*.sh
	@echo "✅ shellcheck OK"

## Script tests with mocked docker/restic/curl (tests/). Runs in a throw-away container:
## no network, no Docker socket, repo read-only — never touches the stack or the host
TEST_IMAGE := python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7
test:
	docker run --rm --network none --cap-drop ALL --security-opt no-new-privileges \
		-e EIGEN_TEST_SANDBOX=1 -v "$(CURDIR):/src:ro" $(TEST_IMAGE) bash /src/tests/run.sh

## Start the chosen services, remove containers of services that are no longer chosen (their volumes stay)
up: runner-token
	docker compose up -d --remove-orphans
	@echo "✅ eigenstack is up"
	@make status

## Stop all services
down:
	docker compose down --remove-orphans
	@echo "⏹️  eigenstack is down"

## Restart all services
restart: runner-token
	docker compose down --remove-orphans && docker compose up -d

## Follow logs (all services)
logs:
	docker compose logs -f

## Show running containers
status:
	docker compose ps

## Post-update smoke test (read-only): image tags = compose, healthy, 0 restarts, no log errors,
## HTTPS + cert + redirect per host, no Traefik 5xx, fail2ban log format. SINCE=30m for the logs.
smoke:
	bash scripts/smoke.sh

## Pull pinned images, recreate changed services, delete images no container uses
## (old versions are never removed by Docker; n8n alone is ~2 GB per version)
update: runner-token
	docker compose pull
	docker compose up -d --remove-orphans
	docker image prune -af

## Another version of a product of your own, with a check and an automatic way back (docs/own-product.md)
## make release NAME=app VERSION=1.4.0
release:
	@bash scripts/release.sh "$(NAME)" "$(VERSION)"

## Back up every compose volume, then push offsite (see scripts/backup.sh)
## Run with sudo — needs /etc/eigenstack/restic.env. Services with files are stopped briefly, PostgreSQL is not.
backup:
	bash scripts/backup.sh

## Copy the live SQLite and PostgreSQL databases and push them offsite (hourly cron; stops nothing; run with sudo)
db-backup:
	bash scripts/backup.sh db

## Push backups/ + .env offsite via restic (offsite storage)
## Requires /etc/eigenstack/restic.env — see README "Offsite backup"
offsite:
	bash scripts/backup.sh offsite

## Restore latest offsite snapshot into restore-test/
restore:
	bash scripts/backup.sh restore

## Restore the latest snapshot into isolated throw-away containers, check them, tear down
## Run with sudo — does not stop or touch the live services
restore-test:
	bash scripts/backup.sh test

## Fill a FRESH install (.env + volumes) from an offsite snapshot; refuses if .env or volume data exist
## Run with sudo. SNAPSHOT=<id> picks a snapshot (default: latest)
recover:
	bash scripts/backup.sh recover $(SNAPSHOT)

## Report for the owner of the server: short German text along the STABIL letters (read-only, sends nothing; run with sudo)
## To a file: sudo make -s report > bericht.txt
report:
	@bash scripts/report.sh

## Audit the host against docs/host-setup.md (read-only; run with sudo)
host-audit:
	bash scripts/host-audit.sh

