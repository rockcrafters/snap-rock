#!/usr/bin/env bash
# build on the systemd rock as a user would, with one enabled unit copied in.
# systemd has to start it at boot, restart it when it dies and stop it with the
# container.

source common.sh

IMAGE=spread-test-systemd-app
docker build --build-arg "BASE=$SYSTEMD_IMAGE:latest" -t "$IMAGE:latest" .

name=$(launch_rock systemd "${BOOT_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT

wait_ready "$name" 60 1

[ "$(docker exec "$name" nsx systemctl is-system-running)" = running ]
docker exec "$name" nsx systemctl --version | grep -qE "^systemd ${SYSTEMD_VERSION%-*} "

# journald and dbus are alive inside the namespace
docker exec "$name" nsx journalctl -b --no-pager -n 3 | grep -q .
docker exec "$name" nsx dbus-send --system --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.systemd1 |
    grep -q 'boolean true'

# the unit came up with the boot, and comes back after a kill
function app_pid() { docker exec "$name" nsx systemctl show app.service -p MainPID --value; }
[ "$(docker exec "$name" nsx systemctl is-active app.service)" = active ]
before=$(app_pid)
docker exec "$name" nsx systemctl kill -s KILL app.service
for ((i = 0; i < 20; i++)); do
    after=$(app_pid)
    [ "$after" != 0 ] && [ "$after" != "$before" ] && break
    sleep 0.5
done
[ "$after" != 0 ] && [ "$after" != "$before" ]

# the unit is stopped with the container, not killed
docker exec "$name" test ! -e /var/log/app-stopped
docker stop -t 30 "$name"
[ "$(docker inspect "$name" --format '{{.State.ExitCode}}')" = 0 ]
docker cp "$name:/var/log/app-stopped" - > /dev/null
