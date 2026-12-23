#!/usr/bin/env bash
# with only the boot flags and a way to mount, snaps can be installed but not
# run. without any flags the container has to exit, not pretend that it is up

source common.sh

name=$(launch_rock tiers "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

docker exec "$name" snap install hello-world
docker exec "$name" ls /snap/hello-world/current/meta/snap.yaml
docker exec "$name" snap run hello-world 2>&1 | grep -qi 'cap_dac_read_search'
docker exec "$name" snap remove hello-world

dump_and_remove "$name"
name=$(launch_rock tiers_none)
# pebble exits with 10 for any failed service
[ "$(timeout 60 docker wait "$name")" = 10 ]
