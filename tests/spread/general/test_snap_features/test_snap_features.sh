#!/usr/bin/env bash
# what snapd needs from the rock for the features which the snaps in the other
# tests don't use

source common.sh

name=$(launch_rock features "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

# snapd reads system.hostname with hostnamectl, also for a get of everything
docker exec "$name" snap get -d system > /dev/null
hostname=$(docker exec "$name" snap get system system.hostname)
[ "$hostname" = "$(docker exec "$name" cat /etc/hostname)" ]

docker cp demo "$name:/root/demo"
docker cp classic "$name:/root/classic"

docker exec "$name" snap try /root/demo
docker exec "$name" demo cat /etc/os-release | grep -qx 'ID=ubuntu-core'
docker exec "$name" demo cat /usr/share/demo/greeting | grep -q 'hello from the layout'

docker exec "$name" snap set demo key=value
[ "$(docker exec "$name" snap get demo seen)" = value ]

# connecting an interface reloads the apparmor profile
if [ -n "$AA_NS" ]; then
    docker exec "$name" demo cat /proc/devices 2>&1 | grep -q 'Permission denied'
fi
docker exec "$name" snap connect demo:hardware-observe
docker exec "$name" demo cat /proc/devices | grep -q 'Character devices'

[ "$(docker exec "$name" systemctl is-active snap.demo.tick.timer)" = active ]
docker exec "$name" systemctl start snap.demo.tick.service
wait_logged "$name" 'demo\.tick\[[0-9]+\]: ticked'

# the service starts on the first connection
[ "$(docker exec "$name" systemctl is-active snap.demo.web.service)" = inactive ]
docker exec "$name" demo python3 -c \
    'import socket; socket.socket(socket.AF_UNIX).connect("/var/snap/demo/common/web.sock")'
wait_logged "$name" 'systemd\[[0-9]+\]: Started snap\.demo\.web\.service'

docker exec "$name" snap try --classic /root/classic
docker exec "$name" demo-classic cat /etc/os-release | grep -qx "VERSION_ID=\"${ROCK_VERSION#*-}\""

docker exec "$name" snap remove --purge demo demo-classic
docker exec "$name" test ! -e /snap/demo
docker exec "$name" test ! -e /etc/systemd/system/snap.demo.tick.timer
assert_no_failed_units "$name"
