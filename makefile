.SUFFIXES:

.DEFAULT_GOAL := help

.PHONY: help
help:  ## Show this help
	@awk 'BEGIN {FS = ":.*?## "} /^##@/ {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)} /^[a-zA-Z0-9_.\/-]+:.*?## / {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

VERSION ?= 2.76-26.04
DOCKER ?= docker
IMAGE ?= snap:$(VERSION)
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

ROCK := snap/$(VERSION)/snap_$(VERSION)_$(NATIVE_ARCH).rock
SRCS := $(shell find snap/$(VERSION)/files snap/$(VERSION)/slices -type f) snap/$(VERSION)/rockcraft.yaml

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
build: $(ROCK)  ## Pack the rock for the native arch (narrow via VERSION=..)

# rockcraft does not see edits under slices/, so the chisel part is cleaned
$(ROCK): $(SRCS) makefile
	@[ "$$(uname -s)" = Linux ] || { \
		echo "packing needs linux: rockcraft is linux-only" >&2 ; exit 1 ; }
	cd snap/$(VERSION) && rockcraft clean $(ROCKCRAFT_ARGS) chisel && rockcraft pack $(ROCKCRAFT_ARGS)

.PHONY: size
size:  ## Show the size of the packed rock
	@du -h $(ROCK)

.PHONY: clean
clean:  ## Remove the packed rocks
	rm -f snap/*/*.rock

##@ run

.PHONY: load
load: $(ROCK)  ## Load the rock into the local docker daemon as IMAGE
	skopeo --insecure-policy copy oci-archive:$(ROCK) docker-daemon:$(IMAGE)

.PHONY: aa-ns
aa-ns:  ## Create the apparmor namespace for strict confinement (needs root)
	mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
	mkdir -p $(AA_NS_DIR)

.PHONY: run
run:  ## Run the loaded rock with the full contract (fuse path)
	$(DOCKER) rm -f snap-rock 2>/dev/null || true
	$(DOCKER) run -d --name snap-rock $(BOOT_FLAGS) $(RUN_FLAGS) $(AA_FLAGS) $(FUSE_FLAGS) $(IMAGE)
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
test: $(ROCK)  ## Run the spread tests (narrow via SPREAD_FILTER=..)
	spread $(SPREAD_FILTER)
