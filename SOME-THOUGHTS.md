# snap-rock: some thoughts

the design is the right way round now. pebble is pid 1, systemd is a normal child with the pebble shim preloaded, and snapd sits on top with one oneshot unit (snap-rock.service) doing the container prep. the nested pid namespace and its nsx / nested-systemd / systemd-ready helpers are gone, and the diff is mostly deletions, which is what you want. the shim is byte-identical to the copy in systemd-rock today, and the setup script passes `sh -n`. nothing has been built or run here, so the rest is read-only review.

what i would tighten, most important first:

- pinning. the chisel part tracks `ubuntu-26.04` and the deb-security-manifest part tracks `main` (snap/2.78-26.04/rockcraft.yaml:61 and :131). a rebuild next month can cut different slices from the same rock version. pin both to a commit, or at least record the sha the rock was built from.
- the CI pack action is unpinned. .github/workflows/build.yaml:28 uses `canonical/craft-actions/rockcraft/pack@main`. the spread runner in .github/workflows/test.yaml:36-39 downloads from `releases/latest`, and the checksum comes from the same release, so it only proves the download matches itself. pin the action to a tag or sha, and the spread version to a tag.
- the version string lives in six places: snap/2.78-26.04/rockcraft.yaml:11, the directory name, makefile:9, spread.yaml:56, and '2.78-26.04' twice in .github/workflows/ci.yaml:19 and :25. nothing checks they agree. the snapd version the rock claims is also just a label, so a bump of the slices can leave it wrong. a one-line check in ci (grep the rockcraft version against the dir and the makefile) would catch drift.
- the shim is vendored from systemd-rock with no check. it is identical today, but the next edit to one copy will silently not reach the other. a `cmp` against the sibling in ci would be a sensible gate, or a make target that copies it.
- the chisel override guard (rockcraft.yaml, override-build) fails the build if chisel-releases already has a vendored slice name. that is good, but it only fires once upstream has the slices, so the vendored copies in slices/ (fuse3, libfuse3-4, snapd) should get a removal note in the readme.

things i checked and did not find a problem with:

- every runtime binary the setup script calls (setcap, capsh, grep, seq, mknod, mount, sh) is covered by a slice in the cut list, and the systemd slices carry systemctl, journalctl and systemd-journald for the services.
- nothing in the readme or the workflows still points at the deleted nsx, nested-systemd, systemd-ready or boot.d/20-snapd.
- the new files are all ascii text, and the snapfuse helper is a plain shell script.

not covered here, as asked: no docker, rockcraft or spread runs, so the slice cut itself is unverified.

## set -e in the setup script

the old boot hook (`boot.d/20-snapd`, now deleted) guarded every step that can fail in a container: `setcap ... || true`, `mount -t tmpfs ... 2>/dev/null || true` and `mknod ... 2>/dev/null || true`. the new `files/snapd/usr/lib/snap-rock/setup` runs under `set -eu` and drops most of those guards:

- `setup:6` setcap is now fatal. it needs CAP_SETFCAP, which docker's default set has, so this only bites on a runtime that drops it.
- `setup:25` the tmpfs over `/sys/module/apparmor` is unguarded, while the two `umount` / `mount` lines next to it keep `|| true`. it needs CAP_SYS_ADMIN, which the readme requires, so again only a misconfigured container hits it.
- `setup:34` the `mknod` loop is unguarded. one failure stops the loop with the nodes below it made and the ones above missing, and snapd then mounts through a loop it can't open.

the failure mode is the part that matters. `snap-rock.service` is only `Before=` the snapd units and nothing `Requires=` it, so a failed setup still lets snapd start, and the pebble check (`systemctl is-active default.target`) doesn't look at it either. the container comes up "ready" with apparmor unhidden or no loop nodes, and the only trace is a failed unit in `systemctl --failed`. the cheap fixes are `|| true` on setcap and the loop, and a `Requires=snap-rock.service` (or an `OnFailure=`) on the snapd units, so a broken prep shows up at boot rather than at the first `snap install`.
