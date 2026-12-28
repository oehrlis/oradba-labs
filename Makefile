# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: Makefile
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026-12-14
# Revision...: 0.3.0
# Purpose....: oradba-labs - one lab on push of a button:
#              make list | up | down | reset | rebuild | status | connect | verify | snapshot LAB=<name>
# Notes......: The lab logic lives in common/scripts/labctl.sh; this file only
#              maps targets to it. Use 'make help' for all targets.
# Reference..: https://github.com/oehrlis/oradba-labs
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------

SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

VERSION := $(shell cat VERSION 2>/dev/null || echo "0.0.0")
# Release version: VERSION is the only source. labctl.sh reads it at runtime;
# the headers of the lab tooling carry the same value - make version-sync writes
# it, make lint (version-check) fails on drift. Other scripts keep their own
# revision. Release: bump VERSION, make version-sync, CHANGELOG, make tag.
VERSION_FILES := Makefile common/scripts/labctl.sh common/scripts/lab_verify.sh \
	common/scripts/lab_health.sh common/scripts/create_lab_baseline.sh \
	common/scripts/lab_fra.sh common/scripts/lab_fra_check.sh common/scripts/lab_copy.sh
LABCTL := common/scripts/labctl.sh
LAB ?=
DB ?=
PURGE ?= 0
OUT ?=
COMPOSE ?= docker
export COMPOSE
DRY_RUN ?=
SIMULATE_FULL ?=
YES ?=
YESFLAG := $(if $(filter-out 0 1 false true FALSE TRUE no yes,$(YES)),$(error YES='$(YES)' unknown - use 1 or 0),$(if $(filter 1 true TRUE yes,$(YES)),--yes,))
DRY := $(if $(filter 1 true TRUE yes,$(DRY_RUN)),--dry-run,)

SHELL_FILES = $(shell find common labs docs scripts tests -name '*.sh' -type f | sort)

# ==============================================================================
# Help
# ==============================================================================

.PHONY: help
help: ## Show this help
	@echo "oradba-labs $(VERSION)"
	@echo ""
	@echo "Usage: make <target> LAB=<name> [DB=db19|db26] [PURGE=1] [DRY_RUN=1] [COMPOSE=docker]"
	@echo ""
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[32m%-12s\033[0m %s\n", $$1, $$2}'

# ==============================================================================
# Lab lifecycle
# ==============================================================================

.PHONY: list up down reset rebuild status connect verify snapshot fra fra-check golden
list: ## List all labs
	@$(LABCTL) list

up: ## Start LAB, wait until ready, create baseline, verify
	@$(LABCTL) $(DRY) up $(LAB)

down: ## Remove LAB containers (data volumes only with PURGE=1)
	@PURGE=$(PURGE) $(LABCTL) $(DRY) down $(LAB)

reset: ## Flash LAB back to its baseline (restore point LAB_BASELINE); LAB_RESET=copy labs (tde26): put the saved data directory back, asks first (YES=1 skips)
	@$(LABCTL) $(DRY) $(YESFLAG) reset $(LAB)

golden: ## LAB_RESET=copy labs (tde26): stop cleanly, save the finished data directory (what make reset restores), start again
	@$(LABCTL) $(DRY) golden $(LAB)

rebuild: ## Remove LAB containers and data, create the databases again
	@$(LABCTL) $(DRY) rebuild $(LAB)

fra: ## Recovery area of LAB: fixed size, purge archived logs; also repairs a full area while the database is down
	@$(LABCTL) $(DRY) fra $(LAB)

fra-check: ## Read-only check of the recovery area of LAB (PASS/FAIL); SIMULATE_FULL=1 fills it on purpose, asks first, rolls back; HOLD_FULL=1 leaves it full until make fra
	@$(if $(filter-out 0 1 false true FALSE TRUE no yes,$(HOLD_FULL)),$(error HOLD_FULL='$(HOLD_FULL)' unknown - use 1 or 0))common/scripts/lab_fra_check.sh --lab $(LAB) $(if $(DB),--db $(DB),) $(DRY) $(if $(filter 1 true TRUE yes,$(HOLD_FULL)),--hold-full,$(if $(filter 1 true TRUE yes,$(SIMULATE_FULL)),--simulate-full,))

status: ## Show LAB containers, health and restore points
	@$(LABCTL) status $(LAB)

connect: ## sqlplus / as sysdba into LAB (DB=db19|db26, default first)
	@$(LABCTL) connect $(LAB) $(DB)

verify: ## Check LAB and print connect strings
	@$(LABCTL) verify $(LAB)

snapshot: ## Single-use dictionary lab: up, snapshot hook, down PURGE=1, cleanup checks (LAB=dict26|dict19 [OUT=dir])
	@OUT=$(OUT) $(LABCTL) $(DRY) snapshot $(LAB)

# ==============================================================================
# DBSAT
# ==============================================================================

PDB ?=
MODE ?=
DBSAT_ARGS ?=

.PHONY: dbsat
dbsat: ## DBSAT against one PDB: make dbsat LAB=seclab DB=db26 PDB=DEMOPDB [MODE=collect,report|discover|all] [DBSAT_ARGS="-g -S SCOTT"] [DRY_RUN=1]
	@test -n "$(LAB)" -a -n "$(DB)" -a -n "$(PDB)" || { echo "ERROR: LAB=, DB= and PDB= required, e.g. make dbsat LAB=seclab DB=db26 PDB=DEMOPDB" >&2; exit 1; }
	@common/scripts/lab_dbsat.sh --lab $(LAB) --db $(DB) --pdb $(PDB) $(if $(MODE),--mode $(MODE),) $(DRY) $(if $(strip $(DBSAT_ARGS)),-- $(DBSAT_ARGS),)

# ==============================================================================
# Sample schemas (ADR 0001): local checkout of oracle-samples/db-sample-schemas
# ==============================================================================

SAMPLE_SCHEMAS_TAG ?= v23.3
SAMPLE_SCHEMAS_HOST_DIR ?= $(HOME)/oradba-labs-data/samples/db-sample-schemas
SAMPLE_SCHEMAS_URL ?= https://github.com/oracle-samples/db-sample-schemas.git

.PHONY: samples
samples: ## Fetch the Oracle Sample Schemas at SAMPLE_SCHEMAS_TAG (default v23.3, pin to be confirmed) into SAMPLE_SCHEMAS_HOST_DIR [DRY_RUN=1]
	@if test -d "$(SAMPLE_SCHEMAS_HOST_DIR)/.git"; then \
		echo "INFO: $(SAMPLE_SCHEMAS_HOST_DIR) exists, checking out $(SAMPLE_SCHEMAS_TAG)"; \
		$(if $(DRY),echo "dry run:",) git -C "$(SAMPLE_SCHEMAS_HOST_DIR)" fetch --tags $(if $(DRY),&& echo "dry run:",&&) git -C "$(SAMPLE_SCHEMAS_HOST_DIR)" checkout "$(SAMPLE_SCHEMAS_TAG)"; \
	else \
		echo "INFO: cloning $(SAMPLE_SCHEMAS_URL) $(SAMPLE_SCHEMAS_TAG) into $(SAMPLE_SCHEMAS_HOST_DIR)"; \
		$(if $(DRY),echo "dry run:",) git clone --branch "$(SAMPLE_SCHEMAS_TAG)" "$(SAMPLE_SCHEMAS_URL)" "$(SAMPLE_SCHEMAS_HOST_DIR)"; \
	fi

# ==============================================================================
# Feature probe
# ==============================================================================

P ?=
IMAGES ?=
DIFF ?=
PROBE_TARGETS = $(foreach i,$(IMAGES),-i $(i)) $(if $(LAB),$(foreach c,$(shell $(COMPOSE) ps --filter label=com.docker.compose.project=oradba-labs-$(LAB) --format '{{.Names}}' | sort),-c $(c)),)

.PHONY: probe
probe: ## Feature traces: make probe [P='mfa_|_mfa'] [LAB=seclab] [IMAGES="img1 img2"] [DIFF=1] - no P: everything
	@test -n "$(strip $(PROBE_TARGETS))" || { echo "ERROR: IMAGES=... or LAB=... missing" >&2; exit 1; }
	@common/scripts/feature_probe.sh $(if $(filter 1,$(DIFF)),--diff,) $(PROBE_TARGETS) '$(P)'

# ==============================================================================
# Quality
# ==============================================================================

.PHONY: test
test: ## Tests with stand-ins (no lab, no tenant): scripts/entra_lab_setup.sh, common/scripts/lab_fra.sh, lab_fra_check.sh, scripts/lab_runtime_check.sh, common/scripts/lab_copy.sh, the copy reset of labctl.sh, labs/tde26/demo/run_block.sh and the COMPOSE switch
	@tests/entra_lab_setup_test.sh
	@tests/lab_fra_test.sh
	@tests/labctl_fra_test.sh
	@tests/lab_fra_check_test.sh
	@tests/lab_runtime_check_test.sh
	@tests/lab_copy_test.sh
	@tests/labctl_copy_test.sh
	@tests/tde26_demo_test.sh

.PHONY: lint lint-shell lint-markdown lint-compose version-check version-sync secrets check
lint: lint-shell lint-markdown lint-compose version-check ## Run all linters

lint-shell: ## shellcheck all shell scripts
	@shellcheck --shell=bash $(SHELL_FILES)
	@echo "shellcheck: $(words $(SHELL_FILES)) files clean"

lint-markdown: ## markdownlint all Markdown files
	@markdownlint '**/*.md'
	@echo "markdownlint: clean"

lint-compose: ## Validate every labs/*/compose.yml against its lab.env.example
	@for d in labs/*/; do \
		DB19_DATA=/tmp/x DB19_ORADATA=/tmp/x DB26_ORADATA=/tmp/x DB26_DBCONFIG=/tmp/x DB19_LOGS=/tmp/x DB26_LOGS=/tmp/x \
		DB26B_ORADATA=/tmp/x DB26B_DBCONFIG=/tmp/x DB26B_LOGS=/tmp/x \
		LAB_SHARED=/tmp/x $(COMPOSE) compose --env-file $$d/lab.env.example -f $$d/compose.yml config -q || exit 1; \
		echo "compose: $$d ok"; \
	done

version-check: ## Header Version/Revision of VERSION_FILES = VERSION (one source)
	@[ -s VERSION ] || { echo "ERROR: VERSION file missing or empty" >&2; exit 1; }
	@bad=0; for f in $(VERSION_FILES); do \
		v=$$(sed -nE 's/^# (Version|Revision)\.+: v?([0-9][0-9.]*).*/\2/p' "$$f" | head -n 1); \
		if [ "$$v" != "$(VERSION)" ]; then echo "ERROR: $$f header $${v:-missing}, VERSION $(VERSION) - run: make version-sync" >&2; bad=1; fi; \
	done; [ "$$bad" -eq 0 ] || exit 1
	@echo "version-check: $(words $(VERSION_FILES)) headers = $(VERSION)"

version-sync: ## Write VERSION into the header Version/Revision of VERSION_FILES
	@[ -s VERSION ] || { echo "ERROR: VERSION file missing or empty" >&2; exit 1; }
	@for f in $(VERSION_FILES); do \
		perl -pi -e 'if (!$$d && s/^(# (?:Version|Revision)\.+: )v?[0-9][0-9.]*/$${1}$(VERSION)/) { $$d = 1 }' "$$f"; \
	done
	@echo "version-sync: $(words $(VERSION_FILES)) headers set to $(VERSION) - check with git diff"

secrets: ## gitleaks over the working tree and the git history
	@gitleaks detect --source . --no-banner --redact
	@gitleaks detect --source . --no-git --no-banner --redact

check: lint secrets ## Lint + secret scan (run before every tag)

# ==============================================================================
# Release
# ==============================================================================

.PHONY: tag
tag: check ## Tag v$(VERSION) and push branch + tag
	@git diff --quiet && git diff --cached --quiet || { echo "ERROR: working tree not clean" >&2; exit 1; }
	@git tag -a "v$(VERSION)" -m "oradba-labs v$(VERSION)"
	@git push origin "$$(git rev-parse --abbrev-ref HEAD)"
	@git push origin "v$(VERSION)"
	@echo "pushed branch and tag v$(VERSION)"
# --- EOF ----------------------------------------------------------------------
