# Process dumpability

PR_SET_DUMPABLE now stores 0 or 1 and PR_GET_DUMPABLE returns that state.
Fork inherits it. An ordinary exec resets it to 1; mixed real/effective user
or group credentials select 0. Effective user/group changes also select 0.
A nondumpable process's maps, smaps and auxv are protected from other processes
with matching credentials; the process itself and CAP_SYS_PTRACE retain access.

Build the desired kernel, then run `tests/dumpability/run` or
`tests/dumpability/run --arch amd64`. The runner accepts the same
isolated-worktree environment variables as tests/network-options. The guest
checks retained values, invalid inputs, fork/exec, credential resets and actual
procfs reads from a same-UID peer.

Mixed real/effective user or group credentials also emit `AT_SECURE=1` in
the initial auxiliary vector, with matching UID/EUID/GID/EGID entries. Ordinary
matching credentials emit zero. The guest checks these after real execs on both
architectures. This closes the existing-credential secure-loader part of SEC4;
executable set-ID and file-capability transitions remain separate work.

The independent guest is maintained in `dumpfixture/core.v`, using native libc
declarations from its ABI header. Both real exec child modes and all 14 original
check sites are retained, producing 15 verdicts across the UID/GID cases. The
runner compiles the selected V target and preserves its 300-second budget.

## Native register core files

Set a nonzero soft core limit in the shell that launches the application.
For example, `ulimit -c 2` gives either native ELF enough room with the
usual shell limit units. A synchronous fatal hardware fault in a dumpable
task can then create an exclusive mode-0600 `core` in its current working
directory. The faulting task's credentials and path policy govern creation.
Both `RLIMIT_CORE` and `RLIMIT_FSIZE` must cover the entire file. An existing
name, including a symlink, takes precedence over the dump. Successful
publication sets `WCOREDUMP` for waitpid and `CLD_DUMPED` for waitid.

The ELF64 file contains a single Linux `NT_PRSTATUS` note with the native
general-purpose registers and identity of the faulting task. Its complete
size is 476 bytes on x86-64 and 532 bytes on AArch64. Pair it with the
original executable for post-mortem register inspection. The existing
retained crash-stack interface remains the source of the validated stack
addresses.
[Linux ELF core note layout](https://github.com/torvalds/linux/blob/master/include/linux/elfcore.h)

The fixture checks ELF layout, faulting register values, account ownership,
file mode, and both wait interfaces. It also exercises disabled, too-small,
non-dumpable, asynchronous, unwritable-directory and existing-symlink cases.
The architecture-specific core bytes are exported from the fixture for
independent ELF tool verification.

### 7 December 2026 native qualification

AArch64 HVF and x86-64 TCG passed the dumpability suite under QEMU 11.1.3.
GNU Readelf identified one `CORE/NT_PRSTATUS` note per ELF. GNU GDB 17.1
decoded the fault signal, program counter, stack pointer and the test
register `0x5a71` on both architectures. Each PC resolved to
`dumpfixture.fixture_fault_site` in the original fixture executable.
Independent stopped-volume readback matched the AArch64 file byte for
byte, including mode 0600 and UID/GID 1000, and `e2fsck -fn` passed.
Apple LLDB crashed in the separate notes-only control.

The compiled ELF writers use stack temporaries on both architectures.
The V allocation scan reported the same 332 AArch64 and 267 x86-64 sites
before and after the change. Both scans reported the same existing
allowlist differences.

The tested source is base `6c4df27d0f7da707a43bc30462a7142592d13efe` plus
`tested-source.patch`. The audit bundle at
`~/.local/state/vinix/section17-core.mDmlis` retains both boot images,
their exact kernels, the ext2 image, original core bytes, tool outputs,
and source and build pins. All 122 entries in `SHA256SUMS` verified. The
manifest SHA-256 is
`d18a656656f1941566528dfe4dbcf522f6afe835248018f5d1af5de27e69cede`.
Verify the members of `final-media.tar.zst` against
`final-media-raw.sha256`.

The [native V controller](../native-guest-tools/abi-guests.md) accepts
`--state-dir FRESH-DIR` to retain artifacts and `--build-only` to qualify the
fixture separately. Every run snapshots an already-built matching kernel.
