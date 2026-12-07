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

## Reproduce the native guest check

Use a native SDK tar and matching bootable ISO from the
[native kernel fixture](native-kernel.md). The SDK archive supplies the
native V executable, its matching source and libraries, and the native
C toolchain. The host verifier repacks it as a compressed initramfs with
the V module test init and qualifier, and boots the resulting read-only
ISO with no network adapter. The fixture checks two fresh workspaces as
UID/GID 1000 and the host verifies both reports and matching application
hashes.

Put a matching V checkout in `V_SOURCE`, the native tool stage for the
guest architecture in `TOOLS`, and use an existing scratch directory for
`WORK`. The following commands build an AArch64 fixture.

```sh
v -nocache -gc none -d no_backtrace -d no_segfault_handler \
  -os linux -arch arm64 -path '@vlib|@vmodules|tests/kernel-gaps|.' \
  -o "$WORK/init.c" tests/development/vmoduleguest/main.v
aarch64-linux-musl-gcc -static -O2 -std=gnu11 -D_GNU_SOURCE \
  "$WORK/init.c" "$V_SOURCE/vlib/os/execute_capture_nix.c" \
  -o "$WORK/init" -lm -lpthread
v -nocache -enable-globals -cc cc \
  -path '@vlib|@vmodules|build-support|tests/native-guest-tools|.' \
  -o "$WORK/v-module-guest" tests/native-guest-tools/development-v-module-main.v
"$WORK/v-module-guest" "$SDK_ISO" "$SDK_TAR" "$WORK/init" \
  "$TOOLS/usr/bin/vinix-qualify" "$STATE"
```

The [tool stager](../../tools/development/README.md) builds the native
`vinix-qualify` executable. For compiler versions that include the process
runtime in generated C, omit the separate `execute_capture_nix.c` input when
linking the fixture.

For x86-64, select the [matching installed-system SDK and boot ISO](installed-system.md#x86-64-combined-qualification-on-7-december-2026),
use `-arch amd64` and `x86_64-linux-musl-gcc` for the guest init, and pass
`--arch x86_64` before the runner's SDK arguments. The runner accepts
the compressed SDK archive directly. It gives QEMU TCG four vCPUs and
allows 90 minutes for both workspaces.

The retained x86-64 SDK predates the stager's inclusion of `GNUmakefile`,
which the V test dispatcher uses to locate its installation. Extract that
file from the SDK's recorded V revision and pass it to the host runner with
`--v-makefile "$WORK/GNUmakefile"` before the SDK arguments.

```sh
git -C "$V_SOURCE" show "${SDK_V_REVISION}:GNUmakefile" > "$WORK/GNUmakefile"
```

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

## 7 December 2026 x86-64 qualification

Vinix under QEMU 11.1.3 TCG passed both `v test` files in two fresh
UID/GID 1000 workspaces. Both workspaces executed the same application
ELF and read back `42`. The verifier matched both execution receipts to
application SHA-256
`dd804180cad6d7b57b9ab9ac15cfbd4a64234d22e20b4e7605cc8da6d45e4063`.

The first boot reached `v test` but the dispatcher could not locate the V
installation because the retained SDK omitted its `GNUmakefile`. The replay
supplied the file from V revision `0a4108c8ff538f4a998e9db9b935c1b3e45a6196`
and routed the fixture's output to COM1. The revised stager also completed a
static x86-64 V SDK build from that same revision and exported the exact
committed `GNUmakefile`.

| Verified boot input | SHA-256 |
| --- | --- |
| Kernel | `6f5d454b29439c371ed0109776ebe8ddbfb9779eeffe9ca298d0fe8dff1e413e` |
| Native V | `5cd454970b077d95d7eca37d03c92e3ae87527b1d0e1041e08fec30a791ce0fb` |
| V source `GNUmakefile` | `faeaf722ca8a3370f7c0554765723796276ccf0c81ab633f8455ab565f96cee9` |

The final AArch64 replay reproduced its previous application hash. All five
host qualifier and V source-staging test files passed. The controller used
`2074bf9965eb760c94621dabb77f28c01a594f63` with the recorded source patch.

The evidence bundle is retained in
`/Users/alex/.local/state/vinix/vmodule-x86.y01VZ5`. Its
`qualification.tar.zst` SHA-256 is
`53a726db24e6d22a5988c818bc3ab40138f0c110d496bdfdcd8b5cbcbd2de5e1`.
Restoring the archive and reconstructing the failed-control ISO verified
all 39 original artifacts against `SHA256SUMS`.
