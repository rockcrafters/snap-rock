#!/usr/bin/env bash
# no fuse device: snapd's NeedsFuse() is false, mount units are Type=squashfs
# and mount(8) sets up loop devices from the nodes the wrapper created.

source common.sh

name=$(launch_rock loop "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${LOOP_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 2
wait_seeded "$name" 60 2

docker exec "$name" test -e /dev/loop0
docker exec "$name" test ! -e /dev/fuse
docker exec "$name" test ! -e /run/systemd/system/snap-.mount.d/10-nosuid.conf

docker exec "$name" snap install hello-world
docker exec "$name" nsx sh -c 'mount | grep "/snap/hello-world/"' | grep -q ' type squashfs '
docker exec "$name" snap run hello-world | grep -q 'Hello World!'
docker exec "$name" snap remove hello-world
