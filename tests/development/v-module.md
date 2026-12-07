# Native V module development

The `v-module` profile creates a V project with a local calculator module.
`v test` discovers and runs a test file in each module. The application then
builds against the same library, writes the result to a file and verifies
the readback. The qualifier records the compiler and the executed binary.

On Vinix, put the native V and C compiler on `PATH` and run the standalone
qualifier as an ordinary account. The output directory must be new.

```sh
vinix-qualify --require-vinix /tmp/new-v-module v-module
```

## Reproduce the AArch64 guest check

Use an AArch64 SDK tar and matching bootable ISO from the
[native kernel fixture](native-kernel.md). The SDK archive supplies the
native V executable, its matching source and libraries, and the native
C toolchain. The host verifier repacks it as a compressed initramfs with
the V module test init and qualifier, and boots the resulting read-only
ISO with no network adapter. The fixture checks two fresh workspaces as
UID/GID 1000 and the host verifies both reports and matching application
hashes.

Put a matching V checkout in `V_SOURCE`, the existing AArch64 tool stage in
`TOOLS`, and use an existing scratch directory for `WORK`.

```sh
v -nocache -gc none -d no_backtrace -d no_segfault_handler \
  -os linux -arch arm64 -o "$WORK/init.c" tests/development/vmoduleguest/main.v
aarch64-linux-musl-gcc -static -O2 -std=gnu11 -D_GNU_SOURCE \
  "$WORK/init.c" "$V_SOURCE/vlib/os/execute_capture_nix.c" \
  -o "$WORK/init" -lm -lpthread
v -nocache -enable-globals -cc cc \
  -path '@vlib|@vmodules|build-support|tests/native-guest-tools|.' \
  -o "$WORK/v-module-guest" tests/native-guest-tools/development-v-module-main.v
"$WORK/v-module-guest" "$SDK_ISO" "$SDK_TAR" "$WORK/init" \
  "$TOOLS/usr/bin/vinix-qualify" "$STATE"
```

The [tool stager](../../tools/development/README.md) builds the AArch64
`vinix-qualify` executable. For compiler versions that include the process
runtime in generated C, omit the separate `execute_capture_nix.c` input when
linking the fixture.

## 7 December 2026 AArch64 qualification

Vinix under QEMU 11.1.3 with HVF passed both test files in each fresh
UID/GID 1000 workspace. Each run built the application, executed that
exact ELF and read back `42`. The two native receipts recorded the same
application SHA-256
`2ed017b1f2bcf0897e10dfebaa2e030d1e76baac4f61a36ec7b722ab4bfd5a3a`.
Both host qualifier test files passed, and two host workspaces produced
matching binaries and readbacks.

The SDK's V source revision was `0a4108c8ff538f4a998e9db9b935c1b3e45a6196`.
The V executable SHA-256 was
`0384b10e440eb54a75e89c2199451608e66d04ffe5fa925b7852e1e951905f89`.
The host independently unpacked the booted kernel ELF from the fixture ISO
and matched it to the retained native-kernel bootstrap. Its SHA-256 was
`43b47680d8525a92a50ace8518c735d89e460b40369902406c779b10f4ea37fb`.

The controller was built from `6c4df27d0f7da707a43bc30462a7142592d13efe`
with the recorded local source patch. The input pins, exact fixture ISO,
booted kernel, host checks and native receipts are retained under
`/Users/alex/.local/state/vinix/vmodule.kTpszf`. All 22 entries in
`SHA256SUMS` verified. Its SHA-256 is
`368a49dc256fcbfd148f090496542175301fe611c1bf5cdd79455e96dcc5deb0`.
The x86-64 native V test workflow remains open.
