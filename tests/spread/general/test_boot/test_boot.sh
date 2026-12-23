#!/usr/bin/env bash
# boot with the minimum contract (BOOT_FLAGS + fuse) and check the things the
# rest of the suite takes for granted.

source common.sh

name=$(launch_rock boot "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 2

# pebble sees one service, active
docker exec "$name" pebble services | grep -E '^systemd +enabled +active'

# systemd finished booting with nothing failed. degraded is tolerated by the
# ready check but this image should be clean.
state=$(docker exec "$name" nsx systemctl is-system-running || true)
[ "$state" = running ] || [ "$state" = degraded ]
[ -z "$(docker exec "$name" nsx systemctl --failed --no-pager --plain --no-legend)" ]

# journald and dbus are alive inside the namespace
docker exec "$name" nsx journalctl -b --no-pager -n 3 | grep -q .
docker exec "$name" nsx dbus-send --system --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.systemd1 |
    grep -q 'boolean true'

# snapd answers and seeds itself (classic fallback model, no seed dir)
wait_seeded "$name" 60 2

# chisel cuts the newest snapd in the archive, whatever the rock is called
snapd_version=$(docker exec "$name" snap version | awk '$1 == "snapd" { print $2 }')
[[ "$snapd_version" =~ ^"${SNAP_VERSION%-*}"([.+~]|$) ]]

docker exec "$name" snap wait system seed.loaded

# the wrapper's re-exec guard is in place for the daemon
docker exec "$name" nsx systemctl show snapd.service -p Environment | grep -q SNAP_REEXEC=0

# the snap mount drop-in is armed on the fuse path
docker exec "$name" test -f /run/systemd/system/snap-.mount.d/10-nosuid.conf

# the snap wrapper resolves before /usr/bin/snap
docker exec "$name" sh -c 'command -v snap' | grep -q '^/usr/local/bin/snap$'
