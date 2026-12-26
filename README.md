# snap-rock

[![Ubuntu](https://img.shields.io/badge/Ubuntu-E95420?logo=ubuntu&logoColor=white)](https://ubuntu.com/)
[![rocks](https://img.shields.io/badge/%F0%9F%AA%A8-rocks-E95420)](https://documentation.ubuntu.com/rockcraft/)

bare-base [rock](https://documentation.ubuntu.com/rockcraft/) with pebble as pid 1, a real systemd (259) under it and the stock ubuntu snapd (2.78) on top of that, all from ubuntu 26.04 chisel slices. it is for test hosts and ci which need to `snap install` things, not a general application base.

```
docker run -d --name snaps \
  --cap-add SYS_ADMIN --cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE \
  --security-opt seccomp=seccomp.json --security-opt apparmor=unconfined \
  --device /dev/fuse \
  snap:2.78-26.04
docker exec snaps snap wait system seed.loaded
docker exec snaps snap install hello-world
docker exec snaps hello-world
docker stop -t 30 snaps
```

on an ubuntu host the snap only runs with an apparmor namespace, see below.

`snap`, `systemctl` and `journalctl` work from `docker exec` as they do on a host. snaps, their data and the journal survive a restart of the container. the container needs network, since snaps come from the store, most of them along with a base and the snapd snap.

## container flags

what for | flags
---|---
booting, and installing snaps | `--cap-add SYS_ADMIN`, and an apparmor option from the next table
mounting snaps, either | `--device /dev/fuse`
or | `--device /dev/loop-control --device-cgroup-rule 'b 7:* rmw'`
running snaps | `--cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE --security-opt seccomp=seccomp.json`

- without `/dev/fuse` the rock creates nodes for `/dev/loop0` to `63`, and snaps are mounted by the kernel. loop devices are shared with the host and its other containers.
- [`seccomp.json`](seccomp.json) in this repo is docker's default profile with `pivot_root` allowed, which snaps need to run. `seccomp=unconfined` works too, but allows everything.

apparmor decides how confined the snaps are:

host | flags | snaps
---|---|---
no apparmor, e.g. docker desktop | `--security-opt apparmor=unconfined`, or nothing | devmode
apparmor, but no snapd | `--security-opt apparmor=unconfined` | devmode
apparmor | `--security-opt apparmor=:<namespace>:unconfined` | devmode
apparmor | `--security-opt apparmor=:<namespace>:unconfined --cap-add MAC_ADMIN` | **strict**

- on a host with snapd, e.g. most ubuntu hosts, `apparmor=unconfined` lets snaps install but not run, since the host's `snap-confine` profile applies inside the container too.
- the namespace has to exist on the host. create one with `mkdir /sys/kernel/security/apparmor/policy/namespaces/<namespace>`. `make aa-ns` does that for the container of `make run`.
- give each container its own namespace. a devmode container breaks the strict containers which share its namespace, and can't run snaps in a namespace which a strict container has used. `rmdir` the namespace and create it again to start over.

in devmode the container is all there is between a snap and the host, and a container with `SYS_ADMIN` and no apparmor is as good as root on the host. only run snaps in the container which you would run on the host.

that is a lot of flags. `--privileged` replaces all of them, with every capability and device of the host, and no seccomp or apparmor profile. it is the least safe option, since nothing is left between a snap and the host.

- on a host with apparmor and snapd, snaps still install but don't run. an apparmor namespace next to `--privileged` only helps processes which the container starts itself, e.g. snap services. docker starts `docker exec` outside the namespace then, so running a snap needs `docker exec <c> aa-exec -n <namespace> -p unconfined -- /snap/bin/<app>` (tried with docker 29.1).
- `--privileged` is also the simple way to give a snap more than the flags in the first table. the `docker` snap needs `NET_ADMIN` for its nat rules, syscalls which `seccomp.json` doesn't allow, and a volume for its data, since overlay can't be mounted on the container's overlay:

```
docker run -d --privileged -v /var/snap/docker/common/var-lib-docker snap:2.78-26.04
```

podman takes the same flags, with some limits (tried with rootful podman 5.7):

- podman refuses an apparmor namespace with _"specified but not loaded"_. snaps are therefore always in devmode, and on a host with snapd they install but don't run.
- podman needs `/dev/fuse`. it sets `$container`, so snapd's systemd generator turns every snap mount into a fuse mount, and snaps don't install with loop devices.

kubernetes should take the same capabilities and devices (untested). it needs a device plugin or `privileged: true` for the devices. pod security `baseline` doesn't admit any of this.

## how it works

pebble has to be pid 1 of the container, and systemd refuses to run in system mode unless it is pid 1. so pebble preloads [`pebble-shim.c`](https://github.com/rockcrafters/systemd-rock/blob/main/systemd/259-26.04/files/pebble-shim/pebble-shim.c) into systemd, which tells systemd that it is. apart from that systemd is a normal child of pebble. the shim, the services and the check are from [systemd-rock](https://github.com/rockcrafters/systemd-rock):

```
pebble (pid 1)
  service systemd  -> systemd 259 -> journald, dbus, snapd, snap mounts, services of snaps
  service journal  -> journalctl --follow
  check systemd    -> systemctl is-active default.target
```

- the check passes once snapd is seeded, since `snapd.seeded.service` is part of the boot.
- stopping the container stops the services of snaps cleanly. they get up to 30s, but only if docker waits as long, hence the `-t 30`.
- the container exits when systemd does, with 10 or 1 if systemd failed. a systemd which hangs only fails the check.
- `docker exec <c> pebble logs journal` has the journal. `docker logs` only has pebble's own lines, unless the container is started with `--verbose` after the image name.

what snapd needs on top of that is in [`files/snap`](snap/2.78-26.04/files/snap):

- `snap-rock.service` runs [`setup`](snap/2.78-26.04/files/snap/usr/lib/snap-rock/setup) before anything of snapd starts, and nothing does if `setup` fails. `setup` hides apparmor from snapd unless snaps can be strict, creates the loop device nodes, and gives `snap-confine` its file capabilities, which rockcraft drops.
- `SNAP_REEXEC=0` is set for everything in the container, so that nothing switches to the store's snapd, which gets installed but isn't used.
- `mount.fuse.snapfuse` adds `nosuid` to snap mounts. without `nosuid`, nothing on a snap mount can be executed on some kernels, e.g. docker desktop's.

## what is missing

- `hostnamectl`, so `snap get system` fails without a key. with a key it works, apart from `system.hostname`.
- `ssh-keygen`, so `snap changes` shows a failed _"Initialize device"_ change. the store works without `ssh-keygen`.
- `strace` and `gdbserver`, for the `snap run` options of those names.
- udev and kmod. the container has the devices which the runtime gives it.

## troubleshooting

- **the container exits right away** systemd has nowhere to print early errors without a tty, so run the container with `-t -e SYSTEMD_LOG_TARGET=console`. a missing flag from the first table is the usual reason, or docker's own apparmor profile, which doesn't allow mounting.
- **the container never gets ready, and `snap wait` hangs** see what `docker exec <c> journalctl -u snap-rock` says. most likely the container lacks something for the loop devices.
- **snaps install but don't run** see what `docker exec <c> journalctl -u snap-rock` says about apparmor, and check the flags for running snaps.
- **_"Too many open files"_ in there** each container takes about 8 inotify instances, and ubuntu allows 128 per user. raise `fs.inotify.max_user_instances` on the host.
- **_"Supervising process ... which is not our child"_ in the journal** harmless. systemd compares the parent pid with the 1 it was told it has.

## developing

```
make build              # rockcraft pack (needs linux and rockcraft)
make load run           # skopeo into docker, run it with all the flags
make aa-ns run          # the same with strict confinement (needs root). NAME=<name> for a second one
make shell              # sh in the running rock
make test               # needs docker, spread and ssh-keyscan, using the rock from make build
make seccomp            # refresh seccomp.json from docker's default profile
```

the rock has the parts of systemd-rock, plus `local-slices` and `snap`:

- `systemd`, the services and the check are copied from systemd-rock. `pebble-shim` is built from the systemd-rock repo, at the tag in [`rockcraft.yaml`](snap/2.78-26.04/rockcraft.yaml).
- chisel writes a manifest for each part with slices, but an image has only one, so [`merge-manifests.jq`](snap/2.78-26.04/merge-manifests.jq) merges them. the build fails if the manifests disagree on a package or a file.

`snapd`, `fuse3` and `libfuse3-4` have no slices in chisel-releases yet, so [`slices/`](snap/2.78-26.04/slices) defines them, and [local-slices](https://github.com/rockcrafters/local-slices) overlays them on chisel-releases for the build. a patch in `slices/` also adds slices for `groupadd` and `groupdel`, which upstream only has in `passwd_bins`. the build fails once chisel-releases has any of these, so that we know to drop ours.

the tests are [spread](https://github.com/canonical/spread) tasks. they run in a privileged [spread-bread](https://github.com/lczyk/spread-bread) container with the docker socket of the host, so every rock they start is a container on the host. they install snaps from the store.

## license

the code in this repo is [Apache-2.0](LICENSE). what is in the image keeps its own licence. systemd is LGPL-2.1-or-later (with GPL-2.0-or-later parts), and snapd and pebble are GPL-3.0. per-package copyright files are under `/usr/share/doc/<pkg>/copyright` in the image. rockcraft's `license` key takes a single spdx id, so it is left unset.
