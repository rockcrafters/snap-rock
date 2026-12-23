# Set bash options
set -eux

# the runtime contract, in tiers. see the readme.
#
# BOOT_FLAGS   -- enough to boot systemd and to `snap install`/`snap remove`
# RUN_FLAGS    -- what snap-confine additionally needs to `snap run`
# FUSE_FLAGS   -- snaps mounted with squashfuse (fuse.snapfuse)
# LOOP_FLAGS   -- snaps mounted with kernel squashfs through loop devices
#
# apparmor: on a host without it, `apparmor=unconfined` is all it takes and
# snaps run as devmode. on a host with it, the container needs its own apparmor
# namespace (host snapd profiles would otherwise attach to the rock's
# snap-confine by path), and with CAP_MAC_ADMIN snapd loads its profiles into
# that namespace and snaps run strictly confined. the spread host is a
# privileged container on the host kernel, so it can create the namespace.
AA_NS=snap-rock-spread
AA_STRICT=0
if [ "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null)" = Y ]; then
    mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
    mkdir -p "/sys/kernel/security/apparmor/policy/namespaces/$AA_NS"
    AA_BOOT_FLAGS=(--security-opt "apparmor=:$AA_NS:unconfined")
    AA_RUN_FLAGS=(--cap-add MAC_ADMIN)
    AA_STRICT=1
else
    AA_BOOT_FLAGS=(--security-opt apparmor=unconfined)
    AA_RUN_FLAGS=()
fi

BOOT_FLAGS=(--tmpfs /run --tmpfs /run/lock --tmpfs /tmp --cap-add SYS_ADMIN "${AA_BOOT_FLAGS[@]}")
RUN_FLAGS=(--cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE
           --security-opt seccomp=unconfined "${AA_RUN_FLAGS[@]}")
FUSE_FLAGS=(--device /dev/fuse)
LOOP_FLAGS=(--device /dev/loop-control --device-cgroup-rule 'b 7:* rmw')

function launch_rock() {
    # launch_rock NAME [docker run flags...]: the snap rock, or $IMAGE
    local name="test_snap_$1"; shift
    docker rm -f "$name" &>/dev/null || true
    docker run -d --name "$name" "$@" "${IMAGE:-$SNAP_IMAGE}:latest" > /dev/null
    echo "$name"
}

function wait_ready() {
    # wait_ready NAME [tries] [nap]: the nested systemd finished booting
    local name="$1" tries="${2:-60}" nap="${3:-2}" i
    for ((i = 0; i < tries; i++)); do
        if docker exec "$name" /usr/local/bin/systemd-ready 2>/dev/null; then
            return 0
        fi
        sleep "$nap"
    done
    printf 'timed out waiting for systemd in %s\n' "$name" >&2
    docker logs "$name" 2>&1 | tail -40 || true
    docker exec "$name" pebble logs systemd 2>&1 | tail -40 || true
    return 1
}

function wait_seeded() {
    # wait_seeded NAME [tries] [nap]: snapd is up and seeded
    local name="$1" tries="${2:-60}" nap="${3:-2}" i
    for ((i = 0; i < tries; i++)); do
        if docker exec "$name" snap changes 2>/dev/null | grep -qE '^[0-9]+ +Done .*Initialize system state'; then
            return 0
        fi
        sleep "$nap"
    done
    printf 'timed out waiting for snapd seeding in %s\n' "$name" >&2
    docker exec "$name" snap changes || true
    docker exec "$name" nsx journalctl -u snapd --no-pager -n 40 || true
    return 1
}

function dump_and_remove() {
    # dump_and_remove NAME: for EXIT traps
    local name="$1"
    docker logs "$name" 2>&1 | tail -30 || true
    docker exec "$name" pebble logs systemd 2>&1 | tail -20 || true
    docker exec "$name" nsx systemctl --failed --no-pager --plain 2>/dev/null || true
    docker rm --force "$name" &>/dev/null || true
}
