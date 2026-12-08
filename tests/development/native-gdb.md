# Native GDB qualification

GNU GDB runs inside Vinix as UID/GID 1000. Its command line reads a saved
ELF register core paired with the original executable and checks the signal,
fault symbol, program counter, stack pointer and test register. A separate
executable compiled from [dwarf.v](native-gdb/dwarf.v) supplies DWARF data.
GDB loads its function type, line address and source text. A GDB/MI2 client
then loads the same executable and requests the source line table using
tokenized input and responses.
[GDB/MI symbol commands](https://sourceware.org/gdb/current/onlinedocs/gdb.html/GDB_002fMI-Symbol-Query.html)

The offline fixture boots with no network adapter and disables debugger
startup files and auto-loading. Its GDB build omits scripting extensions,
debuginfod and the local process target.

## Reproduce

Use `aarch64` or `x86_64`. Build GDB 16.3 from the pinned GNU source
and Alpine musl patch. `PACKAGE_DIR` contains the corresponding Alpine
v3.24 main `APKINDEX.tar.gz` and may also contain the selected APKs.
The builder downloads any missing APKs from Alpine's main repository,
checks the signed index and package payloads, and stages GDB with its
musl libraries. With all APKs supplied, the build uses local inputs.
The source and patch match the checksums published by Alpine.
[GNU GDB source](https://ftp.gnu.org/gnu/gdb/gdb-16.3.tar.xz)
[Alpine package recipe and patch](https://github.com/alpinelinux/aports/tree/c042f67dd171cfa65f71de13731c30342ddfc473/main/gdb)

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tests/development/native-gdb/build.v ARCH GNU_SOURCE MUSL_PATCH PACKAGE_DIR BUILD 6

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|tests/hardware-platform' \
  run tests/development/native-gdb/run.v ARCH KERNEL KERNEL_SHA256 \
  BUILD/stage STAGE_SHA256 CORE CORE_SHA256 INFERIOR INFERIOR_SHA256 RUN
```

The host needs GNU Make, Bash, the corresponding `ARCH-linux-musl`
cross tools and the [native guest harness](../hardware-platform/README.md#what-a-run-needs).
The runner requires a fresh state directory and the stage hash printed by
the builder. It uses the instruction-fault register core and original `init`
from the [native core qualification](../dumpability/README.md#7-december-2026-native-qualification).
The test checks exact registers and offsets for these inputs.

| Architecture | Core SHA-256 | Original `init` SHA-256 |
| --- | --- | --- |
| AArch64 | `8969ec4af2bd7f2ffbc130082154565899ff39544145574131e7cef5226e3bc1` | `3b3f694925a59d4ff6a69c51eee5589050794795891e59c0ce8c60d678479169` |
| x86-64 | `15bccd00c86eab831abdfe42284405b44f0977e6ef483327f77f5c3c860b4442` | `2ee198d159a8857ff95ef28d2c0a9acaa24c940e22cb383ef73dc58b728a5546` |

After poweroff the controller reads back the kernel, init, debugger,
core, inferior, DWARF executable and source directly from the boot medium.

## AArch64 live-process probe

Pass `--native-target` to the builder after the job count to select the
Linux process target. Supply the matching signed Alpine `linux-headers` APK
with the other AArch64 inputs. Its AArch64 ptrace declarations use a separate
SVE header, which avoids the duplicate signal-context declarations in the
cross compiler's older headers. The offline build keeps its original target
and inputs.

The controller uses identical GDB, runtime and inferior bytes in both guests.
Each guest runs the debugger as UID/GID 1000 with networking disabled. GDB
starts its child directly with its normal address randomization. The Linux
control requires a breakpoint, the expected function argument and a normal
exit. The Vinix run records the live result or the observed wait failure.
Both serial traces include GDB's Linux native and inferior-run diagnostics.
[GNU GDB native process startup](https://sourceware.org/gdb/current/onlinedocs/gdb.html/Starting.html)

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tests/development/native-gdb/build.v aarch64 GNU_SOURCE MUSL_PATCH PACKAGE_DIR BUILD 8 --native-target

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|tests/hardware-platform' \
  run tests/development/native-gdb/run.v --live aarch64 VINIX VINIX_SHA256 \
  LINUX LINUX_SHA256 BUILD/stage STAGE_SHA256 RUN
```

Use a fresh build and run directory. The Linux input is the AArch64 Alpine
kernel from the [ptrace reference](../ptrace/README.md#8-december-2026-trace-memory-read-qualification).
The controller retains both serial transcripts and independently reads back
the debugger, guest and inferior from each boot medium.

## 8 December 2026 qualification

GNU GDB 16.3 passed on AArch64 HVF and x86-64 TCG under QEMU 11.1.3.
Both guests ran under UID/GID 1000 and recovered `0x5a71` and the exact
PC and SP from the register cores. AArch64 reported `SIGTRAP` at offset 8
of `dumpfixture.fixture_fault_site`, and x86-64 reported `SIGILL` at
offset 9. Both CLI sessions resolved the V declaration, its function type
and source text. Both MI2 sessions completed the symbol and line requests
and exited cleanly. The controller rejected a changed core hash and a
correctly hashed debugger of the wrong architecture before creating run state.

| Architecture | Vinix kernel SHA-256 | GDB SHA-256 |
| --- | --- | --- |
| AArch64 | `9d00c7e2759cf75f570851260e1477cda881762aa782129752ff21e6fec1deb0` | `7b69a04bfa90688d6865d0e081e09bf3123be46a7d6feaf9689d9b5d570c6b27` |
| x86-64 | `59d68d223e55215cf9275915efdfb35c3a56077e4c0fc78272b1e1f310f2f776` | `8cfdcb3edadec82bd56d1108e59fc7adbd0828f558a95acc172676e838745208` |

The tested fixture hashes and base revision `9dcbb20881b5d9ce8df749ff2307dd3d0755daff`
are recorded in `/Users/alex/.local/state/vinix/section17-native-gdb.tKQnN1`.
The directory retains the pinned GNU source and Alpine patch, 12 signed
Alpine APKs per architecture, exact boot media and firmware, and serial
transcripts. All six restored boot and firmware files matched the saved
SHA-256 values. The 80-entry manifest verified with SHA-256
`2b8c9ca1864ac297cad9b397ed832ddaff1314abf162c13c491af12fa9e22da0`.

## 8 December 2026 live-process diagnostic

Native GNU GDB 16.3 reached the V breakpoint on AArch64 Alpine Linux
`6.12.51-0-lts`, read `value=20` and continued the child to normal exit.
On the combined Vinix kernel from `2ad66c1dd`, GDB launched the same
inferior and repeatedly received `EINVAL` from
`waitpid(-1, ..., __WALL | WNOHANG)` before reaching the breakpoint. The
kernel's `wait4` option mask rejected `__WALL`. At the 30-second deadline
the debugger's syscall sample showed `rt_sigsuspend` (AArch64 syscall 133),
matching GDB's trace while it waited for another child event.

Both guests ran under QEMU 11.1.3 with HVF and no network adapter. The
native debugger used the signed Alpine `linux-headers` 7.0.0-r1 package.
Independent boot-media readback matched the two kernels and the common
GDB, runtime libraries, guest init and V inferior. The controller rejected
a substituted stage hash before creating run state. The original offline
core, source DWARF and MI2 fixtures passed again on both architectures.

The audit at `~/.local/state/vinix/section17-native-gdb-live.vpBgIh` retains
the source patch against `2ad66c1dd`, authenticated input pins, both serial
logs and the stopped boot media. All four media files restored byte for
byte. The 32-entry `SHA256SUMS` digest is
`6e6619b243f0c55dd986267c5af1a667b73c47168520c0e3098351b7a088ce4d`.

### Replay with `__WALL` accepted

With the retained wait-option patch applied to `2ad66c1dd`, GDB collected the
inferior's exec `SIGTRAP` and read PC `0x40019c`. It then failed to read the
original instruction for its software breakpoint at `0x409a60`. GDB target
tracing showed a four-byte read with a null write buffer returning zero bytes.
Opening `/proc/self/mem` and `/proc/PID/mem` returned `ENOENT`, so GDB used
its `PTRACE_PEEKTEXT` fallback. The failed instruction read stopped insertion
before the breakpoint write. The Linux replay still reached the breakpoint,
read argument `20` and continued the child to normal exit.

To reproduce the exact comparison, restore the [first live probe's](#8-december-2026-live-process-diagnostic)
`vinix/boot.img`, `vinix/vars.fd`, `linux/vm/linux` and `linux/vm/initramfs.cpio`
from its media archive. Use the recorded QEMU arguments with fresh state paths.
Copy the Vinix boot image and replace only its kernel file as shown below.
Replay the original Linux kernel and cpio unchanged. The diagnostic trace
uses the same pinned GDB and inferior with `set debug target 1` in the guest
command list. The retained `target-trace.patch` contains that change.

```sh
cp BASELINE/vinix/boot.img REPLAY/boot.img
mcopy -o -i REPLAY/boot.img VINIX_WAIT_FLAGS_KERNEL ::/boot/vinix
mcopy -i REPLAY/boot.img ::/boot/initramfs.tar REPLAY/initramfs.tar
```

The audit at `~/.local/state/vinix/section17-native-gdb-wall.lioeos` retains
the kernel patch, both Vinix serial logs, the Linux control and the stopped
boot media for the exact and diagnostic Vinix runs. Stopped-image readback
verified the candidate kernel and unchanged GDB and inferior. All four
archived boot and firmware files restored byte for byte. The 19-entry
`SHA256SUMS` digest is
`29b42478243533b02359e8962ea0d4f39925209bc0b04a1a22b9eb70d1e3df7f`.

#### Executable page residency at the exec stop

An independent AArch64 replay on `9c066de12` stopped the exact retained
inferior at its exec trap. The raw debugger read at the planned breakpoint
returned `EIO` and left the output word unchanged. The inferior's `smaps`
listed a readable and executable 160 KiB mapping for that address with
only 16 KiB resident. The result is consistent with Vinix's resident-page
restriction on debugger reads. Live breakpoint qualification remains open.

Stopped media yielded the same kernel and inferior bytes. The exact boot
image, firmware and transcript are recorded under
`~/.local/state/vinix/section17-gdb-resident-read.6DW0M6`. The compressed boot
image and firmware restored byte for byte. The `SHA256SUMS` digest is
`8b44a14ea02cc4cefa13f5faef7dc54fc32050a6505385e94746da79856c0e8d`.
