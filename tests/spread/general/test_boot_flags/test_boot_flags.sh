#!/usr/bin/env bash
# the boot flags and a way to mount are enough to install snaps, but not to run
# them

source common.sh

name=$(launch_rock boot_flags "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name"
assert_no_failed_units "$name"

# snapd.seeded.service is part of the boot
docker exec "$name" snap changes | grep -qE '^[0-9]+ +Done .*Initialize system state'

# chisel cuts the newest snapd in the archive, whatever the rock is called
snapd_version=$(docker exec "$name" snap version | awk '$1 == "snapd" { print $2 }')
[[ "$snapd_version" =~ ^"${ROCK_VERSION%-*}"([.+~]|$) ]]

docker exec "$name" snap install hello-world
docker exec "$name" ls /snap/hello-world/current/meta/snap.yaml
docker exec "$name" snap run hello-world 2>&1 | grep -qi 'cap_dac_read_search'
docker exec "$name" snap remove hello-world
