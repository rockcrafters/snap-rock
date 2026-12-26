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

`snap`, `systemctl` and `journalctl` work from `docker exec` as they do on a host. snaps, their data and the journal survive a restart of the container. it needs network, since snaps come from the store, most of them along with a base and the snapd snap.

## container flags

what for | flags
---|---
booting, and installing snaps | `--cap-add SYS_ADMIN`, and an apparmor option from the next table
mounting snaps, either | `--device /dev/fuse`
or | `--device /dev/loop-control --device-cgroup-rule 'b 7:* rmw'`
running snaps | `--cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE --security-opt seccomp=seccomp.json`

- without `/dev/fuse` the rock creates nodes for `/dev/loop0` to `63`, and snaps are mounted by the kernel. loop devices are shared with the host and its other containers.
- [`seccomp.json`](seccomp.json) is a file in this repo, docker's default profile with `pivot_root` allowed. snaps don't run without that. `seccomp=unconfined` works too, but allows everything.

apparmor decides how confined the snaps are:

host | flags | snaps
---|---|---
no apparmor, e.g. docker desktop | `--security-opt apparmor=unconfined`, or nothing | devmode
apparmor, but no snapd | `--security-opt apparmor=unconfined` | devmode
apparmor | `--security-opt apparmor=:<namespace>:unconfined` | devmode
apparmor | `--security-opt apparmor=:<namespace>:unconfined --cap-add MAC_ADMIN` | **strict**

- on a host with snapd, e.g. most ubuntu ones, `apparmor=unconfined` lets snaps install but not run, since the host's profile for `snap-confine` applies to the one in the container too.
- the namespace has to exist on the host. `mkdir /sys/kernel/security/apparmor/policy/namespaces/<namespace>` creates one, and `make aa-ns` does that for the container of `make run`.
- give each container a namespace of its own. a devmode container breaks the strict ones it shares one with, and can't run snaps in one which a strict container has used. `rmdir` the namespace and create it again to start over.

in devmode the container is all there is between a snap and the host, and a container with `SYS_ADMIN` and no apparmor is as good as root on the host. only run snaps in it which you would run there.

podman takes the same flags, with some limits (tried with rootful podman 5.7):

- snaps are always in devmode, since it refuses an apparmor namespace with _"specified but not loaded"_.
- on a host with snapd, snaps install but don't run, for the same reason.
- it needs `/dev/fuse`. it sets `$container`, and snapd's systemd generator then turns every snap mount into a fuse one, so snaps don't install with loop devices.

kubernetes should take the same capabilities and devices (untested). it needs a device plugin or `privileged: true` for the devices. pod security `baseline` doesn't admit any of this.

## how it works

pebble has to be pid 1 of the container, and systemd refuses to run in system mode unless it is pid 1. so pebble preloads [`pebble-shim.c`](https://github.com/rockcrafters/systemd-rock/blob/main/systemd/259-26.04/files/pebble-shim/pebble-shim.c) into it, which tells it that it is. apart from that systemd is a normal child of pebble. the shim, the services and the check are from [systemd-rock](https://github.com/rockcrafters/systemd-rock):

```
pebble (pid 1)
  service systemd  -> systemd 259 -> journald, dbus, snapd, snap mounts, services of snaps
  service journal  -> journalctl --follow
  check systemd    -> systemctl is-active default.target
```

- the check passes once snapd is seeded, since `snapd.seeded.service` is part of the boot.
- stopping the container stops the services of snaps cleanly. they get up to 30s, but only if docker waits as long, hence the `-t 30`.
- the container exits when systemd does, with 10 or 1 if it failed. a systemd which hangs only fails the check.
- `docker exec <c> pebble logs journal` has the journal. `docker logs` only has pebble's own lines, unless the container is started with `--verbose` after the image name.

what snapd needs on top of that is in [`files/snap`](snap/2.78-26.04/files/snap):

- `snap-rock.service` runs [`setup`](snap/2.78-26.04/files/snap/usr/lib/snap-rock/setup) before anything of snapd starts, and nothing does if it fails. it hides apparmor from snapd unless snaps can be strict, creates the loop device nodes, and gives `snap-confine` its file capabilities, which rockcraft drops.
- `SNAP_REEXEC=0` is set for everything in the container, so that nothing switches to the snapd from the store, which gets installed but isn't used.
- `mount.fuse.snapfuse` adds `nosuid` to the mounts of snaps. without it nothing on them can be executed on some kernels, e.g. the one of docker desktop.

## what is missing

- `hostnamectl`, so `snap get system` fails without a key. with a key it works, apart from `system.hostname`.
- `ssh-keygen`, so `snap changes` has an _"Initialize device"_ which failed. the store works without it.
- `strace` and `gdbserver`, for the options of `snap run` with those names.
- udev and kmod. the container has the devices which the runtime gives it.

## troubleshooting

- **the container exits right away** systemd has nowhere to print early errors without a tty, so run it with `-t -e SYSTEMD_LOG_TARGET=console`. a missing flag from the first table is the usual reason, or docker's own apparmor profile, which doesn't allow mounting.
- **the container never gets ready, and `snap wait` hangs** see what `docker exec <c> journalctl -u snap-rock` says. most likely it lacks something for the loop devices.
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

- `systemd`, the services and the check are copies of the ones there. `pebble-shim` is built from its repo, at the tag in [`rockcraft.yaml`](snap/2.78-26.04/rockcraft.yaml).
- chisel writes a manifest for each part with slices, and an image has one, so [`merge-manifests.jq`](snap/2.78-26.04/merge-manifests.jq) merges them. the build fails if they don't agree on a package or a file.

`snapd`, `fuse3` and `libfuse3-4` have no slices in chisel-releases yet, so [`slices/`](snap/2.78-26.04/slices) has them, and [local-slices](https://github.com/rockcrafters/local-slices) puts them on top of chisel-releases for the build. a patch there also adds slices for `groupadd` and `groupdel`, which upstream only has in `passwd_bins`. the build fails once chisel-releases has any of these, so that we know to drop ours.

the tests are [spread](https://github.com/canonical/spread) tasks. they run in a privileged [spread-bread](https://github.com/lczyk/spread-bread) container with the docker socket of the host, so every rock they start is a container on the host. they install snaps from the store.

## license

the code in this repo is [Apache-2.0](LICENSE). what is in the image keeps its own licence. systemd is LGPL-2.1-or-later (with GPL-2.0-or-later parts), and snapd and pebble are GPL-3.0. per-package copyright files are under `/usr/share/doc/<pkg>/copyright` in the image. rockcraft's `license` key takes a single spdx id, so it is left unset.
