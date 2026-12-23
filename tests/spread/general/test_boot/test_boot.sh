#!/usr/bin/env bash
# boot with the fewest flags, and check what the other tests take for granted

source common.sh

name=$(launch_rock boot "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name"
[ "$(docker exec "$name" systemctl is-system-running)" = running ]
assert_no_failed_units "$name"

docker exec "$name" dbus-send --system --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.systemd1 |
    grep -q 'boolean true'

# snapd.seeded.service is part of the boot
docker exec "$name" snap changes | grep -qE '^[0-9]+ +Done .*Initialize system state'

# chisel cuts the newest snapd in the archive, whatever the rock is called
snapd_version=$(docker exec "$name" snap version | awk '$1 == "snapd" { print $2 }')
[[ "$snapd_version" =~ ^"${ROCK_VERSION%-*}"([.+~]|$) ]]

# the journal reaches pebble
wait_logged "$name" 'systemd\[[0-9]+\]: Started snapd\.service'
