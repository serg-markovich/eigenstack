# eigenstack Makefile
# Usage: make <target>

.PHONY: verify lint test up down restart logs status smoke backup offsite restore restore-test host-audit add-service remove-service update

## Validate the stack config (the agent/CI check; does not touch running services)
verify:
	docker compose config --quiet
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

## Start all services
up:
	docker compose up -d
	@echo "✅ eigenstack is up"
	@make status

## Stop all services
down:
	docker compose down
	@echo "⏹️  eigenstack is down"

## Restart all services
restart:
	docker compose down && docker compose up -d

## Follow logs (all services)
logs:
	docker compose logs -f

## Show running containers
status:
	docker compose ps

## Post-update smoke test (read-only): image tags = compose, healthy, 0 restarts, no log errors,
## HTTPS + cert + redirect per host, no Traefik 5xx, fail2ban log format. SINCE=30m for the log window.
smoke:
	bash scripts/smoke.sh

## Pull pinned images, recreate changed services, delete images no container uses
## (old versions are never removed by Docker; n8n alone is ~2 GB per version)
update:
	docker compose pull
	docker compose up -d
	docker image prune -af

## Back up every compose volume, then push offsite (see scripts/backup.sh)
## Run with sudo — needs /etc/eigenstack/restic.env. Services are stopped briefly.
backup:
	bash scripts/backup.sh

## Push backups/ + .env offsite via restic (Backblaze B2)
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

## Audit the host against docs/host-setup.md (read-only; run with sudo)
host-audit:
	bash scripts/host-audit.sh

## Add a new service interactively (compose block + Traefik labels)
add-service:
	bash scripts/add-service.sh

## Remove a service interactively (block + unused volume declaration)
remove-service:
	bash scripts/remove-service.sh
