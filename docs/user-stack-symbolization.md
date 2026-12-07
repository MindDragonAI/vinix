# Symbolize a user stack offline

`vinix-stack-symbolize` resolves instruction addresses from a private stack,
observation, crash or stack capture report using the corresponding maps and
exact ELF objects. Run it on a trusted macOS or Linux workstation with the V
compiler. It reads evidence files and writes a private JSON report to standard
output. [Collect a stack sample](system-diagnostics.md#sample-a-user-stack)

## Identify threads in a persistent wait

Run `vinix-admin diagnostics hang-report PID SECONDS` or
`vinix-diagnostics hang-report PID SECONDS` under an account that can inspect
the process. The collector takes an initial sample and one more per second
for 1 to 10 seconds. It checks a fixed inventory of up to 128 threads and
refuses to print a report if it observes changed membership, task replacement
or revoked inspection permission.

```sh
umask 077
vinix-admin diagnostics hang-report "$pid" 5 > hang-report.json
```

The private JSON report records the boot ID, process accounting ID, PID,
sample count, thread count and a list of stable waits ordered by TID. Each
entry identifies a thread that was sleeping with the same known syscall
number at every sample. A listed thread can wake or enter the same syscall
again between samples. Use its TID with `capture-stack` to examine the waiting
code.

### 8 December 2026 hang report qualification

The direct and administrative commands returned identical reports from
UID/GID 1000 on AArch64 HVF and x86-64 TCG in QEMU 11.1.3. The report matched
the process and boot identities and identified both the worker blocked in
`read` and the leader waiting in `futex`. Revoking dumpability or exiting the
worker during collection produced an error with empty standard output.

The replays used the combined kernels at
`300680cd6a526c128f39afe1dedbc82c1ba2d5b5`. The tested userland is that base
plus `tested-source.patch`. Reports, binaries, serial logs and kernel
checksums are in `~/.local/state/vinix/section17-hang.g0IEh0`. All 30 entries
in `SHA256SUMS` verified. The manifest SHA-256 is
`cb2c6a7aa7728efe71341edd2b0136cbc321968c635ff23d0b232ceee6da30a9`.

## Capture a task and its mappings together

Run `capture-stack` in Vinix with credentials that can inspect the task. It
takes an initial stack and syscall sample and repeats the sample once per
second for 1 to 30 seconds. Add `--thread TID` after the process ID to select
one thread. The command records the boot ID, process accounting ID and up to
2 MiB of `/proc/PID/maps` in the same private JSON report. It checks the
mappings after each sample and refuses to print a report if a check detects
changed maps, a replaced task or revoked access. Mapping changes that reverse
between reads can go undetected. Preserve the ELF bytes for the mapped
executables and libraries at capture time.

```sh
umask 077
vinix-admin diagnostics capture-stack "$pid" 5 > stack-capture.json
sha256sum stack-capture.json application.elf
```

Both `vinix-admin diagnostics capture-stack` and `vinix-diagnostics
capture-stack` use the calling account's task inspection permissions.

On the workstation, give the symbolizer the capture and ELF digests and the
path as it appears inside Vinix. `--captured-maps` uses the maps in the capture.
Use `--observation` to see every sample or `--profile` for counts of repeated
stacks and locations. Both reports carry the boot and accounting IDs and the
SHA-256 digests of the complete capture and decoded maps.

```sh
/tmp/vinix-stack-symbolize --profile --captured-maps --source-lines \
  stack-capture.json "$CAPTURE_SHA256" /opt/work/application \
  application.elf "$ELF_SHA256" > stack-profile.json
```

### Stack capture qualification

On 7 December 2026, ordinary UID/GID 1000 fixtures passed under AArch64 HVF
and x86-64 TCG in QEMU 11.1.3. The collector's embedded maps matched the
independently read maps byte for byte. The boot and accounting IDs matched
the guest values, and the offline reports matched the separately captured
stack and source locations. Changing the target mappings or clearing its
dumpability during capture refused the report with empty standard output.
The symbolizer refused a mismatched capture digest. Four host symbolizer
test files passed with AddressSanitizer and UndefinedBehaviorSanitizer.

The source base was `1b3143227cc5f161e1e2bb286bb3aa1e1b7157c2` plus the
archived capture patch. The QEMU runs reused the architecture-matched
kernels from the retained crash qualification. The patch, kernel pins,
tool versions, guest and host logs, and SHA-256 manifest are in
`~/.local/state/vinix/section17-stack-capture.cWM5Ax`. All 84 checksums verified.
The manifest SHA-256 is
`d940600a3cd6e3834be18aef3983f0621730984a98ed5218507d0b5a682c2343`.

### Administrative stack capture qualification

Revision `6f0b8bf3c` passed eight native test files, including routing and
argument validation. Five focused test files also passed with
AddressSanitizer and UndefinedBehaviorSanitizer.

AArch64 HVF and x86-64 TCG guests used UID and GID 1000. The administrative
command captured the process with the default target and with an explicit
`--thread` selection of its leader. Both matched the direct capture's identities,
independently read maps, symbolized frames, and profile. When the target
changed its mappings or cleared dumpability, the administrative command
returned an error with empty standard output.

The retained archive restored all 143 typed entries. It is stored at
`~/.local/state/vinix/section18-admin-capture.R9yKk7/admin-stack-capture.tar.gz`
with SHA-256 `a434fd4b0351607be2813e05acfad987f8c79f754230399461567061de3985b3`.

### Non-leader thread capture qualification

Revision `51074b208` passed on AArch64 HVF and x86-64 TCG under QEMU as UID
and GID 1000. A blocked `pthread` had a distinct TID and a call chain through
`stack_fixture_worker`. Administrative capture matched the independently
read process mappings and raw stack, and offline symbolization and profiling
preserved the boot ID, process accounting ID, PID, TID, and worker frames.
The AArch64 fixture retains leaf frame pointers so the unwind includes the
worker caller.

The guests rejected the live worker TID paired with a different process.
After the first sample they separately verified empty standard output when
the worker disabled dumpability or exited with its leader still alive.
Four native symbolizer test files passed normally and with AddressSanitizer
and UndefinedBehaviorSanitizer.

The archive at `~/.local/state/vinix/section18-worker-capture.L1FS00/worker-stack-capture.tar.gz`
restored all 170 typed entries and has SHA-256
`ba7d7ab34db388159873df5f20a9252cb1b51a8ab1306d478ccf52287810a884`.

## Collect and verify the input

Capture the stack and maps while the same process is blocked, with the
credentials that already allow inspection. Check the process identity and
compare the maps immediately before and after the sample. If the process or
mappings change, take a fresh sample. Preserve the original mapped executable
and library bytes from that process incarnation. Keep the evidence private
because it contains runtime addresses and can include mapping paths.

```sh
umask 077
cat "/proc/$pid/maps" > maps.before
vinix-diagnostics stack "$pid" > stack.json
cat "/proc/$pid/maps" > maps
cmp maps.before maps && sha256sum stack.json maps application.elf
```

In this example, `application.elf` is the preserved ELF that provided a
mapping such as `/opt/work/application` in the recorded maps file. Record
its digest alongside the capture. A matching hash proves the tool read
the pinned bytes. Determining which ELF the process loaded and whether
the files describe the same process incarnation requires capture evidence
from the operator. A hash calculated later for an unrelated ELF cannot
establish that relationship.

## Resolve the captured addresses

```sh
v -cc cc -o /tmp/vinix-stack-symbolize tools/user-stack-symbolize
/tmp/vinix-stack-symbolize stack.json "$STACK_SHA256" maps "$MAPS_SHA256" \
  /opt/work/application application.elf "$ELF_SHA256" > symbolized.json
```

Supply each additional object as another `MAPPED_PATH ELF ELF_SHA256`
group. The tool accepts up to 16 groups and processes the original stack in
order. Supply the mapped path verbatim from the capture. The tool checks
that each selected path has a single device and inode identity among its
executable mappings. It checks each SHA-256 over the same bytes it parses.
Input files must be regular and their final path components must be direct
files. The size limits are 4 KiB for the stack, 2 MiB for maps, and 128 MiB
for each object.

Each frame reports the original runtime address and a status. A resolved
frame adds the ELF digest, link-time address, function name and offset
within the function. The tool preserves the exact supplied addresses.
A saved return address can point to the instruction after the call.
`object_missing` means there is a named executable mapping without a
supplied ELF. `unmapped` covers anonymous, deleted, or unavailable mappings.
`symbol_missing` means a verified load address has no covering function
symbol in the supplied object. Conflicting load or function ranges refuse
the report.

The tool supports Vinix AArch64 and x86-64 little-endian ELF64 executables
and shared objects. It uses the executable `PT_LOAD` file offset and virtual
address to handle position-independent binaries. It reads nonempty function
ranges from the ELF's symbol tables. Build with function symbols for the
best coverage.

## Resolve a task observation

Capture maps around the full observation and use a single observation only
when the task's executable mappings stayed stable throughout the interval.
Matching endpoint snapshots cannot establish whether a mapping changed and
then returned to its original state. A blocked task with stable mappings is
a suitable target.

```sh
umask 077
cat "/proc/$pid/maps" > maps.before
vinix-diagnostics observe "$pid" 5 --stack > observation.json
cat "/proc/$pid/maps" > maps
cmp maps.before maps && sha256sum observation.json maps application.elf
```

On the workstation, pass the digest of the complete observation and the
same map and ELF pins used for a standalone capture.

```sh
/tmp/vinix-stack-symbolize --observation observation.json "$OBSERVATION_SHA256" \
  maps "$MAPS_SHA256" /opt/work/application application.elf "$ELF_SHA256" \
  > symbolized-observation.json
```

The version 1 report includes `pid`, `tid`, `observation_sha256`,
`maps_sha256` and `samples`. Each sample preserves the recorded `elapsed_ms`,
stack `status` and frame order. `running` and `unavailable` carry empty frame
arrays. The tool accepts a report of up to 32 KiB with 2 to 31 ordered samples
of the same task, each with a stack of up to 16 addresses. Add
`--source-lines` to resolve source locations across the observation.

## Profile the captured stacks

Use `--profile` with the same observation, maps and ELF pins to count repeated
stacks and see where a task was blocked.

```sh
/tmp/vinix-stack-symbolize --profile observation.json "$OBSERVATION_SHA256" \
  maps "$MAPS_SHA256" /opt/work/application application.elf "$ELF_SHA256" \
  > stack-profile.json
```

The report records the task identity and both evidence digests. It counts
`sampled`, `running` and `unavailable` observations separately. Each stack
keeps the original leaf-first order and has a count. For each location,
`leaf` counts samples whose saved instruction belongs there and
`inclusive` counts samples with that location anywhere in the stack.
Repeated frames, including recursion, contribute once per sample to
`inclusive`. Stacks and locations appear in first-observed order.

Locations resolved to a function are grouped by the ELF digest and the
function's starting object address. A pinned object with no covering
function uses the instruction's object address. A frame without a pinned
object keeps its recorded runtime address and resolution status.
`--profile --source-lines` further distinguishes source file, line and
column when present.

Each capture carries equal weight. This measures how often a blocked stack
was observed during the capture. CPU execution time, runnable code and
hardware events are outside this profile. Keep the output private alongside
the observation.

### Blocked-stack profile qualification

On 2 December 2026, QEMU 11.1.3 captured two samples of the same pipe-blocked
PIE task on AArch64 HVF and x86-64 TCG. Each report grouped them into one stack
with count two and attributed both samples to `stack_fixture_block` as the leaf.
The controller verified the task identity, evidence pins and source location.
An additional x86-64 invocation grouped by function, and a changed
observation digest returned an error. All three V test files passed under
AddressSanitizer and UndefinedBehaviorSanitizer.

The guest collector was built from committed revision `72327e343` in an
isolated checkout. The two initial compilation attempts against the shared
checkout are retained alongside the passing runs. All 73 checksums in
`~/.local/state/vinix/section17-stack-profile-20261202/SHA256SUMS` verified.
The manifest SHA-256 is
`929a685ac8fd0d17534e93a28ed1967690acfe15378ebb64a3a97161532a32a4`.

## Resolve a retained crash stack

Preserve `/proc/PID/status`, `/proc/PID/maps`, the running boot ID, and the
exact mapped ELF files while the process is still alive. Use the
`VinixAccountingId` field in the saved status to choose its crash record,
since Vinix can reuse a PID. Collect `vinix-diagnostics crashes` on the same
boot after the fault. Use the saved maps only when the executable mappings
stayed stable from capture to the fault. Keep both the input and resolved
reports private. [Retained crash collection](system-diagnostics.md#read-retained-user-crash-stacks)

```sh
umask 077
cat "/proc/$pid/status" > status
cat "/proc/$pid/maps" > maps
cat /proc/sys/kernel/random/boot_id > boot-id

# After the fault, confirm the boot ID is unchanged before collecting the report.
cmp boot-id /proc/sys/kernel/random/boot_id && vinix-diagnostics crashes > crashes.json
accounting_id=$(awk '/^VinixAccountingId:/ { print $2 }' status)
sha256sum crashes.json maps application.elf

/tmp/vinix-stack-symbolize --crash "$accounting_id" --source-lines \
  crashes.json "$CRASHES_SHA256" maps "$MAPS_SHA256" \
  /opt/work/application application.elf "$ELF_SHA256" > symbolized-crash.json
```

The tool accepts up to 256 records in a 128 KiB report. It resolves the
selected record and preserves its PID, decimal accounting ID, uptime in
milliseconds, signal and frame order. The version 1 output includes the
crash report and maps digests. It returns an error if the accounting ID
is missing or appears more than once. The accounting ID is boot-local, so
preserve the recorded boot ID alongside the inputs.

## Resolve source lines

Compile with debug information and retain the original ELF. Add
`--source-lines` to resolve the same link-time addresses through the object's
embedded DWARF 4 or 5 line table.

```sh
/tmp/vinix-stack-symbolize --source-lines stack.json "$STACK_SHA256" maps "$MAPS_SHA256" \
  /opt/work/application application.elf "$ELF_SHA256" > symbolized.json
```

A frame with a covering line record adds a `source` object with `file`, `line`
and `column`. Column zero indicates an unspecified column. The object is also
available for frames with a missing function symbol. The source path comes
from the pinned object's debug sections. A path in an older line table can
be relative to its compilation directory. Treat these paths as private
diagnostic data.

The reader supports uncompressed embedded line tables on both target
architectures. It bounds the table to 32 MiB and the decoded reference and
display paths to 8 MiB per ELF. Missing tables or line records leave the source
field empty. Malformed supported tables and conflicting source locations
refuse the report. Inline call chains, external debug files and compressed
sections remain outside this lookup.

## Qualification

The native V tests cover stack status and bounds, mapping errors and
identity collisions, aligned relocation against ELF segment offsets,
fixed-address executables and malformed symbol names.

```sh
v -cc cc test tools/user-stack-symbolize
v -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/user-stack-symbolize/run.v aarch64 /path/to/kernel \
  /tmp/vinix-stack-symbolize /path/to/new-state-dir
```

Use `x86_64` with the matching kernel for the x86-64 fixture. The guest runner
requires a kernel with user-stack sampling and retained crash stacks, plus the
hardware test cross toolchain for the selected target. It builds a PIE with
frame pointers, captures stable maps around a real pipe-blocked stack and a
two-sample observation, then releases the same process to execute a known
faulting instruction. The host checks function names, source lines, crash
identity and changed digest refusals.
[Hardware test setup](../tests/hardware-platform/README.md)

Revision `0274e296a` passed on AArch64 HVF and x86-64 TCG. Each guest
captured the production stack report and stable maps for a pipe-blocked
PIE process. The host resolved the saved instruction to
`stack_fixture_block` at its link-time address and refused a changed pin
for each input. Six native cases passed with AddressSanitizer and
UndefinedBehaviorSanitizer. The command also linked as an x86-64 musl
executable.

The complete workspaces and tool binaries are in
`~/.local/state/vinix/section18-stack-symbols`. The boot kernels are
retained in `~/.local/state/vinix/section18-managed-dns-final` and pinned
in the stack workspace. The verified sibling `.inventory.json` has SHA-256
`753552fd96acc6d85181babbe3c55645b16bda5519bd2e78c400ba23b2576c20`.

### 2 December 2026 source-line qualification

QEMU 11.1.3 captured a fresh pipe-blocked stack on AArch64 HVF and x86-64
TCG. The host symbolizer resolved the blocked instruction to
`guest.c.v:22:3` from DWARF 5 and `guest.c.v:33:3` from DWARF 4,
respectively. LLVM independently agreed on the file, line and column for
all five resolved frames across the two guests. Each guest also passed
the function-only invocation and all three changed-digest refusals.
The saved x86-64 ELF from the earlier function-only gate returned the
same report with source-line lookup enabled.

Both V test files passed under AddressSanitizer and UndefinedBehaviorSanitizer.
The added cases cover half-open address ranges, repeated address rows,
truncation, oversized operands, conflicting sequences, linker tombstones,
relative directories and the path expansion budget.

The 58-file evidence bundle is retained under
`/Users/alex/.local/state/vinix/section17-dwarf-lines-20261202`.
It includes the captured stacks, pinned fixture ELFs, transcripts,
LLVM results, source patch and compiler and kernel pins. The complete
manifest verified with SHA-256
`99dfdd5dcfe61c58e0831ba007515e0d115cf74e58225cddf954df60a5f1e5b6`.

### Task observation qualification

Revision `604e01c67` passed on QEMU 11.1.3 with AArch64 HVF and x86-64 TCG.
The production collector captured two samples of the same pipe-blocked PIE
task in each guest. The offline report preserved the elapsed times and task
identity. Both samples matched the standalone capture's frame order,
functions and DWARF 5 or 4 source locations. Changed observation, stack,
maps and ELF digests were refused. Reversing the option order returned the
same observation report, and the older AArch64 standalone invocation
produced byte-identical output against the same new capture.

Both native V test files passed with AddressSanitizer and
UndefinedBehaviorSanitizer. The added cases cover sample and frame bounds,
task identity, missing stacks, elapsed times and unordered or repeated
source lookup addresses.

The runtime captures, compiled fixture and tool binaries, serial traces,
input pins and check logs are retained in
`~/.local/state/vinix/section18-stack-observation-20261202`. The verified
sibling `.inventory.json` has SHA-256
`b50aa7468872544152fb49f495a718bfe7f70b10b0cbe936c25a1b916faf8ba7`.

### Retained crash qualification

Revision `474c5fd7b` passed on QEMU 11.1.3 with AArch64 HVF and x86-64 TCG
using the kernels from the [retained syscall-policy crash qualification](system-diagnostics.md#verification).
The controller matched the live accounting ID and PID to the retained crash,
then resolved the first frame to `stack_fixture_crash` at `guest.c.v:88:3`
on AArch64 and `guest.c.v:90:3` on x86-64. LLVM independently matched both
locations and the following resolved frames. The host refused changed
crash-report digests from both guests. The earlier blocked-stack, observation
and profile checks passed on both, and all four host test files passed under
AddressSanitizer and UndefinedBehaviorSanitizer.

The complete evidence is retained in
`~/.local/state/vinix/section17-crash-symbolization.jTp2i0`. The verified
sibling `.inventory.json` has SHA-256
`f1d8ff47aff5397c64c2f32ade7d6e406a94d89e83fdad0889e7b6027930fb0b`.
