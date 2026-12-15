# Native GNU Fortran

The `fortran` profile compiles a Fortran 2018 module containing an integer
dot product to an object and a `.mod` file. A separate program imports the
module, links against its object, computes the result and round-trips the
exact two bytes `42` through unformatted stream I/O. The qualifier checks
the executable's `libgfortran.so.5` dependency with the packaged `readelf`.
[GNU Fortran language options](https://gcc.gnu.org/onlinedocs/gfortran/Fortran-Dialect-Options.html)

The controller verifies the pinned SDK and runtime, the compiler, binutils,
the exact build and run commands, the resulting module and executable, and
the numerical readback in two fresh UID/GID 1000 workspaces. The guest boots
with networking disabled.

## Reproduce

Supply the architecture-matched signed Alpine v3.24 main `APKINDEX.tar.gz`
and all packages selected by the signed resolver. The stager verifies the
index and archive signatures and matches each archive to its signed index
identity. It assembles the Fortran driver and front end, binutils, runtime
libraries, and the GCC and musl startup inputs. The compiler arguments point
to those staged inputs explicitly.
[Alpine GNU Fortran package](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/gfortran)

```sh
arch=aarch64 # Use x86_64 for x86-64.
build-support/alpine-resolve --with-apk-identities \
  --signed-index main PACKAGE_DIR/APKINDEX.tar.gz "$key" "$key_sha256" \
  gfortran binutils musl-dev

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-fortran.v "$arch" PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=fortran \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Set `key` and `key_sha256` to the architecture's key path and SHA-256 from
`stage-fortran.v`. Place the selected APKs beside the index. Use fresh output
directories. `STAGE/reference-sdk.json` records the index, key, APKs and staged
tree hash. The [development guest instructions](README.md) describe the cross
compiler, ARM64 sysroot and firmware inputs.
For an ARM64 host-toolchain sysroot assembled from musl and GCC, place
`crtbeginT.o`, `crtend.o`, `libgcc.a` and `libgcc_eh.a` in its `lib` directory.

## 8 December 2026 qualification

GNU Fortran 15.2.0-r5, GNU Binutils 2.45.1-r1 and musl 1.2.6-r3 passed natively.
The audited Vinix kernels from `a8e24eebc8e5087d9a90d90874733ebf3d2742cc` booted
under QEMU 11.1.3 with AArch64 HVF and x86-64 TCG. Each controller verified
19 receipts, including two fresh UID/GID 1000 workspaces with networking
disabled. Six project artifacts matched between the workspaces on each
architecture. The sources, compiled module interface and exact numerical
readback also matched across architectures.

| Guest | Module object SHA-256 | Program SHA-256 |
| --- | --- | --- |
| AArch64 | `0688ebdf2cdcbee9059598a13c754bba0d8a3639c991f56ba6b4c31e3e386085` | `cdabf51c33ee069a2fb745b407c8e1f9c8f2f752606b70a67c116fdb81e45209` |
| x86-64 | `fef9e340a703ae15fd2b7c5cc2430250aefbdcb73e67629f5f1ccd5bac4d28ce` | `ac4b0c7834cd95764f83351aaac02597c3bd5b4bfe76aa7188f990e369a47f77` |

Preliminary guests compiled the module and exposed a missing
`libssp_nonshared.a` at link time. The final SDK includes that archive from
the signed musl-dev package. Staging under umask `077` reproduced both final
SDK receipts byte for byte. The stager rejected an altered Fortran APK and
an index signed for the other architecture. All four focused V test files passed.

Independent stopped-ISO readback matched the kernels, fixture init,
qualifier, all four tool pins, and the complete SDK and runtime trees.
The audit at `~/.local/state/vinix/section17-fortran.efmLkZ` retains the
workflow patch against `5ef43b45d`, signed inputs, receipts, boot media
and readback evidence. Its 86-entry `SHA256SUMS` verified with SHA-256
`251c707517f838a00dc0b25ce1a0789d0db457d0ec5f564d2d0934a05be040f7`.
