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
