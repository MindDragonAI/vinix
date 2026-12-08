# Native Ruby and Rake

The `ruby` profile checks the syntax of a local-module project, runs its Rake
file task, repeats the same task to check incremental reuse, and executes the
project directly. The file task reads a local input and round-trips its result
through Ruby's packaged native zlib extension. Both paths write `42`. A separate
artifact records that Rake ran the file action exactly once.

The reference SDK uses the packaged Rake gem entry point with its Rake modules.
The qualifier invokes that entry point with the pinned Ruby executable, explicit
standard-library and Rake paths, and automatic RubyGems activation disabled. The
controller verifies both tool pins, the arguments to all four commands and the
artifact hashes from two fresh UID/GID 1000 workspaces.

## Reproduce

Supply the architecture-matched Alpine v3.24 main `APKINDEX.tar.gz` and its
signed `ruby`, `ruby-libs`, `ruby-rake`, `musl`, `gmp`, `libucontext`, `libgcc`,
`libcrypto3`, `libssl3`, `yaml`, `libffi` and `zlib` APKs. The stager verifies the
index and package signatures and checks every selected payload identity against
the signed index. It stages Ruby 3.4, its architecture-specific standard
library and Rake in one SDK. [Alpine Ruby](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/ruby) · [Alpine Rake](https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/ruby-rake)

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-ruby.v "$arch" PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=ruby \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Use fresh `STAGE`, `NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` directories.
`STAGE/reference-sdk.json` records the signed inputs and the prepared SDK tree
SHA-256. The [development guest instructions](README.md) describe the cross
compiler, sysroot and firmware inputs.

## 8 December 2026 qualification

Ruby 3.4.13 and Rake 13.2.1 passed on AArch64 HVF and x86-64 TCG under QEMU
11.1.3. Both guests booted the audited Vinix kernels from `a8e24eebc` with
networking disabled. Each controller verified 19 receipts, including two fresh
UID/GID 1000 workspaces. All seven project artifacts matched across all four
workspaces.

| Artifact | SHA-256 |
| --- | --- |
| `build.data` and `project.data` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |
| `task-runs.data` | `56f6e6304d02d413bb7d5d463ac5cdc58551266dc7269b467fc385815f39b913` |

The host-only workload and all four focused V test files passed. Repeating the
staging under umask `077` reproduced both SDK receipts byte for byte. The
stager rejected an altered Rake payload and an index signed for the other
architecture. Independent stopped-ISO readback matched each kernel, init,
qualifier, complete SDK and installed runtime.

The audit at `~/.local/state/vinix/section17-ruby-rake.dg0Odt` records the
workflow patch against `293c64e1c`, the signed inputs, native receipts,
boot-media hashes and readbacks. Its 58-entry `SHA256SUMS` digest is
`28acbcfbf7fe080b1b7a9cef420dd685e206293770c7a376e549fe3f386c5f72`.
