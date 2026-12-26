#!/usr/bin/env bash
# a snap which needs a lot from the container, with the flags from the readme.
# the container it runs is the rock itself, so every layer of it gets used

source common.sh

volume=test_snap_docker_data
flags=(--cap-add ALL "${FUSE_FLAGS[@]}"
       --security-opt seccomp=unconfined --security-opt systempaths=unconfined
       -v "$volume:/var/snap/docker/common/var-lib-docker")
inner_flags=(--cap-add SYS_ADMIN --cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE
             --security-opt seccomp=/root/seccomp.json "${FUSE_FLAGS[@]}")
if [ -n "$AA_NS" ]; then
    flags+=(--security-opt "apparmor=:$AA_NS:unconfined")
    # a namespace of its own, since the outer snapd has profiles in $AA_NS. no
    # MAC_ADMIN, since the strict docker snap mounts the root of the inner rock
    # and snaps in it are then denied their own files
    inner_flags+=(--security-opt apparmor=:inner:unconfined)
fi

function cleanup() {
    [ -z "$AA_NS" ] || rmdir "$AA_NS_DIR/namespaces/inner" || true
    dump_and_remove "$name"
    docker volume rm --force "$volume" || true
}

function inner() {
    docker exec "$name" docker exec inner "$@"
}

docker volume rm --force "$volume"
name=$(launch_rock docker "${flags[@]}")
trap cleanup EXIT
wait_ready "$name"

docker exec "$name" snap install docker
for ((i = 0; i < 60; i++)); do
    docker exec "$name" docker info > /dev/null 2>&1 && break
    sleep 1
done
docker exec "$name" snap services docker.dockerd | grep -E '^docker\.dockerd +enabled +active'
if [ -n "$AA_NS" ]; then
    [ "$(docker exec "$name" snap debug confinement)" = strict ]
    docker exec "$name" mkdir /sys/kernel/security/apparmor/policy/namespaces/inner
fi

docker save "$IMAGE_NAME:latest" | docker exec -i "$name" docker load
docker cp "$SPREAD_PATH/seccomp.json" "$name:/root/seccomp.json"
docker exec "$name" docker run -d --name inner "${inner_flags[@]}" "$IMAGE_NAME:latest"
for ((i = 0; i < 120; i++)); do
    inner systemctl is-active default.target 2> /dev/null && break
    sleep 1
done

inner snap install hello-world
[ "$(inner hello-world)" = "Hello World!" ]
[ -z "$(inner systemctl --failed --no-pager --plain --no-legend)" ]

docker exec "$name" docker stop -t 30 inner
[ "$(docker exec "$name" docker inspect inner --format '{{.State.ExitCode}}')" = 0 ]
assert_no_failed_units "$name"
docker stop -t 30 "$name"
[ "$(docker inspect "$name" --format '{{.State.ExitCode}}')" = 0 ]
