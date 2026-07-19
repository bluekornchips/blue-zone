SHELLCHECK ?= shellcheck
SHFMT ?= shfmt
BATS ?= bats
BZ := ./scripts/bin/blue-zone.sh
ARGS ?=
VMID ?= 201
SERVICE ?=

TEST := $(shell find tests -type f -name '*-tests.sh' | sort)
ALL := $(shell find scripts config tests -type f -name '*.sh' | sort)

.DEFAULT_GOAL := check

.PHONY: check lint test format-check
.PHONY: run up down logs

check: format-check lint test

format-check:
	@$(SHFMT) -d $(ALL)

lint:
	@$(SHELLCHECK) $(ALL)

test:
	@$(BATS) --timing --verbose-run $(TEST)

run:
	@$(BZ) $(ARGS)

up:
	@$(BZ) compose "$(VMID)" up $(if $(strip $(SERVICE)),"$(SERVICE)")

down:
	@$(BZ) compose "$(VMID)" down

logs:
	@if [ -z "$(strip $(SERVICE))" ]; then \
		echo "make logs:: set SERVICE=<name>" >&2; \
		exit 1; \
	fi
	@$(BZ) compose "$(VMID)" logs "$(SERVICE)"
