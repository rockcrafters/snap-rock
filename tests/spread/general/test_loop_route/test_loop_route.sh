#!/usr/bin/env bash
# no fuse device, so the mount units are squashfs, and mount(8) sets up loop
# devices from the nodes which the rock creates

source common.sh

name=$(launch_rock loop "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${LOOP_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

docker exec "$name" test ! -e /dev/fuse
docker exec "$name" snap install hello-world
docker exec "$name" mount | grep '/snap/hello-world/' | grep -q ' type squashfs '
docker exec "$name" snap run hello-world | grep -q 'Hello World!'

# /dev is new after a restart, and the nodes have to be back before systemd
# mounts the snaps
docker restart -t 30 "$name"
wait_ready "$name"
assert_no_failed_units "$name"
docker exec "$name" mount | grep '/snap/hello-world/' | grep -q ' type squashfs '
docker exec "$name" snap run hello-world | grep -q 'Hello World!'

docker exec "$name" snap remove hello-world
docker exec "$name" test ! -e /snap/hello-world
