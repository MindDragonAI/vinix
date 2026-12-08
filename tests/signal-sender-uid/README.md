# Signal sender UIDs in user namespaces

Vinix translates the real sender UID when it enqueues the kernel-generated
siginfo for `kill`, `tkill`, `tgkill`, `pidfd_send_signal` with a null
siginfo pointer, broken-pipe `SIGPIPE`, and POSIX message queue notifications.
Receivers get the UID in their own user namespace, or 65534 if their map has
no entry for the sender. In the initial user namespace, the real UID is
already the visible UID.

Vinix preserves the fields supplied by callers of `rt_sigqueueinfo`,
`rt_tgsigqueueinfo`, and `pidfd_send_signal` with a siginfo pointer. The
fixture checks a caller-supplied record within the nested namespace. Linux
also remaps UID fields in some user-supplied layouts across user namespaces.
[Linux 6.12.51 signal code](https://github.com/gregkh/linux/blob/v6.12.51/kernel/signal.c#L1190-L1247)

The ordinary test process starts as UID 1000, maps it to 0 in an outer
namespace and maps outer UID 0 to 42 in the receiver. It uses `sigtimedwait`
to verify sender codes, PIDs, UIDs, and queued values. The outer process
sends to the nested receiver. The initial namespace root sends a separate
signal to exercise the overflow UID.

Alpine Linux 6.12.51 reported UID 65534 for this particular cross-namespace
`mq_notify` case. That version constructs the notification UID in the
registration namespace and then interprets the resulting number in the
sender's namespace during delivery. Here UID 42 exists only in the receiver,
so the second translation overflows. Vinix reports the receiver's UID 42.
The fixture records each result explicitly.
[Linux 6.12.51 mqueue code](https://github.com/gregkh/linux/blob/v6.12.51/ipc/mqueue.c#L803-L826),
[Linux 6.12.51 signal delivery](https://github.com/gregkh/linux/blob/v6.12.51/kernel/signal.c#L1213-L1247)

Build the native kernels in isolated worktrees and use fresh state directories.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/signal-sender-uid/run.v \
  --arch aarch64 --kernel /path/to/arm/kernel/bin/vinix --state-dir /external/signal-uid-arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/signal-sender-uid/run.v \
  --arch x86_64 --kernel /path/to/x86/kernel/bin/vinix --state-dir /external/signal-uid-x86
```

Boot the exact guest executable again under the corresponding Linux control.

```sh
build-support/run-v-tool.sh tests/linux-compat/syscall-reference.v \
  --arch aarch64 --case signalsenderuid --kernel /path/to/linux-aarch64 \
  --init /external/signal-uid-arm/guest/init --state-dir /external/signal-uid-linux-arm
```

## 8 December 2026 qualification

AArch64 HVF and x86-64 TCG passed the sender UID fixture and the opt-in
ptrace regression. Native boot-media readback matched the exact kernels
and fixture ELFs. The same ELFs passed on the pinned Alpine Linux 6.12.51
controls, with the observed message queue result recorded above.

The allocation scan reported 333 AArch64 and 268 x86-64 sites. All 201
normalized counts and 164 existing allowlist exceptions matched the
baseline. The sender record remains 24 bytes on both architectures.

The tested source is `7ae2dc479` plus the retained `tested-source.patch`.
Checksums, receipts, and native serial logs are in
`~/.local/state/vinix/section17-signal-sender-uid.dus2nx`. The
`SHA256SUMS` digest is
`9daf8ba49d3a9d58c32a1c6e1da4be803bc19a018e2a5d2fcf7615ae5a33aa42`.
Extracting the complete archive verified all 64 payload hashes. The host
disk ran out of space when saving the 28 MiB archive, so the verified
archive remains on the mounted RAM volume at
`/Volumes/V17SenderUid/audit/native-and-linux.tar.zst`.
