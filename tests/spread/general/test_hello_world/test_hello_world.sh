#!/usr/bin/env bash
# the life of a snap from the store, with all the flags

source common.sh

name=$(launch_rock hello_world "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

# REGRESSION: snapd.apparmor.service only starts in a container with MAC_ADMIN,
# so test_boot_flags did not see it fail on a missing binary
assert_no_failed_units "$name"

docker exec "$name" snap install hello-world

# snapd registers the device with the first snap, with a key from ssh-keygen.
# only the key is checked, since the serial comes from the store with retries
for ((i = 0; i < 60; i++)); do
    key_task=$(docker exec "$name" snap tasks --last=become-operational 2> /dev/null \
        | grep -E '^(Done|Error) .*Generate device key') && break
    sleep 1
done
[[ "$key_task" == Done* ]]

# without nosuid nothing on the mount can be executed on some kernels. it works
# on most, hence the check for the option
docker exec "$name" mount | grep '/snap/hello-world/' | grep 'fuse.snapfuse' | grep -q 'nosuid'

docker exec "$name" hello-world | grep -q 'Hello World!'
# file capabilities on snap-confine are what lets anyone but root run a snap
docker exec -u 1000:1000 "$name" snap run hello-world | grep -q 'Hello World!'

confinement=$(docker exec "$name" snap debug confinement)
if [ -n "$AA_NS" ]; then
    [ "$confinement" = strict ]
    # writes outside of its sandbox
    docker exec "$name" snap run hello-world.evil 2>&1 | grep -q 'Permission denied'
else
    [ "$confinement" = partial ]
fi

# a new revision, from a file, and back. running the snap has to pick up its mount
from_store=$(docker exec "$name" readlink /snap/hello-world/current)
docker exec "$name" sh -c 'cp /var/lib/snapd/snaps/hello-world_*.snap /root/hello.snap'
docker exec "$name" snap install --dangerous /root/hello.snap
[ "$(docker exec "$name" snap run --shell hello-world -c 'echo $SNAP')" = /snap/hello-world/x1 ]
docker exec "$name" snap revert hello-world
[ "$(docker exec "$name" snap run --shell hello-world -c 'echo $SNAP')" = "/snap/hello-world/$from_store" ]

# removing takes a snapshot, which needs tar and gzip
docker exec "$name" snap remove hello-world
docker exec "$name" snap saved | grep -q '^1 .*hello-world'
docker exec "$name" test ! -e /snap/hello-world

# REGRESSION: a drop-in with nosuid for all snap mounts broke the bind mounts of
# snap try
docker exec "$name" unsquashfs -q -n -d /root/hello /root/hello.snap
# snapd creates the system user which a snap asks for
docker exec "$name" sh -c 'printf "system-usernames:\n  snap_daemon: shared\n" >> /root/hello/meta/snap.yaml'
docker exec "$name" snap try /root/hello
docker exec "$name" snap run hello-world | grep -q 'Hello World!'
docker exec "$name" getent passwd snap_daemon
docker exec "$name" getent group snap_daemon
