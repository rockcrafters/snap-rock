#!/usr/bin/env bash
# with only the boot flags and a way to mount, snaps can be installed but not
# run. with less than that the container must not pretend that it is up

source common.sh

name=$(launch_rock tiers "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

docker exec "$name" snap install hello-world
docker exec "$name" ls /snap/hello-world/current/meta/snap.yaml
docker exec "$name" snap run hello-world 2>&1 | grep -qi 'cap_dac_read_search'
docker exec "$name" snap remove hello-world

docker rm -f "$name"
name=$(launch_rock tiers_none)
# pebble exits with 10 for a failed service, or with 1 if it was still starting
[[ "$(timeout 60 docker wait "$name")" =~ ^(1|10)$ ]]

docker rm -f "$name"
# systemd boots, but without MKNOD there are no loop devices to mount snaps with
name=$(launch_rock tiers_setup "${BOOT_FLAGS[@]}" "${LOOP_FLAGS[@]}" --cap-drop MKNOD)
for ((i = 0; i < 40; i++)); do
    docker exec "$name" systemctl is-failed snap-rock.service && break
    sleep 0.5
done
wait_logged "$name" 'mknod: /dev/loop0'
[ "$(docker exec "$name" systemctl is-system-running --wait)" = degraded ]
[ "$(docker exec "$name" systemctl is-active default.target)" = inactive ]
[ "$(docker exec "$name" systemctl is-active snapd.socket)" = inactive ]
