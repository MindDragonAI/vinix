# Native GNU Autoconf and GNU m4

The `autoconf` profile uses a local `configure.ac` to generate an executable
`configure` with the packaged GNU Autoconf, autom4te and GNU m4. Running
`./configure` probes the native C compiler and `stdint.h` and generates
`config.h` and a Makefile. GNU Make compiles a program that requires the
header probe to have succeeded. A second `make -q` checks the target is
up to date. The qualifier runs the exact binary and verifies its `42` output.

Autoconf and autom4te run through the pinned Perl interpreter with explicit
paths to the Perl core modules, Autoconf macros and GNU m4. The packaged
scripts and macro files retain their original contents. The guest controller
verifies the executed commands, generated files, compiler and tool pins, and
the executable and its readback in two fresh UID/GID 1000 workspaces.

## Reproduce

Prepare the matching SDKs from the [GNU Make and pkgconf stage](make-pkgconfig.md#reproduce)
and [Perl stage](perl.md#reproduce). Supply the architecture-matched Alpine
v3.24 main `APKINDEX.tar.gz` and the corresponding `autoconf` and `m4` APKs.
The stager verifies the index and archive signatures and payload identities.
It imports the Perl runtime and core modules into a copy of the Make and
compiler SDK and gives `configure` the required BusyBox applets. The staged
SDK uses one musl loader from the Perl SDK.
[Alpine GNU Autoconf](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/autoconf), [Alpine GNU m4](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/m4)

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-autoconf.v "$arch" MAKE_SDK PERL_SDK PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=autoconf \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Use fresh `STAGE`, `NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` directories.
`STAGE/reference-sdk.json` records the prerequisite SDK pins, signed inputs,
and prepared tree SHA-256. The [development guest instructions](README.md)
describe the cross compiler, sysroot and firmware inputs.

## 8 December 2026 qualification

GNU Autoconf 2.73, GNU m4 1.4.20, Perl 5.42.3 and GNU Make 4.4.1 passed
on AArch64 HVF and x86-64 TCG under QEMU 11.1.3. Both guests used the audited
Vinix kernels from `a8e24eebc8e5087d9a90d90874733ebf3d2742cc` and booted
with `-nic none`. Each controller verified 19 receipts, including two
fresh UID/GID 1000 workspaces.

`configure`, `config.h` and the Makefile matched across all four workspaces.
The program matched within each architecture, and every `42` readback had
SHA-256 `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049`.

| Guest | Kernel SHA-256 | Project SHA-256 |
| --- | --- | --- |
| AArch64, HVF | `7155637e97471125f90d3608895bdc540366eccb35a931fe00c5e60d5bc815be` | `db2a362074488ebb6aab760da43921939c72988fe2b88a8504d72d10b9019061` |
| x86-64, TCG | `e93557dba724ba688ccc1e0478c1cbfd70823e7e7a7ec457d70d65f17f1d024e` | `e31eb99fa0c8e516fd1aa1448b31d23463bf9c001e68ab6076ab6a27f7b4b7b3` |

Staging each SDK again under umask `077` reproduced its manifest byte for
byte. The stager rejected an altered GNU m4 APK on the payload digest.
Independent stopped-ISO readback matched each kernel, init, qualifier,
complete SDK and installed runtime.

The audit at `~/.local/state/vinix/section17-autoconf.VS7Ugj` records the
source patch against `7ae2dc479`, signed inputs, native receipts, boot-media
hashes and ISO readbacks. Its 52-entry `SHA256SUMS` digest is
`56acd059901f8eae65b5566fa2af157ae067b26f817ded1d572bfa09c4bac317`.
