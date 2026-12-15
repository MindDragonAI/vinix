# Native Lua and luac

The `lua` qualification profile runs a Lua project with a local module,
uses `luac` to compile both the entry point and the module, and executes
the compiled project. The source run resolves only the source module.
The bytecode run resolves only the compiled module. Both runs write
the exact result `42` to separate files.

The ordinary-account reference runner verifies the Lua and luac executable
hashes, each invocation, and matching source files, bytecode and readbacks
from two fresh workspaces. Relative compiler inputs preserve the source
locations in the bytecode without embedding the workspace path.

## Reproduce

Supply a local directory containing an architecture-matched, signed Alpine
v3.24 main `APKINDEX.tar.gz` and its `lua5.4`, `lua5.4-libs`, `musl`,
`readline` and `libncursesw` APKs. The stager verifies the index and package
signatures and payload digests. The staged SDK contains both commands, the
musl runtime and the three libraries required to run the project offline.
[Alpine Lua package](https://pkgs.alpinelinux.org/package/v3.24/main/aarch64/lua5.4)

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-lua.v "$arch" PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=lua \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

`STAGE`, `NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` must be fresh. The
[development guest instructions](README.md) describe the cross compiler,
sysroot and firmware inputs. `STAGE/reference-sdk.json` records the signed
inputs and the prepared SDK SHA-256.

## 8 December 2026 qualification

Lua and luac 5.4.8 passed on AArch64 HVF and x86-64 TCG under QEMU 11.1.3.
Both guests booted the audited Vinix kernels from `a8e24eebc` with `-nic none`.
Each controller validated 19 receipts covering both UID/GID 1000 workspaces.
The compiled entry point and compiled module were byte-identical across all
four workspaces. The source and bytecode readbacks contained `42` each time.

| Artifact | SHA-256 on both architectures |
| --- | --- |
| `bytecode/project.luac` | `6f8155622c72917cb3a1ae5f361fa0f636695174b48b311aa79ff054d43ec422` |
| `bytecode/answer.luac` | `04481a525b77065f9ee3a21ac136a69ef158b8953fe622546b980404954224a5` |
| Source and bytecode readbacks | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |

All seven focused V test files passed. Staging under umask `077` reproduced
both SDK manifests. The stager rejected the modified `lua5.4` APK before
installing its SDK. Stopped ISO readback matched the kernel, guest init,
qualifier, Lua tools and runtime libraries on each architecture.

The archive at `~/.local/state/vinix/section17-lua.Rqgpg1` records the exact
source patch against `f71f49435`, signed package inputs, tool pins, receipts,
serial output and boot media. The restored media matched `boot-media.sha256`.
The 43-entry `SHA256SUMS` digest is
`f403887cb7451ac012e185b27961c7255073763230cf06d3ce68c80f64f662c1`.
