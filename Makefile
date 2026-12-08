# eigenstack Makefile
# Usage: make <target>

.PHONY: verify up down restart logs status backup offsite restore add-service remove-service setup-local update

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

## Local dev setup (run once)
## Requires: mkcert (sudo apt install mkcert)
setup-local:
	@echo "📦 Installing mkcert CA..."
	mkcert -install
	@echo "🔐 Generating local certificates..."
	mkdir -p certs traefik/dynamic
	mkcert -cert-file certs/local.crt -key-file certs/local.key \
		eigenstack.local *.eigenstack.local
	@echo "🌐 Adding /etc/hosts entries..."
	grep -q "eigenstack.local" /etc/hosts || echo "127.0.0.1 eigenstack.local traefik.eigenstack.local vault.eigenstack.local whoami.eigenstack.local" | sudo tee -a /etc/hosts
	@echo "✅ Local setup complete. Run: make up"

## Backup Vaultwarden + n8n data (full volumes)
## Keeps the last 7 days of backups.
backup:
	@mkdir -p backups
	@echo "💾 Backing up Vaultwarden (full /data)..."
	@docker compose stop vaultwarden
	@echo "💾 Backing up n8n..."
	@docker compose stop n8n
	@timestamp=$$(date +%Y%m%d-%H%M%S); \
	docker run --rm -v eigenstack_vaultwarden-data:/data:ro -v $(CURDIR)/backups:/backups alpine \
		tar czf /backups/vaultwarden-$$timestamp.tar.gz -C /data .; \
	docker run --rm -v eigenstack_n8n-data:/data:ro -v $(CURDIR)/backups:/backups alpine \
		tar czf /backups/n8n-$$timestamp.tar.gz -C /data .
	@docker compose up -d vaultwarden n8n
	@echo "🗑️  Removing backups older than 7 days..."
	@find backups -name 'vaultwarden-*.tar.gz' -type f -mtime +7 -delete
	@find backups -name 'vaultwarden-*.sqlite3' -type f -mtime +7 -delete
	@find backups -name 'n8n-*.tar.gz' -type f -mtime +7 -delete
	@echo "✅ Backup saved to backups/"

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
