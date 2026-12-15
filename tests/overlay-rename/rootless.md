# Rootless overlay on private tmpfs

An ordinary account can create a data overlay in a mount namespace owned by
its child user namespace. Mount a private tmpfs in that namespace, then make
four separate directories on that attachment for the lower layer, upper
layer, empty work directory, and merged view. The account must own each
directory. The upper, work, and merged directories must allow writes. Vinix
locks `nosuid`, `nodev`, and `noexec` on the overlay and its bind aliases.

The private profile supports one lower directory and a writable upper. Layer
directories must use the direct tmpfs attachment created by the same user
namespace. Copy-up requires the mount owner's UID and GID on the lower inode
and read access for a regular file. The kernel owns the overlay markers, which
stay in its internal namespace. Administrator-provisioned disk overlays use
the existing mount path.

Build each native kernel in an isolated worktree and run the maintained
fixture in a fresh state directory.

```sh
USE_TCG=0 build-support/run-v-tool.sh tests/overlay-rename/run.v \
  --arch aarch64 --kernel-dir /path/to/arm/kernel \
  --state-dir /external/overlay-arm --case rootless

USE_TCG=1 build-support/run-v-tool.sh tests/overlay-rename/run.v \
  --arch x86_64 --kernel-dir /path/to/x86/kernel \
  --state-dir /external/overlay-x86 --case rootless
```

The guest drops to UID/GID 1000, then maps those IDs to root within its child
user namespace. It checks refusals for inherited tmpfs, layers from different
attachments, overlapping directories, and a nonempty work directory. It
verifies copy-up of files and directories, preservation of the lower data,
locked remount flags through both routes, and whiteout readback after remount.
The parent checks that it still sees its original mount point after the child
unmounts and exits.

## 8 December 2026 qualification

AArch64 HVF and x86-64 TCG passed layer admission, file and directory copy-up,
flag locks on the original attachment and its bind alias, whiteout readback
after remount, and mount namespace isolation. Readback from each stopped ISO
matched the kernel and fixture used by the controller.

The kernel inputs are recorded as a patch on `a8e24eebc` in
`~/.local/state/vinix/section17-rootless-overlay.3QHlmD`. The verified bundle
contains both boot ISOs, build and serial logs, fixture executables, receipts
and ISO readback. Its `SHA256SUMS` digest is
`06cfca01b7e6d4553649517f4aa3aff9064ece97f7908c2162bc19140395787b`.
