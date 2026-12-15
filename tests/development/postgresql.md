# Native PostgreSQL

The fixture initializes an Alpine PostgreSQL 18 cluster as UID/GID 1000 on
a separate ext2 disk. It commits one transaction, rolls another back, and
checks the exact query result with `fsync` and `synchronous_commit` enabled.
The server uses a private Unix socket and an unprivileged TCP port on
`127.0.0.1`. Both boots check peer authentication, SCRAM, wrong-password
refusal and a read-only SQL role. The runner attaches no network device.
[PostgreSQL authentication methods](https://www.postgresql.org/docs/18/auth-methods.html)

The server shuts down cleanly before the guest syncs and unmounts the disk.
The second boot starts a new server against the same database files and
verifies that only the committed row survived. The host independently
checks the stopped filesystem and reads both receipts and server logs.

## Reproduce

Pass `aarch64` or `x86_64` throughout. Stage the signed Alpine 3.24 package
closure into a fresh directory, then use its printed overlay hash and a
pinned Vinix kernel. The stager accepts an optional fourth argument with
the retained `archives` directory for an offline run. It verifies the signed
index and package payloads before extraction.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tests/development/postgresql/stage.v ARCH STAGING

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|tests/hardware-platform' \
  run tests/development/postgresql/run.v ARCH KERNEL KERNEL_SHA256 \
  STAGING/overlay OVERLAY_SHA256 NEW_RUN
```

The controller uses the [native guest harness](../hardware-platform/README.md#what-a-run-needs)
and the host's `mke2fs`, `e2fsck` and `debugfs`. Set `VINIX_MKE2FS`,
`VINIX_E2FSCK` and `VINIX_DEBUGFS` if those executables are outside `PATH`.
On an AArch64 cross-build, set `VINIX_AARCH64_SYSROOT` when the harness cannot
find its usual musl sysroot.

## 7 December 2026 qualification

PostgreSQL 18.7 passed both cold boots on ARM64 HVF and x86-64 TCG under
QEMU 11.1.3. The ARM64 Linux 6.8.0-147 control used the same guest binary and
overlay and passed the same two boots. Each architecture verified 25
Alpine packages, including the versioned server, client and BusyBox
required by `initdb`. Offline staging reproduced each overlay SHA-256.
Supplying the correctly hashed x86-64 overlay to the AArch64 controller
failed its ELF architecture check before creating run state.

| Input | SHA-256 |
| --- | --- |
| ARM64 Vinix kernel | `fa4d95fb65c2c240b68dab404e06f2b6b3c5698dfedf5bb4dd97f3581e3c3f7e` |
| ARM64 PostgreSQL overlay | `41164fe3422f50f0cbb7a639830917981cb3c3e337b955c461b40f9719b45b01` |
| x86-64 Vinix installer kernel | `6f5d454b29439c371ed0109776ebe8ddbfb9779eeffe9ca298d0fe8dff1e413e` |
| x86-64 PostgreSQL overlay | `39f436bca236c5de64b3ace179be648342449def3723bfada463caf5a776b21a` |

A second x86-64 run used the syscall-tracing kernel
`4683ef6fa542078c18f65a8cb895580f16f049da6e872ce82e17402f5a1c6b38`.
Earlier traced runs hit the `initdb` deadline during cluster creation.
The 600-second fixture deadline let this run complete both boots.
An early ARM64 fixture put the Unix socket on ext2 and hit a busy unmount
after the database stopped. The final fixture puts the socket under `/run`
and requires ordinary unmount before each poweroff.

Independent boot-media extraction matched the kernel, fixture init and exact
signed `initdb`, `postgres` and `psql` from all three native runs. Read-only
`e2fsck` completed successfully. The stopped disks held exactly `42|durable`
in both receipts, and the client credential inode was mode 0600 and owned by
UID/GID 1000. The 170-entry manifest verified in
`/Users/alex/.local/state/vinix/section17-postgresql.xbQrxX`. The directory
contains the signed indexes and APKs, exact compressed media, source pins,
readbacks and serial transcripts. Its `SHA256SUMS` SHA-256 is
`c53fada9f7c2ab7e9269a4580707985afc936eee2ce786fcdab16aa05463178a`.
