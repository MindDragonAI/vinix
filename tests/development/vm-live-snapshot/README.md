# Managed QEMU execution snapshots

The fixture uses a real Alpine kernel and a small static V guest init.
It changes a value kept in guest memory and a VirtIO disk sector, restores
both in the same QEMU process, and restores them again before running any
guest instructions in a fresh QEMU process. Between processes it changes a
sector of the firmware qcow2 and verifies the entire decoded firmware image
against the saved snapshot bytes. It also verifies that recovery publishes
the snapshot pair after the original QMP client disconnects, and that the
pending record blocks resume.

Build the runner from the checkout root. Its inputs are a pinned Alpine ISO,
QEMU, the matching EDK2 firmware and the Linux musl cross compiler for the
selected architecture. Set `VINIX_VM_TEST_FIRMWARE` if the firmware is
outside the standard QEMU share directory. Use a fresh, short work directory
on a volume with space for the sparse qcow2 and raw readbacks.

```sh
v -enable-globals -gc none -cc cc \
  -path '@vlib|@vmodules|.|tools|tools/development' \
  -o /tmp/vinix-live-snapshot tests/development/vm-live-snapshot/run.v
/tmp/vinix-live-snapshot aarch64 "$ARM_ISO" "$ARM_ISO_SHA256" "$ARM_RUN"
/tmp/vinix-live-snapshot x86_64 "$X86_ISO" "$X86_ISO_SHA256" "$X86_RUN"
```

## 8 December 2026 qualification

On ARM64 macOS, QEMU 11.1.3 TCG passed the fixture for AArch64 and x86-64
guests. Each restored the saved memory marker and disk sector in both the
original QEMU process and a fresh paused process. Both restored firmware
images matched their respective saved bytes. Each recovery published its
snapshot pair and retired the pending QMP job. All seven `vmcore` test
files passed. The manager cross-linked as static Linux ELF64 for AArch64
and x86-64.

The fixture used Alpine Standard 3.22.2 for AArch64 and Alpine Virt 3.22.2
for x86-64. The source base was `a8e24eebc`. The 52-entry manifest under
`~/.local/state/vinix/section17-live-snapshot.rcC7AA` verified with SHA-256
`49666a8b2ad8d6231620e294d2d4e4e648063c1b6450311362ccca54c8a56402`.

## Running on installed Vinix

Use the qualified [installed-host inputs](../vm-installed-host.md), a fresh
staging directory and a completed host run for the same architecture.
Extract `/boot/initramfs.tar.gz` from the native nested fixture ISO and
unpack it into `NATIVE_ROOT`. For x86-64, the
[signed direct-boot fixture](../vm-installed-host.md#installed-x86-64-replay)
provides the QEMU root. The stage command checks the signed QEMU binary,
image utility and firmware against the pins in that root. It copies the Alpine
kernel and fixture initramfs and verifies the copies against the host run's
`config.json`. The staged VM uses an empty 64 MiB VirtIO disk and keeps
networking and guest agent access disabled.

```sh
/tmp/vinix-live-snapshot --stage-arm64 "$NATIVE_ROOT" "$ARM_RUN"
/tmp/vinix-live-snapshot --stage-x86-64 "$NATIVE_ROOT" "$X86_RUN" 256 1 900 120
```

The staged guest defaults to 256 MiB of RAM and two vCPUs. Append `128 1`
to stage the smaller ARM64 timing probe. Append `128 1 300 30` to set its
manager's snapshot and resume deadlines to 300 and 30 seconds as well.
The interrupted-save fixture uses the configured snapshot deadline for
its own QMP submission and records the submission and recovery separately.
The x86-64 command selects one guest vCPU and opt-in deadlines of 900 and
120 seconds. The installed x86-64 fixture allows up to 1,800 seconds for the
first guest console marker under nested TCG. Its initialization, launch
and image checks each have a five-minute deadline.

Cross-link `run.v` and `native.v` as static Linux executables for the Vinix host.
For x86-64, generate C with `-os linux -arch amd64` and link with
`x86_64-linux-musl-gcc`. For ARM64, use `-arch arm64` and
`aarch64-linux-musl-gcc`. Include the V compiler's
`vlib/os/execute_capture_nix.c` in both native links. Build the current
`vinix-vm` as described in the installed-host replay instructions.
Use `-enable-globals -gc none` and the module path
`@vlib|@vmodules|.|tools|tools/development|tests/kernel-gaps` for both V
sources. Install the resulting `run.v` binary as
`$NATIVE_ROOT/usr/bin/vinix-execution-test`, the `native.v` binary as
`$NATIVE_ROOT/sbin/init` and the manager as `$NATIVE_ROOT/usr/bin/vinix-vm`.
Pack the root as a root-owned `ustar` gzip archive and replace the base
installer's `/boot/initramfs.tar.gz` with `xorriso -boot_image any replay`.
Run the [partition installer gate](../../iso-partition-install/README.md)
with the staged ISO and `--development` on a disposable sparse disk. For the
x86-64 nested TCG replay use `amd64` and
`VINIX_PARTITION_DEVELOPMENT_TIMEOUT=5400`.

The native driver requires an installed VJFS root. It verifies the pinned
QEMU binary before approving its read-only JIT mount and drops to UID/GID
1000 for the execution snapshot workload. The fixture records snapshot
completion and monitor timings in `operations.log`. If a resume exchange
fails, the fixture queries the VM's status before reporting the failure.
The partition installer gate boots the Vinix disk again and reads the saved
verdict from VJFS.

### Installed ARM64 results on 8 December 2026

Two runs with signed QEMU 9.1.2 TCG on the installed Vinix root completed
snapshot creation, restored the snapshot and confirmed that QEMU was
paused. The nested Alpine guest reported `changed-memory 34` before the
restore. Independent readback from the stopped second run found all 512
sector bytes restored to `17`, a healthy qcow2 and 123,883,006 bytes of
saved execution state. Both post-restore `resume` exchanges reached the
five-second QMP deadline. Both later managed `quit` commands exited
cleanly. Those runs left guest RAM readback and cold restore unverified.

A third run tested a longer resume deadline. It reached the existing
120-second deadline during snapshot creation of the 256 MiB guest and
left the pending journal. The default lifecycle deadline for that version
was five seconds. The AArch64 macOS control also passed the full fixture with
only `qemu-img` for firmware mutation and readback.

The installed runs used the manager from `76d545676` and the separately
archived test patches. The 86-entry manifest under
`~/.local/state/vinix/section17-native-live-snapshot.eFgjOp` verified with
SHA-256 `f9acc69c521133f0195d21496029b261388374ceed1fe3a209879ef72e5e5212`.

### Installed ARM64 timing probes on 8 December 2026

The 128 MiB, one-vCPU probe with the standard deadlines reached Linux and
wrote the saved disk marker. The 120-second create deadline expired. Stopped
VJFS readback showed an incomplete save journal and no published checkpoint.
The 64 MiB, one-vCPU probe reached the console startup deadline after the
pinned EDK2 firmware asserted a 128 MiB minimum.

A separate 128 MiB replay used fixture-only budgets of 300 seconds for
snapshot operations and 30 seconds for resume. Signed QEMU 9.1.2 saved the
checkpoint in 198.749 seconds. Live resume took 5.083 seconds and resume in
the fresh QEMU process took 2.628 seconds. After the guest reported
`changed-memory 34`, both restores reported `saved-memory 17`. The later
interrupted-save check reached its first QMP exchange deadline and left its
synthetic `recovered` journal. The managed QEMU quit exited successfully.
Independent stopped-image readback matched the firmware bytes and all 512
bytes of the disk marker. The full installed-host gate remained open in
those two probes.

The probes used source `f71f49435` and the archived fixture patches. The
106-entry manifest in `~/.local/state/vinix/section17-native-snapshot-timing.TWb2UW`
verified with SHA-256
`fbb9d3449f970593b9a29bafc634113846d357d1d0086e80e6b2250fbbb16a98`.

### Installed ARM64 interrupted-save recovery on 8 December 2026

Signed QEMU 9.1.2 TCG passed the full installed Vinix fixture as UID/GID
1000. The nested guest used 128 MiB, one vCPU, and the manager's opt-in
300-second snapshot and 30-second resume deadlines. The baseline save
took 222.307 seconds. Live resume took 3.776 seconds and fresh-process
resume took 2.459 seconds. In both processes the restored guest reported
`saved-memory 17` after the original guest had reported `changed-memory 34`.

The interrupted-save QMP handshake took 2 milliseconds. The save request
returned after 33.539 seconds. After that client disconnected, the manager
published the recovered snapshot pair and retired its pending job in
76 milliseconds. The fixture deleted both checkpoints and the cold Vinix
host boot read back the completed verdict from VJFS. Independent stopped
readback matched the full saved firmware image and all 512 bytes of the
saved guest disk marker. Both extracted qcow2 images passed `qemu-img check`
and reported an empty snapshot inventory.

The default-deadline fixtures also passed on macOS for AArch64 and x86-64.
All seven `vmcore` and three `qmpclient` test files passed. The replay overlay,
exact input pins, source patch, and native and host readbacks are retained at
`~/.local/state/vinix/section17-execution-deadlines.XiqUbW`. Its 68-entry
`SHA256SUMS` digest is
`d1db15a9990a95a2cd987d4f6dc6c6db12828408549f624f921dffac844824a2`.

### Installed x86-64 results on 8 December 2026

An ordinary account on disk-installed x86-64 Vinix launched signed QEMU 9.1.2
as UID/GID 1000. Both the Vinix host and its Alpine Virt 3.22.2 guest ran
under TCG on ARM64 macOS. The guest used 256 MiB of RAM,
one vCPU and the 900-second snapshot and 120-second resume deadlines.
Alpine reached the console marker in 631.791 seconds. The baseline save
took 123.485 seconds. The live restore took 3.985 seconds and resume took
82 milliseconds. The fresh paused process restored in 4.215 seconds and
resumed in 64 milliseconds. The guest reported `changed-memory 34` before
rollback and `saved-memory 17` after both restores.

The interrupted-save request was accepted after 146.186 seconds.
The manager recovered the snapshot pair in 856 milliseconds after the QMP
client disconnected. The test confirmed the pending job blocked resume.
Both checkpoints were deleted and a cold Vinix boot read the verdict from
VJFS. Independent readback matched the installed inputs, the full restored
firmware and all 512 bytes of the saved disk sector. Both qcow2 images passed
`qemu-img check` and their snapshot inventories were empty.

The current fixture also passed on installed ARM64 and on macOS for both
guest architectures. All seven `vmcore` and all three `qmpclient` test files
passed with temporary state on a RAM volume.

The replay used source `7ae2dc479` and the retained fixture patch. Exact
input pins, the overlay, boot transcripts and stopped-image readbacks
are retained at `~/.local/state/vinix/section17-x86-execution-snapshot.Z5mNbQ`.
Its 90-entry `SHA256SUMS` digest is
`a9d3cb6e47e7355ea632709c19f0bfc4a493adc387b7c4fe7bc201e1e807f3a5`.
