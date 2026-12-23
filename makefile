.SUFFIXES:

.DEFAULT_GOAL := help

.PHONY: help
help:  ## Show this help
	@awk 'BEGIN {FS = ":.*?## "} /^##@/ {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)} /^[a-zA-Z0-9_.\/-]+:.*?## / {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

SNAP_VERSION ?= 2.78-26.04
SYSTEMD_VERSION ?= 259-26.04
DOCKER ?= docker
SNAP_IMAGE ?= snap:$(SNAP_VERSION)
SYSTEMD_IMAGE ?= systemd:$(SYSTEMD_VERSION)
# e.g. --destructive-mode when building inside a throwaway vm
ROCKCRAFT_ARGS ?=

# macos reports arm64, linux reports aarch64
UNAME_M := $(shell uname -m)
ifeq ($(UNAME_M),x86_64)
  NATIVE_ARCH := amd64
else ifneq ($(filter $(UNAME_M),aarch64 arm64),)
  NATIVE_ARCH := arm64
else
  $(error unsupported host arch: $(UNAME_M))
endif

SPREAD_FILTER ?= docker:ubuntu-26.04-$(NATIVE_ARCH)

SNAP_DIR := snap/$(SNAP_VERSION)
SYSTEMD_DIR := systemd/$(SYSTEMD_VERSION)
SNAP_ROCK := $(SNAP_DIR)/snap_$(SNAP_VERSION)_$(NATIVE_ARCH).rock
SYSTEMD_ROCK := $(SYSTEMD_DIR)/systemd_$(SYSTEMD_VERSION)_$(NATIVE_ARCH).rock
SNAP_SRCS := $(shell find $(SNAP_DIR)/files $(SNAP_DIR)/slices -type f) $(SNAP_DIR)/rockcraft.yaml
SYSTEMD_SRCS := $(shell find $(SYSTEMD_DIR)/files -type f) $(SYSTEMD_DIR)/rockcraft.yaml

# the runtime contract, see the readme. RUN_FLAGS are what snap-confine needs
# on top of BOOT_FLAGS to actually `snap run` something.
#
# apparmor: with an apparmor namespace of our own (`make aa-ns`, needs root)
# the host's snap-confine profile does not attach to ours and snapd can load
# its profiles into the namespace: snaps run strictly confined. without one
# (or on a host without apparmor) snaps run as devmode.
AA_NS := snap-rock
AA_NS_DIR := /sys/kernel/security/apparmor/policy/namespaces/$(AA_NS)
# decided when the recipe runs, so `make aa-ns run` works in one go
AA_FLAGS = $$(if [ -d $(AA_NS_DIR) ]; then \
              echo "--security-opt apparmor=:$(AA_NS):unconfined --cap-add MAC_ADMIN"; \
            else echo "--security-opt apparmor=unconfined"; fi)
BOOT_FLAGS := --tmpfs /run --tmpfs /run/lock --tmpfs /tmp --cap-add SYS_ADMIN
RUN_FLAGS  := --cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE \
              --security-opt seccomp=unconfined
FUSE_FLAGS := --device /dev/fuse

##@ build

.PHONY: build
build: check $(SNAP_ROCK) $(SYSTEMD_ROCK)  ## Pack both rocks for the native arch

# rockcraft does not see edits under slices/, so the chisel part is cleaned
define pack
	@[ "$$(uname -s)" = Linux ] || { \
		echo "packing needs linux: rockcraft is linux-only" >&2 ; exit 1 ; }
	cd $(@D) && rockcraft clean $(ROCKCRAFT_ARGS) chisel && rockcraft pack $(ROCKCRAFT_ARGS)
endef

$(SNAP_ROCK): $(SNAP_SRCS) makefile
	$(pack)

$(SYSTEMD_ROCK): $(SYSTEMD_SRCS) makefile
	$(pack)

# a managed rockcraft build only sees its own project dir, so each rock has a copy
.PHONY: check
check:  ## Check that both rocks carry the same systemd files
	diff -r $(SYSTEMD_DIR)/files/systemd $(SNAP_DIR)/files/systemd

.PHONY: size
size:  ## Show the size of the packed rocks
	@du -h $(SNAP_ROCK) $(SYSTEMD_ROCK)

.PHONY: clean
clean:  ## Remove the packed rocks
	rm -f snap/*/*.rock systemd/*/*.rock

##@ run

.PHONY: load
load: $(SNAP_ROCK) $(SYSTEMD_ROCK)  ## Load both rocks into the local docker daemon
	skopeo --insecure-policy copy oci-archive:$(SNAP_ROCK) docker-daemon:$(SNAP_IMAGE)
	skopeo --insecure-policy copy oci-archive:$(SYSTEMD_ROCK) docker-daemon:$(SYSTEMD_IMAGE)

.PHONY: aa-ns
aa-ns:  ## Create the apparmor namespace for strict confinement (needs root)
	mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
	mkdir -p $(AA_NS_DIR)

.PHONY: run
run:  ## Run the loaded snap rock with the full contract (fuse path)
	$(DOCKER) rm -f snap-rock 2>/dev/null || true
	$(DOCKER) run -d --name snap-rock $(BOOT_FLAGS) $(RUN_FLAGS) $(AA_FLAGS) $(FUSE_FLAGS) $(SNAP_IMAGE)
	@for i in $$(seq 60); do \
		$(DOCKER) exec snap-rock /usr/local/bin/systemd-ready 2>/dev/null && exit 0 ; \
		sleep 1 ; \
	done ; \
	echo "systemd did not come up, see: $(DOCKER) logs snap-rock" >&2 ; exit 1
	@$(DOCKER) exec snap-rock snap wait system seed.loaded
	@echo "up: docker exec snap-rock snap install hello-world"

.PHONY: shell
shell:  ## Open a shell inside the nested systemd of the running rock
	$(DOCKER) exec -it snap-rock nsx bash

.PHONY: stop
stop:  ## Stop and remove the running rock
	$(DOCKER) rm -f snap-rock

##@ test

.PHONY: test
test: check $(SNAP_ROCK) $(SYSTEMD_ROCK)  ## Run the spread tests (narrow via SPREAD_FILTER=..)
	spread $(SPREAD_FILTER)
