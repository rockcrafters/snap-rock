
.DEFAULT_GOAL := help

help:
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-30s\033[0m %s\n", $$1, $$2}'


DOCKER ?= docker
IMAGE ?= snap:2.76-26.04
ROCK := snap_2.76-26.04.rock
ROCKCRAFT_ARGS ?=   # e.g. --destructive-mode when building inside a throwaway vm

# Native arch for `make test` -- map uname output to docker/spread arch.
UNAME_M := $(shell uname -m)
ifeq ($(UNAME_M),x86_64)
  NATIVE_ARCH := amd64
else ifeq ($(UNAME_M),aarch64)
  NATIVE_ARCH := arm64
else ifeq ($(UNAME_M),arm64)    # macos reports arm64, linux reports aarch64
  NATIVE_ARCH := arm64
else
  $(error unsupported host arch: $(UNAME_M))
endif

# Default to native arch only -- override w/ PLATFORMS="amd64 arm64" for both.
PLATFORMS ?= $(NATIVE_ARCH)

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
LOOP_FLAGS := --device /dev/loop-control --device-cgroup-rule 'b 7:* rmw'

.PHONY: aa-ns
aa-ns:  ## Create the apparmor namespace for strict confinement (root, apparmor hosts)
	mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
	mkdir -p $(AA_NS_DIR)

.PHONY: build-test-image
build-test-image:  ## Build the spread sshd test image (docker caches unchanged builds)
	@$(foreach arch,$(PLATFORMS), \
		$(DOCKER) build \
			--tag sshd-ubuntu-26.04-$(arch) \
			--file hack/Dockerfile.sshd-ubuntu-26.04 \
			--platform linux/$(arch) . ; )

.PHONY: build
build: $(ROCK)  ## Pack the rock

# linux guard is per-target: a mac can still `make test` against a prebuilt rock.
$(ROCK): rockcraft.yaml $(wildcard files/*) $(wildcard slices/*.yaml)
	@[ "$$(uname -s)" = Linux ] || { \
		echo "packing needs linux: rockcraft and umoci are linux-only" >&2 ; exit 1 ; }
	rockcraft pack $(ROCKCRAFT_ARGS)
	@base=$$(ls -t snap_2.76_*.rock | sed -n 1p) ; mv "$$base" $@ ; echo "packed: $@"

.PHONY: load
load: $(ROCK)  ## Load the rock into the local docker daemon as $(IMAGE)
	skopeo --insecure-policy copy oci-archive:$(ROCK) docker-daemon:$(IMAGE)

.PHONY: run
run:  ## Run the rock with the full contract (fuse path); `make shell` to get in
	$(DOCKER) rm -f snap-rock 2>/dev/null || true
	$(DOCKER) run -d --name snap-rock $(BOOT_FLAGS) $(RUN_FLAGS) $(AA_FLAGS) $(FUSE_FLAGS) $(IMAGE)
	@until $(DOCKER) exec snap-rock /usr/local/bin/systemd-ready 2>/dev/null; do sleep 1; done
	@$(DOCKER) exec snap-rock snap wait system seed.loaded
	@echo "up: docker exec snap-rock snap install hello-world"

.PHONY: shell
shell:  ## Shell inside the nested systemd's namespace of the running rock
	$(DOCKER) exec -it snap-rock nsx bash

.PHONY: stop
stop:  ## Stop and remove the running rock
	$(DOCKER) rm -f snap-rock

# Default `make test` to the native arch only; override w/ SPREAD_FILTER=...
# (e.g. SPREAD_FILTER= make test  to run every system).
SPREAD_FILTER ?= craft-adhoc:ubuntu-26.04-$(NATIVE_ARCH)

.PHONY: test
test: $(ROCK) build-test-image  ## Run tests (native arch; override SPREAD_FILTER=)
	spread $(SPREAD_FILTER)

.PHONY: size
size:  ## Show size of the rock if present
	@if [ -f $(ROCK) ]; then \
		du -h $(ROCK) | cut -f1; \
	else \
		echo "$(ROCK) not built"; \
	fi

.PHONY: ls-rock
ls-rock: $(ROCK)  ## List the rock filesystem (skopeo -> docker export -> tar tv)
	@tag=snap-ls-rock-$$$$ ; \
		skopeo --insecure-policy copy oci-archive:$(ROCK) \
		    docker-daemon:$$tag:latest > /dev/null ; \
		cid=$$($(DOCKER) create $$tag:latest) ; \
		$(DOCKER) export $$cid | tar tv ; \
		$(DOCKER) rm $$cid > /dev/null ; \
		$(DOCKER) rmi $$tag:latest > /dev/null

.PHONY: clean-test-image
clean-test-image:  ## Remove sshd-ubuntu-26.04 test images
	@$(foreach arch,$(PLATFORMS), \
		$(DOCKER) rmi -f sshd-ubuntu-26.04-$(arch) || true ; )

.PHONY: clean
clean:  ## Remove built artifacts
	rm -f systemd_259*.rock
	rm -rf build/oci
