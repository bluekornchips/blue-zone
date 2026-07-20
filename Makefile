SHELLCHECK ?= shellcheck
SHFMT ?= shfmt
BATS ?= bats
BZ := ./scripts/bin/blue-zone.sh
ARGS ?=
VMID ?= 100
SERVICE ?=

TEST := $(shell find tests -type f -name '*-tests.sh' | sort)
ALL := $(shell find scripts config tests -type f -name '*.sh' | sort)

.DEFAULT_GOAL := check

.PHONY: check lint test format-check
.PHONY: run deploy create destroy start stop restart logs

check: format-check lint test

format-check:
	@$(SHFMT) -d $(ALL)

lint:
	@$(SHELLCHECK) $(ALL)

test:
	@$(BATS) --timing --verbose-run $(TEST)

run:
	@$(BZ) $(ARGS)

deploy:
	@if [ -z "$(strip $(SERVICE))" ]; then \
		echo "make deploy:: set SERVICE=<name>" >&2; \
		exit 1; \
	fi
	@$(BZ) install "$(VMID)" "--$(SERVICE)" --force
	@$(BZ) compose "$(VMID)" create "$(SERVICE)"

create:
	@$(BZ) compose "$(VMID)" create $(if $(strip $(SERVICE)),"$(SERVICE)")

destroy:
	@$(BZ) compose "$(VMID)" destroy $(if $(strip $(SERVICE)),"$(SERVICE)")

start:
	@$(BZ) compose "$(VMID)" start $(if $(strip $(SERVICE)),"$(SERVICE)")

stop:
	@$(BZ) compose "$(VMID)" stop $(if $(strip $(SERVICE)),"$(SERVICE)")

restart:
	@$(BZ) compose "$(VMID)" restart $(if $(strip $(SERVICE)),"$(SERVICE)")

logs:
	@if [ -z "$(strip $(SERVICE))" ]; then \
		echo "make logs:: set SERVICE=<name>" >&2; \
		exit 1; \
	fi
	@$(BZ) compose "$(VMID)" logs "$(SERVICE)"
