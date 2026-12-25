#!/usr/bin/env bash
# the point of a real systemd. mosquitto is a small snap with a daemon

source common.sh

name=$(launch_rock service "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

unit=snap.mosquitto.mosquitto.service
docker exec "$name" snap install mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +active'
docker exec "$name" snap logs mosquitto | grep -q .
wait_logged "$name" "systemd\[[0-9]+\]: Started $unit"

# REGRESSION: only snapd.service had it, so the snap command in the services of
# snaps would have switched to the snapd from the store
for service in snapd.service "$unit"; do
    pid=$(docker exec "$name" systemctl show "$service" -p MainPID --value)
    docker exec "$name" grep -qzx 'SNAP_REEXEC=0' "/proc/$pid/environ"
done

docker exec "$name" snap stop mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +inactive'
docker exec "$name" snap start mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +active'

# the memory limit of a quota group reaches the cgroup, and doesn't go away with
# a restart of the container
docker exec "$name" snap set-quota limited --memory=128MB mosquitto
quota=/sys/fs/cgroup/snap.limited.slice/memory.max
[ "$(docker exec "$name" cat "$quota")" = 128000000 ]

# stopping the container is a shutdown, well within the grace period
start=$SECONDS
docker stop -t 30 "$name"
[ $((SECONDS - start)) -lt 15 ]
[ "$(docker inspect "$name" --format '{{.State.ExitCode}}')" = 0 ]

# REGRESSION: the drop-in with nosuid was written after systemd had read the
# mount units of installed snaps
docker start "$name"
wait_ready "$name"
assert_no_failed_units "$name"
docker exec "$name" systemctl is-active "$unit"
[ "$(docker exec "$name" cat "$quota")" = 128000000 ]
docker exec "$name" mount | grep '/snap/mosquitto/' | grep 'fuse.snapfuse' | grep -q 'nosuid'

docker exec "$name" snap remove mosquitto
docker exec "$name" test ! -e "/etc/systemd/system/$unit"
docker exec "$name" test ! -e /snap/mosquitto
