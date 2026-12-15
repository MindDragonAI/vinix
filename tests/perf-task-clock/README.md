# Per-thread software perf event qualification

An ordinary process can open a Linux `PERF_TYPE_SOFTWARE` event on the calling
thread. `PERF_COUNT_SW_TASK_CLOCK` and per-thread `PERF_COUNT_SW_CPU_CLOCK`
count the calling thread's scheduled CPU time in nanoseconds. Vinix uses the
same task accounting for both events. `PERF_COUNT_SW_CONTEXT_SWITCHES` counts
the task's voluntary and involuntary switches away from a CPU.
`PERF_COUNT_SW_CPU_MIGRATIONS` counts
dispatches of the task onto a different logical CPU. The first dispatch
establishes the initial CPU. `PERF_COUNT_SW_PAGE_FAULTS` counts entries into the
page-fault handler for user-mode faults on userspace addresses, including
faults the kernel cannot resolve. `PERF_COUNT_SW_PAGE_FAULTS_MIN` and
`PERF_COUNT_SW_PAGE_FAULTS_MAJ` count successfully resolved faults classified
as minor or major by the Vinix VM subsystem. Use `pid=0` or the caller's TID,
`cpu=-1`, `group_fd=-1`, and optional `PERF_FLAG_FD_CLOEXEC`.
`attr.disabled` controls the initial state. The default read format returns a
single native `u64` count. Enable, disable and reset operate on the shared event
across `dup` and `fork`. Each event follows the calling task through exec and
retains its final value after exit.

Select `PERF_FORMAT_TOTAL_TIME_ENABLED`, `PERF_FORMAT_TOTAL_TIME_RUNNING`,
`PERF_FORMAT_ID` and `PERF_FORMAT_LOST` in `attr.read_format` to append the
corresponding `u64` fields in that order. Both times measure CPU time while
the event was enabled. The event runs without multiplexing, so the two times
are equal. Resetting the count preserves that timing history. Read the same
event ID with `PERF_EVENT_IOC_ID`, even when `PERF_FORMAT_ID` is absent from
the read format. Counting mode reports zero lost samples. See the
[Linux perf UAPI](https://github.com/torvalds/linux/blob/v6.8/include/uapi/linux/perf_event.h).

Sleeping leaves both clocks unchanged while switching out to sleep adds to
the context-switch count. Linux implements the per-thread CPU clock by
sampling the CPU-local clock while the event is scheduled.
[Linux software clock implementations](https://github.com/torvalds/linux/blob/v6.12/kernel/events/core.c#L10627-L10746)

The switch counter uses the same task accounting as
`getrusage(RUSAGE_THREAD)`, along with the minor and major fault counters.
Vinix also counts faults resolved explicitly for kernel user-page access.
Linux separates perf delivery from resource accounting for kernel page
pinning and applies a separate major-fault rule after retries. See the
[Linux fault accounting code](https://github.com/torvalds/linux/blob/v6.8/mm/memory.c#L4994-L5055).
The aggregate counts hardware fault entries in the user thread. The
minor and major events also include explicit Vinix user-page materialization,
so their sum can differ from the aggregate. The fixture compares these events
on anonymous and file mappings and also reads them in a `SIGSEGV` handler
on a pre-faulted alternate stack after an inaccessible mapping produces an
unresolved fault. The aggregate also follows the descriptor through leader and
worker exec.

Linux marks a pending migration when it reassigns a task to another CPU and
delivers the event at scheduling in. The shared fixture forces migrations
with `sched_setaffinity` and checks the destination CPU with `getcpu` before
reading the counter. See [Linux's scheduler perf hooks](https://github.com/torvalds/linux/blob/v6.8/include/linux/perf_event.h#L1376-L1391).

## Software event groups

Open a leader with `group_fd=-1`, then pass its descriptor as `group_fd` for
other software counters on the same thread. Vinix supports up to 32 events in
a group. `PERF_FORMAT_GROUP` requests the number of events, optional leader
timing fields, and the count and requested ID and lost fields for each event.
The leader appears first, followed by members in the order they were opened.
Each group read takes a single accounting sample. A short buffer returns
`ENOSPC`.

Enabling and disabling the leader gates counters whose individual setting is
enabled. Pass `PERF_IOC_FLAG_GROUP` to enable, disable or reset every event in
one operation from any member descriptor. Reset preserves timing history.
Closing a member removes it from subsequent group reads. Closing the last
leader reference leaves each remaining member as an independent counter.
[Linux perf group read and detach semantics](https://github.com/torvalds/linux/blob/v6.8/kernel/events/core.c#L5488-L5603)

CPU-wide or foreign-task monitoring, filters, exit notifications, sampling,
hardware counters and mixed software and hardware groups remain open.

## Run

Build matching kernels in separate worktrees. Run the fixture with the
repository's native guest runner and retain the outputs in fresh directories.
Enable `LIMINE_MP=1` for the AArch64 QEMU kernel. The migration check needs at
least two online CPUs in the fixture's affinity mask.
Set `VINIX_AARCH64_SYSROOT` if the ARM64 musl SDK is outside the repository's
default build directory. To share the exact ARM64 ELF with Linux for the
control below, follow the archive's fixture build commands and pass that ELF
with `--prebuilt-init` in place of `--source`.
On x86-64, use `--source` so the runner links the
[serial bridge](../kernel-gaps/serialcore/core.v) into PID 1. A prebuilt ELF
must include the bridge to emit its verdict on the runner's serial console.

```sh
tests/kernel-gaps/run-native --arch aarch64 --no-network \
  --kernel-dir /path/to/arm64/kernel --state-dir /path/to/arm64-results \
  --source tests/perf-task-clock/fixture/core.v \
  --expect 'PERF SOFTWARE EVENTS: PASS CPU CLOCK' \
  --expect 'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES' \
  --expect 'PERF SOFTWARE EVENTS: PASS CPU MIGRATIONS' \
  --expect 'PERF SOFTWARE EVENTS: PASS GROUPS' \
  --expect 'PERF SOFTWARE EVENTS: PASS MINOR FAULTS' \
  --expect 'PERF SOFTWARE EVENTS: PASS PAGE FAULTS' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
tests/kernel-gaps/run-native --arch x86_64 --no-network \
  --kernel-dir /path/to/x86/kernel --state-dir /path/to/x86-results \
  --source tests/perf-task-clock/fixture/core.v \
  --expect 'PERF SOFTWARE EVENTS: PASS CPU CLOCK' \
  --expect 'PERF SOFTWARE EVENTS: PASS CONTEXT SWITCHES' \
  --expect 'PERF SOFTWARE EVENTS: PASS CPU MIGRATIONS' \
  --expect 'PERF SOFTWARE EVENTS: PASS GROUPS' \
  --expect 'PERF SOFTWARE EVENTS: PASS MINOR FAULTS' \
  --expect 'PERF SOFTWARE EVENTS: PASS PAGE FAULTS' \
  --expect 'PERF TASK CLOCK: PASS UID/GID 1000' --fail 'FAIL: perf task clock'
```

Use the matching prebuilt fixtures with the physical ext2 runner to
exercise major faults. Require the `PASS MAJOR FAULTS` and
`PASS MINOR FAULTS` markers in the serial log. The runner checks the stopped
disk with `e2fsck`. On x86-64 the kernel option selects the disposable
pre-seeded filesystem as its root.

```sh
tests/resource-accounting/run --arch aarch64 --kernel /path/to/arm64/kernel \
  --prebuilt-init /path/to/arm64-fixture --state-dir /path/to/ext2-results
VINIX_CMDLINE=vinix.disk=legacy tests/resource-accounting/run --arch amd64 \
  --kernel /path/to/x86/kernel --prebuilt-init /path/to/x86-fixture \
  --state-dir /path/to/x86-ext2-results
```

For a Linux control, install the ARM64 fixture from the Vinix run as
`/sbin/init` on a disposable ext4 disk with `/dev`, `/proc`, `/root`, `/run`,
`/sys` and `/tmp` directories. Boot the Linux guest with a matching initrd, the disk
as `/dev/vda`, and the kernel command line below. The fixture sets the guest's
`perf_event_paranoid` to 0 before dropping to UID/GID 1000. Use a guest with
no network and a snapshot of the disk.

```text
console=ttyAMA0 root=/dev/vda rootfstype=ext4 rw rootwait init=/sbin/init panic=1 -- --linux-control
```

## December 2, 2026 qualification

The isolated Vinix AArch64 and x86-64 QEMU guests passed at UID/GID 1000. The
byte-identical AArch64 fixture passed on Ubuntu Linux 6.8.0-147-generic.
Both systems exercised short reads, invalid pointers and attributes,
close-on-exec, CPU work versus sleeping, enable/disable/reset, shared
descriptors across fork, thread exit, and exec from both leaders and workers.

The Vinix runs also exercised 400 last-reference descriptor replacements
against 500 concurrent procfs opens. All 18 ARM64 slab classes and all 14
x86-64 classes showed zero growth over 512 additional open/dup/read/reset/close
cycles after warm-up. The procfs exercise checks progress during replacement.
The independent lifetime review covered the lock order, exec handoff,
descriptor adoption failures, and task exit.

The repository-wide allocation scanner reported 161 existing allowlist
violations. A clean baseline run reported the identical 161 violations and
the same allocation-site count on each architecture.

The base was `e5f86b795259df6cdc7e14b37f41637fd5369cbf` plus the archived scoped
source patch. The builds used V `edda834`, Clang/LLD 23.1.5, and
`KERNEL_LINK_RANDOMIZE=0`. The fixture used musl cross GCC 14.2.0 and the
runner's `--prebuilt-init` option to preserve the exact Linux control ELF.
The ARM64 Vinix guest ran on QEMU 11.1.3 HVF with four vCPUs. The x86-64
TCG guest and ARM64 Linux HVF guest each used two vCPUs. Extracting each ISO
confirmed the kernel and fixture identities. Extracting the Linux ext4 disk
confirmed the same ARM64 fixture identity.

The external audit archive contains the source patch, commands and input
versions, boot inputs, console and build logs, and a SHA-256 manifest.

- Archive `/Users/alex/.local/state/vinix/section17-task-clock-20261202/qualification.tar.gz`
- SHA-256 `f95b3af81bd8f47f1d47f67c764d1bafc536110536d31a3607e7544b77621cb6`

## Read format and event ID qualification

On 2 December 2026, AArch64 Vinix under QEMU HVF, x86-64 Vinix under QEMU
TCG, and Ubuntu Linux AArch64 6.8.0-147-generic under QEMU HVF passed as
UID/GID 1000. The Linux guest ran the byte-identical AArch64 fixture.
The fixture checked all sixteen combinations of the four record fields,
including zero-length and short reads, exact record length, invalid ID
pointers, and a stable ID shared by duplicated descriptors. It also checked
that a reset preserves accumulated timing while the event is enabled and
while it is disabled.

Both Vinix runs also passed the existing lifecycle, concurrent descriptor
replacement and churn checks with zero growth across all reported slab
classes. The repository allocation scanner reported the same 161 violations
and identical per-architecture allocation counts in the candidate and clean
baseline. The dispatch inventory check and eight host test files passed.

The build used source base `567e2e14d` and the archived patch. Independent
readback matched the kernel and fixture in both native ISOs and the fixture
on the Linux disk. The archive contains all three boot images and logs,
generated code, commands, and 39 verified SHA-256 entries.

- Archive `/Users/alex/.local/state/vinix/section17-perf-read-format-20261202/qualification.tar.zst`
- SHA-256 `e3cde647f0eb7d5d90ff1b4853d6b5e289cadec3b916ee0dc04d59e7bc7dd6fd`

## Context-switch qualification

On 2 December 2026, the context-switch event passed on AArch64 Vinix under
QEMU HVF, x86-64 Vinix under QEMU TCG, and Ubuntu Linux AArch64
6.8.0-147-generic under QEMU HVF. Each fixture ran as UID/GID 1000. The
AArch64 Vinix and Linux guests ran the same fixture ELF. Independent
readback matched the fixture and kernel in each Vinix ISO and the fixture
on the Linux ext4 disk.

The fixture compared the new counter with per-thread `getrusage` during
eight blocking sleeps. It checked disabled intervals, shared reset across
`dup` and `fork`, preservation of CPU time metadata, and a frozen count
after the opening thread exited. Leader and worker exec each retained
enabled task-clock and context-switch events across image replacement.

The prior task-clock checks also passed. Both Vinix guests showed zero live
slab growth across 512 mixed counter cycles after warm-up, including all 18
AArch64 and all 14 x86-64 classes. The allocation scanner reported the same
161 existing violations and the same per-architecture site counts in clean
and candidate builds. The generated dispatch inventory check and all eight
coverage test files passed.

The evidence uses source base `3d167c1a4` and the archived scoped patch.
The archive contains both Vinix ISOs, the Linux ext4 disk, generated code,
commands, logs, pinned references to the reused Linux boot inputs, and 33
verified SHA-256 entries. Use a sparse-capable volume for ISO staging.

- Archive `/Users/alex/.local/state/vinix/section17-perf-context-switches-20261202/qualification.tar.zst`
- SHA-256 `55e66e1a0ee7b73566a3543ac63d38342b6cee707671e8e1081e4c7c695bb35f`

## Page-fault qualification

On 2 December 2026 the two Vinix architectures passed as UID/GID 1000
using physically backed ext2 volumes. The byte-identical AArch64 fixture
passed on an Ubuntu Linux 6.8.0-147-generic ext4 guest. Every measured major
count matched per-thread `getrusage`. Minor counts matched or fell within the
four-event allowance for the counter control calls around the measurement.

| Workload | ARM64 Vinix minor / major | x86-64 Vinix minor / major | ARM64 Linux minor / major |
| --- | ---: | ---: | ---: |
| First touches in an anonymous reservation | 32 / 0 | 32 / 0 | 32 / 0 |
| Cold 128 KiB file mapping | 0 / 8 | 0 / 32 | 3 / 1 |
| Mapping after explicit cache priming | 8 / 0 | 32 / 0 | 3 / 0 |

The fixture checked initial zero counts and disabled intervals for the fault
events. The earlier shared-reset, task-clock and context-switch checks also
passed. The cache-primed
case used a file small enough to leave room for ext2 metadata in the device
cache. Exploratory large mappings could produce fresh block reads on remap.
Both stopped native disks passed `e2fsck`. Independent readback checked the
native ISOs and the installed x86-64 and Linux fixture binaries.

The existing resource-accounting fixture failed its 2 MiB ext2 warm-remap
assertion at `guest.c:195` on both the patched x86-64 kernel and the clean
`ba58bf261` baseline. Both runs used the same fixture ELF and legacy disk
selection. The failure is reproducible without the new perf events.

The 512-cycle churn check exercised all four event types. The event and
task-clock slab classes stayed flat on both architectures. All ARM64 classes
stayed flat, and the physical x86-64 run observed two additional 32-byte
objects. Independent review confirmed unchanged object ownership and slab
classes. A separate network-disabled x86-64 initramfs run showed all 14 slab
classes flat. The allocation scanner found the same 161 violations and identical
site counts in the baseline and candidate. All eight dispatch inventory test
files passed, and the fully regenerated inventory passed its check in the
isolated worktree.

The audit uses base `ba58bf261` plus the archived scoped source patch. Both
native ISOs and disks, the exact Linux control disk, and the logs are in a
49-file checksum-verified archive. The Linux boot inputs are pinned to the
earlier preserved qualification bundle.

- Archive `/Users/alex/.local/state/vinix/section17-perf-page-faults-20261202/qualification.tar.zst`
- SHA-256 `ca843192ab343b942ac55b8184105bf4c82bcbb8733bc15144ee910cf676e89a`
- x86-64 initramfs replay manifest `x86-isolated-SHA256SUMS` in the same directory
- Manifest SHA-256 `5342e5318a093d0463bd56a59ad5e9b5c29b1799fce0a4002294ae64b56b9b4a`
- x86-64 resource-accounting baseline `base-x-SHA256SUMS` in the same directory
- Manifest SHA-256 `d1845a500118ea0149a98b3a26134c54a550386056d29316247c367562e7bc98`

## CPU-migration qualification

The fixture pins the thread to each CPU in turn and verifies exact enabled
counts, disabled intervals, a reset through a duplicated descriptor and
unchanged counts while blocking on one CPU. It also checks that the final
count survives thread exit and that the descriptor keeps counting after
both leader and worker exec.

On 7 December 2026, both Vinix QEMU guests and Ubuntu Linux AArch64
6.8.0-147-generic passed as UID/GID 1000 with two vCPUs. Vinix ran under HVF
on AArch64 and TCG on x86-64. The Linux HVF guest ran the byte-identical
AArch64 fixture. Independent readback matched the kernel and fixture in
each Vinix ISO and the fixture on the Linux ext4 disk. The stopped Linux disk
passed `e2fsck`.

Both Vinix guests passed 400 descriptor replacements racing 500 procfs
lookups. The 512-cycle churn check mixed all five software event types and
found no retained growth across 18 AArch64 and 14 x86-64 slab classes.
The compiled event is 528 bytes on AArch64 and uses its 768-byte slab class.
On x86-64 the event is 512 bytes. The retained task clock is 96 bytes on
both architectures. The existing budget reservations are 768 bytes per
event and 128 bytes per retained task clock.

The builds used base `71bb5839865c7995aeccd23bb4be92307f13e05e` and the
preserved candidate patch. The initial x86-64 host benchmark generator
failed to compile `sourcecommand`. Direct V emission using the same
heapbench source and flags supplied the required benchmark C. The fixed
host wrapper subsequently emitted byte-identical benchmark C.

- Evidence `/Users/alex/.local/state/vinix/section17-perf-migrations.URPl3K`
- Manifest SHA-256 `941a131d9c273ada9d624f154f3005ff015539544479136c954d9e41ed23f954` for 38 verified `SHA256SUMS` entries

## Aggregate page-fault qualification

On 7 December 2026, the physical ext2 runner passed as UID/GID 1000 on
AArch64 Vinix with HVF and x86-64 Vinix with TCG. The same AArch64 fixture
ran on Ubuntu Linux 6.8.0-147-generic with HVF. Each guest had two vCPUs
under QEMU 11.1.3. The previous AArch64 Vinix kernel refused the same
fixture's aggregate event with `ENOENT`.

| Guest | Anonymous total / minor / major | Cold file | Warm file | Unresolved |
| --- | --- | --- | --- | --- |
| AArch64 Vinix | 32 / 32 / 0 | 8 / 0 / 8 | 8 / 8 / 0 | 1 / 0 / 0 |
| x86-64 Vinix | 32 / 32 / 0 | 32 / 0 / 32 | 32 / 32 / 0 | 1 / 0 / 0 |
| AArch64 Linux | 32 / 32 / 0 | 4 / 3 / 1 | 3 / 3 / 0 | 1 / 0 / 0 |

The alternate signal stack is populated before enabling the counters. Signal
delivery can otherwise materialize the signal frame's pages through checked
kernel copies, which contributes minor faults alongside the unresolved access.
Both Vinix guests refused opening the aggregate for the parent task. All
three guests preserved the aggregate through leader and worker exec. Both
native guests passed the descriptor replacement race and 512 mixed open,
duplicate, reset and close cycles. The retained clock is 104 bytes, and the
event is 480 bytes on AArch64 and 464 bytes on x86-64. The 128-byte and
512-byte slab classes stayed flat. All stopped filesystem checks passed.

The builds used base `2de4f569cf7c1be1293d6379eb2d22f4f36bb7e8` and the
retained candidate patch. Both boot images independently matched their
kernel ELF and fixture. The x86-64 ext2 root and Linux ext4 root were also
read back independently. The macOS host tool needed an include shim for
`pty.h` to select Darwin's `util.h`. The kernel and fixture used their
standard cross-build commands.

- Evidence `/Users/alex/.local/state/vinix/section17-perf-allfaults.t1FGlB`
- Manifest SHA-256 `2cd9068b18258e3c3454679c4216563fb0995c9a76ad4a6db7da770272c30805` for 41 verified `SHA256SUMS` entries

## 8 December 2026 software group qualification

AArch64 HVF, x86-64 TCG and an AArch64 Linux 6.8.0 guest passed the group
fixture as UID/GID 1000. It checked group layout, leader timing, per-member
IDs, group enable/disable/reset and a concurrent read during the final
leader close. The Linux control allowed an oversized read buffer after
leader retirement because its kernel retained the prior group's size.
Vinix returned the exact singleton size and refused a 33rd event. Both native
guests preserved the existing counter, fault and exec checks and passed
read-only `e2fsck` on their physical backing disks.

The native fixture ran 512 additional singleton cycles and 512 group
create/read/close cycles after warm-up. None of the 18 AArch64 or 14 x86-64
slab classes increased. The allocation scan matched all 201 baseline
file and allocation kind counts and its 164 existing allowlist exceptions.
Independent lifetime review confirmed lock order and stack storage for the
FD reservation in generated C.

Boot-media readback matched each kernel and fixture. The x86-64 physical
root and Linux ext4 root matched their exact fixture as well. The verified
archive under `~/.local/state/vinix/section17-perf-groups.mZw8ik` records the
tested patch against `f71f49435` and reproduces all 34 media entries. Its
`SHA256SUMS` digest is
`6d46616d4441b8ad4bfc5b9ad59c0a102db1df1d1cec513565a67b459c843a44`.

## 8 December 2026 per-thread CPU clock

AArch64 Vinix and the same fixture ELF on AArch64 Linux passed as
UID/GID 1000. The CPU clock increased during CPU work, stayed within
the specified tolerance across sleeps, froze when disabled, and
shared state through dup and fork. The earlier AArch64 kernel returned
`ENOENT` on the new event.

The first x86-64 replay had no serial verdict because its prebuilt fixture
omitted the serial bridge. QMP register observations confirmed userspace
syscall activity after initramfs extraction. The replay using the native
runner's source build passed the full suite as UID/GID 1000 and showed flat
live counts in every slab class. The exact same fixture on the earlier
x86-64 kernel returned `ENOENT` on CPU-clock open. Independent stopped-ISO
readback matched both x86-64 kernels and the shared fixture. The archive at
`~/.local/state/vinix/section17-cpu-clock-x86.ibqncn` restored and verified all
26 entries. Its `SHA256SUMS` digest is
`cadc1a337c6aefb2645345376cfe5a8deca5846b74159fc85ae8ef03aaecac6a`.

The allocation scan matched all 201 baseline counts and the 164 existing
allowlist exceptions. Independent readback matched the native media and the
Linux fixture on ext4. The archive at
`~/.local/state/vinix/section17-cpu-clock.GkBVhu` restored and verified all
41 entries. Its `SHA256SUMS` digest is
`471cd1f704e303eaf28a3ddabb1c9f04a5a2ea4b15f16398d95a0a513a8690fe`.
