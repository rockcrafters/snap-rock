# snap-rock

[![Ubuntu](https://img.shields.io/badge/Ubuntu-E95420?logo=ubuntu&logoColor=white)](https://ubuntu.com/)
[![rocks](https://img.shields.io/badge/%F0%9F%AA%A8-rocks-E95420)](https://documentation.ubuntu.com/rockcraft/)

bare-base [rock](https://documentation.ubuntu.com/rockcraft/) that runs the stock ubuntu snapd (2.78) with pebble as pid 1, on top of a real systemd (259, ubuntu 26.04 chisel slices). `docker exec <c> snap install <thing>` works.

```
docker run -d --name sysd \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp \
  --cap-add SYS_ADMIN --cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined \
  --device /dev/fuse \
  snap:2.78-26.04
docker exec sysd snap wait system seed.loaded
docker exec sysd snap install hello-world
docker exec sysd snap run hello-world      # Hello World!
docker exec sysd nsx systemctl status       # the systemd inside
docker rm -f sysd
```

there is a second, smaller rock in here, `systemd`, with the same nested systemd and no snapd. see [the systemd rock](#the-systemd-rock).

## how it works

systemd refuses to run unless it is pid 1 of its pid namespace, and pebble has to be pid 1 of the container. so the one pebble service, `nested-systemd`, starts systemd inside a nested pid+mount namespace:

```
pebble (pid 1)
  service systemd  -> unshare --pid --fork --mount-proc --propagation unchanged /usr/lib/systemd/systemd
    systemd 259 (pid 1 of the nested ns)
      journald, dbus
      snapd.socket / snapd.service, snap mount units, snap.*.service
```

- `nsx <cmd>` ("namespace exec") runs a command inside that namespace (`nsenter -t <pid> -p -m`); it is a no-op when already inside. `/usr/local/bin/snap` is `nsx /usr/bin/snap`, so `snap` from `docker exec` or `pebble exec` reaches the daemon, and `nsx bash` (`make shell`) gives a shell where `systemctl`, `journalctl` and `snap` behave as on a host. `/snap/bin` is on the image's PATH.
- `/snap/*` mounts made inside propagate back out (the wrapper marks `/` rshared before unsharing), so the outer namespace sees installed snaps too. anything that talks to systemd or snapd, or needs the pid namespace (`snap run`), goes through `nsx`.
- pebble's SIGTERM is turned into SIGRTMIN+3 for the nested systemd, so `docker stop` is a clean shutdown (well under a second).
- the wrapper mounts its own read-write `cgroup2` in the container's cgroup namespace before starting systemd. docker's read-only mount is not enough and a bind mount of the host tree gives systemd and snapd a view that does not match `/proc/self/cgroup` (journald fails to start, `snap-update-ns` freezes its own scope).
- `SNAP_REEXEC=0` everywhere (image environment, `snapd.service` drop-in): the image is immutable, the daemon must not replace itself with the snapd snap from the store. the snapd snap still gets installed as a prerequisite of core-based snaps; it is not used.
- pebble checks: `systemd-ready` (systemd finished booting; if it stops answering, pebble shuts the container down) and `snapd-ready` (`snap version` answers). journald forwards to the console, so `docker logs` / `pebble logs systemd` carry the whole journal.

## runtime contract

tiers. everything is `--cap-add` and `--security-opt`, no `--privileged`.

| tier | flags | what works |
| --- | --- | --- |
| boot | `--tmpfs /run --tmpfs /run/lock --tmpfs /tmp --cap-add SYS_ADMIN --security-opt apparmor=<see below>` | systemd boots (`running`, nothing failed), journald, dbus, snapd seeds; `snap install`/`remove` with a mount source |
| run | + `--cap-add DAC_READ_SEARCH --cap-add SYS_PTRACE --cap-add SYS_RESOURCE --security-opt seccomp=unconfined` | `snap run`: snap-confine needs those capabilities and `pivot_root`, which docker's default seccomp profile denies |
| mount source | `--device /dev/fuse` **or** `--device /dev/loop-control --device-cgroup-rule 'b 7:* rmw'` | with fuse, snapd mounts snaps with squashfuse; without it, kernel squashfs through loop devices (the wrapper creates nodes for `/dev/loop0-63`; loop devices are host-global, the host's own are skipped). if both are given, fuse wins |

apparmor, which decides how confined the snaps are:

| host | `--security-opt` | result |
| --- | --- | --- |
| kernel without apparmor (docker desktop, ...) | `apparmor=unconfined` (accepted, no-op) | snaps run as devmode (`snap debug confinement` = `partial`) |
| ubuntu host, no namespace | `apparmor=unconfined` | boots and installs; the host's own `/usr/lib/snapd/snap-confine` profile attaches to the rock's snap-confine by path and `snap run` gets an exec denial. the wrapper warns about it |
| ubuntu host, own namespace | `apparmor=:snap-rock:unconfined` after `mkdir /sys/kernel/security/apparmor/policy/namespaces/snap-rock` on the host (`make aa-ns`) | devmode; nothing of the host's policy attaches |
| ubuntu host, own namespace + `--cap-add MAC_ADMIN` | same | the wrapper exposes securityfs, snapd loads its profiles into the namespace, snaps run **strict**: `snap debug confinement` = `strict`, `hello-world.evil` is denied |

`seccomp=unconfined` is the blunt form; a docker default profile with `pivot_root` added should do (untested). without any flags the service cannot start and the container exits, on purpose. docker's own `docker-default` apparmor profile denies the wrapper's mounts, so some `apparmor=` option is always needed on apparmor hosts.

podman: the same caps and devices. kubernetes: `capabilities.add`, a fuse device plugin or `privileged: true`, memory-backed `emptyDir`s for `/run` and `/tmp`; pod security `baseline` will not admit it.

## the systemd rock

journald, dbus and whatever units you add. it is for running or testing packaged units in a container, and a starting point for rocks of software which needs systemd. if your app is happy under pebble alone, use pebble.

it needs only the boot tier of the contract above, and no mount source. to add a unit, copy it in and enable it:

```
FROM systemd:259-26.04
COPY app.service /etc/systemd/system/
RUN systemctl enable app.service
```

```
docker run -d --name app \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp \
  --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
  <your-image>
docker exec app nsx systemctl status app
```

there is no `apt` in it, so for anything with dependencies copy the `chisel` and `systemd` parts, with `files/systemd/`, into a rockcraft.yaml of your own and add slices to the cut. `/bin/sh` is dash, there is no bash.

## what is in the image

- ubuntu 26.04 chisel slices: `systemd` and the base userland are cut from the [`chore/26.04/fix-systemd`](https://github.com/lczyk/chisel-releases/tree/chore/26.04/fix-systemd) branch of chisel-releases, the rest from upstream. `systemd_core` (pid 1, journald, sysusers, tmpfiles, the targets a packaged unit names, pid 1 on the system bus) plus `systemd_detect-virt`, which snapd runs to choose fuse over loop devices and to skip udev rule reloads in a container. no logind, hostnamed, localed, timedated or networkd: nothing in the container needs them. then `dbus`, `libc-bin`, `base-files`, `base-passwd`, bash, dash, coreutils, grep, sed, tar, gzip, procps, util-linux, mount, libcap2-bin, squashfs-tools, apparmor, ca-certificates, tzdata.
- `snapd`, `fuse3` and `libfuse3-4` have no chisel slices upstream, so `slices/` here carries a first cut of them (`snapd_bins`, `snapd_confine`, `snapd_daemon`, `snapd_fuse`, `fuse3_bins`, `libfuse3-4_libs`), overlaid on the chisel-releases checkout at build time. they are meant to go to the branch and then upstream. what they leave out of the snapd deb: the ubuntu core only tooling (`snap-bootstrap`, `snap-preseed`, `snap-recovery-chooser`, `snap-repair`, `snap-fde-keymgr`, `snap-gpio-helper`, about half of the deb), the strace / gdbserver shims, the user session agent and desktop integration, shell completion. none of the deb's dependency closure is in the image: what used to arrive with it (`systemd`, `udev`, `dbus`, `apparmor`, `openssh-client`, `adduser`, `debconf`, ...) is either a slice above or not wanted.
- rock-side fixups that a deb postinst would normally do: `snap-confine` file capabilities, `/var/lib/snapd/void`, unit enablement, plus `/usr/sbin/init`, `default.target -> multi-user.target`, masks for getty/firstboot/modules-load/udevd, an empty `/etc/machine-id`, `/usr/src` and the other directories snap-confine bind-mounts into every snap.

## what is not there / caveats

- **confinement**: strict only inside an apparmor namespace of its own with `CAP_MAC_ADMIN` (see the contract). everywhere else snapd runs everything as devmode (`snap debug confinement` = `partial`) and the container is the security boundary. seccomp filtering of snaps works either way.
- **squashfuse 0.5.x bug**: on a `fuse.snapfuse` mount without `nosuid`, every `execve` fails with EINVAL (the kernel's `security.capability` xattr lookup goes wrong). the wrapper installs a drop-in that adds `nosuid` to all snap mount units on the fuse path. the loop-device path does not need it.
- no udev, no kmod, no resolved/timesyncd (masked or absent: containers get devices, dns and time from the runtime).
- no `hostnamectl`: `snap get system` with no key (or `-d`) and `snap get system system.hostname` fail with _"cannot get hostname"_, because snapd reads the hostname through it. everything else under `snap get system` works, and `snap set system hostname=` is ubuntu core only anyway. `systemd_hostname` would fix it, at the price of `systemd-hostnamed`, polkit and most of the system units that were taken out.
- no `ssh-keygen`: snapd generates its device key with it, so the "Initialize device" change (store registration, after the first `snap install`) fails and retries with backoff. nothing depends on it, the store serves unregistered devices; `snap changes` shows the error. `openssh-client_bins` would fix it.
- `snap run --strace` and `--gdb` are out with their shims; there is no strace or gdbserver in the image.
- `snap remove` takes a snapshot with `tar` and `gzip`; they are in the image for that reason only.
- the snapd snap and the base snaps are downloaded from the store on first use, so the container needs network for anything snap.

## developing

```
make build              # rockcraft pack, both rocks (needs linux and rockcraft)
make load run           # skopeo both into docker, run the snap rock with the full contract
make shell              # bash inside the nested systemd
make check              # both rocks carry the same systemd files
make test               # needs docker, spread and ssh-keyscan, using the rock from make build
```

tests are [spread](https://github.com/canonical/spread) tasks under `tests/spread/`. spread runs them in a privileged [spread-bread](https://github.com/lczyk/spread-bread) `bread-docker` container with the host's docker socket mounted, so every rock they start is a sibling container on the host. the backend is inline in `spread.yaml`. tests: `test_boot`, `test_stop`, `test_snap` (fuse), `test_loop_route`, `test_snap_service` (mosquitto), `test_tiers`, and `test_systemd` for the systemd rock.

## layout

the `chisel` part makes one cut of every slice in the image. its source is a chisel-releases branch, which rockcraft's own `stage-packages` cannot cut from, and `slices/*.yaml` is copied over the checkout first. the build fails as soon as a local slice file is identical to the one in chisel-releases, so we know to remove it. the `systemd` and `snapd` parts then add each component's own files from `files/<part>/`, laid out as in the image, and the postinst work they redo.

```
makefile
spread.yaml         the backend and the suite
tests/spread/       lib/common.sh + general/test_*
snap/2.78-26.04/
  rockcraft.yaml
  files/systemd/    usr/local/bin/{nested-systemd,nsx,systemd-ready}, journald drop-in
  files/snapd/      usr/local/bin/snap, snapd.service drop-in, snap mount drop-in,
                    usr/lib/nested-systemd/boot.d/20-snapd (setcap, apparmor, fuse-or-loop)
  slices/           snapd.yaml, fuse3.yaml, libfuse3-4.yaml: chisel slices not upstream yet
systemd/259-26.04/
  rockcraft.yaml
  files/systemd/    a copy of the one above
```

`nested-systemd` runs every executable in `/usr/lib/nested-systemd/boot.d/` before it unshares, so a part can prepare the container for its own component without the systemd part knowing about it.

`files/systemd/` is in both rocks, since a managed rockcraft build only sees its own project dir. edit one, copy it to the other. `make check` fails when they differ, and `make build` and ci run it.

## license

systemd is LGPL-2.1-or-later (with GPL-2.0-or-later parts), snapd is GPL-3.0; per-package copyright files are under `/usr/share/doc/<pkg>/copyright` in the image. rockcraft's `license` key takes a single spdx id, so it is left unset.
