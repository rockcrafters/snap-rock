# Set bash options
set -eux

# the container flags, see the readme
BOOT_FLAGS=(--cap-add SYS_ADMIN)
RUN_FLAGS=(--cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE
           --security-opt "seccomp=$SPREAD_PATH/seccomp.json")
FUSE_FLAGS=(--device /dev/fuse)
LOOP_FLAGS=(--device /dev/loop-control --device-cgroup-rule 'b 7:* rmw')

# on a host with apparmor each test gets a namespace of its own, since a
# container without MAC_ADMIN breaks the strict ones it shares a namespace with.
# the spread host is a privileged container on the kernel of the host, so it can
# create them
AA_NS=
if [ "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null)" = Y ]; then
    AA_NS="snap-rock-${PWD##*/}"
    AA_NS_DIR="/sys/kernel/security/apparmor/policy/namespaces/$AA_NS"
    mount -t securityfs securityfs /sys/kernel/security 2>/dev/null || true
    mkdir -p "$AA_NS_DIR"
    BOOT_FLAGS+=(--security-opt "apparmor=:$AA_NS:unconfined")
    RUN_FLAGS+=(--cap-add MAC_ADMIN)
fi

function launch_rock() {
    # launch_rock NAME [docker run flags...]
    local name="test_snap_$1"; shift
    docker rm -f "$name" &>/dev/null || true
    docker run -d --name "$name" "$@" "$IMAGE_NAME:latest" > /dev/null
    echo "$name"
}

function wait_ready() {
    # wait_ready NAME [tries] [nap]: systemd finished booting, and snapd is seeded
    local name="$1" tries="${2:-120}" nap="${3:-1}" i
    for ((i = 0; i < tries; i++)); do
        if docker exec "$name" systemctl is-active default.target 2>/dev/null; then
            return 0
        fi
        sleep "$nap"
    done
    printf 'timed out waiting for systemd in %s\n' "$name" >&2
    return 1
}

function wait_logged() {
    # wait_logged NAME PATTERN [tries] [nap]: PATTERN shows up in `pebble logs`
    local name="$1" pattern="$2" tries="${3:-20}" nap="${4:-0.5}" i
    for ((i = 0; i < tries; i++)); do
        if docker exec "$name" pebble logs -n all journal | grep -qE "$pattern"; then
            return 0
        fi
        sleep "$nap"
    done
    printf 'no %s in the pebble logs of %s\n' "$pattern" "$name" >&2
    return 1
}

function assert_no_failed_units() {
    local failed
    failed=$(docker exec "$1" systemctl --failed --no-pager --plain --no-legend) && [ -z "$failed" ]
}

function dump_and_remove() {
    # dump_and_remove NAME: for EXIT traps
    local name="$1"
    docker logs "$name" 2>&1 | tail -30 || true
    docker exec "$name" pebble logs -n 40 journal 2>&1 || true
    docker exec "$name" systemctl --failed --no-pager --plain 2>/dev/null || true
    docker rm --force "$name" &>/dev/null || true
    [ -z "$AA_NS" ] || rmdir "$AA_NS_DIR" || true
}
