# Nested Alpine on disk-installed Vinix

The AArch64 gate runs `vinix-vm` as UID/GID 1000 on a Vinix system
installed to a disposable GPT disk. QEMU uses HVF for the outer Vinix
guest on Apple silicon and TCG for the Alpine guest inside Vinix.
Both guests run with external networking disabled.

## Replay

Supply the [partition installer ISO](../iso-partition-install/README.md)
and the successful
[initramfs-hosted Alpine installer fixture ISO](../../tools/development/virtual-machines.md#vinix-hosted-aarch64-installer)
with their SHA-256s. The nested fixture ISO supplies its exact root
archive, signed Alpine package overlay and OpenSSL addition. Stage the
current native VM manager and supply its recorded SHA-256. Keep the state
directory new and on a filesystem that supports sparse files.

```sh
build-support/source-tools/run install-qmp /path/to/vinix-qmp
v -gc none -cc cc run tools/development/stage.v aarch64 /path/to/development
v -cc cc -path '@vlib|@vmodules|.' run \
  tools/development/vmfixture/installed-host.v \
  BASE_INSTALLER_ISO BASE_SHA256 NESTED_FIXTURE_ISO NESTED_SHA256 \
  /path/to/development/usr/bin/vinix-vm MANAGER_SHA256 \
  /path/to/vinix-qmp /path/to/new-state
```

The controller uses QEMU, `qemu-img`, `sgdisk`, `xorriso`, `bsdtar`,
`dd`, `debugfs` and the AArch64 musl cross compiler. Set `VINIX_DEBUGFS`,
`VINIX_QEMU_IMG` or `CC_AARCH64` for tools outside the normal search
path. The partition gate checks both GPT copies and unrelated data.
The installed-host fixture gives each outer disk-only boot 2,400 seconds
to cover the nested TCG boots and the disk installation.

The outer installer first refuses an occupied partition. After a successful
install, the fixture boots Vinix with the installer detached. The guest
confirms that the emulator, manager, installer and package index are on the
installed VJFS root. It checks that an ordinary account's unapproved JIT
request is denied, then authorizes JIT on a read-only emulator bind mount.

The ordinary account provisions the managed 2 GiB qcow2, installs Alpine
from the signed packages on a read-only 9p share, detaches the optical
media and boots the inner disk. Alpine observes a writable ext4 root and
writes a receipt. The second cold boot of Vinix repeats the JIT policy
check, starts the same managed disk and verifies the Alpine receipt.

After Vinix shuts down, the controller uses a scratch copy of its VJFS
partition to extract the three nested serial logs and the exact qcow2.
It checks the saved install, disk boot and persistence markers and runs
`qemu-img check` on the extracted disk.

### Optional guest networking and guest agent

Append `--guest-integration APK_REPO REPO_SHA256 SSH_ROOT SSH_ROOT_SHA256`
to the replay command. `APK_REPO` is the `--guest aarch64` output of
[`native-repository.v`](../../tools/development/vmfixture/native-repository.v).
The staged `SSH_ROOT` contains `usr/bin/ssh` and `usr/lib/libcrypto.so.3`
from the [AArch64 network-tools layer](../../scripts/build-network-tools-aarch64.sh).
Use `vinix-build hash` on each tree to obtain its pin. The controller
generates fresh fixture keys and pins the guest's public key in the
installed Vinix client configuration.

After verifying the existing persistence receipt on the second outer
disk boot, the ordinary Vinix account starts Alpine again from its qcow2.
The outer QEMU still has no network adapter. Inside Vinix, the VM manager
enables QEMU user networking with the SSH forward on `127.0.0.1:2222`
and the private guest-agent socket. Alpine installs the signed OpenSSH
and guest-agent packages from the read-only 9p share and obtains its
address through QEMU DHCP. The fixture checks the live forwarding socket
in `/proc/net/tcp`, exercises SSH with and without the test key and
validates the four guest-agent replies. The guest agent enables the four
read-only queries plus the synchronization command. Host readback of the
stopped VJFS partition verifies the saved replies and SSH evidence and
checks the qcow2 again.

The networking boot gives Alpine up to 1,200 seconds to reach its serial
login prompt. A stopped disk with the original persistence record can
retry that stage on its next boot. The controller's
`--readback STOPPED_STATE --guest-integration` mode repeats the disk
readback without starting either VM. The state must contain the stopped
`vm/target.img`, `vm/disk-build.log` and `vm/disk-verify.log` and must have
room for a scratch partition and a new `evidence/` directory.

## Provisioning controls

The original manager reached the installed Vinix root and passed the
ordinary-account JIT denial. After 900 seconds its VM directory held both
64 MiB firmware files and 172,108,800 bytes of the 288,890,880-byte
installer ISO. The manager had yet to create the config or qcow2. The
host confirmed these observations with read-only inode inspection on a
scratch copy of the stopped VJFS partition.

The manager in `8b0489909` provisioned the same private VM in 98 seconds,
including verification of the stored input digests. This replay reached
Alpine's OpenRC hardware-driver stage by the original 180-second login
limit. The installed-host fixture now allows 480 seconds for the login
prompt.

## Qualification on 2 December 2026

The final replay provisioned the VM in 61 seconds under QEMU 11.1.3 HVF.
The Vinix installer refused the occupied target and preserved both GPT
copies and the unrelated partition. Both later Vinix processes booted
with only the installed disk. On each boot the root mount, the installed
input device and UID/GID 1000 checks passed.

Alpine 3.22.2 ran under native QEMU 9.1.2 TCG. Its installer consumed the
signed 9p package repository and shut down after installing to the qcow2.
Alpine then booted twice with the installer medium removed. The second
boot also followed a cold boot of the outer Vinix host and read the
receipt from the first Alpine disk boot. Native and host `qemu-img check`
passed. The live Alpine installer reported a RAM-root remount warning
while powering off.

The base installer was qualified from Vinix source `dd52d6868`. The
outer kernel read back from the installed EFI partition matched the
kernel extracted from both outer ISOs. The manager was built from
`b39c2b0b9` with the exact copy change in `8b0489909`.

| Artifact | SHA-256 |
| --- | --- |
| Base installer ISO | `d9c56abd4c0b6a36ba944233223503545378a974cd88bc924275cb245e05964b` |
| Native nested fixture source ISO | `f5d483152d4774cdddedb843ce0394a52481174ce40c6da87e752748f24d9131` |
| Final outer installer fixture ISO | `057caddd00114a50e8a368fe8bf63ed53e71226c0b3f5fe184b32bc1d33e05f0` |
| Installed outer kernel ELF | `b1b354b2f3a68b51ac5d67bc9ffbbe804c5d2969ea7e4f9ae07b765cce439a35` |
| Installed native manager | `cdcc5f83240edbf1a55eefc22a62a31c78ad10c3ae631dc25122a83f4981fce6` |
| Alpine qcow2 read back from VJFS | `62698a5938a28ae7b7c644bcd77156a7a998f9ce3438a1a5b3535a62ceec7aaf` |

The inputs, original Vinix disks, both controls and final readback are
retained in `/Users/alex/.local/state/vinix/s17-installed-vm-20261202`.
The passing workspace is `c`. Its typed inventory `c.inventory.json` has
SHA-256 `3af1d49c88a7c0d03907fda8d7d54402d5264313dc024cb69c2e020dccec757f`.
The `SHA256SUMS` manifest verified all 74 entries and has SHA-256
`02d4872ad7bacf22e3e9f6d8153b18f3de64dcef2126ad498ff81eefd391fbc8`.
`outer-disks.sha256` records the original byte digests of all three outer
disks. The seven VM core host test files also passed with the buffered
manager in an isolated checkout.

## Guest integration on 2 December 2026

The `6976858ae` fixture passed on disk-installed ARM64 Vinix as
UID/GID 1000. Native QEMU 9.1.2 TCG booted Alpine 3.22.2 from the
managed qcow2. Alpine installed OpenSSH `10.0_p1-r11` and QEMU guest
agent `10.0.0-r1` from the signed, read-only 9p repository. QEMU DHCP
assigned `10.0.2.15`. The manager obtained all four guest-agent replies
and verified that the guest enabled those queries and the synchronization
command. Vinix exposed one TCP listener on `127.0.0.1:2222`. OpenSSH
refused the connection without a key, then accepted the pinned test key
and returned `vinix-guest-share` as the ordinary Alpine account.

The 480-second control reached OpenRC's login-record stage before timing
out. A retry reached login and found Alpine's installer share already
mounted by `fstab`. The fixture now allows up to 1,200 seconds for the
networking boot and releases the existing mount before mounting the
integration share. A further control verified guest-agent replies and
the no-key refusal. The fixture now preserves the expected exit status
from that refusal so it can continue with the keyed check.

The passing retry cold-booted a private copy of the original installed
Vinix disk with the final fixture `/sbin/init`. The host verified the
updated ELF by byte comparison and checked both GPT copies. Vinix and
Alpine shut down cleanly. Independent VJFS readback verified the agent
JSON, listener row, both SSH results and nested serial log. Native and
host `qemu-img check` passed. The extracted qcow2 SHA-256 is
`a5251fb74a67be3a1e48d60ac55e36457113e59a4fc6edc224ed42e9f23cc954`.
The macOS-hosted integration controls also passed on AArch64 and x86-64,
and all seven VM core host test files passed.

The transcripts, input pins, readbacks and exact disk reconstruction
deltas are retained under
`/Users/alex/.local/state/vinix/s17-installed-vm-net-20261202`.
The compact bundle includes replay instructions. Its 148-entry
`SHA256SUMS` verified with SHA-256
`a77022419764590c0efc4f80539a38bf785122fc1ea7f120123f97904337b6ad`.

## x86-64 installed VM media check

The x86-64 fixture runs Alpine's live system from a read-only virtual CD-ROM.
It writes a test marker to the private 64 MiB qcow2 and reads it after a cold
boot of the Vinix host. The native `qemu-img` checks the qcow2 after each
Alpine shutdown. The controller extracts it from the stopped VJFS partition,
checks it again with the host tool and verifies the marker bytes independently.
The initial installer refusal and both GPT checks use the same partition runner
as the ARM64 fixture.

Supply the verified Alpine x86-64 APK closure for `qemu-system-x86_64` and
`qemu-img`. The stager checks the dependency tree pin and the Alpine Virt
ISO and OVMF pins. It sets the serial console in the live ISO's GRUB
configuration and records the transformed ISO digest in the VM config.
Both the Vinix host and its nested VM run offline under TCG.

Alpine ships x86-64 TCG as a loadable module. The stager puts the module
and QEMU's firmware data under the emulator's relocated `qemu-bundle`.
The bundle follows QEMU's [module and data path lookup](https://github.com/qemu/qemu/blob/v9.1.2/util/cutils.c#L1093).

```sh
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development' run \
  tools/development/vmfixture/installed-x86-stage.v \
  VERIFIED_APKS APK_TREE_SHA256 ALPINE_VIRT_ISO ISO_SHA256 \
  OVMF_CODE CODE_SHA256 OVMF_VARS VARS_SHA256 NEW_STAGE_DIR
v -gc none -cc cc run tools/development/stage.v x86_64 /path/to/development
v -cc cc -path '@vlib|@vmodules|.' run \
  tools/development/vmfixture/installed-host.v --x86-media \
  BASE_INSTALLER_ISO BASE_SHA256 NEW_STAGE_DIR/rootfs ROOT_SHA256 \
  /path/to/development/usr/bin/vinix-vm MANAGER_SHA256 \
  /path/to/vinix-qmp /path/to/new-state
```

The stager prints the root tree digest for `ROOT_SHA256`. The Vinix fixture
checks the installed QEMU and media paths belong to the VJFS root and to root.
It confirms that the ordinary account's unapproved JIT exec is refused and
that the fixture's administrator-approved read-only QEMU mount permits
launching the pinned emulator. The manager creates and starts the VM as
UID/GID 1000 without changing this mount policy. The fixture allows up to
1,200 seconds for each nested boot's serial login prompt. Append
`--early-console` to the stager command to enable Linux UART early output
and remove `quiet` from the kernel command line. Add `--debug-init`
after `--early-console` to trace Alpine's boot-media discovery, including
the `nlplug-findfs` device scan. [Alpine mkinitfs 3.12.0](https://github.com/alpinelinux/mkinitfs/blob/3.12.0/initramfs-init.in#L762-L774)

Append `--sata-optical` after any diagnostics flags to present the ISO on
the Q35 AHCI controller and load Alpine's AHCI driver at boot. The target
disk remains VirtIO. The fixture follows new serial output while waiting for
markers, including markers split across reads.

Use `--no-vga` after the optical profile flags to omit the
x86-64 guest's VGA device. Its GRUB terminal and Linux UART continue to use
the managed serial socket.

Append `--no-autodetect` after the other optical flags to pass Alpine's
`noautodetect` boot argument. OpenRC bypasses its general hardware-driver
scan. The initramfs still loads the specified optical, VirtIO, loop and
SquashFS drivers, and the fixture still checks serial login, read-only
media, disk persistence and poweroff.

Use `--early-console --explicit-modloop --sata-optical` to give Alpine's
OpenRC service the exact `/boot/modloop-virt` path on the read-only boot
media. The stager requires that image on the pinned ISO and changes the
GRUB command line. OpenRC then verifies and mounts the named image directly.
[Alpine 3.22 modloop service](https://github.com/alpinelinux/aports/blob/3.22-stable/main/openrc/modloop.initd)

Use `--early-console --explicit-modloop --trace-coldplug --sata-optical`
to record the commands run by Alpine's `mdev` service. Alpine discovers
the local configuration archive on the optical image. It enables shell
tracing for `mdev` and retains the default OpenRC runlevels. The trace
shows USB sysfs discovery, any per-device triggers and `mdev -s`.
[Alpine configuration archive discovery](https://github.com/alpinelinux/mkinitfs/blob/3.12.0/initramfs-init.in#L796-L834)

Use `--readback STOPPED_STATE --x86-media` for a separate host readback
after both media markers have been recorded and the Vinix host has shut
down. Set `CC_X86_64`, `VINIX_DEBUGFS` or `VINIX_QEMU_IMG` when the
corresponding tool lives outside `PATH`.

After a timed-out replay has shut down, use `installed-host --optical-traces
STOPPED_STATE`. It exports the serial logs, manager exit record, VM
configuration, ISO and qcow2 to `STOPPED_STATE/optical-traces/`. The export
records hashes for recovered files and names any absent files.

Use `--x86-media --extended-login` for a replay with up to 1,800 seconds
for each nested login. The outer 2,400-second allowance covers VM startup,
the guest checks and shutdown.

Use `--x86-media --slow-login` for a replay with a 2,400-second login
deadline per nested boot and a 3,000-second outer allowance per Vinix boot.
The guest records the selected login deadline in its serial log. The
ordinary-account, media, persistence and shutdown checks use their existing
limits.

### x86-64 native qualification on 2 December 2026

All 49 APKs in the Alpine 3.21 dependency closure passed their RSA
signatures and signed SHA-256 payload checks. The fixture installed Vinix
from the x86-64 partition installer built at `dd52d6868`. The occupied
partition was refused. Vinix then booted from its installed VJFS root and
confirmed the JIT denial for UID/GID 1000 before applying the fixture's
approved read-only mount.

Native `qemu-img` and `qemu-system-x86_64` both reported version 9.1.2,
packaged as `9.1.2-r1`. The ordinary account provisioned the 64 MiB qcow2
in 29 seconds. A control with the module outside the relocated bundle
failed to load TCG. With the bundle, the manager reached QMP readiness.
The inner UEFI selected the VirtIO SCSI CD-ROM and GRUB selected Alpine.
The Alpine GRUB build reported that its serial module was unavailable.
UEFI console redirection still recorded those boot messages.

The baseline nested run did not reach Alpine login within 1,200 seconds.
The fixture sent a successful QMP quit and QEMU recorded exit code zero.
Host readback from the stopped Vinix disk matched the staged binaries,
TCG module and optical ISO byte for byte. The extracted 64 MiB qcow2
passed `qemu-img check`. Its marker sector was still zeroed. The baseline
did not reach the second Vinix boot.

A direct macOS QEMU 11.1.3 control with the final ISO and the same
machine settings also reached GRUB and timed out awaiting serial login.
An earlier direct control booted a separate build of the Alpine ISO,
confirmed the read-only optical mount and wrote the expected sector
marker to its qcow2. Linux login and cold marker persistence on installed
x86-64 Vinix remain open.

| Artifact | SHA-256 |
| --- | --- |
| Base installer ISO | `45e172e160c1f77c2b4a36f33f795fb8c7e6a5d63e6472667ef4a3af8169cc12` |
| Native VM manager | `4518d3f8a9e56dd887c110d3c827bf28be95c8a745e5a3920cd2636bfd2f1269` |
| Native QEMU executable | `24b87793264fce00c0cc38f71e5b36d59780cff9015fe77d0cd4784f550155c5` |
| Native qemu-img | `4a8a870260442b884b4a32fb351f5b7dfaa9fb06efd6743a75e1701065a619c3` |
| Native QEMU TCG module | `f4a80f5437b9fa22c9ea0b6e714732d34f1fecd5c7e4df276d6a2f2835cd8783` |
| Transformed Alpine optical ISO | `b9f1e05e9470473482c51a195ba7311328fc3f127d530f4ede7f66cd03f7035c` |
| qcow2 from the stopped Vinix disk | `1b7af784841125887e688254229e282829e17245d0e47fe7280da9b68a30d9e1` |

The disk, serial logs, package proofs and controls are retained under
`/Users/alex/.local/state/vinix/section17-native-x86-vm.NsJ6ec`.
The 37-entry `native-baseline-SHA256SUMS` verified with SHA-256
`d4d154110efa732b153b34327abb69a5d4d0e9d94928f876784723c1e9b58b35`.
It pins the separately verified package and control manifest
`input-control-SHA256SUMS`.

#### Early-console replay

A second fresh installation used the same signed QEMU binaries and the
Alpine media staged with `--early-console`. The ordinary account provisioned
the qcow2 in 57 seconds and reached QMP readiness. Linux 6.12.51-0-virt
enabled its UART boot console and ran `/init`. Alpine Init 3.12.0-r0 found
the 64 MiB VirtIO disk at `/dev/vda` and the VirtIO SCSI CD-ROM at
`/dev/sr0`. It finished loading boot drivers and reached
`Mounting boot media...` at kernel time 626.798003 seconds.

The serial transcript was unchanged in the 17-minute, 19-minute and
final readbacks. The 1,200-second login bound expired and the fixture
sent a successful QMP quit. QEMU recorded exit code zero. The stopped
Vinix disk readback matched the staged ISO and native QEMU inputs byte
for byte. The extracted qcow2 was byte-identical to the baseline qcow2,
passed host `qemu-img check` and had a zeroed marker sector. The completed
media mount, Alpine login and cold marker persistence remain open.

| Early-console artifact | SHA-256 |
| --- | --- |
| Transformed Alpine optical ISO | `f69efe034080355da9e4c6bb859406daab7f5dcc7ae8f00cb7c21eeda2480cd7` |
| Nested serial transcript | `7a0f5e81e6041b3c8a675283f2f4043a3cf0bd8d29dce4752affe3acae83504c` |

The 48-entry `native-early-console-SHA256SUMS` in the same state
directory verified with SHA-256
`c3547dbd380636886a944c99e9dc9d66af81828dff336cb981845448ba2b6d27`.
It includes the serial snapshots, stopped disk and readback. All seven
VM core host test files passed. The ARM64 fixture cross-compiled and
read back its earlier stopped VJFS disk. The x86-64 host readback
rejected the incomplete baseline because its first nested media receipt
was missing.

#### Direct optical controls

Five direct macOS QEMU 11.1.3 TCG controls used the manager's x86-64
Q35 machine settings, OVMF inputs and VirtIO disk. Each waited for
the login prompt in the serial log before connecting. The original,
baseline and early-console ISOs passed with VirtIO SCSI. The
`--early-console --debug-init` ISO passed first with the same VirtIO
SCSI device and then with a SATA CD-ROM. Both diagnostic controls
recorded the device scan and completed Alpine's boot-media mount.
All five verified the read-only optical mount and wrote a marker
independently read from the checked qcow2.

The 65-entry `direct-optical-SHA256SUMS` in the same state directory
verified with SHA-256
`a0ab51b35d974c56bf27ea00edb89487ce317fbb7c9cc29b1d68dfee2ce53804`.

#### Native optical discovery

The same VirtIO-SCSI diagnostic ISO booted on installed x86-64 Vinix.
`nlplug-findfs` identified `/dev/sr0` as ISO 9660, mounted it and added
its APK repository. Alpine finished mounting the media at kernel time
558.348216 seconds and installed all 28 packages for the live root
without networking. It switched to the new root and started OpenRC
0.62.6. OpenRC had mounted `/dev/mqueue` when the serial login deadline
expired. The fixture sent QMP quit and native QEMU exited with code zero.

Host readback of the stopped VJFS disk matched the staged optical image
and native QEMU inputs byte for byte. Its qcow2 passed `qemu-img check`
and the test-marker sector was zeroed. The diagnostic ISO SHA-256 is
`238e4d7b78d200f791e2b61633978679758b72c2388f503e8f89cdc29be3a2c3`.
The stopped nested serial SHA-256 is
`cbfe93c73094aa3391fc165b76029da42f668fd9b95ee319a9478eaaf04b6e32`.

The 41-entry `native-discovery-SHA256SUMS` in the same state directory
verified with SHA-256
`22b86b355f849f951d71a07cbfeff6f6f90135978dcfa59d6dadae81b850b641`.
It includes the stopped disk, nested transcript and the media comparison.

#### Managed SATA optical control

On 7 December 2026, the manager built from `1b3143227` with the SATA
change in the retained patch booted Alpine Virt 3.22.2 with QEMU 11.1.3
TCG on macOS. UEFI selected the SATA DVD-ROM and Linux mounted it
read-only as `/dev/sr0`. The guest logged in on the serial console,
wrote a marker to its VirtIO disk and powered down. Host `qemu-img check`
passed and independent sector readback matched the expected marker.

The 16-entry `host-SHA256SUMS` under
`/Users/alex/.local/state/vinix/s17-sata.hxNTrM` verified with SHA-256
`3f8a174599619d7d055b42c101af8deede06e69762d7e7a05140e7cb0748a3fe`.
It covers the source patch, executable pins, staged media, serial
transcript and marker readback.

#### Installed SATA optical replay

On 7 December 2026, the SATA fixture passed the occupied-partition refusal
and booted the installed x86-64 Vinix disk with the installer detached.
Vinix refused the unapproved JIT request and provisioned the managed VM
as UID/GID 1000 in 42 seconds. Under native QEMU 9.1.2 TCG, UEFI selected
the SATA DVD-ROM. Linux found the DVD and the separate 64 MiB VirtIO disk.
Alpine Init mounted `/dev/sr0` as ISO 9660 at kernel time 1111.956082
seconds and installed all 28 live-root packages from the optical media.

The 1,800-second login bound expired during Alpine's serial-console setup.
QMP quit succeeded and QEMU recorded exit code zero. Readback from the
stopped Vinix disk matched the staged ISO, emulator, image tool and TCG
module byte for byte. Host `qemu-img check` passed and the marker sector
was zeroed. Alpine login and the second Vinix boot remain open.

The replay used the manager from the host control and the fixture source
in the retained patch. The 27-entry `native-SHA256SUMS` in the same state
directory verified with SHA-256
`d065c4449b6058d1bc6eba19132a7ce740418a722400bd8ed297f696109adcb8`.
It includes the stopped disk and exact transcripts and readbacks.

#### SATA login replays without shell tracing

Two macOS QEMU 11.1.3 boots of the quiet SATA fixture reached Alpine's
serial login. Each boot mounted the ISO read-only, and the second verified
the full VirtIO sector written by the first. Both powered off and the
qcow2 passed the host check after each boot.

Installed x86-64 Vinix refused the occupied target and provisioned both
replays offline as UID/GID 1000. Native QEMU 9.1.2 selected the SATA ISO
and reached GRUB. The quiet run's serial transcript ended there. The
early-console run mounted the boot media, installed all 28 live-root
packages and entered OpenRC. Its final line showed OpenRC mounting Alpine's
modloop. Each run reached the 1,800-second deadline before serial login
and stopped with QEMU exit code zero.

Independent stopped VJFS readback recovered both transcripts and both
managed qcow2 disks. Each disk passed `qemu-img check` and its whole marker
sector held zeroes. The early-console ISO recovered from VJFS matched the
staged SATA ISO byte for byte. The interactive login and cold marker
replay on installed x86-64 Vinix remain open.

The replays used source revision `6c4df27d0`. The 161-entry
`SATA-SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-sata-login.1kcjbR` verified with
SHA-256 `f795316e97104b9444b66159a80dbbb1b241544d2aed9debaf8e84fd6a3fa016`.
It includes both host logins, both native timeout transcripts, the staged
input pins, independent readbacks and exact stopped Vinix disk archives.

#### Exact modloop path on the SATA optical fixture

On 8 December 2026, both macOS QEMU 11.1.3 cold boots of the Alpine Virt
3.22.2 SATA fixture passed with `--early-console --explicit-modloop
--sata-optical`. OpenRC selected `/media/cdrom/boot/modloop-virt`, recorded
signature verification and completed the mount on both boots. Both serial
logins worked. Each guest verified that `/dev/sr0` was mounted read-only,
and the second reproduced the exact VirtIO marker sector. `qemu-img check`
passed after both shutdowns. Installed x86-64 Vinix still needs both
interactive logins and cold disk verification.

Stopped ISO readback matched the generated GRUB configuration and the
original 20 MiB modloop image. The stager refused a correctly pinned ISO
with the modloop removed and refused the option in direct-boot mode.
The 28-entry `HOST-SHA256SUMS` under
`~/.local/state/vinix/section17-explicit-modloop.zwaG3S` verified with
SHA-256 `f020dffd198cd1cc5a345d00779c1cab19626c7ea77f0ca68855a5f79ea1b9cc`.
The ISO patch in `media/installer.iso.zst.patch` reconstructs the exact
transformed ISO with `zstd -d --patch-from=ORIGINAL` against the pinned
Alpine ISO named in `media/inputs.json`.

The `--optical-traces` control on the earlier stopped SATA timeout disk
recovered the serial log, QEMU log, exit record, configuration, ISO and
qcow2 byte for byte. Its missing-file list identified both incomplete
login phases. The 12-entry `TRACE-CONTROL-SHA256SUMS` in the same audit
directory verified with SHA-256
`4820adfe77e4703e155f0c215efc2583909c3de63a8029c0f67ae781d0f44d31`.

#### Installed exact-modloop replay

On 8 December 2026, signed QEMU 9.1.2 ran the same SATA fixture on
installed x86-64 Vinix as UID/GID 1000 after the JIT approval check.
Alpine Virt 3.22.2 booted Linux 6.12.51-0-virt from `/dev/sr0`, found
the managed VirtIO disk and installed all 28 live-root packages. OpenRC
0.62.6 verified and mounted `/media/cdrom/boot/modloop-virt` and started
BusyBox `mdev`. The last serial line was the hardware-scan banner. That
banner precedes USB sysfs discovery, USB uevent triggers and `mdev -s`.
The first boot reached the 1,800-second login deadline, then QEMU stopped
with exit code zero. Interactive login and the second cold boot remain
open. [Alpine's `mdev` service](https://github.com/alpinelinux/aports/blob/3.22-stable/main/busybox/mdev.initd#L17-L26)

Independent stopped VJFS readback recovered the ISO, qcow2, configuration,
exit record and both logs. Both login completion markers were absent. The
ISO matched the staged bytes, including the GRUB configuration and the
original signed modloop. `qemu-img check` passed and two independent reads
confirmed all 512 bytes of the marker sector were zero. The compressed
outer fixture ISO and stopped Vinix disk restored byte for byte, and a
fresh trace export from the restored disk matched all six recovered files
and both inventories.

The native fixture used `eafd50517` and the readback used `56693aa9a`.
The 45-entry `NATIVE-SHA256SUMS` under
`~/.local/state/vinix/section17-explicit-modloop.zwaG3S` verified with
SHA-256 `21a5334a97d8cc3c279211673bcfb33115012b861e4c2970768c457e4b0216ad`.

#### SATA coldplug tracing controls

The first macOS QEMU 11.1.3 diagnostic boot completed `mdev` but reached a
90-second deadline while loading hardware drivers. With a 210-second host
control deadline, both cold boots recorded the USB sysfs scan and
`mdev -s` before reaching serial login. Both used the SATA ISO read-only
and powered off normally. The second reproduced the full VirtIO marker
sector, and `qemu-img check` passed after each boot.

Readback matched the pinned ISO's APKs, kernel, initramfs and modloop
byte for byte. The GRUB configuration matched the prior exact-modloop
control. The stager refused tracing with direct boot or without SATA
and an explicit modloop path. The 26-entry `COLDPLUG-HOST-SHA256SUMS` in
the same audit directory verified with SHA-256
`d364c29060c45bb9e0b878d4bb22bc54d235de534f5e4813dda448a09905f575`.

#### Interrupted installed coldplug replay

An installed x86-64 Vinix replay of the same diagnostic ISO was interrupted
before its login deadline. The stopped disk retained 16 KiB of Alpine serial
output, ending partway through the devtmpfs initialization line at kernel
time 28.803 seconds. The manager exit record and both phase markers were
absent. The persisted output gives no verdict for OpenRC or serial login.

The recovered SATA ISO matched the staged diagnostic ISO byte for byte.
The extracted qcow2 passed `qemu-img check`, and `qemu-img dd` and `qemu-io`
independently confirmed that all 512 marker-sector bytes were zero. The
compressed outer fixture ISO and interrupted Vinix disk restored with the
same SHA-256 digests as the originals. The 38-entry `SHA256SUMS` under
`~/.local/state/vinix/section17-coldplug-interrupted.1lFum9` verified with
SHA-256 `7befa0f5e16e127dae9dce5f96bbba0118c10b176db29287e0d085a0dcb92acb`.

#### Installed SATA coldplug replay

On 8 December 2026, the fresh installed x86-64 Vinix replay refused the
occupied target and booted from the installed disk. It denied unapproved JIT
execution and ran signed QEMU 9.1.2 as UID/GID 1000. Alpine Linux
6.12.51-0-virt ran `/init`, found `/dev/sr0` and the 64 MiB VirtIO disk, and
loaded its boot drivers.
The transcript recorded `Mounting boot media...` at kernel time 752.470
seconds. It ended with the HPET/TSC watchdog skipping a clock-skew check
at 760.470 seconds. The first boot reached the 1,800-second serial login
deadline and QEMU stopped with exit code zero. Boot-media mount completion,
the OpenRC coldplug trace, serial login and the second boot remain open.

Stopped-disk readback matched the pinned diagnostic ISO. It recovered both
logs, the VM configuration and the manager exit record. Both phase markers
were absent. The extracted qcow2 passed `qemu-img check`, and both marker
reads confirmed 512 zero bytes. The compressed outer fixture and stopped
Vinix disk restored with the original digests. A fresh export from the
restored disk matched all six recovered files and both inventories.

The fixture used `e1a81dc92`. The 48-entry `SHA256SUMS` under
`~/.local/state/vinix/section17-coldplug-replay.3qsJcC` verified with SHA-256
`af68c358195f6f31a91cea6b4d43da76d609724d52d94726766b9a1874150f0e`.

### Serial-only SATA optical controls

On 8 December 2026, pinned macOS QEMU 11.1.3 booted the exact diagnostic
ISO twice with default VGA and twice with `-vga none`. Each boot reached
Alpine's serial login and root shell, mounted `/dev/sr0` read-only as
ISO 9660, and saw the 64 MiB VirtIO disk. Clean shutdown, qcow2 checks and
full 512-byte marker readback passed on both paths. The VGA-enabled boots
logged `simpledrm` and a framebuffer. The serial-only boots omitted both.

| Configuration | First login | Second login |
| --- | ---: | ---: |
| Default Q35 VGA | 102.680 s | 70.668 s |
| `-vga none` | 102.599 s | 69.175 s |

The comparison ran the two configurations concurrently and showed similar
login times. The production manager from `4c91e67e1` repeated the two
serial-only boots with the same pinned QEMU and ISO, and the sector matched
again. The VM manager suite passed all eight files, including a live QMP
test for the serial socket, read-only installer and absence of a PCI
display controller during both install and normal boot.

The host `SHA256SUMS` under
`~/.local/state/vinix/section17-serial-optical.I5CP7u/host` verified with
SHA-256 `ce31c14d439baa8d5796638f6ea62845b949741eb5d180a3982a76648adae3ba`.

#### Installed serial-only SATA replay

On 8 December 2026, the manager from `4c91e67e1` used `disable_vga` and
the exact diagnostic ISO from the installed coldplug replay. The fixture
refused the occupied target, booted the installed disk and checked that
UID/GID 1000 needed administrator JIT approval to launch signed QEMU
9.1.2. Alpine Virt 3.22.2 found the SATA CD-ROM and 64 MiB VirtIO disk.
Its PCI list contained no VGA controller.

Alpine mounted the boot media at kernel time 590.114 seconds and finished
installing all 28 live-root packages at 717.020 seconds. OpenRC verified
and mounted the named modloop. The trace showed the USB sysfs search and
successful `mdev -s`. The first boot reached the 1,800-second login deadline
at OpenRC's `Loading hardware drivers ...` line. QEMU stopped with exit
code zero. Serial login and the second cold boot remain open.

Stopped VJFS readback matched the pinned ISO and recorded `disable_vga`.
Both phase markers were absent. The qcow2 passed `qemu-img check`, and
`qemu-img dd` and `qemu-io` both confirmed the 512-byte marker sector was
zero. The compressed outer fixture and stopped disk restored with matching
SHA-256 digests. A fresh export from the restored disk matched all six
recovered files and both trace inventories.

The 50-entry `SHA256SUMS` under
`~/.local/state/vinix/section17-serial-optical.I5CP7u/native` verified with
SHA-256 `06333c9b904150f4b7ce522ae6d2c44accf66fbb81030caceef9b6b2c5bd60d7`.

#### Explicit optical drivers control

The pinned Alpine OpenRC 0.62.6 package accepts the `noautodetect` boot
argument. The new diagnostic adds only that argument to the preceding
serial-only ISO. Both extracted optical trees matched after normalizing
that one GRUB change, including the kernel, initramfs, modloop, local
configuration archive and APKs. The stager reproduced the exact GRUB
configuration and refused the option for direct boot.

Both macOS QEMU 11.1.3 boots recorded OpenRC bypassing autodetection after
the BusyBox hardware scan. They reached serial login in 20.022 and 17.694
seconds, found the read-only SATA ISO and the 64 MiB VirtIO disk, and
powered off cleanly. The stopped qcow2 passed both integrity checks, and
the full marker sector matched the serial-only control.

The 21-entry `SHA256SUMS` under
`~/.local/state/vinix/section17-serial-optical.I5CP7u/noautodetect-host`
verified with SHA-256
`4f46b5c79de7c71ca6a5a55f6e994b577ae8c9657351968dcf8b6e257785b74c`.

#### Installed explicit optical drivers replay

On 8 December 2026, signed QEMU 9.1.2 launched as UID/GID 1000 on a fresh
installed x86-64 Vinix disk after the JIT approval check. It booted the
exact optical image from the preceding host control. Alpine mounted the
SATA ISO at kernel time 663.496 seconds and finished installing all 28
live-root packages at 799.930 seconds. Linux found the 64 MiB VirtIO disk.

OpenRC verified the signed modloop, completed the BusyBox device scan and
reported the opt-in autodetection bypass. It loaded the configured modules,
set the UTC hardware clock, checked and remounted the filesystems, and
completed `Mounting local filesystems ... [ ok ]`. The first boot reached
the same 1,800-second deadline before serial login. QEMU stopped with exit
code zero. Interactive login and the cold persistence check remain open.

Stopped VJFS readback matched the exact optical image and configuration.
Both phase markers were absent. The qcow2 passed `qemu-img check`, and
both sector reads confirmed all 512 bytes were zero. The compressed outer
fixture and installed disk restored with matching SHA-256 digests. A
fresh trace export matched all six recovered files and both inventories.

The 50-entry `SHA256SUMS` under
`~/.local/state/vinix/section17-serial-optical.I5CP7u/noautodetect-native`
verified with SHA-256
`62fb2e70cfe94cf6756e792c3caa9fc150c697533000399e259360f4b27cd187`.

## x86-64 direct Linux persistence

Use the inputs from the x86-64 installed VM media check and pass
`--direct-probe` to `installed-x86-stage.v`. It extracts the pinned Alpine
kernel and its matching VirtIO block driver from the ISO. The stager builds
a small initramfs containing the driver and
[`linux-disk-probe.v`](../../tools/development/vmfixture/linux-disk-probe.v).
The fixture uses 384 MiB of guest memory.

```sh
v -cc cc -path '@vlib|@vmodules|.' run \
  tools/development/vmfixture/installed-host.v --x86-direct \
  BASE_INSTALLER_ISO BASE_SHA256 X86_ROOT ROOT_SHA256 \
  NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE
```

The fixture tests the existing JIT authorization and starts the guest
through `vinix-vm start` as UID/GID 1000 on each disk-only Vinix boot.
The Alpine kernel runs the probe as its init process. The probe loads
the VirtIO block driver, checks the exact 64 MiB capacity and writes a
padded 512-byte marker at sector 1 on the first boot. On the second boot
it reads the whole sector and reports the persisted marker. Each guest
powers off before Vinix checks the qcow2.

The controller independently reads both serial logs and the qcow2 from
the stopped VJFS partition and checks the exact sector bytes. To repeat
this host-side check, pass `--readback STOPPED_STATE --x86-direct`.
Use a private state directory containing `vm/target.img`,
`vm/disk-build.log`, and `vm/disk-verify.log` with room for a new
`evidence/` directory and a scratch partition.

### Managed host control

On 7 December 2026, `vinix-vm` built from `33f8f8600` with the retained
direct-boot patch started this probe twice under macOS QEMU 11.1.3 TCG.
The Alpine 6.12.51-0-virt kernel started `/init` at 2.541 seconds on
the first boot and 2.345 seconds on the second. The first serial log
recorded the write and the second recorded the persisted sector. Both
guests powered down cleanly. Host `qemu-img check` passed and an
independent read matched all 512 expected bytes at sector 1.

The 17-entry `host-SHA256SUMS` under
`/Users/alex/.local/state/vinix/sec17-direct.moYMJW` verified with SHA-256
`fa94aa18b59600c5ca7198ee3235870a079aaa00ce0a032e20abcc29b78b4c36`.
It covers the source patch, staged kernel and initramfs, serial logs,
qcow2, and marker bytes.

### Installed x86-64 replay

The installer refused the occupied partition and then installed the
fixture on the disposable VJFS disk. On its first disk-only boot,
Vinix denied an unapproved JIT execution and provisioned the managed
disk as UID/GID 1000 in 18 seconds. Under native QEMU 9.1.2 TCG,
Alpine ran `/init` at kernel time 263.900 seconds. The probe wrote the
marker and powered down at kernel time 316.991 seconds. Native
`qemu-img check` passed. Independent VJFS readback found a clean
qcow2 and matched all 512 expected bytes at sector 1 after the write.

The 22-entry `first-native-SHA256SUMS` in the same state directory
verified with SHA-256
`cc188e44ac514399a0cd0874aa99bf17b17c09fb1497c9912e77bf3dd5281ec2`.
It covers the source and build pins, installed inputs, first serial
transcript, checked qcow2, and marker bytes.

The second disk-only Vinix boot repeated the JIT authorization check and
started the same qcow2 as UID/GID 1000. Alpine ran `/init` at kernel time
211.251 seconds, reported the persisted marker and powered down at
247.011 seconds. Native and host `qemu-img check` passed. Independent
VJFS readback recovered both serial logs, and the qcow2 and all 512
sector bytes matched the first boot. A separate `--readback` invocation
on a copy of the stopped disk reproduced the same evidence digests.

The 32-entry `native-SHA256SUMS` in the same state directory verified
with SHA-256
`a52a65f2b26b0fae923aabadd930cc7cd41084f28e6be75e04dbc3668fa59159`.
It includes the stopped VJFS disk, both boot command lines and logs,
the exported qcow2, and the exact marker sector.

The direct fixture qualifies an Alpine kernel and VirtIO disk persistence.
The full x86-64 Alpine live-media login remains open.

The same signed x86-64 QEMU runtime passed the installed
[execution snapshot fixture](vm-live-snapshot/README.md#installed-x86-64-results-on-8-december-2026).

### Direct-boot guest-agent replay

The x86-64 direct-boot fixture can also check Alpine's packaged `qemu-ga`.
Use a verified x86-64 guest tools repository prepared with
[`native-repository.v`](../../tools/development/vmfixture/native-repository.v)
and `--guest x86_64`. Verify its `SHA256SUMS` and obtain the tree digest
with `vinix-build hash`. Replace the stager's `--direct-probe` with
`--direct-agent VERIFIED_AGENT_REPO REPO_SHA256`, and use
`installed-host --x86-direct-agent` for installation and
`installed-host --readback STOPPED_STATE --x86-direct-agent` for independent
readback.

The stager resolves the agent's native dependency closure from the pinned
repository and embeds it in the direct-boot initramfs. The Alpine kernel
provides the VirtIO console driver. The VM manager opens its private
VirtIO-serial agent channel with networking and shared directories disabled.
During both cold Vinix boots, the ordinary account uses `vinix-vm` to query
the running agent for ping, version and capabilities, and its interface list.
The checks require exactly the four allowed RPCs, including synchronization,
and a single loopback interface. Once the replies pass, a separate private
serial channel lets the fixture ask Alpine to shut down. The readback checks
both sets of agent replies, both serial transcripts, and the persisted
512-byte VirtIO disk marker. The fixture sets `guest_agent_timeout_seconds`
to 45 for nested TCG. Other configurations retain the five-second default
unless they set a different timeout.

The macOS control passed both direct boots with QEMU 11.1.3 TCG and Alpine's
`qemu-guest-agent` `10.0.0-r1`. Both boots reported the four allowed RPCs
and only `lo`. Both powered off cleanly. The qcow2 passed `qemu-img check`
and an independent read matched the 512-byte marker. The installed-host
controller also rejected the agent-enabled stage when invoked with the
basic direct-boot profile. The basic profile booted a guest and refused a
guest-agent query when the channel was disabled.

The 26-entry `host-SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-direct-agent.MM1mnX` verified with
SHA-256 `adad8660a68efd23f27d0811196d4dd50a64153f86eae0401643eaa4a5a4ebd0`.
It covers the source patch, input pins, replies, serial logs and exact
managed disk readback.
All eight host test files passed, and the legacy installed bootstraps
cross-linked as static ELF binaries on ARM64 and x86-64. The deadline test
accepted a read-only reply delayed by six seconds with a 15-second setting
and rejected out-of-range settings. The macOS control also passed both boots
with the 45-second fixture setting. Its 20-entry `retry-host-SHA256SUMS`
verified with SHA-256
`f962ff4b75eb68e1fa13c9767cc2f3d16b256a072dbf0ae5a1ca6fbb84d6429a`.

An initial installed x86-64 run reached the packaged Alpine agent and
persisted the successful `guest-ping` response. `guest-info` expired at the
five-second deadline. The stopped disk independently supplied the ping JSON
and the nested Alpine transcript. The 15-entry `negative-SHA256SUMS` in the
same evidence directory verified with SHA-256
`d87225355d85fabc92a2600032341a81124129cf0d69f9e7cd1454f1b2aab89b`.
It includes the compressed stopped disk and the SHA-256 of its decoded bytes.

The first 45-second replay completed all three queries. Alpine's serial log
recorded an incomplete shutdown acknowledgment, and the fixture did not
finish powering off within the observation window. After stopping that
disposable VM, independent VJFS readback verified all three replies, the clean
qcow2 and the exact sector. The 26-entry `shutdown-control-SHA256SUMS` verified with
SHA-256 `13b5e263ad220837156818cb081b0e401f88ad63993ce6fb50180fca659d68c6`.
The updated fixture lets PID 1 sync and power off without waiting for the
agent to close its VirtIO port. Its two macOS controls passed and the
17-entry `final-host-SHA256SUMS` verified with SHA-256
`109b4795ddae3002aa0be1f2d61a446a6cf35aa3c40014c3a1656486641a7f75`.

The native control with that payload again passed all three queries. Both
incomplete serial transcripts ended in `70 6f 77 65 72 6f 66 66`, the eight
bytes of `poweroff`, with no terminating `0a`. The native controller had
closed the serial connection immediately after writing the acknowledgment.
It now keeps the connection open until Alpine emits the verdict and exits.
The 28-entry `serial-control-SHA256SUMS` verified with SHA-256
`33479eeac8639560fa35a8555c264294d1c109272f2142fd835b7fbbbd3fcc6d`.
It includes the raw serial bytes, all three replies and the exact disk sector.

With the connection kept open, disk-installed x86-64 Vinix provisioned and
started the guest under native QEMU 9.1.2 TCG as UID/GID 1000. Alpine's
transcript recorded `poweroff` followed by `0d 0a` and a clean poweroff.
VJFS readback recovered the three successful replies, a clean qcow2 and the
exact written sector. The 19-entry `first-native-SHA256SUMS` verified with
SHA-256 `03758c8070813b359d7d481d855d548bfc256f05047fca563313a393e735b046`.

The second cold Vinix boot again confirmed the JIT policy and ran the same
VM as UID/GID 1000. Alpine answered all three queries, reported the
persisted sector and powered off cleanly. Host and native `qemu-img check`
passed. The qcow2 and its 512-byte marker matched the first boot byte for
byte. A second invocation of `--readback` on a copy of the stopped disk
reproduced the automatic readback's complete hash map for both transcripts,
all six replies, and the disk evidence.

The 53-entry `native-SHA256SUMS` in the same evidence directory verified
with SHA-256 `1b3fa2d937186e05e4a1544134a085675b9c46b42027ee9da2aae9e68da4c9fc`.
It covers the original and independent readbacks, source patch, build and
input pins, and exact stopped disk in `native/target.img.zst`. For another
independent readback, decode the archived disk to `STOPPED_STATE/vm/target.img`
and verify its SHA-256 against `native/raw-disk.sha256`. Copy `disk-build.log`
and `disk-verify.log` from `native/outer/` into `STOPPED_STATE/vm/` and run
`installed-host --readback STOPPED_STATE --x86-direct-agent`.

### Bounded serial waits in the installed fixture

After connecting to its private Unix serial socket, the installed fixture
switches the connection to nonblocking mode. It uses 100 ms when waiting
for read readiness and five seconds for write readiness. An outer marker
deadline governs repeated reads.
The host regression delays the peer's first reply by 450 ms. The fixed
client times out on its first read and receives the complete reply on its
next read. The blocking control receives the delayed reply during its
first read and fails the timeout assertion.

Two cold boots of installed x86-64 Vinix passed the direct-agent fixture
with the new connection settings. UID/GID 1000 launched native QEMU 9.1.2
on Vinix. Alpine's packaged agent reported only loopback and returned all
six read-only query replies. Both serial logs recorded the complete
`poweroff` line, and both guests shut down cleanly. An independent readback
of the stopped VJFS disk reproduced the exported hashes and marker sector.

The 69-entry `SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-sata-login.1kcjbR/serial-transport`
verified with SHA-256
`16c206ed57b41b78dbfb2d7022609a786f0b42042c98059477e5ad0a9dd2e75b`.
It covers the timeout controls, ARM64 cross-link, source and input pins,
both native boots, independent readback and exact stopped disk archive.

### Direct-boot loopback SSH replay

Use the same signed x86-64 Alpine Virt ISO and verified guest tools
repository as the direct-agent replay. The guest repository must also
contain the resolved Alpine OpenSSH server packages. Supply the x86-64
OpenSSH client from the verified network-tools stage and its SHA-256.
Use `--direct-network VERIFIED_GUEST_REPO REPO_SHA256 VERIFIED_SSH_CLIENT
CLIENT_SHA256` when staging. This profile also needs `unsquashfs` to
read the E1000 module from the pinned ISO's module archive.

The stager creates a fixture client key, an Alpine host key and a second
host pin for the mismatch check. The V init in the gzip-compressed
initramfs configures `10.0.2.15` on Alpine's E1000 adapter, sets ownership
of the guest account's authorized key and launches `sshd`. The outer QEMU
runs with its NIC disabled. Inside Vinix, the VM
manager forwards `127.0.0.1:2222` to Alpine's SSH server and opens the
private guest-agent socket. The controller checks all three agent replies,
the IPv4 loopback listener and the absence of a listener for that port in
`/proc/net/tcp6`. It verifies signed SSH readback as the guest's UID 1000,
public-key authentication refusal without a client key and host-key
verification refusal with the second pin. The x86-64 replay gives each
SSH connection and initial handshake up to 120 seconds and caps each
client process at 150 seconds.

Use `installed-host --x86-direct-network` for the installed replay and
`installed-host --readback STOPPED_STATE --x86-direct-network` for the
stopped-disk readback. The readback checks both boots' SSH and agent evidence
with the serial verdicts and the exact managed disk sector.

The original macOS control passed two cold boots using QEMU 11.1.3 TCG. Both
boots verified the three queries against Alpine's `qemu-ga` 10.0.0,
reached SSH as UID 1000, refused both negative authentication cases and
recorded a single IPv4 loopback listener. The second boot observed the
first boot's exact 512-byte marker sector. `qemu-img check` passed, and
the installed controller rejected this network stage when invoked with
the isolated `--x86-direct-agent` profile.

The 38-entry `HOST-SHA256SUMS` under
`/Users/alex/.local/state/vinix/section17-network-direct.ufcxoV`
verified with SHA-256
`51e59fa356f7b62abe6949ce2974355981fa59fe56028001bfd11d116c764111`.
It covers the host replies, SSH evidence, serial transcripts, source patch,
managed disk and marker sector.

The V setup and 9.4 MiB gzip initramfs passed both macOS cold boots with
the same SSH and agent checks. The two qcow2 files were byte-identical,
and both had the expected 512-byte marker sector. The 37-entry
`V-HOST-SHA256SUMS` in the same directory verified with SHA-256
`0690f9a30da799183217ebfc5846ff37be4e86967fa4f083a68a5b6724f0bd88`.

The first installed x86-64 run used the original setup and a 30-second
SSH handshake limit. Its first cold boot passed the three agent queries,
both SSH refusals, signed SSH and clean shutdown. The second cold boot
passed the agent queries and published the loopback listener evidence.
OpenSSH connected and reported `Connection timed out during banner
exchange` before the unauthenticated login reached the server's public-key
authentication check. Independent readback of the stopped disk recovered
the first boot's results, the second boot's error and the exact marker
sector. The 59-entry `ORIGINAL-NATIVE-SHA256SUMS` verified with SHA-256
`b95f0f3417c1023e1d82c2f3412748cd0bb70da002e8adfe80b00c1b62b156c0`.

The V setup repeated the banner timeout on its first installed boot with
the 30-second limit, after the three agent queries and the listener check
passed. The 37-entry `V-30S-NATIVE-SHA256SUMS` verified with SHA-256
`efcc0d55aaaf3c0ed0c1aa3e44f642a99ac38b41473f34081d841e206716d6c2`.
It covers the exact stopped disk, the decoded disk hash and the recovered
agent, SSH and storage evidence.

On 8 December 2026, the fixture passed all checks on the first cold boot
of installed x86-64 Vinix with the 120-second SSH handshake limit and
150-second process watchdog. UID/GID 1000 launched QEMU 9.1.2, Alpine returned the three
agent replies, and the forward listened on IPv4 loopback. The guest
accepted signed SSH as UID 1000 and rejected the no-key and wrong-host
cases. The guest shut down cleanly after the serial acknowledgment.

The second cold boot again passed the agent queries, loopback listener
and no-key refusal. The signed SSH client reached the process watchdog
with empty output. The VM manager acknowledged its QMP quit during
cleanup. Both guest serial transcripts reported HPET/TSC watchdog delays,
and the emulator log was empty. The stopped logs leave the stage of the
signed SSH stall and its transport or scheduling cause unresolved.

Independent readback from the decoded stopped image recovered both sets
of agent and listener evidence, the first boot's SSH verdicts, the second
boot's no-key refusal and the exact marker sector. The 106-entry
`NATIVE-SHA256SUMS` in the same directory verified with SHA-256
`ec3488b66fdff0dc56b5f8d6203c6acccfbc2da74075f275f738541773aec6a8`.
It includes the stopped image, raw digest, test logs and the fixture patch
against `d82712e029910899c6b42916b14d58629c573164`.

#### SSH transport diagnostics

The direct network fixture records separate OpenSSH client traces for the
no-key, signed and wrong-host-key attempts. The proof command still has to
produce the exact expected standard output. Alpine records verbose server
events on its serial console, so the server side survives a forced stop.
The fixture keeps the 120-second handshake deadline and 150-second client
watchdog.

Use `installed-host --ssh-traces STOPPED_STATE` after a replay. The command
copies the installed partition to scratch space and exports the available
client traces and guest serial logs to `STOPPED_STATE/ssh-traces`. It lists
absent files in `missing.json` and records SHA-256 digests in `sha256.json`.
This also works for an earlier stopped disk with an incomplete result.

The host control boots the staged Linux kernel and initramfs twice on the
same disk under local QEMU. It selects an available IPv4 loopback port
and verifies the original public host-key pins at that port.

```sh
v -enable-globals -cc cc -o /path/to/vinix-vm tools/development/vm.v
v -cc cc -path '@vlib|@vmodules|.|tools|tools/development' run \
  tools/development/vmfixture/direct-network-control.v \
  STAGED_ROOT ROOT_SHA256 /path/to/vinix-vm FRESH_STATE
```

Both macOS-hosted TCG boots passed the agent and SSH checks and recorded
the accepted public-key login on the serial console. An independent
`qemu-img` read matched the persisted 512-byte marker sector. The trace
exporter also recovered the serial logs of the earlier failed installed
replay and reported the client traces that were absent from that disk.
The host and extractor evidence is in
`~/.local/state/vinix/section17-ssh-traces.rdMoII`. The verified
`HOST-SHA256SUMS` has SHA-256
`8de80d2ea9b9b6ddeabcb2bb6424f66b59c90b7b375927b1f66bcfd18bd9bd3a`.

#### Installed x86-64 SSH qualification on 8 December 2026

The fixture from `375d7e555` passed both cold boots on installed x86-64
Vinix. Signed QEMU 9.1.2 ran as UID/GID 1000. Both Alpine guests answered
the agent queries and returned the exact SSH proof as UID 1000 through
the loopback-only listener. Both refused the missing client key and the
mismatched host key. The OpenSSH client recorded exit status 0 and the guest
serial console recorded the accepted key and command session on each boot.

The stopped VJFS disk preserved both sets of evidence. The nested image
passed `qemu-img check`, and its saved 512-byte sector matched the earlier
replay. The replay used the original handshake and watchdog deadlines.
The strict gate and trace exporter also passed on a byte-identical disk
decoded from the archive. The boot media, stopped disk and readbacks are in
`~/.local/state/vinix/section17-ssh-traces.rdMoII`. Its 118-entry
`NATIVE-SHA256SUMS` digest is
`112898c809216551eb38997a9bb700c353ebaed9961825e165097c9821531122`.
