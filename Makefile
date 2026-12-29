SHELL := /bin/bash

.PHONY: help doctor build pull up up-release deploy-release down restart ps logs deploy upgrade backup restore clean config psql user-create user-reset rotate-master-key encrypt-secrets project-create

COMPOSE := docker compose
SERVICE ?= veiraforge
BACKUP_DIR ?= ./backup

help: ## Show this help
	@grep -E '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | sort

doctor: ## Check .env and this host before starting, and say what's wrong (changes nothing)
	@./doctor.sh

build: ## Build the veiraforge/worker images from ../veiraforge (does not touch postgres)
	$(COMPOSE) build veiraforge worker

pull: ## Pull the base images this stack doesn't build itself (postgres only)
	$(COMPOSE) pull postgres

up: ## Start the stack, building veiraforge/worker from source first (never a stale/absent ghcr.io pull)
	$(MAKE) build
	$(COMPOSE) up -d

up-release: ## Start the stack from the images GitHub publishes to ghcr.io (IMAGE_TAG in .env), building nothing
	$(COMPOSE) pull veiraforge worker postgres
	$(COMPOSE) up -d --no-build

deploy-release: ## Move to the published images of IMAGE_TAG, recreating only veiraforge/worker; backs up first (SKIP_BACKUP=1 to skip)
	@# The new version upgrades the database when it starts: a dump taken
	@# just before is the way back.
	@[ -n "$(SKIP_BACKUP)" ] || $(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) backup
	$(COMPOSE) pull veiraforge worker
	$(COMPOSE) up -d --no-build --no-deps veiraforge worker

down: ## Stop the stack
	$(COMPOSE) down

restart: ## Restart all services in place
	$(COMPOSE) restart

ps: ## Show service status
	$(COMPOSE) ps

logs: ## Tail logs; SERVICE=worker make logs for one service, default is all
	$(COMPOSE) logs -f --tail=200 $(SERVICE)

deploy: ## Rebuild veiraforge/worker from source and recreate only what changed; backs up first (SKIP_BACKUP=1 to skip)
	$(MAKE) build
	@[ -n "$(SKIP_BACKUP)" ] || ! $(COMPOSE) ps --status running -q postgres | grep -q . || $(MAKE) --no-print-directory -f $(firstword $(MAKEFILE_LIST)) backup
	$(COMPOSE) up -d --no-deps veiraforge worker

upgrade: deploy ## Alias for deploy (kept for anyone used to `make upgrade` from the other repos)

config: ## Validate docker-compose.yml and the resolved .env substitutions, without starting anything
	$(COMPOSE) config -q

backup: ## Dump the Postgres database to $(BACKUP_DIR)/veiraforge-<timestamp>.sql (local only, never off-box)
	@# Readable by this user only (password hashes, sealed secrets), and
	@# named as a backup only once pg_dump has finished.
	@mkdir -p $(BACKUP_DIR) && chmod 700 $(BACKUP_DIR)
	@umask 077; f=$(BACKUP_DIR)/veiraforge-$$(date +%Y%m%d%H%M%S).sql; \
	if $(COMPOSE) exec -T postgres pg_dump -U veiraforge veiraforge > "$$f.partial" && [ -s "$$f.partial" ]; then \
		mv "$$f.partial" "$$f" && echo "Backed up to $$f"; \
	else rm -f "$$f.partial"; echo "Backup failed: nothing written." >&2; exit 1; fi
	@# BACKUP_KEEP=N (make's or .env's): only the newest N dumps stay; unset keeps all.
	@keep="$(BACKUP_KEEP)"; [ -n "$$keep" ] || keep=$$(sed -n 's/^BACKUP_KEEP=//p' .env 2>/dev/null | tail -n 1 | tr -d '[:space:]"'); \
	case "$$keep" in ""|0|*[!0-9]*) ;; *) \
		ls -1 $(BACKUP_DIR)/veiraforge-*.sql 2>/dev/null | sort -r | tail -n +$$((keep + 1)) | \
		while read -r old; do rm -f "$$old" && echo "Removed old backup $$old"; done ;; \
	esac

restore: ## Replace the database with a dump from make backup: make restore FILE=backup/veiraforge-<timestamp>.sql
	@test -f "$(FILE)" || { echo "Usage: make restore FILE=backup/veiraforge-<timestamp>.sql"; exit 1; }
	@read -r -p "This replaces veiraforge's whole database with $(FILE) (the current one is dumped first). Type restore to go on: " answer; [ "$$answer" = restore ] || { echo "Not restored."; exit 1; }
	$(MAKE) backup
	$(COMPOSE) stop veiraforge worker
	@# Dropping and making the database takes the cluster's superuser: a new
	@# install's veiraforge role isn't one (postgres-init/), an older
	@# install's is and has no other.
	$(COMPOSE) exec -T postgres sh -c 'su=veiraforge; psql -U "$$POSTGRES_USER" -d postgres -Atc "select 1" >/dev/null 2>&1 && su="$$POSTGRES_USER"; psql -U "$$su" -d postgres -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS veiraforge WITH (FORCE)" -c "CREATE DATABASE veiraforge OWNER veiraforge"'
	$(COMPOSE) exec -T postgres psql -U veiraforge -d veiraforge -v ON_ERROR_STOP=1 -q -o /dev/null < "$(FILE)"
	$(COMPOSE) start veiraforge worker

clean: ## Stop the stack and remove its containers, networks and orphans (keeps the postgres-data volume)
	$(COMPOSE) down --remove-orphans

psql: ## Open a psql shell on the bundled Postgres
	$(COMPOSE) exec postgres psql -U veiraforge veiraforge

user-create: ## Bootstrap a dashboard login: make user-create EMAIL=... PASSWORD=... [ADMIN=1] (the first one needs ADMIN=1)
	$(COMPOSE) exec veiraforge /veiraforge user create -email "$(EMAIL)" -password "$(PASSWORD)"$(if $(ADMIN), -admin)

user-reset: ## Forgotten password (e.g. the only admin): make user-reset EMAIL=...; asks for the new one, ends its sessions
	@test -n "$(EMAIL)" || { echo "usage: make user-reset EMAIL=you@example.com"; exit 2; }
	@read -s -p "New password: " pw; echo; printf '%s\n' "$$pw" | $(COMPOSE) exec -T veiraforge /veiraforge user set-password -email "$(EMAIL)"

rotate-master-key: ## New VEIRAFORGE_MASTER_KEY: stops veiraforge/worker, re-encrypts every stored secret, prints the new key for .env
	@command -v openssl >/dev/null || { echo "needs openssl"; exit 2; }
	$(COMPOSE) stop veiraforge worker
	@key=$$(openssl rand -hex 32); \
	printf '%s\n' "$$key" | $(COMPOSE) run --rm -T --no-deps veiraforge master-key rotate && \
	printf '\nNew key: %s\nPut it in .env as VEIRAFORGE_MASTER_KEY now (keep the old one until a backup made with the new one exists), then start the stack again (make up-release or make up).\n' "$$key"

encrypt-secrets: ## After first setting VEIRAFORGE_MASTER_KEY: encrypt the secrets saved before it, which stay in the clear until saved again
	$(COMPOSE) stop veiraforge worker
	$(COMPOSE) run --rm -T --no-deps veiraforge master-key encrypt
	@echo "Start the stack again (make up-release or make up)."

project-create: ## Register a project: make project-create NAME=... PLATFORM=... REPO=owner/repo [CLONE_URL=...]
	$(COMPOSE) exec veiraforge /veiraforge project create -name "$(NAME)" -platform "$(PLATFORM)" -repo "$(REPO)" $(if $(CLONE_URL),-clone-url "$(CLONE_URL)")
