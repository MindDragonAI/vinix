# Debug an opted-in child

A dumpable, single-threaded child can register its parent as debugger with
`PTRACE_TRACEME`. The parent and child must share their PID and user
namespaces. The real-credential inspection check and MAC peer policy
apply to every parent, including one holding `CAP_SYS_PTRACE`. The kernel
authorizes each stop, register read and continue against that parent
process identity.

An opted-in child stops on `SIGSTOP` delivery and at the entry point of a
successful `execve`. The parent can wait with `waitpid` or `waitid`.
`waitid` reports `CLD_TRAPPED`. `PTRACE_GETREGSET` with `NT_PRSTATUS`
returns the native Linux general-purpose register layout. Aligned shorter
buffers receive a prefix and the iovec length records the bytes copied.
[Linux ptrace ABI](https://man7.org/linux/man-pages/man2/ptrace.2.html)

`PTRACE_CONT` and `PTRACE_DETACH` accept a zero signal argument. The
tracing parent can release a stopped child with detach after a credential
change. Tracer exit also releases a stop. External `SIGKILL` can terminate
the tracee while stopped. The kernel clears the registration if several
threads are present when the child reaches a trace stop.

Other signal stops, attaching by PID, register and memory changes, single
stepping and live GDB remain open.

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
