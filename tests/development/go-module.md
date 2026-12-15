# Offline native Go module qualification

The `go-module` profile creates two modules in a fresh workspace. The main
module requires `example.org/vinix/answer` at `v0.1.0` and resolves it through a
[local replacement](https://go.dev/ref/mod#go-mod-file-replace). The qualifier
checks the declared edge in `go mod graph` and runs `go vet` and uncached tests
for both modules. The built application uses the dependency from a goroutine,
writes and reads back `42`, and prints the success marker. The qualifier
checks both manifests against the original contents after execution.

## Reproduce

Use a prepared overlay containing the native Go distribution in `usr/lib/go`
and an ordinary matching loader in `lib/ld-musl-ARCH.so.1`. The architecture
names for the Go distribution are `arm64` and `amd64`. Verify its archive
against the [publisher's checksums](https://go.dev/dl/) before extraction.
The [development guest setup](README.md) describes the staged commands,
firmware and kernel inputs.

```sh
arch=aarch64 # Use x86_64 for x86-64.
v -gc none -cc cc run tools/development/stage-go.v "$arch" "$OVERLAY" "$SDK_STAGE"
v -gc none -cc cc run tools/development/stage.v "$arch" "$TOOLS"

VFLAGS='-enable-globals -nocache' \
VINIX_DEVELOPMENT_REFERENCE_SDK="$SDK_STAGE/sdk" \
VINIX_DEVELOPMENT_REFERENCE_PROFILES=go-module \
tests/development/run-guest "$arch" "$KERNEL_DIR" "$TOOLS" "$STATE"
```

The controller boots without a network interface and runs the profile twice
as UID/GID 1000. The qualifier uses private caches, ignores external Go
configuration and workspace files, and disables proxy, checksum-service and
automatic toolchain downloads. The compiler uses pure Go and trims build
paths. The controller checks the exact tool and application invocations,
the executable used, and matching SHA-256 hashes for both manifests, the
application and its output file. The guest log retains the graph and test
output for both runs.

For x86-64 TCG, the controller provisions four vCPUs and allows 5,700 seconds
for boot, fixture setup and the two fresh workspaces. The qualification
step has a 2,700-second build deadline in each workspace, and individual
qualifier commands have a 900-second deadline. Vet uses `-trimpath` on x86-64
so its compiled packages can serve the test in the same private workspace.

## 7 December 2026 AArch64 qualification

Go 1.27.4 passed in two fresh UID/GID 1000 workspaces on Vinix AArch64 under
QEMU 11.1.3 with HVF. The controller verified 19 receipts and the serial log
recorded both tests executing and passing in each workspace.

| Artifact | SHA-256 |
| --- | --- |
| Application | `272a22fe3fff2e4592ff9bdc254c0c7150f36fa66edd173592205909f4134e17` |
| Main `go.mod` | `abd5462fa010f2d346ddb0d3c52e39c18fc69d6035b7c1e98dd3b03aff04187e` |
| Dependency `go.mod` | `d3f47faa06d72a526bcbc91fe2f5d40da4bc5ed588a74a83e17d81f9347cd820` |
| `project.data` containing `42` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |

The Go Linux ARM64 archive matched the publisher's SHA-256
`3392582988a273a87ab5043ee1b2c9c17a2c3c00580bf9326c47a2e0aaaeac92`.
The guest used the release kernel from
`2d8498bed484a49c0c51db36a5b56cbceb31c758` with SHA-256
`11f43c9d5b68a5f0a85076d40484e15d8056690c1f86ce09fe6a3c731ea6a735`.
The SDK tree SHA-256 was
`50e0e6cab27fa7cc3b921e984eda877213e907c32b279650852edb6e5ba15b96`.

The controller used source revision `1b3143227cc5f161e1e2bb286bb3aa1e1b7157c2`
with the retained fixture patch. Independent readback of the boot ISO matched
the kernel, fixture init, qualifier, Go and musl inputs byte for byte. The
controller, source and input pins, ISO, receipts and serial log are retained
under `/Users/alex/.local/state/vinix/section17-go-module.K4mkP0`.
The AArch64 manifest `SHA256SUMS.arm` passed all checks and has SHA-256
`4f443a574c62c458c61ad42bf441f2b27c2a50c66d9852aee6c0073b49d57622`.

## 7 December 2026 x86-64 attempt

The Vinix guest booted under QEMU 11.1.3 TCG and passed the baseline account,
job and build checks. It completed the Go 1.27.4 version step and started
qualification in the first workspace. The 900-second guest deadline expired
before that workspace produced a receipt.

The tested kernel came from `4c53fc9c383982d78a559a64872101225b9cdec4` and
had SHA-256
`e74b2e9b8822074e3fe00f4c7b545bbed409d75abc96ffdecd5b27ef7854bdf2`.
The x86-64 ISO readback matched the kernel, fixture init, qualifier, Go and
musl inputs. The same evidence directory holds the failing receipt,
transcript and `SHA256SUMS.x86-timeout` manifest, with manifest SHA-256
`f09913f69866497e68b4209afde4c590a81aa7f92f989e8f6c52cdf0f68625e4`.

A four-vCPU replay used the same native binaries and byte-identical build
plan with a longer host deadline. The module graph and vet completed in the
first workspace. The 600-second command deadline terminated `go test` while
the Go compiler was building `go/ast` and `encoding/json/v2`. The controller
retained both the incomplete build receipt and the command logs under
`/Users/alex/.local/state/vinix/sec17-go-x86.mkfVlg`. The verified manifest
`SHA256SUMS` has SHA-256
`0a046a1e7b672442324c0ba3b22d2d40b89302925a85c7d5bc9061821efdb0d6`.

## 7 December 2026 x86-64 qualification

Go 1.27.4 passed in two fresh UID/GID 1000 workspaces on Vinix x86-64 under
QEMU 11.1.3 TCG with four vCPUs and no network interface. The controller
verified all 19 receipts. The serial log records the resolved dependency,
both tests passing, and the expected application readback in each workspace.

| Artifact | SHA-256 |
| --- | --- |
| Application | `1bc84fc9e09878e4cd118051a0cf67d189a23b109d96fcc118082525d88b3a2c` |
| Main `go.mod` | `abd5462fa010f2d346ddb0d3c52e39c18fc69d6035b7c1e98dd3b03aff04187e` |
| Dependency `go.mod` | `d3f47faa06d72a526bcbc91fe2f5d40da4bc5ed588a74a83e17d81f9347cd820` |
| `project.data` containing `42` | `73475cb40a568e8da8a045ced110137e159f890ac4da883b6b17dc651b3a8049` |

The Go Linux AMD64 archive matched the publisher's SHA-256
`7226736c2339719cda28fbf3a54d71aa63bcefe376e98cef00034268dab24840`.
The verified SDK and runtime tree SHA-256 values were
`f818f99607a7b3c11e9f8ff1f11d930bc0f4015e317c74d6498777d451f1ed31` and
`e2ed051512b0628d2a3b643305ab6f5b85fca3ddf5e15136512a9c5463e8ad66`.
The guest reused the kernel pinned in the earlier x86-64 attempt.

The controller used source revision `a0d7291794b69f77a59ac4adb747fd88f389ce27`
with the retained controller and qualifier patch. Independent ISO readback
matched the kernel, fixture init, `vinix-build`, qualifier, Go and musl inputs.
The input pins, ISO, receipts and transcripts are retained under
`/Users/alex/.local/state/vinix/sec17-go-x86-final.mXyjEg`. The verified
manifest `SHA256SUMS` has SHA-256
`c1e144af4625523b86fc6b0bb9515cf61e429d07e30010441112b305cd7e4815`.
