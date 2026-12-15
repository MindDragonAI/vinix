# Native Perl and prove

The `perl` profile checks a project with `perl -c`, runs two test files with
the packaged `prove` TAP harness, then executes the project. The tests use a
local module, the core JSON parser and the native `Digest::SHA` extension.
The project and arithmetic test write `42`. The serialization test writes
`[42]`. The qualifier verifies all six test results, and the host controller
independently verifies the readback hashes, complete command arguments and
pinned interpreter and harness inputs.

The qualifier invokes `prove` through the pinned Perl interpreter. It supplies
the SDK core paths to both `prove` and its test processes, and disables user
configuration with `--norc`.

## Reproduce

Supply a local directory containing the architecture-matched, signed Alpine
v3.24 main `APKINDEX.tar.gz` and the corresponding `perl`, `perl-utils`,
`musl`, `libbz2` and `zlib` APKs. The stager checks the index and package
signatures, verifies the selected payload identities and stages both core
module trees and the required shared libraries.
[Alpine Perl package](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/perl), [Alpine Perl utilities](https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/perl-utils)

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-perl.v "$arch" PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=perl \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Use fresh `STAGE`, `NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` directories.
`STAGE/reference-sdk.json` records the signed inputs and the staged tree hash.
The [development guest instructions](README.md) describe the cross compiler,
sysroot and firmware inputs.

## 8 December 2026 qualification

Perl 5.42.3 and `prove` with TAP::Harness 3.50 passed on AArch64 HVF and
x86-64 TCG under QEMU 11.1.3. Both guests booted the audited `a8e24eebc`
Vinix kernels with networking disabled. Each controller validated 19
receipts, including two fresh UID/GID 1000 workspaces. The project and
test files and all three readbacks matched across all four workspaces.

| Artifact | SHA-256 on both architectures |
| --- | --- |
| `project.data` and `test-total.data` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |
| `test-serialization.data` | `b86b1ea11b28136fe5224b9d1e3017b7efb68d4fae0b90c4940e0c0f89b3907a` |

All four focused V test files passed. Staging under umask `077` reproduced
the SDK tree hashes, and an altered Perl APK was rejected on its payload
digest. Independent stopped-ISO readback matched the kernel, init,
qualifier, complete Perl SDK and installed runtime on both architectures.

The audit at `~/.local/state/vinix/section17-perl.cRC4Wl` records the source
patch against `d4ab3a7b5`, signed packages, native receipts, boot-media
hashes and ISO readback. Its 48-entry `SHA256SUMS` digest is
`32f410d15796644d8d4337356fa5d5a5f63eb901711af4d49e9e3811e65414b3`.
