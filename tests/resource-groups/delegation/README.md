# Native cgroup delegation

Build both kernels in isolated worktrees and run each fixture from the
checkout. The hardware-platform harness boots an isolated guest with
networking disabled and a disposable cgroup hierarchy.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/resource-groups/delegation/run.v \
  --arch aarch64 --kernel /path/to/arm/kernel/bin/vinix --scenario delegation \
  --state-dir /external/cgroup-delegation-arm
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/resource-groups/delegation/run.v \
  --arch x86_64 --kernel /path/to/x86/kernel/bin/vinix --scenario delegation \
  --state-dir /external/cgroup-delegation-x86
```

The administrator grants directory and membership control to UID 1000 under
two independent groups. The worker creates subgroups with setgid ownership,
enables the PID controller, and checks membership and task admission through
migration, `fork`, and direct `clone3` placement. Leaf and ancestor
ceilings each refuse an extra task with `EAGAIN`. Task charges return to zero
after the workers exit. Removing an individual membership file returns
`EPERM`.

The fixture requires `EACCES` for placement across the two delegation
boundaries and after a credential change through an inherited membership
descriptor. It requires `ENOENT` when targeting a removed group through an
open directory descriptor. A privileged process in a scoped cgroup namespace
also receives `EACCES` for attempts to use inherited descriptors outside
that namespace. The fixture verifies membership after the denials.

## 8 December 2026 qualification

Isolated kernels built from `9dcbb2088` with the delegation change passed
the fixture on AArch64 and x86-64. The stopped boot media contained the
exact built kernel and fixture executable on each architecture. Both
native resource-group acceptance suites passed with zero change in all
measured slab classes, and signed stock `runc` passed the device policy
lifecycle on each architecture. The two controller and creator-budget
host tests passed.

The exact kernels, boot media, serial logs and input manifests are in
`~/.local/state/vinix/section17-delegation.nZNmWs/delegation.tar.zst`.
The archive SHA-256 is
`36d0ab48e0db611ff4606dfe12409392e531196cb64faaeed94be67fe54047e9`.
Extracting the archive reproduced the files in `SHA256SUMS.raw`.
