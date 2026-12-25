#!/usr/bin/env bash
# systemd boots, but without MKNOD there are no loop devices to mount snaps with.
# the container must not pretend that it is up

source common.sh

name=$(launch_rock setup_fails "${BOOT_FLAGS[@]}" "${LOOP_FLAGS[@]}" --cap-drop MKNOD)
trap 'dump_and_remove "$name"' EXIT

for ((i = 0; i < 40; i++)); do
    docker exec "$name" systemctl is-failed snap-rock.service && break
    sleep 0.5
done
wait_logged "$name" 'mknod: /dev/loop0'
[ "$(docker exec "$name" systemctl is-system-running --wait)" = degraded ]
[ "$(docker exec "$name" systemctl is-active default.target)" = inactive ]
[ "$(docker exec "$name" systemctl is-active snapd.socket)" = inactive ]
