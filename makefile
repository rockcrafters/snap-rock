.SUFFIXES:

.DEFAULT_GOAL := help

.PHONY: help
help:  ## Show this help
	@awk 'BEGIN {FS = ":.*?## "} /^##@/ {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)} /^[a-zA-Z0-9_.\/-]+:.*?## / {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

VERSION ?= 2.78-26.04
DOCKER ?= docker
IMAGE ?= snap:$(VERSION)
NAME ?= snap-rock
# e.g. --destructive-mode when building inside a throwaway vm
ROCKCRAFT_ARGS ?=
# the release of github.com/moby/profiles which seccomp.json is from
SECCOMP_TAG ?= seccomp/v0.3.0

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

ROCK_DIR := snap/$(VERSION)
ROCK := $(ROCK_DIR)/snap_$(VERSION)_$(NATIVE_ARCH).rock
SRCS := $(shell find $(ROCK_DIR)/files $(ROCK_DIR)/slices -type f) \
        $(ROCK_DIR)/rockcraft.yaml

# the container flags, see the readme
BOOT_FLAGS := --cap-add SYS_ADMIN
RUN_FLAGS  := --cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE \
              --security-opt seccomp=$(CURDIR)/seccomp.json
FUSE_FLAGS := --device /dev/fuse
# one for each container, since they can't share it
AA_NS := $(NAME)
AA_NS_DIR := /sys/kernel/security/apparmor/policy/namespaces/$(AA_NS)
# decided when the recipe runs, so `make aa-ns run` works in one go
AA_FLAGS = $$(if [ -d $(AA_NS_DIR) ]; then \
              echo "--security-opt apparmor=:$(AA_NS):unconfined --cap-add MAC_ADMIN"; \
            else echo "--security-opt apparmor=unconfined"; fi)

##@ build

.PHONY: build
build: $(ROCK)  ## Pack the rock for the native arch

# rockcraft does not see edits under files/ and slices/, so the parts which use
# them are cleaned, and the systemd one since it has to come from the same archive.
# the manifest one too, since rockcraft does not run it again when the others change
$(ROCK): $(SRCS) makefile
	@[ "$$(uname -s)" = Linux ] || { \
		echo "packing needs linux: rockcraft is linux-only" >&2 ; exit 1 ; }
	cd $(@D) && rockcraft clean $(ROCKCRAFT_ARGS) systemd local-slices snap deb-security-manifest \
		&& rockcraft pack $(ROCKCRAFT_ARGS)

.PHONY: size
size:  ## Show the size of the packed rock
	@du -h $(ROCK)

.PHONY: clean
clean:  ## Remove the packed rock
	rm -f snap/*/*.rock

# snap-confine needs pivot_root, which docker's own profile doesn't allow
.PHONY: seccomp
seccomp:  ## Refresh seccomp.json from docker's default profile (needs jq, SECCOMP_TAG=..)
	profile=$$(curl -fsSL https://raw.githubusercontent.com/moby/profiles/$(SECCOMP_TAG)/seccomp/default.json) \
		&& printf '%s\n' "$$profile" \
		| jq --tab '(.syscalls[] | select(.includes.caps == ["CAP_SYS_ADMIN"]).names) |= (. + ["pivot_root"] | sort)' \
		> seccomp.json

##@ run

.PHONY: load
load: $(ROCK)  ## Load the rock into the local docker daemon
	skopeo --insecure-policy copy oci-archive:$(ROCK) docker-daemon:$(IMAGE)

.PHONY: aa-ns
aa-ns:  ## Create the apparmor namespace of NAME, for strict confinement (needs root)
	mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
	mkdir -p $(AA_NS_DIR)

.PHONY: run
run:  ## Run the loaded rock as NAME, and wait for snapd
	$(DOCKER) rm -f $(NAME) 2>/dev/null || true
	$(DOCKER) run -d --name $(NAME) $(BOOT_FLAGS) $(RUN_FLAGS) $(AA_FLAGS) $(FUSE_FLAGS) $(IMAGE)
	$(DOCKER) exec $(NAME) snap wait system seed.loaded

.PHONY: shell
shell:  ## Open a shell in the running rock
	$(DOCKER) exec -it $(NAME) sh

.PHONY: stop
stop:  ## Stop and remove the running rock
	$(DOCKER) rm -f $(NAME)

##@ test

.PHONY: test
test: $(ROCK)  ## Run the spread tests (narrow via SPREAD_FILTER=..)
	spread $(SPREAD_FILTER)
