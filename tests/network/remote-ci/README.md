# Remote CI over SSH

The host pushes a Go project over SSH to a disposable Vinix guest, then requests
two `vinix-jobs run-due` ticks as UID/GID 1000. The guest exports the pushed
commit to a private checkout. `vinix-build` verifies the checkout and SDK pins, runs
the Go unit test, builds the application and executes it. The host retrieves
both build receipts, test logs, binaries and program outputs using SFTP. It
checks the native ELF architecture, exact output bytes, recorded step commands
and matching binary hashes across the two fresh attempts.

The only listener exposed by QEMU is a host loopback forward on the selected
port. The client pins a fresh Ed25519 host key, and the guest accepts only the
disposable account and client key. A mismatched host key and an unregistered
client key must each fail. Password login, root login and SSH forwarding are
disabled on the fixture listener. The Go commands resolve their SDK locally
and run with the module proxy, checksum service and toolchain downloads disabled.

The fixture supplies a synthetic job credential over SSH stdin to an
account-owned mode 0600 file. The scheduled process checks that it receives
the selected credential and that an unselected parent variable is absent.
It writes the credential to both output streams so the host can check that
the scheduler discards them. The `vinix-build` child proves that none of
those variables reach the build environment. The receipt and output checks
also verify the account and mode of the schedule and credential files.

## Reproduce

Use a built kernel ELF, a factory base staging tree with BusyBox and the
`sshd` account, and matching packaged Git and OpenSSH. Supply the staged
Vinix account binaries, the [development command stage](../../../tools/development/README.md),
and a [Go SDK stage](../../../tools/development/stage-go.v)
containing `reference-sdk.json` and `sdk`. Use a fresh external state directory
and an unused host loopback port. The host needs Git and the OpenSSH client
commands. The controller uses the
[hardware guest build and firmware setup](../../hardware-platform/README.md#what-a-run-needs).

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' \
  run tests/network/remote-ci/run.v "$arch" "$kernel_elf" \
  "$base_root" "$network_root" "$accounts_root" "$development_stage" \
  "$go_stage" "$new_state" 48723
```

Use `aarch64` or `x86_64` with inputs for that architecture. The state
directory is private and holds disposable boot media, guest and host logs,
and the build and schedule receipts. A passing run writes `receipt.json`
with the source commit and hashes of the kernel, fixture, boot inputs,
build and schedule plans, SDK and downloaded artifact.

## Qualification on 7 December 2026

AArch64 HVF and x86-64 TCG passed on QEMU 11.1.3 with release kernels from
`4c53fc9c383982d78a559a64872101225b9cdec4`, Alpine OpenSSH 9.9p2 and Git
2.47.3. Each guest accepted the pinned login and push, rejected both key
controls, then tested, built and ran the project twice as UID/GID 1000.
The downloaded binaries matched on each architecture. All four host
jobcore test files passed.

| Guest | Go toolchain | Matching binary SHA-256 |
| --- | --- | --- |
| AArch64 HVF | Alpine Go 1.23.9 | `3f43f2c34a29be21598b6553cebadfaab9c74c25a8db972957f0c9e1470ed9b0` |
| x86-64 TCG | Go 1.27.4 | `3b04cbbc3c1daa7aa1259b180322bf994953ed76d122a94b77123a4b05179fd9` |

The first x86-64 build receipt recorded expiry of the original 500-second
command budget during a cold `go test`. The passing runner allows a
900-second build step and a 1,200-second scheduled attempt for software
emulation.

The complete workspaces and verified inventories are retained under
`/Users/alex/.local/state/vinix/section17-remote-ci.4k6Q3b` alongside the
controller and guest source at revision `39e8537f6`. The earlier x86-64
command-deadline receipt is `amd64-final/failed-1-receipt.json`.

The ARM64 workspace stores `boot.img`, `initramfs.tar` and `vars.fd` as
Zstandard archives in `arm64-tcg-budget-compressed`. The x86-64 workspace
stores `initramfs.tar` in `amd64-tcg-budget-compressed`. Verify each set with
its `SHA256SUMS.compressed-images`, then decompress the files into their
original paths in a scratch copy of the workspace. Check the restored files
against `SHA256SUMS.raw-images`. For each architecture, extract the restored
`initramfs.tar` into an empty `rootfs` directory with `bsdtar -xpf` to
reconstruct the staging tree. The extracted trees matched the original file
contents, modes and symlinks. Validate the complete workspace inventories
with both the files and the trees restored.

| Workspace | Inventory SHA-256 |
| --- | --- |
| `arm64-tcg-budget` | `3950b7920e2f8898856b7797e5b641fa89de157dac35388743b519b2550b2593` |
| `amd64-tcg-budget` | `4ee525c95d7f06802a2beaedce28fb48f6e770953a7bef7afc6026ccd07f6917` |
