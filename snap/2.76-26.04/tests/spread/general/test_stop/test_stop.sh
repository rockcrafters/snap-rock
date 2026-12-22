#!/usr/bin/env bash
# pebble sends SIGTERM to the service; the wrapper turns it into SIGRTMIN+3 for
# the nested systemd. the container must stop well inside docker's grace period
# and exit 0, not be SIGKILLed.

source common.sh

name=$(launch_rock stop "${BOOT_FLAGS[@]}" "${FUSE_FLAGS[@]}")
trap 'docker rm --force "$name" &>/dev/null || true' EXIT

wait_ready "$name" 60 2

start=$(date +%s)
docker stop -t 30 "$name"
elapsed=$(( $(date +%s) - start ))
[ "$elapsed" -lt 15 ]

code=$(docker inspect "$name" --format '{{.State.ExitCode}}')
[ "$code" = 0 ]
