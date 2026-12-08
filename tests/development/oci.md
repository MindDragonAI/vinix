# Native OCI lifecycle

Prepare a root-relative overlay from signed Alpine packages for `crun`, musl,
libcap, json-c and libseccomp. Preserve the runtime's library files and aliases.
The [fixture](oci/config.json) runs a static V executable from a minimal OCI
root with `noNewPrivileges` and a read-only root filesystem. The runner boots
a disposable VM with networking disabled and uses crun's standard root pivot.

```sh
v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/development/oci/run.v "$AARCH64_KERNEL" "$CRUN_OVERLAY" "$STATE"
```

Pass a fresh state directory. The runner defaults to `aarch64-linux-musl-gcc`
for the probe. Set `VINIX_OCI_ARCH=x86_64` and supply the matching kernel and
overlay to use `x86_64-linux-musl-gcc`. `OCI_AARCH64_CC` and `OCI_X86_64_CC`
select compatible cross-compilers. The kernel setup follows the
[hardware test prerequisites](../hardware-platform/README.md).

## Stock runc baseline

Set `VINIX_OCI_RUNTIME=runc` and supply a root-relative overlay with the
signed `runc` executable, musl and libseccomp to run the same baseline
bundle through stock runc. This profile runs as guest root with runc's
default cgroup manager. The bundle retains its read-only root, private
mount, PID, UTS, IPC and network namespaces and restricted `/proc` mount.

On 7 December 2026, Alpine `runc` 1.2.2-r5 reported its version on AArch64
Vinix under QEMU HVF. `create` reached the `/proc` mount and failed when
`openat2` on `/proc/thread-self/fd/` returned `EOPNOTSUPP`. This reproduces
the [authenticated Docker runtime's procfs blocker](../../docs/alpine-userland-provenance.md#authenticated-docker-runtime-qualification)
with the standalone OCI CLI. The retained kernel contains the sealed-memfd
exec change. Its source base was `71bb5839865c7995aeccd23bb4be92307f13e05e`
with the retained CPU migration patch.

Ubuntu Linux `6.8.0-147-generic` under AArch64 HVF ran the same executable,
probe and bundle. `create`, `state`, forced deletion and `run` passed. The
probe observed PID 1, its private hostname, an absent outer-guest file and
`EROFS` on root writes. The default crun profile also passed on x86-64 Vinix.
The runner refused an unknown runtime and unsupported runc profile
combinations before creating state.

Native boot and Linux disk readback matched the authenticated Alpine
runtime files and the fixture binaries and configuration. The 29-entry
`SHA256SUMS` under `/Users/alex/.local/state/vinix/section17-runc-baseline.omGAjg`
verified with SHA-256
`dfdbc8c39c7e3a5a5bc67787e208905091e9cf4e97def4d153d9b0f5faa48a89`.
Restored image digests are in `media-uncompressed.sha256`.

### Confined procfs lookup replay

The AArch64 resolver candidate from `c4dbe7bd23971678e7c17de0fb6312bdda948bdb`
and the retained patch passed the previous `/proc` mount step with the
same signed runtime, probe and OCI bundle. The next operation in `create`
was cgroup device policy setup. Runc reported `ENOSYS` from
`bpf_prog_query(BPF_CGROUP_DEVICE)` and did not reach `state` or `run`.

Independent boot-media readback verified kernel SHA-256
`2701a7be935c8dcfa26896e9851eb314e9d70b4e2b79b09856e5934bff5aeb8f`
and matched the unchanged fixture and runtime bytes against the baseline
image. All 12 entries in the evidence manifest under
`/Users/alex/.local/state/vinix/section17-runc-proc-candidate.RDfAAB`
verified. The manifest SHA-256 is
`d986843d334ce3c76c327c7e009c9ec81c29bb9d1ae5fb5d88b7f9757c66a856`.

### Cgroup device policy qualification

Set `VINIX_OCI_DEVICES=1` to run the rootful cgroup v2 device-policy probe.
With `VINIX_OCI_RUNTIME=runc`, it also selects the
[device rules bundle](oci/devices-config.json). Use a signed runtime overlay,
a matching kernel and a fresh state directory.

```sh
VINIX_OCI_RUNTIME=runc VINIX_OCI_DEVICES=1 VINIX_OCI_ARCH=aarch64 \
  v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/development/oci/run.v "$KERNEL" "$RUNC_OVERLAY" "$STATE"
```

Use `VINIX_OCI_ARCH=x86_64` for the x86-64 inputs. The direct probe attaches
a filter that allows reading `/dev/zero` and refuses its writable opens and
`mknod` with `EPERM`. It also opens `/dev/null` read-write. An allow filter in
the child cgroup leaves the parent restriction in effect for both the member
and its forked child. The outer process still has its original access. The
probe verifies direct and effective program IDs, refusal of an incomplete
filter, `EPERM` for UID/GID 1000 on load, ID lookup and query, and program
lifetime after close, replace, detach and cgroup removal.

On 7 December 2026, AArch64 Vinix under HVF and x86-64 Vinix under TCG passed
the direct probe and the full `create`, `state`, forced `delete` and `run`
lifecycle with stock Alpine `runc` `1.2.2-r5`. The unmodified runtime applied
the OCI read-only device rule inside the namespace, and the guest captured
the payload's refusal of the writable `/dev/zero` open. The baseline
namespace and read-only root checks also passed. Networking was disabled.

Ubuntu Linux `6.8.0-147-generic` on AArch64 and Alpine Linux `6.12.51-0-virt`
on x86-64 passed the same direct probe and signed runtime workload. The
AArch64 Linux control with the baseline bundle passed the direct checks
and then reported the expected writable `/dev/zero` when the bundle rule
was omitted. The previous AArch64 Vinix build stopped at the first device
program query with `ENOSYS`.

The retained proof includes signed indexes and three authenticated APKs
per architecture, kernel and fixture pins, transcripts, and the exact
native boot media and Linux control disks. Independent media extraction
matched the kernel, probe, configuration, signed runtime and library bytes.
The x86-64 ISO readback matched the staged root and verified its appended
image ID. Both kernels used source `6c4df27d0` with the cgroup device patch
from `53efe0dba`. The archive and restoration instructions are under
`/Users/alex/.local/state/vinix/section17-oci-devices.C8FGGO`. All 142 entries
in `SHA256SUMS` verified. Its SHA-256 is
`00e433053ef4ff1c93f9e463ddbaf34a464b38973cf82449be56962d57e5e72c`.

### Stock rootless runc qualification

Set `VINIX_OCI_RUNTIME=runc VINIX_OCI_ROOTLESS=1` with the signed Alpine
`runc` overlay. The runner invokes `runc --rootless=true` as ordinary guest
UID/GID 1000 and uses the [one-ID bundle](oci/rootless-config.json). Use
`VINIX_OCI_ARCH=x86_64` for the matching x86-64 kernel and overlay.

On 8 December 2026, stock Alpine `runc` 1.2.2-r5 passed `create`, `state`,
forced `delete`, `run` and state cleanup on AArch64 Vinix under HVF and
x86-64 Vinix under TCG with guest networking disabled. The process saw
UID/GID 0 through exact `0 1000 1` maps, PID 1, its private hostname and
an absent outer-guest file. Writing to the root returned `EROFS`. The
same AArch64 runtime, fixture and bundle passed on Ubuntu Linux
`6.8.0-147-generic`. The existing rootful `runc` device profile and default
`crun` lifecycle also passed on AArch64 Vinix with the updated runner.

The original kernels from `9ddd15080` rejected the terminating NUL that
stock `runc` includes in the `uid_map` write count. Accepting the terminator
advanced both architectures to `setuid(0)`, which failed with `EPERM`
because the syscall compared the local ID against the outer account ID.
The final kernels used the same base with the two kernel changes from
`d93f25bf1`. Both passed the full user-namespace fixture, including exact
write counts for both maps, rejection of surplus bytes after an interior
NUL, mapped and unmapped legacy credential IDs, and 100 storage cycles with
zero growth in big slab pages. The Linux reference passed all 60 shared
sandbox checks.

The evidence under `/Users/alex/.local/state/vinix/section17-rootless-runc.8HAgNy`
includes exact final native boot media and the Linux OCI control disk.
Independent extraction matched the staged kernels, fixture executables,
configurations and signed executables. The signed Alpine indexes and
packages are recorded in the cgroup device qualification above. All 68
archived files restored byte for byte. The seven-entry `SHA256SUMS` verified
with SHA-256 `0a566bd554c89b0fa68549d08f90ee81426c84d69043cd580f61abbb1b944597`.

### Stock rootless runc policy and storage profiles

Keep `VINIX_OCI_RUNTIME=runc` and the matching signed runtime overlay. Run
each profile with its own state directory. All three passed `create`, `state`,
forced `delete`, `run`, and state cleanup as UID/GID 1000 on AArch64 Vinix
under HVF, x86-64 Vinix under TCG, and AArch64 Ubuntu Linux `6.8.0-147-generic`.
The tests used stock Alpine `runc` 1.2.2-r5 and the one-ID namespace maps.

| Runner options | Verified behavior |
| --- | --- |
| `VINIX_OCI_DELEGATED_PIDS=1` | Runc placed the created process in a UID/GID 1000-owned cgroup with `pids.max=2`. After exec, the payload forked once, received `EAGAIN` on a second fork, and forked again after reaping. Both teardown paths removed their workload group. The administrator retired the empty delegated subtree. |
| `VINIX_OCI_ROOTLESS=1 VINIX_OCI_SECCOMP=1` | The signed runtime applied the requested filter. The payload saw `no_new_privs=1`, five empty capability sets and `EACCES` on raw `getppid` both at entry and after fork and exec. The outer developer account remained unfiltered. |
| `VINIX_OCI_ROOTLESS=1 VINIX_OCI_STORAGE=1` | The runtime bind-mounted administrator-provisioned overlay storage with `nodev`, `nosuid`, and `noexec`. The probe copied up a lower file, hid another, and created an upper file. Remount verified all three changes and the original lower files. The outer developer could neither write the lower layer nor mount its own filesystem in the outer namespace. |

Runc's created init held six Go tasks on AArch64 Vinix and five on x86-64
Vinix and Linux before exec. The fixture's initial single-task check failed
on AArch64 Vinix and Linux. The revised check matches the sole member PID
against `state` and compares `pids.current` with the same process's thread
inventory. The single-threaded payload checks the enforced quota after exec.
The existing AArch64 `crun` delegated profile still counted one task.

The Ubuntu storage control reproduced `ENODEV` without its overlay module
and passed after loading it. The AArch64 rootful `runc` device profile also
passed. The runner rejected incompatible profiles before staging, and all
14 hardware harness test files passed.

The Vinix kernels use `9ddd15080` with the ABI changes from `d93f25bf1`.
Stopped-media readback matched the kernel, fixture executables, bundle and
signed runtime on both architectures. Linux ext4 readback matched the
corresponding AArch64 payloads. The restored media matched the original
SHA-256 values. The audit is under
`/Users/alex/.local/state/vinix/section17-runc-profiles.10O56L`.
Its 150-entry `SHA256SUMS` verified with SHA-256
`1d9dfa61c98c7fc08f5830ea7ea00b49bb5b79d99d577d69512cd2b95669758c`.

All three profiles also passed on x86-64 Alpine Linux `6.12.51-0-virt`
with the exact x86-64 Vinix probe and bundles. The ext4 control used the
existing `/boot-oci` initramfs entry and supplied the standard character
devices expected by rootless `runc`. The storage control loaded the matching
overlay module before executing the probe. Stopped-disk readback matched the
test executables, configurations, signed runtime and libraries. All 36 entries
in `~/.local/state/vinix/section17-runc-linux-x86.7O4AVV/SHA256SUMS` verified.
Its SHA-256 is
`431410a9ea0f197616932f4eefa39003b2072df19fa52ca995fb3d8b8a0eae25`.

## 2 December 2026 AArch64 qualification

Alpine `crun` 1.31, upstream revision `a84965e1278d08d6c75d5b8a41a3e72a7a11fa5b`,
passed on AArch64 Vinix under QEMU 11.1.3 HVF. The same runtime, configuration
and static probe passed on Ubuntu Linux `6.8.0-147-generic` with an ext4 root.
Seven Alpine 3.24 package signatures and signed payload SHA-256s verified
before extraction. The dynamic `crun` executable SHA-256 was
`65c128325204991ae00278c5690cce58832f7b6d1418d93467677bb30c4981cb`.

The rootful test runs the runtime and container process as UID/GID 0. It mounts
cgroup v2 for runtime discovery and selects `--cgroup-manager=disabled` for
this bundle without resource limits. The bundle requests separate mount, PID,
UTS, IPC and network namespaces. The payload independently observed PID 1,
the container hostname, absence of an outer-guest file, and `EROFS` when
creating a file under the container root. The [namespace profile](#network-and-ipc-namespace-qualification)
checks abstract Unix sockets and POSIX queues independently. [crun options](https://github.com/containers/crun/blob/1.31/crun.1.md)

On both kernels, `create` returned success, `state` reported `created`, and
explicit `delete --force` removed the created state directory. `run` executed
the probe to completion and retired its own state. A subsequent `state` query
failed and the path was absent. The [PID limit profile](#cgroup-v2-pid-limit-qualification)
exercises the cgroupfs manager. Rootless execution, additional security policy
and orchestration remain separate qualification gates.

The Vinix kernel was built from `2d8498bed484a49c0c51db36a5b56cbceb31c758`
with SHA-256 `11f43c9d5b68a5f0a85076d40484e15d8056690c1f86ce09fe6a3c731ea6a735`.
Extraction from the Vinix boot image matched the kernel and initramfs inputs.
Readback from the immutable Linux ext4 input matched the fixture's `crun`,
probe and configuration bytes. The earlier controls recorded crun's refusal
when the outer cgroup filesystem was missing and Linux's `EINVAL` for a root
pivot from its special initial rootfs.

The 44-file evidence bundle at
`/Users/alex/.local/state/vinix/section17-crun-aarch64-20261202` retains
the signed packages, source pins, common OCI bundle, boot inputs, transcripts
and controls. `SHA256SUMS` passed in full with manifest SHA-256
`50d2b4852108de36e10c26cc6de1548fcc7dae0cae6035a058e69932fc5bee89`.
Decoding the compressed images reproduced the original file digests.

## 2 December 2026 x86-64 qualification

The same rootful bundle and isolation checks passed with Alpine `crun` 1.31
on x86-64 Vinix under QEMU 11.1.3 TCG. All five x86-64 APK signatures and
signed payload SHA-256s verified before extraction. The runtime ELF SHA-256
was `aa767f830ba3d649188363ba6e1be6391c21399df6d1af2cdb11ea481cf93692`.
The controller observed `created`, removal after explicit delete, a successful
`run` with the four payload checks above, and automatic state retirement.
The extended runner also passed a fresh AArch64 replay and refused an invalid
architecture and a mismatched overlay before creating test state.

The passing TCG launch used 2 GiB RAM and the release kernel from
`4c53fc9c383982d78a559a64872101225b9cdec4`, SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
Earlier serial-only attempts captured initramfs unpacking. The x86-64
fixture init now directs its output to COM1. The container probe keeps the
runtime's captured standard streams. ISO extraction verified the embedded
kernel, crun, init, probe, and OCI configuration.

The 71-file evidence bundle at
`/Users/alex/.local/state/vinix/section17-crun-x86-20261202` retains the
signed packages, complete boot and firmware inputs, initramfs, logs and
controls. `SHA256SUMS` passed in full with manifest SHA-256
`f32c431c63e3fbe9d89c3c87d57eb367ab6bf7af41ccc9deda4920f93e560bf6`.
The restored passing ISO SHA-256 was
`a676685c18878ace228d6ae839c41d35a504e338a4f6609acc62846e937ac1d5`.

## Overlay storage qualification

Set `VINIX_OCI_STORAGE=1` to run the [storage bundle](oci/storage-config.json)
through the same signed crun runtime. Crun mounts a writable overlay at
`/data` in a container whose root remains read-only. The probe modifies a
lower-layer file, removes another lower-layer file and creates a new file.
The controller verifies that create followed by delete leaves the upper layer
empty. After a run, it verifies the original lower-layer data and mounts the
same layers again to verify the copied and new files and the retained whiteout.

On 7 December 2026 the storage fixture passed on AArch64 Vinix under HVF,
x86-64 Vinix under TCG and Ubuntu Linux `6.8.0-147-generic` under AArch64 HVF.
The Vinix kernels were built from `1b3143227`. The Linux run used the same
AArch64 probe and configuration on ext4, with the matching Ubuntu overlay
module loaded. Media readback matched the Vinix boot kernels, runtime ELFs,
configuration and probes. Linux ext4 readback matched the same configuration
and AArch64 probe. Both native kernels with the rootless changes also passed
the storage profile. These checks cover remount persistence in the test guest.

The logs, images and inputs are retained in
`/Users/alex/.local/state/vinix/section17-oci-current.y5qi8k`.
The verified `proof/overlay-sha256.txt` manifest has SHA-256
`a24eefee26ea4345ecce5edc669c92011f5cff27034ae3df6ec504a8eb7befdd`.

## AArch64 rootless attempt

Set `VINIX_OCI_ROOTLESS=1` to select the [rootless bundle](oci/rootless-config.json)
with the same runner and signed AArch64 overlay. The guest prepares mode-0700
directories owned by UID/GID 1000 for its OCI home and runtime state. It clears
supplementary groups and verifies that the runtime starts with real and
effective UID/GID 1000. The bundle requests a user namespace mapping its UID
and GID 0 to guest UID and GID 1000, with one ID in each map. Cgroup limits
remain disabled. The acceptance checks add process IDs and the exact UID/GID
maps to the existing lifecycle and isolation checks.

On 2 December 2026 the signed AArch64 `crun` 1.31 ELF exited with status 1 on
Vinix for both `--version` and `create`. Both commands reported
`Failed to re-execute libcrun via memory file descriptor` before OCI namespace
setup. This runtime diagnostic establishes the failing stage. The kernel
error code and syscall responsible remain unverified.

The same ELF, static probe and bundle passed version, create, state, explicit
delete, run and cleanup on Ubuntu Linux `6.8.0-147-generic` booted from ext4.
The probe verified UID/GID 0 inside, both `0 1000 1` kernel mappings, PID 1,
its isolated hostname, an absent outer-guest file, and `EROFS` on root writes.
Both hosts used their default security policy. The fixture invokes the signed
runtime in regular executable mode and maps only the ordinary guest IDs.
Fresh rootful replays passed on both architectures. An invalid rootless
option failed before staging.

The 62-file bundle at
`/Users/alex/.local/state/vinix/section17-crun-rootless-aarch64-20261202`
retains signed packages, both boot inputs, fixture sources and transcripts.
Image readback matched the signed `crun`, probe, init and OCI configuration
on both guests. `SHA256SUMS` passed in full with manifest SHA-256
`83994002e3fe89a318349cd9d6d0c53f66abe511df39a7dd7bbd384c019cee66`.

### 7 December 2026 rootless replay

Current kernels with the sealed executable memfd support ran signed crun
`--version` as UID/GID 1000 on both architectures. Initial `create` replays
timed out while the runtime waited for its namespace bootstrap child. An
authorized diagnostic in the disposable AArch64 guest observed that child
waiting on its synchronization socket with empty UID and GID maps.

The parent user-namespace owner can now configure the child namespace with
the existing single-self-ID limits and setgroups denial. `setresuid` and
`setresgid` translate namespaced IDs before applying their credential checks.
The memory stream devices report their Linux numbers so the signed runtime can
verify `/dev/null` after pivoting. Ordinary users with matching credentials
can query and signal processes in their directly owned user namespaces through
`kill` and pidfds, subject to the existing mandatory access check.

The signed runtime passed `--version`, `create`, `state`, `delete --force`
and `run` on AArch64 Vinix under HVF and x86-64 Vinix under TCG. Both tests
started as UID/GID 1000 and observed `0 1000 1` in both container maps, PID 1,
the container hostname, an isolated root that rejected writes with `EROFS`,
and automatic state retirement. Ubuntu Linux `6.8.0-147-generic` passed with
the same AArch64 runtime, probe ELF and configuration on ext4. Media readback
verified the runtime, configuration and probe on all three boots and the
tested kernel ELF on both Vinix boots.

The [user namespace fixture](../linux-compat/usernsfixture/core.v) verifies
the parent’s own UID and GID maps, refusal of another host ID, permanent
setgroups denial, immutable maps, credential translation and live child
signal checks through `kill` and pidfds. All 12 checks passed on both Vinix
architectures and on AArch64 Linux with the same native probe ELF.
Both Vinix architectures also passed the `sigqueue` and `pidfdwait` fixtures.

The source base was `1b3143227`. The exact kernel patch, build logs, serial
transcripts and boot inputs are retained in
`/Users/alex/.local/state/vinix/section17-oci-current.y5qi8k`.
The verified `proof/rootless-sha256.txt` manifest has SHA-256
`84e5f395bf6bdfb4836784c0ce6c48dbb262e7ea2995ffc86e4cebc0154103e1`.
The verified `proof/native-regressions-sha256.txt` manifest has SHA-256
`67855bc0661fdfcd9715ba891f264a4d154f4ab4ffb1993509e021bca93a3ad8`.
Rootless subordinate ID provisioning, rootless networking and direct overlay
mounts from a child user namespace remain open.

### Administrator-delegated cgroup with rootless crun

Set `VINIX_OCI_DELEGATED_PIDS=1` to select the
[rootless PID limit bundle](oci/rootless-delegated-pids-config.json).
Use the matching signed `crun` overlay and a fresh state directory.

```sh
VINIX_OCI_DELEGATED_PIDS=1 VINIX_OCI_ARCH=aarch64 \
  v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/development/oci/run.v "$KERNEL" "$CRUN_OVERLAY" "$STATE"
```

The administrator enables the PID controller and delegates a subtree to
UID/GID 1000. The runtime starts in a caller leaf. Crun uses its standard
`cgroupfs` manager to create a separate workload leaf with `pids.max=2`.
After `create`, the fixture matches the sole member against `crun state`
and verifies the PID control's ownership and values. During `run`, the
payload observes the workload leaf through `/proc/self/cgroup`, checks
`EAGAIN` at the task ceiling and forks again after reaping its child.
Explicit deletion and normal exit each remove the workload leaf and runtime
state. The outer fixture reaps any adopted runtime descendants, observes
zero remaining tasks and removes the delegation.

On 7–8 December 2026, signed Alpine `crun` 1.31 passed this profile on
AArch64 Vinix under HVF, x86-64 Vinix under TCG and AArch64 Ubuntu Linux
`6.8.0-147-generic` under HVF. The Vinix kernels use source base
`9dcbb2088` and the recorded delegation patch. The AArch64 rootful PID
profile also passed. The runner rejected incompatible profiles and an
invalid option before staging state.

Independent boot-media extraction matched the kernel, runtime, configuration,
init and probe on both Vinix boots. Linux disk readback matched the same
AArch64 runtime, configuration, init and probe. The evidence at
`/Users/alex/.local/state/vinix/section17-crun-delegated-20261208` retains the
complete boot images in compressed form, input pins and logs. All 53 entries
in `SHA256SUMS` verified. Its SHA-256 is
`bc5a887ca962187cd7c983ba8e4d001fa79df797ddf2a3704ba16c4355c7ca1c`.

### Administrator-provisioned overlay with rootless crun

Set both `VINIX_OCI_ROOTLESS=1` and `VINIX_OCI_STORAGE=1` to run the
[managed storage bundle](oci/rootless-storage-config.json). In the outer guest,
the administrator provides a writable overlay over a read-only lower
attachment and grants UID/GID 1000 access to the fixture files. The runtime
starts as that account and bind-mounts the existing overlay at `/data` in the
container's private mount namespace. The container root stays read-only and
the bind retains `nodev`, `nosuid` and `noexec`.

On 7 December 2026, signed `crun` 1.31 passed the combined profile on
AArch64 Vinix under HVF, x86-64 Vinix under TCG and Ubuntu Linux
`6.8.0-147-generic` under AArch64 HVF. Before launch, the ordinary account
received `EROFS` when opening its lower-layer file for writing and `EPERM`
when requesting a mount in the outer namespace. The payload confirmed its
user namespace maps and mount restrictions, copied up a file, hid a
lower-layer entry and created an upper-layer file. After runtime state
retirement, an administrator remounted the same layers and verified that
the lower data remained intact and the copy, new file and whiteout survived
the remount. The rootful storage profile passed again on AArch64 Vinix.

The fixture uses Vinix revision `33f8f8600` plus the retained test sources
and the kernels and signed runtime inputs from the previous rootless run.
Boot-media readback matched the two Vinix kernels and the exact bundles,
runtime ELFs and probes. The Linux ext4 readback matched the AArch64
bundle, runtime and probe. The replays and readbacks are retained under
`/Users/alex/.local/state/vinix/sec17-oci-storage.hWDLyH`. The verified
`SHA256SUMS` manifest has SHA-256
`025ca2859625ff8e6f50a5933224b7714e0381281705b916679eaf5d7523c160`.

### Rootless seccomp and capability policy

Set `VINIX_OCI_ROOTLESS=1` and `VINIX_OCI_SECCOMP=1` to select the
[policy bundle](oci/rootless-seccomp-config.json). It requests `noNewPrivileges`,
five empty capability sets and a test filter that returns `EACCES` for the
raw `getppid` syscall. The probe checks the syscall result, kernel policy
queries and `/proc/self/status` at container entry and again in a child
after exec. The outer UID/GID 1000 process makes the same policy queries
before and after the lifecycle and confirms `getppid` still succeeds there.

On 7 December 2026, the signed Alpine `crun` 1.31 bundle passed on AArch64
Vinix under HVF, x86-64 Vinix under TCG and Ubuntu Linux `6.8.0-147-generic`
under AArch64 HVF. The Linux control omitted only the seccomp rule set.
The container retained `no_new_privs=1`, reported seccomp mode zero and
failed the probe as expected. The existing AArch64 rootless storage profile
and all 14 host harness tests also passed. On the initial AArch64 Vinix run,
kernel and guest text interleaved within the UID-map marker. An unchanged
replay passed every required marker.

The run used fixture source base `2de4f569cf7c1be1293d6379eb2d22f4f36bb7e8`
and the kernels and signed runtime inputs pinned in the previous rootless
qualification. Readback matched the native kernels and the fixture binary,
runtime and configuration on both Vinix boot images. The Linux disk matched
the exact AArch64 probe, signed runtime and bundle. The 52-entry manifest is
retained under `/Users/alex/.local/state/vinix/section17-oci-seccomp.DITRwO`.
`SHA256SUMS` verified with SHA-256
`99e31d4ba94685bd32ce88a77b28ebfc06e95ea49d5e49e3a36b7ca45f94caba`.
Decoding the compressed images matched `media-uncompressed.sha256`.

### Captured OCI probe verdicts

The guest harness checks the runtime's captured standard output for the isolation
verdict and every selected profile verdict. It emits a single serial verdict
after the runtime exits and its state is retired. This avoids losing guest
verdicts when kernel tracing interleaves with forwarded output. An earlier
ARM64 seccomp run timed out waiting for a split probe marker, and an overlay
run lost its forwarded isolation, storage and UID-map markers in the same way.

Ten native replays passed with the exact kernels from the cgroup device
qualification. Both architectures passed rootless seccomp, rootless managed
overlay, and stock `runc` device policy. ARM64 passed CPU quota and PID limits.
x86-64 passed memory limits and network and IPC namespace isolation.
Independent boot readback matched the kernel, signed runtime, configuration
and probe in every replay. The four rootless boot images also decoded from
their archives to the original SHA-256 hashes.

The 97-entry `SHA256SUMS` verified under
`/Users/alex/.local/state/vinix/section17-device-rootless.4kj2M2`. Its SHA-256 is
`c69085c57f6645954a721cc315863a83a948721d59eacaf9254b32c7d70b2bf4`.

## Cgroup v2 PID limit qualification

Set `VINIX_OCI_PIDS=1` on the command above to select the rootful
[PID limit bundle](oci/pids-config.json). The bundle sets
`linux.resources.pids.limit` to two tasks under `/vinix-oci-limit`. Crun
uses its standard `cgroupfs` manager to create, configure and remove the
group. [OCI PID limit specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#pids) · [crun options](https://github.com/containers/crun/blob/1.31/crun.1.md)

After `create`, the guest checks `pids.max=2`, `pids.current=1` and that
`cgroup.procs` contains exactly the container PID from `crun state`.
During `run`, the PID 1 payload holds its first child alive, observes
`EAGAIN` on the next fork, then successfully forks again after the first
child exits. The guest verifies cgroup cleanup after both explicit deletion
and automatic retirement, alongside the existing isolation checks.

On 2 December 2026 the PID limit profile passed with the signed Alpine
`crun` 1.31 above, using AArch64 HVF and x86-64 TCG on QEMU 11.1.3.
The exact AArch64 runtime, probe and configuration also passed on Ubuntu
Linux `6.8.0-147-generic` with an ext4 root. Readback from both Vinix boot
images and the Linux disk verified the tested fixture bytes. Both Vinix
no-limit profiles passed, and the AArch64 rootless replay reproduced the
memory-file re-execution failure. All 14 hardware harness test files passed.

The 307 verified files under
`/Users/alex/.local/state/vinix/section17-crun-pids-20261202` include
the boot media, Linux control disk, signed APKs and verification logs,
guest serial transcripts and pinned source. The runner source base was
`2fd671bcdb76767f9607163575dcd3809682bc7c` with the recorded fixture
changes. The `SHA256SUMS` manifest has SHA-256
`b9add61cc16bccdf42111b5e6ac019704b7186cbae18158f5a75c5d642eff3c6`.
Other OCI resource controllers and runtime delegation remain separate
qualification gates.

## Cgroup v2 memory limit qualification

Set `VINIX_OCI_MEMORY=1` on the command above to use the rootful
[memory limit bundle](oci/memory-config.json). The fixture enables the memory
controller in the disposable guest's root cgroup and lets the standard
`cgroupfs` manager apply the OCI `linux.resources.memory.limit` of 64 MiB.
The probe reads its group's counters through a read-only cgroupfs bind mount.
[OCI memory specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#memory) · [Linux cgroup v2 memory interface](https://docs.kernel.org/admin-guide/cgroup-v2.html#memory-interface-files)

After `create`, the outer fixture verifies `memory.max=67108864` and checks
that `cgroup.procs` lists exactly the PID from `crun state`. During `run`,
PID 1 verifies that touching 8 MiB of anonymous memory raises
`memory.current` and that unmapping releases the charge. An inherited
cgroup member attempts to touch 128 MiB. PID 1 reaps it with `SIGKILL`,
observes increases in the `max`, `oom` and `oom_kill` counters, and finishes
the namespace and lifecycle checks. The outer fixture verifies group removal
after both explicit deletion and automatic retirement.

On 2 December 2026 this profile passed with the same signed Alpine
`crun` 1.31 on native AArch64 Vinix under HVF and x86-64 Vinix under TCG.
The identical AArch64 runtime, config and probe passed on Ubuntu Linux
`6.8.0-147-generic` from ext4.

| Guest | Before touch | After touch | After unmap |
| --- | ---: | ---: | ---: |
| Vinix AArch64 | 756,504 B | 9,196,056 B | 791,320 B |
| Vinix x86-64 | 9,670,040 B | 18,121,880 B | 9,712,792 B |
| Ubuntu Linux AArch64 | 876,544 B | 9,252,864 B | 851,968 B |

Media readback matched the pinned Vinix kernels, generated probe, init,
configuration and signed runtime. Both architectures passed fresh no-limit
and PID-limit replays. The existing AArch64 rootless re-execution failure
reproduced. All 14 hardware harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-memory-20261202/qualification`
retains the compressed boot media and control disk, transcripts, verified
input pins and fixture sources based on
`c5ef878ea844d994838fa4e3ed4af7d29d0f42d2`. All 41 files passed checksum
verification. The manifest SHA-256 is
`2968e29892e86f681acadfb698843275003d7e67782c23e9bf6d3cab4479d73e`.
The previous [PID limit evidence](#cgroup-v2-pid-limit-qualification)
retains the signed APKs, original kernels and firmware reused by the memory
tests.

## Cgroup v2 CPU quota qualification

Set `VINIX_OCI_CPU=1` on the command above to use the rootful
[CPU quota bundle](oci/cpu-config.json). The fixture enables the CPU
controller in the root cgroup. Crun's standard manager applies the OCI
`linux.resources.cpu` quota of 16,000 microseconds per 80,000-microsecond
period. After `create`, the outer fixture checks both fields of `cpu.max`
and matches the group's sole PID against `crun state`. [OCI CPU specification](https://github.com/opencontainers/runtime-spec/blob/v1.1.0/config-linux.md#cpu) · [Linux cgroup v2 CPU interface](https://docs.kernel.org/admin-guide/cgroup-v2.html#cpu-interface-files)

The PID 1 payload runs a single arithmetic loop for at least 750 ms and
reads `cpu.stat` before and after through a read-only mount. The test
requires recorded CPU use of at most half the elapsed time, at least three
periods and throttle events, and at least 100 ms of throttled time. It
also verifies group removal after both explicit deletion and automatic
retirement.

On 2 December 2026 the signed Alpine `crun` 1.31 profile passed on
Vinix AArch64 HVF and x86-64 TCG. The same AArch64 runtime, config and
probe passed on Ubuntu Linux `6.8.0-147-generic` from ext4.

| Guest | Elapsed | CPU use | Throttle events | Throttled time |
| --- | ---: | ---: | ---: | ---: |
| Vinix AArch64 | 796,625 µs | 172,866 µs | 10 | 613,890 µs |
| Vinix x86-64 | 781,562 µs | 175,144 µs | 10 | 603,148 µs |
| Ubuntu Linux AArch64 | 769,617 µs | 160,085 µs | 10 | 609,551 µs |

Boot-media readback verified the known Vinix kernels and the actual
config, init, probe and runtime in all three guests. Fresh no-limit,
PID-limit and memory-limit profiles passed on both Vinix architectures.
All 14 hardware harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-cpu-20261202` retains
the compressed boot images, Linux disk, transcripts, readback and source
inputs based on `4288f8ecdcefc3fe0a2853fe1a08841f87b716b7`. All 42 files
passed checksum verification. The manifest SHA-256 is
`3b31c82daff126b6a17acdceaec4f545e5ef8e277c25290184506c23d1a0a949`.
CPU weights, delegation and rootless execution remain open.

## Network and IPC namespace qualification

Set `VINIX_OCI_NAMESPACES=1` to exercise both namespaces in the standard
[rootful bundle](oci/config.json). The offline outer guest binds an abstract
Unix datagram socket and primes a named POSIX message queue. The container
must get `ECONNREFUSED` sending to the outer socket and `ENOENT` opening the
outer queue. Its PID 1 can then bind the same abstract name, create the same
queue name, exchange data using both, and unlink its queue. After crun
retires its state, the outer guest can still receive through its original
socket and verifies the exact single message in its original queue.
[Linux network namespaces](https://www.kernel.org/pub/linux/docs/man-pages/book/man-pages-6.13.pdf#page=3497) · [Linux IPC namespaces](https://www.kernel.org/pub/linux/docs/man-pages/book/man-pages-6.11.pdf#page=3417)

On 2 December 2026 this profile passed on AArch64 Vinix under HVF and
x86-64 Vinix under TCG using the signed Alpine `crun` 1.31 above. The
identical AArch64 runtime, config and probe passed on Ubuntu Linux
`6.8.0-147-generic` from ext4. One Linux control omitted the network
namespace and the outer socket accepted the datagram. The other omitted
the IPC namespace and the container could open the outer queue. Both
controls failed at their corresponding probe.

Readback from the two Vinix boot images and all three Linux disks
confirmed the pinned runtime, init, probe and intended config bytes.
The no-limit lifecycle passed on both Vinix architectures. The AArch64
CPU and x86-64 memory profiles passed their replays. All 14 hardware
harness test files passed.

The evidence at
`/Users/alex/.local/state/vinix/section17-crun-namespaces-20261202`
retains exact boot media, Linux control disks, transcripts and fixture
sources based on `bba172627e56acd25659eb67f3cf6e859d3ed68e`. All 48 files
passed checksum verification. The manifest SHA-256 is
`034fafc369e87a3fa05236ef49b4f5ddcc15d7ffcbc06b6f530464d05f0f5c57`.
The private IPv4/IPv6 stack and veth paths remain open.
