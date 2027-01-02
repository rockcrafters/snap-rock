#!/usr/bin/env bash
# the lxd snap runs an unprivileged system container, and a snap in it, with
# nearly the flags of the docker snap

source common.sh

volume=test_snap_lxd_data
flags=(--cap-add ALL "${FUSE_FLAGS[@]}"
       --security-opt seccomp=unconfined --security-opt systempaths=unconfined
       -v "$volume:/var/snap/lxd/common/lxd")
if [ -n "$AA_NS" ]; then
    flags+=(--security-opt "apparmor=:$AA_NS:unconfined")
fi

function cleanup() {
    # lxd keeps a namespace for each container which it didn't get to stop
    [ -z "$AA_NS" ] || rmdir "$AA_NS_DIR"/namespaces/* 2> /dev/null || true
    dump_and_remove "$name"
    docker volume rm --force "$volume" || true
}

function c1() {
    docker exec "$name" lxc exec c1 -- "$@"
}

docker volume rm --force "$volume"
name=$(launch_rock lxd "${flags[@]}")
trap cleanup EXIT
wait_ready "$name"

# docker mounts /sys read-only, and then the kernel doesn't let a user namespace
# mount a sysfs of its own. before the install, since the snap keeps the mounts
# it first saw
docker exec "$name" mount -o remount,rw /sys

docker exec "$name" snap install lxd
docker exec "$name" lxd waitready --timeout 120
docker exec "$name" snap services lxd.daemon | grep -E '^lxd\.daemon +enabled +active'
if [ -n "$AA_NS" ]; then
    [ "$(docker exec "$name" snap debug confinement)" = strict ]
fi

docker exec "$name" lxd init --auto --storage-backend dir
if [ -n "$AA_NS" ]; then
    # lxd gives each container an apparmor namespace below the one of the rock,
    # and the kernel lets nothing load profiles that deep from a user namespace.
    # hide apparmor as the rock does for itself, and snapd there uses devmode
    printf '%s\n' \
        'lxc.mount.entry = tmpfs sys/module/apparmor tmpfs ro,nosuid,nodev 0 0' \
        'lxc.mount.entry = tmpfs sys/kernel/security tmpfs ro,nosuid,nodev 0 0' \
        | docker exec -i "$name" lxc profile set default raw.lxc -
fi
docker exec "$name" lxc launch ubuntu-minimal:24.04 c1
for ((i = 0; i < 120; i++)); do
    [ "$(c1 systemctl is-system-running 2> /dev/null)" != running ] || break
    sleep 1
done
[ "$(c1 systemctl is-system-running)" = running ]

# unprivileged, with an address from the bridge of lxd, and lxcfs
c1 cat /proc/self/uid_map | grep -qE '^ +0 +1000000 '
for ((i = 0; i < 30; i++)); do
    docker exec "$name" lxc list c1 -c 4 -f csv | grep -q eth0 && break
    sleep 1
done
docker exec "$name" lxc list c1 -c 4 -f csv | grep eth0
c1 grep -q ' /proc/cpuinfo .* fuse.lxcfs ' /proc/self/mountinfo

c1 snap wait system seed.loaded
c1 snap install hello-world
[ "$(c1 hello-world)" = "Hello World!" ]
[ -z "$(c1 systemctl --failed --no-pager --plain --no-legend)" ]

docker exec "$name" lxc stop c1
[ "$(docker exec "$name" lxc list c1 -c s -f csv)" = STOPPED ]
assert_no_failed_units "$name"
docker stop -t 60 "$name"
[ "$(docker inspect "$name" --format '{{.State.ExitCode}}')" = 0 ]
