.PHONY: help up down restart logs ps backup test lint

BACKUP_DEST ?= ./backups
BACKUP_KEEP ?= 7

help:  ## Show available commands
	@grep -E '^[a-z]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

up:  ## Build and start the stack
	docker compose up -d --build

down:  ## Stop the stack (volumes are kept)
	docker compose down

restart:  ## Restart all services
	docker compose restart

logs:  ## Follow logs of all services
	docker compose logs -f --tail=100

ps:  ## Show service status
	docker compose ps

backup:  ## Back up all volumes (BACKUP_DEST, BACKUP_KEEP)
	./scripts/backup-volumes.sh --dest $(BACKUP_DEST) --keep $(BACKUP_KEEP) --pause

test:  ## Run the backup/restore test suite (no Docker needed)
	./tests/test-backup.sh

lint:  ## ShellCheck all scripts and validate the compose file
	shellcheck --severity=style scripts/*.sh tests/*.sh
	docker compose --env-file .env.example config --quiet
