# Installed development qualification

Run the qualification from the Vinix checkout. Supply a partition installer
ISO and the matching root archive from the
[native kernel qualification](native-kernel.md), each with its full SHA-256.
The source revision is the full Vinix commit ID from which to build
`util-vinix/lscpu`. For x86-64, add `--arch amd64` before the ISO path.
The default is `arm64`.

```sh
build-support/source-tools/run install-qmp /path/to/vinix-qmp
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  /path/to/base.iso BASE_ISO_SHA256 /path/to/initramfs.tar.gz SDK_SHA256 \
  VINIX_SOURCE_REVISION /path/to/vinix-qmp /path/to/new-state-dir
```

For the retained x86-64 SDK, verify the checksum of `run9-inputs.tar.zst`
against its manifest and extract `run9/initramfs.tar` into private scratch
storage.

```sh
zstd --long=29 -dc /path/to/run9-inputs.tar.zst | \
  bsdtar -xOf - run9/initramfs.tar > /path/to/x86-sdk-root.tar
```

The controller needs QEMU, `sgdisk`, `bsdtar`, `xorriso`, `dd`,
`debugfs` and a musl cross compiler for the target. Use `VINIX_DEBUGFS`,
`CC_AARCH64` or `CC_AMD64` for tools in nonstandard locations. The state
directory must be new, and its filesystem must support sparse files. The
virtual target disk is 6 GiB. AArch64 macOS uses HVF.

The controller stages the pinned Alpine GCC SDK, native V and
`vinix-build` in a fixture ISO. It uses the
[partition installer](../iso-partition-install/README.md) to reject an
occupied target, install a VJFS root on the cleared partition, and compare both
GPT copies and the unrelated partition. The installer boot creates the
developer home on the installed disk and shuts down.

The first boot with the ISO detached starts a new QEMU process with only
the installed disk and networking disabled. The guest checks for the VJFS
root, which the mount table reports as `ext2`. It checks the ownership and
device of its installed tools, sets real and effective UID and GID to 1000,
and runs the pinned `vinix-build` plan under that account. The plan
executes the four portable tests of the ARM64 `lscpu` parser, builds
`lscpu`, and runs it to check the guest architecture and two online CPUs.
The AArch64 utility reads Vinix `/proc/cpuinfo`. On x86-64, it reads CPUID
data and the online CPU count exposed through the V runtime. V's
`no_backtrace` define supplies compatibility with the musl SDK.

The second boot starts another QEMU process with the same disk and verifies
the persisted receipt, executable and logs against the checksums from the
build boot. It runs the same executable as UID/GID 1000 and compares its
output with the saved output. The controller extracts the evidence directly
from a scratch copy of the VJFS partition. It presents the copied primary
superblock with the ext2 signature and uses read-only `debugfs` to validate
the build plan, receipt, output hashes and target ELF header. The state
directory holds the input manifest, QEMU arguments, serial transcripts and
extracted artifacts.

## Optional package build

Add `--package /path/to/native/vinix-package CLI_SHA256` before the ISO path
and after any `--arch` flag. The controller verifies the package CLI pin
and target ELF architecture, then stages it with the SDK. The build plan
pins the installed CLI and BusyBox alongside V and GCC and includes the
package recipe as a separate input.

After compiling `lscpu`, UID/GID 1000 copies the exact executable into a
private payload directory and runs `vinix-package pack`. The command writes
a native package manifest and its content-addressed payload object. BusyBox
archives the manifest and objects directory from the local repository.
The build receipt records the payload copy, manifest and archive hashes.

On both disk-only boots, the developer verifies the archive inventory and
checks that the archived payload, repository object and staged payload all
match the built ELF. The second boot also checks the hashes first recorded
on the installed disk. The host extracts these files from the VJFS copy,
validates the manifest with the package model and checks the two archive
members independently with `bsdtar`. The extracted files are under
`evidence/package`.

## Optional native kernel build

Use the retained `kernel-plan.json` and complete SDK archive from the native
[AArch64](native-kernel.md#reproducible-builds-with-the-staged-compiler) or
[x86-64](native-kernel.md#reproducible-x86-64-builds) build. The archive must
include the pinned `/source` tree. Supply its Vinix source revision and both
input hashes. The controller uses `mcopy` and the target's cross readelf
(`aarch64-linux-musl-readelf` or `x86_64-linux-musl-readelf`). Use
`READELF_AARCH64` or `READELF_AMD64` for a different tool path.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  --kernel /path/to/kernel-plan.json PLAN_SHA256 \
  /path/to/base.iso BASE_ISO_SHA256 /path/to/initramfs.tar.gz SDK_SHA256 \
  VINIX_SOURCE_REVISION /path/to/vinix-qmp /path/to/new-state-dir
```

For x86-64, use the matching partition installer ISO, add `--arch amd64`
before `--kernel`, and use the plan and `initramfs.tar` from the qualified
`run11` replay. The x86-64 plan allows two hours for each build step under
QEMU TCG.

The first disk-only boot uses 8 GiB of RAM on ARM64 and 12 GiB on x86-64.
It builds the kernel as UID/GID 1000 on the installed VJFS volume. A second
disk-only boot verifies the installed build receipt, kernel and log. On
x86-64 it also verifies the native sampler ELF, generated C and sampler logs.
The host extracts the evidence from the installed partition, verifies the receipt and checks
that the kernel ELF contains symbols and DWARF sections.

The controller copies the complete disk image into `candidate.img`, places
the extracted ELF at `/boot/vinix` on the copy's EFI System Partition,
and verifies the bytes read back through FAT. A third disk-only boot uses
that copy and verifies the installed build files again. The candidate boot
transcript is under `candidate-boot` and the hashes for the ESP readback
and extracted kernel are in `evidence/candidate.sha256`.

## Optional native desktop build

Pass `--desktop` and a pinned SDK root archive with the desktop development
files. The root needs the native V compiler, Alpine TinyCC and its headers
and libraries, musl development files, the desktop runtime and assets,
`/usr/bin/vinix-build` and `/usr/bin/vinix-desktop-build`. Run the desktop
image builder for the target architecture with `--with-v` to stage the
desktop source and modules. On x86-64 pass `--arch amd64` before `--desktop`
or `--desktop-seat` and use the x86-64 partition installer and SDK. Use a
matching native `vinix-build` from the kernel SDK when the root does not
include one. Write the full desktop source commit to
`usr/share/vinix/desktop-dev/SOURCE_REVISION` when sealing the archive. The
fixture checks this against the supplied Git commit and hashes the complete
source tree.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  --desktop /path/to/partition-install.iso ISO_SHA256 \
  /path/to/desktop-sdk.tar.gz SDK_SHA256 VINIX_SOURCE_REVISION \
  /path/to/vinix-qmp /path/to/new-state-dir
```

The first disk-only boot uses 8 GiB RAM and runs the shipped helper with
`--no-reload` as UID/GID 1000. It records the output in the pinned build
receipt. A second disk-only boot verifies the persisted ELF and receipt as
UID/GID 1000. The host reads the ELF, receipt and compile log independently
from VJFS and verifies their checksums.

On an installed desktop image with the development layer, run
`vinix-desktop-build --no-reload` from an ordinary account to build a
compositor in that account's home directory. It uses the native compiler,
the system-owned source tree and a cache under that account's home.

Use `--desktop-seat` to also qualify the rebuilt compositor's first frame.
This mode needs `/usr/sbin/vinix-session` and an SDK that leaves the fixture
account name `developer` and ID 1000 available. It creates the account with
a locked password and uses `vinix-session run --seat` to start the exact
persisted ELF. The guest verifies that the kernel assigned the display seat
to the developer's login session. It waits for the compositor's first-frame
marker and monitors the same process for ten more seconds. The host then
captures the frame through QMP in `vm/desktop.ppm`.

Use the partition runner to replay a stopped desktop-seat fixture from
its disposable disk. It checks the persisted build and captures the frame
in the new state directory.

```sh
v -cc cc run tests/iso-partition-install/main.v \
  --verify-development-disk ARCH DISK QMP_CLIENT NEW_STATE --desktop-seat
```

## Optional native userland build

Pass `--userland` to build the shipped `chsh`, `fetch`, `mount`, `lscpu`,
`init` and `vinix-package` from a full Vinix source revision. Use the same
partition installer and pinned native GCC and V SDK as the basic installed
gate. The controller exports the committed source closure for all six
programs and pins it alongside V, GCC, BusyBox, the compiler and runtime
trees, and the package recipe.

```sh
VINIX_PARTITION_DEVELOPMENT_TIMEOUT=3600 \
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  --userland /path/to/partition-install.iso ISO_SHA256 \
  /path/to/sdk.tar.gz SDK_SHA256 VINIX_SOURCE_REVISION \
  /path/to/vinix-qmp /path/to/new-state-dir
```

For x86-64, pass `--arch amd64` before `--userland` and use the x86-64
partition installer and SDK. The x86-64 plan allows up to 2,400 seconds
per step for GCC under QEMU TCG. The environment setting above gives each
disk-only boot 3,600 seconds.

On the first disk-only boot, UID/GID 1000 builds all six programs,
checks their read-only entry points and uses the rebuilt package CLI to
pack the rebuilt `lscpu`. On both disk-only boots the developer executes
the exact ELF files, compares the output with the build logs, and verifies
the package payload and archive. The host extracts the ELFs, logs, receipt,
manifest and package payload from the stopped VJFS system. It checks that
all six programs target the selected architecture and the package contains
the rebuilt `lscpu`. The rebuilt `init` runs its `--version` entry point.

## Combined installed build

Use `--combined` to build the kernel, desktop, userland tools and package on
one installed system. Merge the native kernel plan's SDK archive and a
same-architecture desktop-seat SDK archive. The stager preserves the kernel
SDK's compiler and toolchain. It adds the desktop source, builder, TinyCC,
session launcher and missing account and applet files. The desktop's V
installation goes in `/opt/vlang-desktop`. The kernel and userland use
`/usr/lib/vlang`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools' run tools/development/stage-installed-sdk.v \
  KERNEL_SDK_ARCHIVE KERNEL_SDK_SHA256 DESKTOP_SDK_ARCHIVE DESKTOP_SDK_SHA256 NEW_STAGE
```

Use `NEW_STAGE/installed-sdk.tar.gz` and the SHA-256 printed by the stager.
The input and output pins are recorded in `NEW_STAGE/inputs.json`. The guest
verifies the compiler and tool pins when it runs each plan.
For an older desktop SDK, pass `--desktop-builder HELPER HELPER_SHA256`
after `NEW_STAGE` to stage a checked replacement for `vinix-desktop-build`.
This allows the x86-64 desktop compiler wrapper fix to be applied while
retaining the archived desktop sources and native compilers.

Supply full Git revisions for the kernel and desktop in the `--combined`
option and for userland after the SDK hash. The recorded revisions identify
each source tree and can differ when replaying separately pinned projects.
For the x86-64 fixture, pass `--arch amd64` before `--combined`.

```sh
v -cc cc -path '@vlib|@vmodules|.|tools' run \
  tests/native-guest-tools/development-installed-main.v \
  --combined KERNEL_PLAN PLAN_SHA256 KERNEL_REVISION DESKTOP_REVISION \
  BASE_ISO ISO_SHA256 SDK_ARCHIVE SDK_SHA256 USERLAND_REVISION QMP_CLIENT NEW_STATE
```

The first disk-only boot runs three plans as UID/GID 1000. The userland
plan builds the package CLI and uses it to package the rebuilt `lscpu`.
The combined build boot allows 3,900 seconds on ARM64 and 10,800 seconds on
x86-64 TCG. Override that outer deadline with
`VINIX_PARTITION_DEVELOPMENT_TIMEOUT` in seconds. The individual build plans
retain their own step deadlines.
The next cold boot verifies the receipts and artifacts together and gives
the rebuilt compositor the display seat. The controller reads the evidence
from VJFS, then places the exact kernel ELF in the EFI partition on a copy
of the disk. A third cold boot verifies the same builds and paints the
desktop while running that kernel. The independent readbacks are under
`evidence/kernel`, `evidence/userland` and `evidence/desktop`.
The build boot requires two online CPUs. On later combined boots, the guest
checks the `lscpu` count against the running kernel's affinity mask and
compares the rest of the output with the saved build log.

### AArch64 combined qualification on 7 December 2026

QEMU 11.1.3 with HVF installed the combined fixture on a disposable GPT
disk, after refusing the occupied partition. Three plans ran as UID/GID
1000 on the installed VJFS root. The six rebuilt userland programs ran
their probes, and the rebuilt `vinix-package` packed the rebuilt `lscpu`.
The second disk-only boot checked the build files and captured the
compositor's first frame. Independent VJFS readback verified all three
receipts and matched the package payload with the built executable.

| Build source | Git revision | Artifact | SHA-256 |
| --- | --- | --- | --- |
| Kernel | `4f1ebb0ac0eb29594258c68b3fcdfd0bebc1bd87` | `vinix` | `2d41b6879abdc317e536f6befdb7680f402825ea0ac3936a5c3bd973f57e7de4` |
| Desktop | `3072aee52ba493059a00d1b9b49d7788e0c16d02` | `vinix-desktop` | `2b87ed5ddfcf0ecbe8bc2afc4354ea3a06bc0fb4db0ccee0e4fab78b12bd0262` |
| Userland | `fd618d0c21d2e03e63525b4808e5cb5f9ae28a52` | `lscpu` package archive | `c908f554737fe7bd69abe975b81318bc5213c60c24f093bb17efb927203b3f47` |

The candidate kernel matched the prior native reproduction and was read
back byte for byte from the EFI partition. Its build plan left Limine MP
disabled, so the first candidate boot exposed one online CPU and failed the
original fixed-count comparison. The corrected verification binary was
installed offline on disposable copies of the stopped base and candidate
disks. Both replays verified the original persisted artifacts. The base
reported two online CPUs, the candidate reported one, and both painted
with the exact rebuilt desktop and passed the 1024×768 QMP frame check.
The verifier also cross-linked as a static x86-64 ELF.

The sealed SDK, fixture ISO, receipts, initial candidate failure, replay
commands and both final frames are retained under
`/Users/alex/.local/state/vinix/sec17-suite.xQG98Y`. All 124 entries in
`SHA256SUMS` verified. The manifest SHA-256 is
`7c7f400c5b1af2ccb31384314a89133ab1eb02f69cad54b3ed25aa687a0c5703`.
The raw disks are retained as a compressed base and verified deltas in
`compressed-disks`. Its `RESTORE.txt` gives the reconstruction steps for the
four disks and the two byte-identical ESP readbacks before checking the
original manifest.

### x86-64 combined qualification on 7 December 2026

QEMU 11.1.3 with TCG and networking disabled refused an occupied target and
installed a fresh VJFS root. On the first disk-only boot with 12 GiB of RAM,
UID/GID 1000 built the kernel and all three sampler steps, rebuilt six
userland programs and packaged the rebuilt `lscpu` with the rebuilt package
CLI. The installed development kernel plan used `-O1` for the monolithic C
build. The [separate native kernel reproduction](native-kernel.md#reproducible-x86-64-builds)
used `-O2`.

The initial desktop link reported a duplicate `__atomic_thread_fence`.
The TinyCC wrapper now removes the legacy x86-64 assembly argument when V
provides its private fence. On a stopped disk clone, a replay init verified
the existing kernel, userland probes and package as UID/GID 1000 before
rebuilding the desktop with the corrected helper and its updated plan pin.
The GPT copies, unrelated partition and original EFI boot file contents
matched the stopped original. The ordinary verifier was restored for both
cold boots.

| Build source | Git revision | Artifact | SHA-256 |
| --- | --- | --- | --- |
| Kernel | `4f1ebb0ac0eb29594258c68b3fcdfd0bebc1bd87` | `vinix` | `9589f7d0bccc1353e62ec68503723c738ecb7d1a82bf374f6c848fb5d6e35e7a` |
| Desktop | `1b3143227cc5f161e1e2bb286bb3aa1e1b7157c2` | `vinix-desktop` | `2fc1cf347a44d8bcf7970b058a56d999fed506a9abea4b0acde84c19df23d564` |
| Userland | `fd618d0c21d2e03e63525b4808e5cb5f9ae28a52` | `lscpu` package archive | `56c08b5a26e6207188319ca3e1d0fbe411b6c84ee98b88a7e925c0455319edb7` |

The standard cold verifier ran the persisted programs and acquired the
display seat as UID/GID 1000. Independent VJFS readback checked all three
receipts, each persisted SHA-256 and the package payload. A clone booted the
exact new kernel from its EFI partition, verified the same builds and again
painted with the exact rebuilt desktop. Both boots reported two online CPUs
and supplied a 1024 × 768 framebuffer capture. The fixture omits the separate
Files launcher. A second EFI readback after shutdown matched the rebuilt
ELF byte for byte, including its debug sections.

The exact fixture ISO, original and corrected SDKs, input plans, initial
link failure, three stopped disks, receipts, independent readbacks and both
frames are retained in `/Users/alex/.local/state/vinix/sec17-x86-suite.W4D9KJ`.
All 211 entries in `SHA256SUMS` verified. The manifest SHA-256 is
`1c4fb7fa59b1928be889feb958b2c7b8ff065fbc9255e4c9d602e4b4de7278cf`.
Follow `disks/RESTORE.txt` to reconstruct the original, replayed and
candidate disks and verify their raw hashes. All three restored disks
matched their recorded hashes.

## AArch64 run on 2 December 2026

QEMU 11.1.3 with HVF installed the fixture on a disposable GPT disk and
booted it twice with the ISO detached. The installed V compiler built
Vinix source `8cb435ab34923c3deea6c9a35110f7b9ec63ab0e` with Alpine GCC
14.2.0. All four parser cases passed. Both disk-only boots confirmed
UID/GID 1000 and reported two AArch64 CPUs from the built executable.

| Artifact | SHA-256 |
| --- | --- |
| Base partition installer ISO | `d9c56abd4c0b6a36ba944233223503545378a974cd88bc924275cb245e05964b` |
| SDK archive | `b2e0db0d085aaab07797657f8516e20e9fe22b87e285c75a592fd9111a39b1df` |
| Native V | `6b244cd591039c4ef6d0592e1a17f539225f0297fede4fdaa436ca6f2c9e24cc` |
| Built `lscpu` | `14d26675bbbf1b17510833397aaa006dc6a8755069fea021608c24ba33765a97` |
| Result archive | `543f359eca5f9dcd6680e9f734c99b93814f0ff1e541f415bb466dc827608d26` |
| Compressed installed disk | `e2448e5422f0cfcdd0105fbe2770e174ff9a9ba1658230629e1923fa0ca31a56` |
| Original 6 GiB disk | `fa9898eb642e54695457fb9aac9b04dcc7260936aea0a722c759ebacae352af8` |

The result archive and `target.img.zst` are retained with `SHA256SUMS`
under `/Users/alex/.local/state/vinix/section17-installed-development-20261202`.
Decoding the archive with `zstd --long=28 -dc` reproduced the original
disk checksum. The input manifest names the original ISO and SDK archive
in their source qualification directories. The portable mount check also
passed on AArch64 with the same built ELF. Its receipt and logs are in
`arm-portable-regression.tar.gz` with SHA-256
`aaa02d0a17607f9026a5fcadbf3bfd008dcd6cb2f7376b32d3fe096743e2a0da`.

## x86-64 run on 2 December 2026

The x86-64 fixture uses QEMU 11.1.3 with TCG. It uses the same `lscpu`
source revision and the Alpine GCC 14.2.0 SDK and native V from the
retained x86-64 kernel build archive. The guest reports its checked
`/proc/mounts` record on COM1 during both disk-only boots. An initial
control completed the build and cold verification and showed that the
kernel's installed-root message was absent from this serial stream.
The controller with the portable mount check passed the complete replay.
Both boots reported UID/GID 1000, x86-64 and two CPUs. All four parser
cases passed, and the host verified the build receipt and x86-64 ELF.

| Artifact | SHA-256 |
| --- | --- |
| Base partition installer ISO | `45e172e160c1f77c2b4a36f33f795fb8c7e6a5d63e6472667ef4a3af8169cc12` |
| Retained kernel inputs | `8730e841f679c20d1f69f2d1fbd53df169274ff8055ae3444f7adc6a0a7d2f47` |
| SDK archive extracted from kernel inputs | `53ef186ec1318e6ce1ce196b124569d1cbbd45b3e7c6b8dfa53403ca8de05563` |
| Native V | `5cd454970b077d95d7eca37d03c92e3ae87527b1d0e1041e08fec30a791ce0fb` |
| Built `lscpu` | `e01e0d1ed96fef28affd8e4689da8f05b2fe1c99c71dc3808ea6e82ada7eb4c1` |
| Result archive | `e8dc39af7035782ac63060fa4a840c0c781964a921aa1b4d952a977162b50cf6` |
| Compressed installed disk | `32bc92540e2977b7d0ddb65c59d09208c73efaa487be8989600492434ce1a71d` |
| Original 6 GiB disk | `1a260eaf40661c961f3806c56a3c29ba9defd06addfbc4291f1373b20e93246c` |

The serial transcripts, extracted build data and 64.7 MiB compressed
disk are retained together with `SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-installed-development-x86-20261202`.

## AArch64 package run on 2 December 2026

The package mode passed on QEMU 11.1.3 with HVF. It used the static
AArch64 `vinix-package` retained by the
[installed offline media qualification](../packages/installed-media-check.md).
The seven-step receipt names UID 1000 and pins the package recipe and CLI.
Both disk-only boots verified the same archive, and the archived object,
repository object and built executable all matched by SHA-256.

| Artifact | SHA-256 |
| --- | --- |
| Native package CLI | `e9563014b9ec966a8c61007b29930f054ff5d1d2e36655d9eae78ebe4c70e53b` |
| Built `lscpu` and payload object | `14d26675bbbf1b17510833397aaa006dc6a8755069fea021608c24ba33765a97` |
| Package manifest | `6be97cd1ef4dd2e2e5ac7fd80b6492f7ff70278e8bfaacaf71f1888c09845e80` |
| `lscpu-package.tar` | `45ed4a986d8549c0dd0cb455a6ddc4a13414aeb5aef9b58ba6aaed33b8470336` |
| Result archive | `d807cd70c9c4cba8a480253ed42c33f81ab8aab56feea727220089eb1fd9512e` |
| Compressed installed disk | `d711cbd27b5fbc6886ae6b09aa0442ba6eed9a172410aaa3b521eab2a7344bda` |
| Original 6 GiB disk | `242931f878a1cefd055e1a75107b1fa0a093fcfb86eb07a3c0496a52cfab6ce7` |

The result archive, 82.5 MiB compressed disk and passing default-mode
regression are retained with `SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-installed-package-20261202`.
The package run exercises a local unsigned package build.

## x86-64 package run on 2 December 2026

The same seven-step package mode passed on QEMU 11.1.3 with TCG, using
the static x86-64 `vinix-package` from the installed offline media run.
The first disk-only boot compiled and packaged `lscpu` as UID/GID 1000.
All four parser tests passed. The second disk-only boot verified the
same archive, and the host matched both archived members and the
repository object to the manifest and build receipt.

| Artifact | SHA-256 |
| --- | --- |
| Native package CLI | `60adae0e9f0184ddfe479c2361ff6e45f0efbd19c9b6f4fb50be48fe968bcf79` |
| Built `lscpu` and payload object | `e01e0d1ed96fef28affd8e4689da8f05b2fe1c99c71dc3808ea6e82ada7eb4c1` |
| Package manifest | `43ec1e25c4311dee1eb70cede640039992381760a99745246e154d365e07ff90` |
| `lscpu-package.tar` | `b87fd36d963718d23ab0a33597a4147d991a2951756d5cf51db1a5df7690d5a5` |
| Result archive | `413ad53bfebaac3452ca95ce08c3ff15db8be32900c0091ff0ddcd46f37820c0` |
| Compressed installed disk | `8efe61c03bb345e3e438b942829c44c9189a9bc6ddcbc6d90dad5c2b6bcd6daa` |
| Original 6 GiB disk | `fba9b3fbd63fc679f18a118861c4acd264d859686963a1012b28a050be59071e` |

The result archive and 65.9 MiB compressed disk are retained with
`SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-installed-package-x86-20261202`.

## AArch64 installed kernel run on 2 December 2026

QEMU 11.1.3 with HVF ran the native kernel workload from the installed VJFS
root as UID/GID 1000. The staged V and Alpine GCC 14.2.0 built Vinix source
`4f1ebb0ac0eb29594258c68b3fcdfd0bebc1bd87` using the same pinned recipe as the
earlier reproducibility proof. The ELF was byte-identical to both earlier
initramfs-built kernels and retained `.debug_info`, `.debug_line` and `.symtab`.

The first cold boot built the kernel with the ISO detached. The second boot
verified the persisted artifact and receipt. The controller matched the
VJFS and ESP readbacks, then booted the new ELF with only the copied disk
attached. That boot also verified the same kernel artifact as UID/GID 1000.
An independent ESP readback after shutdown matched the original ELF.

| Artifact | SHA-256 |
| --- | --- |
| Pinned native build plan | `3b368fe961e94a844c2e67b4365744f5e47ac883d636f9f8593c4748e3758ea9` |
| Fixture installer ISO | `fc314d04f90ba58b4163694348681de8d7c15242e33d9b027fe9136b26efd774` |
| Installed build and ESP kernel ELF | `2d41b6879abdc317e536f6befdb7680f402825ea0ac3936a5c3bd973f57e7de4` |
| Result archive | `d83a46ec034a78769a22b7a45f2c9dc173af201c8ad72adcd26dd41878f87eb9` |
| Original installed disk, compressed | `604d34dfcf0ecbf84165c34b001b20f5dc097e971546cd42f5cc4053bfaf41dc` |
| Candidate installed disk, compressed | `517aee33d72823324b620b9dede1fca7b2e973d6ae4183168795f60a43e20ac4` |
| Original installed disk, 6 GiB raw | `6f2f5726a196e7b0e74223c79845b26f67cd31e41c7ca53ecc2587d623e56883` |
| Candidate installed disk, 6 GiB raw | `eb2b08c22b2ba9355a1f2f8ace352bf887be43b09892919532ff453c0a9443a6` |

The original and candidate disk archives, exact installer ISO, receipts,
transcripts, and passing default and package regressions are retained with
`SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-installed-native-kernel-20261202`.
Decoding both compressed disks with `zstd --long=28 -dc` reproduced the
original raw disk checksums. The host devcore suite passed all four tests.
The controller refused a wrong plan digest before creating test state.
The updated guest fixture also cross-linked for x86-64.

The [x86-64 combined profile](#x86-64-combined-qualification-on-7-december-2026)
subsequently completed with an `-O1` installed kernel plan. The disk-only
candidate verification uses the serial verdict directly. The old runner
failed to boot the retained AArch64 candidate under a state path longer
than macOS's socket limit.
The updated runner booted the same candidate from the disk and verified the
same ELF as UID/GID 1000 under an equally long path. The control logs are in
`~/.local/state/vinix/section17-installed-kernel-x86-20261202/long-state-control`.
That directory stores the exact disk as `arm64-candidate.img.zst`. Verify
`SHA256SUMS.compressed-disk` before decoding it, then check the decoded
image against `SHA256SUMS.raw-disk`.

The earlier x86-64 `r3` trial in that state completed the native sampler
steps and reached GCC's `-O2` kernel compilation before the host deadline.
Its stopped disk and the interrupted `run` disk are stored as `target.img.zst`
in the respective `vm` directories. Verify `SHA256SUMS.compressed-disk`
before decoding each image and checking it against `SHA256SUMS.raw-disk`.
The `r3`, `r2`, `run` and `replay-5787` installer ISOs contain the exact
`boot/initramfs.tar.gz` from their original staging directories.
Each directory's `restore-fixture-archive.txt` records how to recover the
archive and reconstruct the expanded root.
The separate `interrupted-5787-checkpoint` directory retains the stopped
clone and its scratch filesystem view as Zstandard archives. Its
`RESTORE.txt` records the verified hashes and reconstruction steps.
The retained `arm64-fixture.tar.gz` also reconstructs the staging tree for
its AArch64 control. See `restore-arm64-archive-root.txt` in the same state.

## AArch64 installed desktop qualification on 2 December 2026

QEMU 11.1.3 with HVF ran the partition installer and two disk-only boots.
The installer refused an occupied target before installing the VJFS root.
UID/GID 1000 rebuilt the desktop from source revision `567e2e14d35962f244cb7c8590e6010ef6fbb27e`
using the shipped V and TinyCC helper. The staged Alpine TinyCC packages
were version `0.9.27_git20250619-r1`.

Both disk-only boots recorded the same desktop ELF SHA-256.
The host independently extracted and checked the executable, receipt and
compiler log from the original VJFS disk. The native output was a static
AArch64 ELF with debug information.

| Evidence | SHA-256 |
| --- | --- |
| Desktop ELF | `e9b5159cfa659997ae3705d43902f52a12c84061dcb98f3ca140691d9bc5ed98` |
| Build fixture ISO | `d0413724e537eb43dd309994728bf1788a9108dd25610ba80d9a085503c52155` |
| Installed disk | `cd15645fd1d4e6a511cc05207ef4af050fb2c26f3b5af6c2a71d711735d2d352` |

The separate `--desktop-seat` trial verified its rebuilt ELF after the cold
boot and acquired the display seat as UID/GID 1000. The compositor opened
the framebuffer and selected software rendering, then reported an invalid
memory access during `Desktop__apply_tray_sample` before drawing the first
frame.

The four host devcore tests passed. The unchanged installed `lscpu` gate
passed on AArch64. The guest fixture cross-linked for x86-64, and the
controller refused a wrong SDK digest and an unsupported desktop target.

The external archive retains both receipts, native transcripts, extracted
ELFs, checksummed source, and lossless replay data for both ISOs and disks.
Both ISOs decoded byte for byte, and both restored disk streams matched
their original checksums. The archive
passed 125 checksum checks. Its harness base is `8852f1a5cbcd000ebb6291e3152678752e633f99`
with the archived source changes.

- Archive `/Users/alex/.local/state/vinix/section17-installed-desktop-20261202/qualification.tar.zst`
- SHA-256 `d7cd937ba2d012d6fcda58f238a3051ab6ee3bbed7e7e5251c32c1650f47cd1b`

### AArch64 installed desktop first-frame replay

The replay used trial revision `3072aee52`, whose tray source matches
`8574816fb` byte for byte. Both disk-only boots verified desktop ELF
`02ed73d850457d0b6c5ea514ebeb60862b252a78d6ac59f1ab10214f2eebd20c`.
On the second boot the session manager granted the display seat to UID/GID
1000. The rebuilt compositor painted in software, opened Files, and stayed
alive for the framebuffer capture. The 1024 × 768 frame contained 8,731
distinct colors and had SHA-256
`a7afc3a5a66f6f10e55bd5eb489cc81c9e11962a76f6404fa135e7da40356e42`.

The first controller run reached the guest verdict and then could not find
`debugfs` on the host. Independent read-only VJFS extraction using
`VINIX_DEBUGFS` verified the desktop ELF, build receipt and compiler log
against the cold-boot results. The replay bundle, including the installer,
compressed installed disk, capture and serial logs, is retained at
`~/.local/state/vinix/section17-desktop-startup.lthMVu/audit-first-frame`.
The verified sibling `.inventory.json` has SHA-256
`c3f8b952fb02a52eede06f02718bd1e5984b8477109ceb7c3e613f282818695b`.

## x86-64 installed desktop qualification on 7 December 2026

QEMU 11.1.3 with TCG refused an occupied target and installed a fresh VJFS
root. UID/GID 1000 rebuilt the desktop from Vinix revision
`1b3143227cc5f161e1e2bb286bb3aa1e1b7157c2` on the first disk-only boot.
The SDK used V `3c6a2222a936bee76c6f4a2d9ca67e25828cc9ff`, ui2
`ce3579e70bd97d1b05e8df3231d7a88a98a22364` and Alpine TinyCC
`0.9.27_git20250619-r1`. Read-only VJFS extraction matched the completed
receipt, compiler log and static x86-64 ELF to the guest's persisted hashes.

The first cold verification matched the build and refused to start the seat
because the fixture SDK supplied `/etc/shadow` with mode 0644. Fixture
preparation now sets mode 0600 before provisioning the account. A stopped
disk clone with only that inode mode corrected acquired the authorized seat
as UID/GID 1000, verified the exact ELF, painted in software and stayed
alive for the 1024 × 768 QMP capture. The fixture omits the separate Files
launcher.

| Artifact | SHA-256 |
| --- | --- |
| SDK archive | `5d37a91593fb4b03c24907b12bb6b894468c52f88e0d0d3b41d8646e23a67e57` |
| Fixture ISO | `efa1ce64f5bfada171f545eebd3299f3f5778441bce39aa771c5ad3b74dc2809` |
| Persisted desktop ELF | `970b071ded2a959cc9f463894070f6584fd4970d3b0c7f8c1d42c00279adf4cc` |
| Build receipt | `78bac538872861e3abad732bd79066a173e07ba5d79ebf68a83e504eb5db08bc` |
| Framebuffer readback | `8271400c5395e5b28e207d9353b20f6436d5d4889963167fdc6895a17b238dde` |

The fixture inputs, original and replay disks, byte comparison, build
receipt, serial logs and frame are retained in
`/Users/alex/.local/state/vinix/sec17-dev.qQ46aB`. All 21 entries in
`SHA256SUMS` verified. The manifest SHA-256 is
`b40b1d526dd51a59b9279d992b4359cbb40ed5531730aebb1ad9afa4186cffec`.
The two disks are stored as `target.img.zst` files in their original
directories. Verify `SHA256SUMS.compressed-disks`, then decompress both into
their original relative paths in scratch storage before checking the
complete `SHA256SUMS` manifest.

## AArch64 installed userland qualification on 2 December 2026

QEMU 11.1.3 with HVF installed a fresh VJFS system. With the installer
detached, UID/GID 1000 used the pinned native V compiler and Alpine GCC
14.2.0 to build `chsh`, `fetch`, `mount`, `lscpu`, `init` and
`vinix-package` from Vinix revision `fd618d0c21d2e03e63525b4808e5cb5f9ae28a52`.
The SDK's V source pin was `0a4108c8ff538f4a998e9db9b935c1b3e45a6196`.
All 17 plan steps completed. The rebuilt `vinix-package` packed the rebuilt
`lscpu` into a local unsigned package.

The second disk-only boot ran the same six ELFs as UID/GID 1000 and matched
their versions, CPU inspection and package capabilities to the first boot's
logs. Independent host readback matched the persisted receipt, ELFs,
manifest, repository object and archived payload. The guest ran the
`init --version` entry point. Booting that ELF as PID 1 remains open.

| Artifact | SHA-256 |
| --- | --- |
| Exported source tree | `b4bdc1f55ba400e49c4da7cf313a463d1baf6276e5c63c22160bbdaeb467f33a` |
| Installed build plan | `1d6cdc8b8abe0cd3607fefd7c6f3f0eac167257942b745cbcff85f14fefdc2f4` |
| Rebuilt `vinix-package` | `9c9d1ce2500d4d8769658845084915be17d1683b6b1def4385d8cfce45b9f6d1` |
| Rebuilt `lscpu` and payload object | `60e226c42ed61fa94cea52aba129ec7b139d24faf9bfcd7be6394341042f733a` |
| Local package archive | `45d67ec4be40192a0fb278782d4ee06c512f5feb3429aebc8310130b799ec6cb` |
| Fixture installer ISO | `3d58f3b850f6b7af3ad679cc6ff853cfb735f83f78402844a3234d857c221ee8` |
| Installed disk, 6 GiB raw | `b46832e5a8956aee21f335e01dbfe12f0a46fbd5bcc37b9624c59faf3db1c4ff` |

The first installed run exposed two missing imports from the native source
export. The corrected export includes `launchhold` and `wineadapter` and
translated successfully from the exported tree alone. All five development
host test files passed. The guest fixture also cross-linked for x86-64. The
prebuilt package regression passed both disk-only boots, and a wrong SDK
digest was rejected before extraction.

The native receipts, extraction logs, fixture ISOs, build sources and
compressed target disks are retained under
`/Users/alex/.local/state/vinix/section17-installed-userland-20261202/audit`.
Both decoded disk streams matched the original disk checksums. All 138 files
passed verification against `SHA256SUMS` with manifest SHA-256
`accd9364db103ca86ff3f122686d58c6bfaeea84b14ca30fe8099eb518d73ee3`.

## x86-64 installed userland qualification on 2 December 2026

QEMU 11.1.3 with TCG installed a fresh VJFS system. The first disk-only
boot used the retained x86-64 SDK's native V compiler from source pin
`0a4108c8ff538f4a998e9db9b935c1b3e45a6196` and Alpine GCC 14.2.0.
UID/GID 1000 rebuilt `chsh`, `fetch`, `mount`, `lscpu`, `init` and
`vinix-package` from Vinix revision `fd618d0c21d2e03e63525b4808e5cb5f9ae28a52`.
All 17 plan steps passed. The rebuilt `vinix-package` packed the rebuilt
`lscpu` into a local unsigned package.

The second disk-only boot ran the same six musl-linked x86-64 ELFs as
UID/GID 1000. Both boots verified the version and package capabilities
outputs, and `lscpu` reported two x86-64 CPUs. The host read the receipt,
ELFs, package manifest, repository object and archived payload directly
from VJFS and matched their hashes to the cold-boot manifest. The rebuilt
`init` ran `--version`. Booting that ELF as PID 1 remains open.

| Artifact | SHA-256 |
| --- | --- |
| Native V compiler | `5cd454970b077d95d7eca37d03c92e3ae87527b1d0e1041e08fec30a791ce0fb` |
| Exported source tree | `b4bdc1f55ba400e49c4da7cf313a463d1baf6276e5c63c22160bbdaeb467f33a` |
| Installed build plan | `ec0120b97193719bf20c9fef2180e3b08ecac70018d18ae11735a3adf360f367` |
| Rebuilt `vinix-package` | `4fdc7f6750111593a0a3394d5a22eeac671268a712b57ff2374fe3dd5a1106a8` |
| Rebuilt `lscpu` and payload object | `092bec4ed26ef494dbf8ffa55e5f9d3caf59667cf341aa93b636f61bb31001ac` |
| Local package archive | `84a72feb96441bf837d64e2c0a0397bbb16b5718b28d30edf871b9dd61b7657a` |
| Fixture installer ISO | `6ccd0ca47100bf936aa52674a934aeb4588a2e604fd916c8b89e2f14d28b81fd` |
| Installed disk, 6 GiB raw | `b3e012099b4cc5851cf4f2d05d55c4c8e84f36eb9a0605f4f34c7f8294b252b5` |

The initial fresh-disk run hit the 600-second deadline while compiling
`vinix-package`. The retry allowed 2,400 seconds per step and reproduced
the first run's five completed ELF hashes. All five devcore and sourcecore
host test files passed.

The external audit at
`/Users/alex/.local/state/vinix/section17-installed-userland-x86-20261202/audit`
retains both runs' exact installer ISOs, disk images, receipts, native
transcripts, and independent readback of the passing disk. Both decoded
disk streams matched their original checksums. All 159 files passed
verification against `SHA256SUMS` with manifest SHA-256
`88ec4d88df8fbc229bd6e1a3a560fbe87435288ec4cc1cf04c3ec278daa39e60`.
