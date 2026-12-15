# Debug an opted-in child

A dumpable, single-threaded child can register its parent as debugger with
`PTRACE_TRACEME`. The parent and child must share their PID and user
namespaces. The real-credential inspection check and MAC peer policy
apply to every parent, including one holding `CAP_SYS_PTRACE`. The kernel
authorizes each stop, register operation and continue against that parent
process identity.

An opted-in child stops on `SIGSTOP` delivery and at the entry point of a
successful `execve`. The parent can wait with `waitpid` or `waitid`.
Both wait calls accept Linux's `__WALL` option. `waitid` reports
`CLD_TRAPPED`. `PTRACE_GETREGSET` with `NT_PRSTATUS`
returns the native Linux general-purpose register layout. Aligned shorter
buffers receive a prefix and the iovec length records the bytes copied.
[Linux ptrace ABI](https://man7.org/linux/man-pages/man2/ptrace.2.html)

`PTRACE_SETREGSET` with `NT_PRSTATUS` writes an aligned register prefix.
The next continue or detach applies the edited general registers, user
program counter, stack pointer and permitted status bits. The write is
bound to the same stopped child throughout the tracer-buffer copy. The
kernel refuses invalid return addresses and ARM64 exception modes. On
x86-64 it preserves the captured selectors, TLS and syscall metadata. The
captured privileged status bits stay fixed on both architectures.

`PTRACE_GETSIGINFO` returns 128 bytes for the current trace stop. For
`SIGSTOP` it preserves the recorded sender code, PID and UID, plus the
value when the signal was queued. For `kill` and `tgkill`, the kernel records
the sender's real UID as seen in the tracee's user namespace. The legacy exec
`SIGTRAP` reports `SI_USER` with the child's PID and real UID as seen in its
namespaces. See the [sender UID fixture](../signal-sender-uid/README.md).

`PTRACE_SETOPTIONS` accepts `PTRACE_O_TRACEEXEC` or zero on an authorized
trace stop. With the option enabled, successful exec reports
`SIGTRAP | (PTRACE_EVENT_EXEC << 8)` through `waitid`'s `si_status`,
`waitpid`'s `status >> 8` and `PTRACE_GETSIGINFO`'s `si_code`.
`PTRACE_GETEVENTMSG` returns the former thread ID as seen by the tracer.
An ordinary signal stop returns zero. Clearing the option restores the
legacy exec trap. The new requests use the same stop and credential checks
as register and signal-info inspection.

`PTRACE_PEEKTEXT` and `PTRACE_PEEKDATA` copy an eight-byte word from the
authorized child's resident user pages, including unaligned words that cross
a page boundary. The raw syscall writes the word to the tracer's `data`
pointer and returns zero. An unavailable tracee byte returns `EIO` before
writing output, and a bad output pointer returns `EFAULT`. The requests use
Vinix's existing remote-read policy for resident user pages.
[Linux PEEK implementation](https://linux.googlesource.com/linux/kernel/git/torvalds/linux/+/bfe8eb3b85c571f7e94e1039f59b462505b8e0fc/kernel/ptrace.c)

`PTRACE_CONT` and `PTRACE_DETACH` accept a zero signal argument. The
tracing parent can release a stopped child with detach after a credential
change. Tracer exit also releases a stop. External `SIGKILL` can terminate
the tracee while stopped. The kernel clears the registration if several
threads are present when the child reaches a trace stop.

Other signal stops, attaching by PID, demand-paged debugger reads,
floating-point and vector register writes, memory writes, single stepping
and live GDB remain open.

## Run the native fixture

Build each kernel in an isolated worktree. Use a fresh directory for
each run.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/ptrace/run.v \
  --arch aarch64 --kernel /path/to/arm/kernel/bin/vinix --state-dir /external/ptrace-arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/ptrace/run.v \
  --arch x86_64 --kernel /path/to/x86/kernel/bin/vinix --state-dir /external/ptrace-x86
```

The UID/GID 1000 fixture checks both wait interfaces, malformed register
requests, and the program counter at the exact ELF entry before the new
program executes. It verifies same-UID peer refusal, revoked dumpability,
32 distinct wait events, delivery of `SIGKILL` and release on tracer exit.
The `__WALL` check observes an opted-in stop with `waitid` and `WNOWAIT`,
consumes it with `waitpid(-1, ..., __WALL | WNOHANG)`, and checks an empty
poll and the child's final exit.
It also checks the sender of `raise`, `kill`, and a queued `SIGSTOP`, the
legacy exec origin, zeroed siginfo padding, and `EFAULT` for a null output.
The exec event check covers both wait APIs, the exact ELF entry, a rejected
option bit, the former thread ID, a subsequent `SIGSTOP` and detach. Native
Vinix exercises the existing process-wide opt-in when a worker execs after
the leader registered. Linux exercises the leader case because its tracing
attachment is per thread.
The PEEK check reads a private all-ones word, an unaligned word split across
two pages and the instruction bytes at the stopped program counter. It
checks that a read crossing into an unmapped page leaves output intact. It
also checks a wrapping source address, a missing tracer output pointer,
refusal to a same-UID peer and tracee exit. Both Vinix kernels also check a
nondumpable child.
The register-write check verifies short and full iovecs, bad buffers and
unchanged snapshot fields. The child then exits from a replacement entry
point with the new stack and argument registers. Vinix also tests rejection
of invalid return frames and preservation of captured privileged status bits.
Use the [Linux reference controller](../linux-compat/README.md) with
`--case ptrace` and the same fixture ELF from the native run to compare
these memory reads and signal and leader exec stops against a supplied Linux
kernel.

## 8 December 2026 native qualification

AArch64 HVF and x86-64 TCG passed the fixture and the existing terminal
job-control suite. Stopped boot-media readback matched each exact kernel
and debugger fixture. The V allocation scan reported 333 AArch64 and
268 x86-64 sites before and after the change. The normalized allocation
counts and existing allowlist differences matched the baseline.

The tested source is `a8e24eebc` plus the archived `tested-source.patch`.
The kernel builds, exact boot media, fixture binaries, serial transcripts
and allocation comparison are retained at
`~/.local/state/vinix/section17-ptrace.xVd6V3`. The 28-entry
`SHA256SUMS` verified with SHA-256
`310609817650c930a0b7784cc8292a6c5d10fdea79b0cdbac563457fdd4e58c4`.
Extracting `final-media.tar.zst` reproduced all seven entries in
`media-raw.sha256`.

## 8 December 2026 signal info qualification

The fixture passed on AArch64 HVF and x86-64 TCG as UID/GID 1000. Boot-media
readback matched each exact native kernel and fixture. The same fixture
ELFs checked signal and exec stops on Alpine Linux 6.12.51 for both
architectures. Both native kernels also passed the terminal job-control
suite. The allocation scan matched all 201 baseline file and allocation
kind counts, including its existing 164 allowlist exceptions. Generated C
keeps the trace stop on the stopped thread's stack.

The tested base is `f71f49435` plus `tested-source.patch`. The audit bundle
under `~/.local/state/vinix/section17-ptrace-siginfo.iahDbK` preserves the
exact boot media, both Linux controls, and the readbacks. Its `SHA256SUMS`
digest is `7c78fa74bd06107b38a50120ece055e0bf5b01106654b4d9339c9cbe2d564be3`.
Extracting `native-and-linux.tar.zst` reproduced all 43 entries in
`media-raw.sha256`.

## 8 December 2026 TRACEEXEC qualification

AArch64 HVF and x86-64 TCG passed the fixture as UID/GID 1000. Both
reported the actual former worker TID at the ELF entry, refused a same-UID
peer, and preserved legacy exec, later signal stops and detach. The same
fixture ELFs passed the leader case on Alpine Linux 6.12.51. The separate
terminal job-control regression passed on both native kernels.

The allocation scan matched the `d4ab3a7b5` baseline across 201 file and
allocation kind counts, including 164 existing allowlist exceptions. Both
architectures kept the existing stop snapshot on the stopped thread's
stack. Readback from the stopped boot media matched both tested kernels
and both fixture ELFs byte for byte.

The verified bundle under `~/.local/state/vinix/section17-traceexec.3aan3j`
preserves the patch against `d4ab3a7b5`, native boot media, Linux receipts
and the readbacks. It references the previous siginfo bundle for the
identical Linux kernel inputs by SHA-256. Its `SHA256SUMS` digest is
`ec2bd14a76dbc49560497b78228eedc922ac0fc081e8d51cdfb13935dead9340`.
Extracting `native-and-linux.tar.zst` reproduced all 40 entries in
`media-raw.sha256`.

## 8 December 2026 trace memory read qualification

AArch64 HVF and x86-64 TCG passed the new PEEK checks as UID/GID 1000
with the existing trace stop and terminal job-control suites. The exact
fixture ELFs passed the common checks on Alpine Linux 6.12.51 on both
architectures. Stopped boot-media readback matched the native kernels and
probe ELFs byte for byte, and the Linux initramfs readback matched those
same probe bytes. Generated C kept the read word on the kernel stack on
both architectures. The allocation scan matched all 201 baseline file
and allocation kind counts and its 164 existing allowlist exceptions.

The replay used `1a9b12127` with the retained `tested-source.patch`. The
audit bundle under `~/.local/state/vinix/section17-ptrace-peek.MwIhO0`
contains the exact native boot media, Linux receipts, readbacks and
terminal regression logs. Its `SHA256SUMS` digest is
`38016ae9b79fa1d8af8ecd986776acc043a4425c6e306a176a2c193980dd9a80`.
Extracting `native-and-linux.tar.zst` reproduced all 32 entries in
`media-raw.sha256`.

## 8 December 2026 register-write qualification

AArch64 HVF and x86-64 TCG passed the full ptrace fixture and terminal
job-control regression. The same ptrace fixture ELFs passed the shared
checks on Alpine Linux 6.12.51. Both architectures resumed the child at
the replacement function, which verified the new stack and argument
registers before exiting with the written status. On x86-64 this includes
the argument in RCX, independent of the new instruction pointer.

Stopped-media reads matched both kernels and both sets of native
fixtures. Linux initramfs readback matched the respective Vinix ptrace
fixture. The compiler kept the stop snapshot and both write buffers on
the kernel stack. The allocation scan matched all 201 baseline file and
allocation kind counts and the 164 existing allowlist exceptions.

The replay used `293c64e1c` with the retained patch. The audit at
`~/.local/state/vinix/section17-ptrace-registers.P1t5A4` includes the
native boot media, Linux receipts and byte-checked readbacks. Extracting
`qualification.tar.zst` reproduced all 71 entries in `contents.sha256`.
The `SHA256SUMS` digest is
`513b7feee891fbf946c4fc0d77f4f149323ac0756ba8919ebf2a0cbcbb9e1c77`.

## 8 December 2026 wait-option qualification

AArch64 HVF and x86-64 TCG passed the `__WALL` trace-stop, poll and exit
checks. The same fixture ELFs passed on Alpine Linux 6.12.51. The earlier
AArch64 Vinix kernel rejected the first `__WALL | WNOHANG` wait with
`EINVAL`. The native `waitabi` and `waitempty` regression suites passed on
both updated kernels. All Vinix child exit notifications currently use
`SIGCHLD`, so the option uses the existing eligible child set.
[Linux wait options](https://man7.org/linux/man-pages/man2/waitpid.2.html)

The [AArch64 GDB replay](../development/native-gdb.md#replay-with-wall-accepted)
collected the inferior's exec trap with this change. It then failed to read
the original instruction at the planned software breakpoint.

The proof under `~/.local/state/vinix/section17-ptrace-wait-flags.BYkTrY`
records the tested patch against `2ad66c1dd`. Independent boot-media
readback matched the native kernels and fixture ELFs. The Linux initramfs
readbacks matched the respective native ptrace fixtures. Extracting
`qualification.tar.zst` reproduced all 78 entries in `media-contents.sha256`.
The `MEDIA-SHA256SUMS` digest is
`8c540c383b273b4108287072f2c79abbf658a9deb3a84676664b40dc5353b7c7`.
