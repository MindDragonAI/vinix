# Native GNU Make with pkg-config

The `make-pkgconfig` profile uses GNU Make and pkgconf to compile a
two-object C project against the headers, library and unmodified
`zlib.pc` from signed Alpine packages. The project compresses and
decompresses a payload and checks that the loaded zlib version matches
the headers. A second Make invocation verifies the target is up to date.
`readelf` checks the executable declares `libz.so.1` as a runtime dependency.

The development guest runs the profile in two fresh UID/GID 1000
workspaces without a network adapter. The controller checks the exact
pkgconf, Make, ELF inspection and execution commands, the two matching
object files and executables, and the `42` readback from each workspace.

## Reproduce

Use the prepared AArch64 or x86-64 compiler prefix from the
[native CMake and Ninja setup](cmake.md#reproduce). Supply a local
directory containing Alpine v3.24 main's signed `APKINDEX.tar.gz` and
its matching `make`, `pkgconf`, `zlib` and `zlib-dev` APKs. The
stage verifies the index, APK signatures and payload hashes before
importing the workload files. It keeps the compiler prefix's libc and
provides the zlib files at their relocated library and include paths.
[Alpine GNU Make package](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/make)

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-make-pkgconfig.v "$arch" COMPILER_SDK PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=make-pkgconfig \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

`STAGE`, `NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` must be fresh. The
[development guest instructions](README.md) describe the cross compiler,
sysroot and boot requirements. `STAGE/reference-sdk.json` records the
compiler, signature key, index, archives and prepared SDK SHA-256.

## 8 December 2026 qualification

GNU Make 4.4.1, pkgconf 2.5.1 and zlib 1.4 passed on both architectures
under QEMU 11.1.3. The guests booted Vinix revision
`a8e24eebc8e5087d9a90d90874733ebf3d2742cc` with `-nic none`. Each
controller verified 19 receipts across two fresh UID/GID 1000 workspaces.
The two objects and the executable matched across workspaces on each
architecture. Every `42` readback had SHA-256
`73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049`.

| Guest | Kernel SHA-256 | Project SHA-256 |
| --- | --- | --- |
| AArch64, HVF | `7155637e97471125f90d3608895bdc540366eccb35a931fe00c5e60d5bc815be` | `132025eb4d22172ed0ba47215605d946082a0a6674fb097f22991da1ef7fc362` |
| x86-64, TCG | `e93557dba724ba688ccc1e0478c1cbfd70823e7e7a7ec457d70d65f17f1d024e` | `5767476bd9ee021c359a2d2148d3b81a49e5eff9511620b539afe361128b7c01` |

The four host test files passed. Staging each SDK again under umask
`077` reproduced its manifest byte for byte. The stager rejected a
`zlib-dev` APK with a modified payload before installing the SDK.

The evidence is retained under
`/Users/alex/.local/state/vinix/section17-make-pkgconfig.e4TNUJ`.
The bundle includes the exact boot media, firmware, verified package
inputs, receipts, serial logs, and staging controls. The restored boot
media matched all entries in `boot-media.sha256`. The SHA-256 of the
verified `SHA256SUMS` manifest is
`a1bf711760626e6948ad27a81b4a3c20629bc510044c3a9992f6e202863857cc`.
