#!/usr/bin/env bash
# full contract: install hello-world from the store, run it through the real
# snap-confine, see the mounts from outside the namespace, remove it.

source common.sh

name=$(launch_rock snap "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 2
wait_seeded "$name" 60 2

# REGRESSION: snapd.apparmor.service only starts where the container has its own
# apparmor namespace, so test_boot did not see it fail on a missing binary
[ -z "$(docker exec "$name" nsx systemctl --failed --no-pager --plain --no-legend)" ]

docker exec "$name" snap install hello-world
docker exec "$name" snap list | grep -E '^hello-world '

# mounted with squashfuse, nosuid (the drop-in), visible from pebble's namespace
docker exec "$name" nsx sh -c 'mount | grep "/snap/hello-world/"' | grep -q 'fuse.snapfuse'
docker exec "$name" nsx sh -c 'mount | grep "/snap/hello-world/"' | grep -q 'nosuid'
docker exec "$name" ls /snap/hello-world/current/meta/snap.yaml

# run it, both spellings
docker exec "$name" snap run hello-world | grep -q 'Hello World!'
docker exec "$name" nsx sh -c 'PATH=/snap/bin:$PATH hello-world' | grep -q 'Hello World!'

# confinement: strict inside our own apparmor namespace, devmode elsewhere
confinement=$(docker exec "$name" snap debug confinement)
docker exec "$name" snap debug sandbox-features || true
if [ "$AA_STRICT" = 1 ]; then
    [ "$confinement" = strict ]
    # hello-world.evil writes outside its sandbox and must be denied
    docker exec "$name" snap run hello-world.evil 2>&1 | grep -q 'Permission denied'
else
    [ "$confinement" = partial ]
fi

# remove (the snapshot step needs tar+gzip in the image)
docker exec "$name" snap remove hello-world
docker exec "$name" snap list 2>/dev/null | grep -qE '^hello-world ' && exit 1
docker exec "$name" nsx sh -c '! mount | grep -q "/snap/hello-world/"'
