# eigenstack Makefile
# Usage: make <target>

.PHONY: verify up down restart logs status backup offsite restore add-service remove-service update

## Validate the stack config (the agent/CI check; does not touch running services)
verify:
	docker compose config --quiet
	@echo "✅ compose config OK"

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

## Pull latest images
update:
	docker compose pull
	docker compose up -d

## Backup Vaultwarden + n8n volumes, then push offsite (see scripts/backup.sh)
## Run with sudo — needs /etc/eigenstack/restic.env. Services are stopped briefly.
backup:
	bash scripts/backup.sh

## Push backups/ + .env offsite via restic (Backblaze B2)
## Requires /etc/eigenstack/restic.env — see README "Offsite backup"
offsite:
	bash scripts/restic-offsite.sh

## Restore latest offsite snapshot into restore-test/
restore:
	bash scripts/restic-restore.sh

## Add a new service interactively (compose block + Traefik labels)
add-service:
	bash scripts/add-service.sh

## Remove a service interactively (block + unused volume declaration)
remove-service:
	bash scripts/remove-service.sh
