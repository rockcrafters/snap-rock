#!/usr/bin/env bash
# a real tool from the store. it needs the network, its cache and the home of the
# user

source common.sh

name=$(launch_rock chisel "${BOOT_FLAGS[@]}" "${RUN_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'dump_and_remove "$name"' EXIT
wait_ready "$name"

docker exec "$name" snap install chisel
docker exec "$name" chisel version | grep -qE '^v[0-9]+\.'

# an old release, since chisel takes ~20s longer to read the newer ones
docker exec "$name" mkdir /root/cut
docker exec "$name" chisel cut --release ubuntu-22.04 --root /root/cut busybox_bins base-files_release-info
docker exec "$name" chroot /root/cut /bin/busybox grep -x 'VERSION_ID="22.04"' /etc/os-release
