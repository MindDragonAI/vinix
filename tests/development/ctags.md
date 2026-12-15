# Native Universal Ctags and readtags

The `ctags` profile indexes a two-file C project with Universal Ctags. The
JSON Lines index must contain exactly two function definitions with the
expected language, kind, relative path and line. The traditional tags file
uses numeric addresses. The qualifier verifies its exact bytes and tells
`readtags` to use the sorted index for an exact-name lookup of `add_values`
in `src/arithmetic.c` on line 3.
The declaration in `src/main.c` is excluded by the function-kind filter.
[Universal Ctags JSON output](https://docs.ctags.io/en/stable/man/ctags-json-output.5.html) · [readtags manual](https://docs.ctags.io/en/stable/man/readtags.1.html)

The controller verifies both pinned executables, the exact commands, the
complete SDK and runtime, and all five project artifacts in two fresh
UID/GID 1000 workspaces with networking disabled.

## Reproduce

Supply the architecture-matched signed Alpine v3.24 main and community
indexes and the Ctags package closure selected by the signed resolver.
The stager checks the indexes and archive signatures, matches each archive
to its signed index identity, and copies the tools and runtime into a fresh
SDK. [Alpine Ctags package](https://pkgs.alpinelinux.org/package/v3.24/community/aarch64/ctags)

```sh
arch=aarch64 # Use x86_64 for x86-64.
build-support/alpine-resolve --with-apk-identities \
  --signed-index main MAIN_APKINDEX "$key" "$key_sha256" \
  --signed-index community COMMUNITY_APKINDEX "$key" "$key_sha256" ctags

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-ctags.v "$arch" MAIN_APKINDEX COMMUNITY_APKINDEX PACKAGE_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=ctags \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Set `key` and `key_sha256` to the architecture's key path and hash from
`stage-ctags.v`. Place the selected APKs in `PACKAGE_DIR` and use fresh
output directories. `STAGE/reference-sdk.json` records the index, key, APKs
and SDK tree hash. The [guest instructions](README.md) describe the cross
compiler, AArch64 sysroot and firmware inputs.

## 8 December 2026 qualification

Signed Alpine Universal Ctags and readtags 6.2.1-r0 passed on AArch64 and
x86-64 Vinix. The kernels from `a8e24eebc8e5087d9a90d90874733ebf3d2742cc`
booted under QEMU 11.1.3 with AArch64 HVF and x86-64 TCG. Each controller
verified 19 receipts. All five project artifacts matched byte for byte across
all four offline workspaces.

| Output | SHA-256 |
| --- | --- |
| `symbols.jsonl` | `591e24f6bc8d6aede6ead779456fd7c5ea78d89dd969e3a5b8ffd01ea1671a3b` |
| `tags` | `b881c053c95b3d2b7f21562ff8c176615b626b16ccda7ed5e4c0344e1291dfee` |
| `lookup.txt` | `c60d5e52210e202b29ccefdb4070c46e27a2e1a84c9bc5cd50d9d25e4c9e87c9` |

The preliminary native runs found a cross-workspace difference in the
traditional tags file. The final profile omits pseudo-tags and verifies the
exact two sorted lines. Staging under umask `077` reproduced both SDK
receipts byte for byte. The stager refused an altered Ctags APK and an
index signed for the other architecture. All four focused V test files passed.

Independent stopped-ISO readback matched the kernels, fixture init,
qualifier, both executable pins and the complete SDK and runtime trees.
The audit at `~/.local/state/vinix/section17-ctags.JjWJrL` retains the
workflow patch against `78a874f18`, signed inputs, receipts, boot media and
readback evidence. Its 58-entry `SHA256SUMS` verified with SHA-256
`e346cc895252bc4eb3ef5e0be44ef2b10f37ed545ef7c3acb1cd8345a7fc7d2d`.
