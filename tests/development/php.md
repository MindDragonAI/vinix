# Native PHP and Composer

The `php` profile lints a PHP project, uses Composer to lock and copy a versioned
local path dependency, and executes the project through its generated PSR-4
autoloader. The project calls the dependency, round-trips the result through
zlib and writes the exact two-byte string `42`. The qualifier deletes the
generated `vendor` directory, reinstalls from the lock and reruns the project.
It compares the lockfile and autoloader before and after reinstalling, and
checks that the installed dependency is a copy of the local source.

The project disables Packagist. The qualifier invokes the pinned PHP CLI and
Composer PHAR with plugins, scripts and PCRE JIT disabled, with
`COMPOSER_DISABLE_NETWORK=1` and fresh private home and temporary directories.
The reference guest boots with networking disabled. Composer uses the pinned
BusyBox shell for its executable lookup. The controller verifies the tool pins,
exact command arguments, the Composer network setting and both readbacks in two
UID/GID 1000 workspaces. [Composer path repositories](https://getcomposer.org/doc/05-repositories.md#path) · [Composer environment variables](https://getcomposer.org/doc/03-cli.md#composer-disable-network)

## Reproduce

Supply the architecture-matched signed Alpine v3.24 main and community
`APKINDEX.tar.gz` files and all APKs selected by the signed resolver. The
stager checks the index and package signatures and verifies each
payload against the identity from its signed index. It stages PHP 8.5, the six
matching modules, their runtime libraries, the Composer 2 PHAR and BusyBox `sh`.
[Alpine PHP](https://pkgs.alpinelinux.org/package/v3.24/community/aarch64/php85) · [Alpine Composer](https://pkgs.alpinelinux.org/package/v3.24/community/x86_64/composer)

```sh
arch=aarch64 # Use x86_64 for x86-64.
build-support/alpine-resolve --with-apk-identities \
  --signed-index main MAIN_APKINDEX "$key" "$key_sha256" \
  --signed-index community COMMUNITY_APKINDEX "$key" "$key_sha256" \
  composer busybox php85 php85-common php85-curl php85-iconv php85-mbstring php85-openssl php85-phar php85-zip

v -cc cc -path '@vlib|@vmodules|.|tools|tools/development|build-support' \
  run tools/development/stage-php.v "$arch" MAIN_APKINDEX COMMUNITY_APKINDEX APK_DIR STAGE
v -gc none -cc cc run tools/development/stage.v "$arch" NEW_DEVELOPMENT_TOOLS

VFLAGS=-enable-globals \
VINIX_DEVELOPMENT_REFERENCE_SDK=STAGE/sdk \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=php \
tests/development/run-guest "$arch" KERNEL_DIR NEW_DEVELOPMENT_TOOLS NEW_RUN_STATE
```

Set `key` and `key_sha256` to the architecture's key path and SHA-256 from
`stage-php.v`. Place the selected APKs in `APK_DIR`. Use fresh `STAGE`,
`NEW_DEVELOPMENT_TOOLS` and `NEW_RUN_STATE` directories.
Set `VINIX_AARCH64_SYSROOT` to the native musl headers and library prefix if
the repository's default `build-aarch64-userland/sysroot` is unavailable.
`STAGE/reference-sdk.json` records the signed inputs and the prepared SDK tree
SHA-256. The [development guest instructions](README.md) describe the cross
compiler and firmware inputs.

## 8 December 2026 qualification

The reference SDKs contain PHP 8.5.13, Composer 2.10.3 and BusyBox 1.37.0 from
36 verified Alpine packages per architecture. Staging under umask `077`
reproduced both SDK receipts byte for byte. The stager rejected an altered
Composer archive and a community index signed for the other architecture.
All four reference and qualifier V test files passed.

Both native profiles booted audited Vinix kernels from `a8e24eebc` under QEMU
11.1.3. AArch64 used HVF and x86-64 used TCG. Preliminary boots established
that the packaged musl loader needs execute permission, Composer needs a shell
for executable lookup, and PHP's default PCRE JIT cannot allocate executable
memory under the reference guest's W^X policy. The staged loader, shell and
explicit interpreter settings keep the full workflow inside that policy.

Each controller verified 19 receipts with networking disabled, including two
fresh UID/GID 1000 workspaces. All 11 project artifacts matched across all four
workspaces. Independent stopped-ISO readback matched each kernel, fixture init,
qualifier, all three tool pins, the complete reference SDK and `/lib` runtime.

| Artifact | SHA-256 |
| --- | --- |
| Before- and after-install lockfiles | `5f7b24e9c8cb18e7d00011780e3a49f5bf27ace3b6e2682203c72b69944f96ec` |
| `vendor/autoload.php` | `eb897c496afa98e9fc8cab5f2cc79c29dd326c280628a59fa7185b490df60fa8` |
| Local and installed `Total.php` | `2aac3ada6a427a7e22540cc8a163d9c17a04946b30c320e8b4754b13b1c78af6` |
| `update.data` and `project.data` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |

The audit at `~/.local/state/vinix/section17-php-composer.vOAl3L` records the
workflow patch against `3c81ee354`, signed inputs, native receipts, boot media
and readbacks. The 111-entry `SHA256SUMS` digest is
`6141a6054f1a6ba600d23ea6c0a1f7a1a67cf0e2135f91e482e866135be958e4`.
