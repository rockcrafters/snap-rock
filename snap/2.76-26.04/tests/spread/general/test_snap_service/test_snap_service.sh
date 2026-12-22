#!/usr/bin/env bash
# the point of carrying a real systemd: snap services are systemd units, with
# journal, restart and all. mosquitto is a small official snap with a daemon.

source common.sh

name=$(launch_rock service "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 2
wait_seeded "$name" 60 2

if ! docker exec "$name" snap info mosquitto >/dev/null 2>&1; then
    echo "mosquitto not reachable in the store, skipping"
    exit 0
fi

docker exec "$name" snap install mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +active'
docker exec "$name" nsx systemctl is-active snap.mosquitto.mosquitto.service
docker exec "$name" nsx journalctl -u snap.mosquitto.mosquitto.service --no-pager -n 5 | grep -q .

# stop/start through snapd, which drives systemd
docker exec "$name" snap stop mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +inactive'
docker exec "$name" snap start mosquitto
docker exec "$name" snap services mosquitto | grep -E '^mosquitto\.mosquitto +enabled +active'

docker exec "$name" snap remove mosquitto
# unit file gone and nothing running (systemd may still list the unit as
# not-found until its next reload)
docker exec "$name" test ! -e /etc/systemd/system/snap.mosquitto.mosquitto.service
docker exec "$name" nsx systemctl is-active --quiet snap.mosquitto.mosquitto.service && exit 1
docker exec "$name" nsx sh -c '! mount | grep -q "/snap/mosquitto/"'
