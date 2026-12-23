#!/usr/bin/env bash
# tier 1 (BOOT_FLAGS + a mount source): systemd boots, snapd installs and
# removes, but snap-confine refuses to run anything. the readme promises exactly
# this; keep it true.

source common.sh

name=$(launch_rock tiers "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 2
wait_seeded "$name" 60 2

docker exec "$name" snap install hello-world
docker exec "$name" ls /snap/hello-world/current/meta/snap.yaml

# no DAC_READ_SEARCH etc: snap-confine bails out with its permissions message
out=$(docker exec "$name" snap run hello-world 2>&1 || true)
echo "$out" | grep -qiE 'snap-confine.*(permission|capabilit)|cap_dac_read_search'

docker exec "$name" snap remove hello-world

# and no flags at all: the service cannot start, pebble shuts down, the
# container exits instead of pretending to be up
name2=test_snap_tiers_none
docker rm -f "$name2" &>/dev/null || true
docker run -d --name "$name2" "$SNAP_IMAGE:latest" >/dev/null
sleep 25
state=$(docker inspect "$name2" --format '{{.State.Status}}')
docker logs "$name2" 2>&1 | grep -v '^$' || true
docker rm -f "$name2" &>/dev/null || true
[ "$state" = exited ]
