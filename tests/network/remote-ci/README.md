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

AArch64 passed on QEMU 11.1.3 with HVF, the release kernel from
`4c53fc9c383982d78a559a64872101225b9cdec4`, Alpine OpenSSH 9.9p2 and
Git 2.47.3, and Go 1.23.9. Both scheduled attempts tested, built and ran
the Git project as UID/GID 1000. The downloaded ELF matched on both attempts
with SHA-256 `3f43f2c34a29be21598b6553cebadfaab9c74c25a8db972957f0c9e1470ed9b0`.
An earlier replay passed with that same ELF hash. All four host jobcore test
files passed.

An x86-64 TCG run passed SSH authentication, Git delivery and both source
and SDK pins. The build receipt recorded expiry of the original 500-second
command budget during its first cold `go test` invocation. The maintained
runner allows a 900-second build step and a 1,200-second scheduled attempt
for software emulation.

The evidence is retained under
`/Users/alex/.local/state/vinix/section17-remote-ci.4k6Q3b`. The final ARM64
workspace is `arm64-tcg-budget`. Its complete verified inventory
`arm64-tcg-budget.inventory.json` has SHA-256
`3950b7920e2f8898856b7797e5b641fa89de157dac35388743b519b2550b2593`.
The earlier x86-64 command-deadline receipt is `amd64-final/failed-1-receipt.json`.
The controller and guest source used for this run are retained alongside the
workspace and are based on Vinix revision `1b3143227`.
