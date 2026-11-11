SHELLCHECK ?= shellcheck
SHFMT ?= shfmt
BATS ?= bats
BATS_JOBS ?= $(shell nproc 2>/dev/null || echo 4)
BATS_COMMAND := $(BATS) --timing --verbose-run --formatter pretty --jobs $(BATS_JOBS) --no-parallelize-within-files
BZ := ./scripts/bin/blue-zone.sh
ARGS ?=
VMID ?=
SERVICE ?=

ifeq ($(strip $(VMID)),)
GUEST_TYPE :=
else
GUEST_HOME := $(shell BLUE_ZONE_HOME="$(BLUE_ZONE_HOME)" $(BZ) home 2>/dev/null)
GUEST_CONFIG := $(GUEST_HOME)/guests/$(VMID)/config.json
GUEST_TYPE := $(shell jq -r '.type // empty' $(GUEST_CONFIG) 2>/dev/null)
endif
SERVICE_ARG := $(if $(strip $(SERVICE)),"$(SERVICE)")

require_vmid = $(if $(strip $(VMID)),,$(error make $(1):: set VMID=<id>))

SHELL_TEST_FILES := $(shell find tests -type f -name '*-tests.sh' | sort)
SHELL_FILES := $(shell find scripts config tests -type f -name '*.sh' | sort)

# $1: action word, always one of create, destroy, start, stop, restart.
# guest has no "create" verb; bare "guest <vmid>" provisions instead, so
# drop the word only for that one case.
define lifecycle
	@if [ "$(GUEST_TYPE)" = "lxc" ]; then \
		$(BZ) guest "$(VMID)" $(filter-out create,$(1)); \
	else \
		$(BZ) compose "$(VMID)" $(1) $(SERVICE_ARG); \
	fi
endef

.DEFAULT_GOAL := check

.PHONY: check lint test format-check
.PHONY: run deploy create destroy start stop restart logs

check: format-check lint test

format-check:
	@$(SHFMT) -d $(SHELL_FILES)

lint:
	@$(SHELLCHECK) $(SHELL_FILES)

test:
	@$(BATS_COMMAND) $(SHELL_TEST_FILES)

run:
	@$(BZ) $(ARGS)

deploy:
	$(call require_vmid,deploy)
	@if [ "$(GUEST_TYPE)" = "lxc" ]; then \
		$(BZ) guest "$(VMID)" --force; \
	elif [ -z "$(strip $(SERVICE))" ]; then \
		echo "make deploy:: set SERVICE=<name>" >&2; \
		exit 1; \
	else \
		$(BZ) install "$(VMID)" "--$(SERVICE)" --force && \
		$(BZ) compose "$(VMID)" create "$(SERVICE)"; \
	fi

create:
	$(call require_vmid,create)
	$(call lifecycle,create)

destroy:
	$(call require_vmid,destroy)
	$(call lifecycle,destroy)

start:
	$(call require_vmid,start)
	$(call lifecycle,start)

stop:
	$(call require_vmid,stop)
	$(call lifecycle,stop)

restart:
	$(call require_vmid,restart)
	$(call lifecycle,restart)

logs:
	$(call require_vmid,logs)
	@if [ -z "$(strip $(SERVICE))" ]; then \
		echo "make logs:: set SERVICE=<name>" >&2; \
		exit 1; \
	fi
	@$(BZ) compose "$(VMID)" logs "$(SERVICE)"
