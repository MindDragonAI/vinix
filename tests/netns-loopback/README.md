# Private network namespace loopback

A new network namespace starts with `lo` down and no configured address.
Route netlink supports bringing `lo` up and down and adding or deleting its
host-scoped `127.0.0.1/8` address. Bringing the link up configures loopback
addresses. Bringing it down retains the IPv4 configuration. Requesting the
same up state again preserves an explicit IPv4 deletion. `RTM_GETLINK`,
`RTM_GETADDR` and the interface ioctls describe that namespace's state.

A route socket keeps its network namespace through descriptor inheritance
and a later `unshare`. Link and address changes require `CAP_NET_ADMIN`
over the socket's namespace at both open and send. The operation works
before the new user namespace's ID maps are written, as in bubblewrap.
Vinix publishes the change only after any reply fits in the socket queue.

A private network namespace supports IPv4 UDP through loopback when the
link is up and has an IPv4 address. IPv6 UDP uses `::1` whenever the link
is up, including after the IPv4 address is removed. Private IPv6 sockets
default to IPv6-only. Setting `IPV6_V6ONLY=0` before explicit or automatic
binding enables IPv4-mapped IPv6 addresses for private loopback UDP. A
dual-stack wildcard bind reserves the port for IPv4 and IPv6. Binds to
`::1` and to mapped addresses reserve the port only for their respective
family and address. IPv6 sockets report IPv4 peers as mapped `sockaddr_in6`
addresses. Each namespace selects its own ephemeral ports. A UDP socket
stays with the namespace where it opened across descriptor inheritance
and `unshare`.
`SIOCSIFFLAGS` on that socket can set loopback's up flag when the caller
has `CAP_NET_ADMIN` over the socket's namespace.
The receive queue accounts for both datagram bytes and allocator rounding.

Private IPv4 and IPv6 TCP support loopback binds, listeners, byte streams
and per-direction shutdown. New connections require the loopback link up.
IPv4 also requires an IPv4 address. IPv6 TCP defaults to `IPV6_V6ONLY=1`.
Set `IPV6_V6ONLY=0` before binding to connect to mapped IPv4 loopback
addresses and to accept IPv4 clients on a dual-stack wildcard listener.
An IPv6-only wildcard reserves its port independently from IPv4. A
dual-stack `::` bind reserves the port for both families, while a specific
bind reserves its address in the corresponding family. A native `::1`
bind fixes the socket to IPv6-only. Mapped connections use IPv4 loopback
routing and preserve the socket families in accepted and connected names.
TCP sockets retain their creation namespace through descriptor inheritance
and `unshare`. The same local listening port can serve independently in
the initial namespace and in separate private namespaces.

Each direction has a 16 KiB buffer allocated on the first write. The
listener queues at most 32 connections. A connection attempt to a full
listener returns `ECONNREFUSED`. A nonblocking write to a full stream
returns `EAGAIN`, and a read that frees space restores writable readiness.
Write shutdown preserves queued bytes through EOF and keeps the reverse
direction open. Closing a listener with unaccepted connections resets
them and releases their storage. Receives support `MSG_DONTWAIT`,
`MSG_PEEK` and `MSG_WAITALL`. A wait-all peek is limited to the available
buffer capacity.

`/proc/net/tcp` and `/proc/net/tcp6` capture their network view when
opened. Duplicated and inherited descriptions retain the same view after
`unshare`. Reads from the beginning refresh the rows in that view.
Private rows report listeners and connected sockets with their inode,
owner, endpoints, state and queued receive bytes. Each socket appears in
the table for its own address family. IPv4 connections on IPv6 sockets
appear once in `tcp6` with mapped addresses. Queued server endpoints
enter the inventory when taken by accept.

`SO_REUSEADDR`, `TCP_NODELAY`, port sharing, TCP TIME_WAIT, external
routing, multicast and veth remain open.

[Linux loopback device initialization](https://codebrowser.dev/linux/linux/drivers/net/loopback.c.html#loopback_net_init)
[Linux IPv4 loopback address configuration](https://codebrowser.dev/linux/linux/net/ipv4/devinet.c.html#L1610)
[Linux netlink capabilities](https://codebrowser.dev/linux/linux/net/netlink/af_netlink.c.html#__netlink_ns_capable)
[Linux UDP socket behavior](https://man7.org/linux/man-pages/man7/udp.7.html)
[Linux dual-stack option](https://man7.org/linux/man-pages/man2/IPV6_V6ONLY.2const.html)
[Linux IPv6 socket options](https://github.com/torvalds/linux/blob/master/net/ipv6/ipv6_sockglue.c)
[Linux interface ioctls](https://man7.org/linux/man-pages/man7/netdevice.7.html)

Build each kernel in an isolated worktree. Run the native fixture with fresh
state directories. It drops to UID/GID 1000 before creating the two private
namespaces. The Linux control runs the same fixture ELF as `/sbin/init` with
`--reference` on a disposable root. The initramfs reference uses the same
ELF as `/init` with `rdinit=/init -- --reference` on the command line.

```sh
v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/netns-loopback/run.v --arch aarch64 --kernel /path/to/arm/kernel/bin/vinix \
  --state-dir /external/loopback-arm

v -cc cc -path '@vlib|@vmodules|tests/hardware-platform' run \
  tests/netns-loopback/run.v --arch x86_64 --kernel /path/to/x86/kernel/bin/vinix \
  --state-dir /external/loopback-x86

v -cc cc run tests/netns-loopback/slab-retention.v \
  /external/loopback-arm/netns-loopback/serial.log \
  /external/loopback-x86/netns-loopback/serial.log
```

## 8 December 2026 qualification

AArch64 HVF and x86-64 TCG passed address setup before ID mapping, link
changes, IPv4 deletion and readback, descriptor ownership across `unshare`,
opener and sender capability checks, and rollback when the reply queue was
full. Ubuntu Linux `6.8.0-147-generic` passed the common checks with the
same AArch64 fixture ELF. Both native user-namespace suites also passed
their 100-cycle storage check. The kernel allocation scan matched all 201
baseline file and allocation-kind counts and its 164 existing exceptions.

Independent readback matched the native kernels and fixtures, the Linux
control fixture, and both user-namespace regression fixtures. The archive
under `~/.local/state/vinix/section17-netns-loopback.4a9hr1` records the
tested patch against `d4ab3a7b5` and reproduces all 23 boot-media and log
entries. Its 20-entry `SHA256SUMS` digest is
`a6eb1ba0bc8b00d5611ec10488e1a2f94c49394d986d30b56d65a8ee27fb404c`.

The signed stock rootless `crun` replay passed create, state, forced delete
and run on the same native kernels. Independent boot-media readback matched
each kernel, runtime, fixture and OCI configuration. The eight-entry
`OCI-SHA256SUMS` in the same audit directory has digest
`9ee45c859b28063710ebd7b2b6562840819c618945ef4a2b1e3f37f041874701`.

## Private IPv4 UDP qualification

AArch64 HVF and x86-64 TCG verified same-port isolation among the host and
two private namespaces, descriptor ownership, connected peer filtering,
empty records, truncated reads and the 65,507-byte IPv4 UDP payload limit.
Once the receive queue reached its allocation budget, it preserved the
queued records and accepted new records after draining. Ubuntu Linux
`6.8.0-147-generic` passed the common checks with the identical AArch64
fixture ELF.

Both native kernels passed two 200-cycle UDP open, send and close loops.
Every slab class kept its live object count. Large allocation pages and
the write-after-free counter also stayed flat. The 1,536-byte class kept
one additional backing page after the first loop and stayed flat after the
second. Both kernels passed the user-namespace regression, including its
100-cycle check, and signed stock rootless `crun` passed create, state,
forced delete and run. The allocation scan matched all 201 baseline counts
and 164 pre-existing allowlist exceptions.

Stopped media readback matched both native kernels, both UDP fixtures,
the Linux fixture, the rootless `crun` configuration and runtime, and the
user-namespace regression fixtures. The archive at
`~/.local/state/vinix/section17-private-ipv4-udp.Wo42eI` records the tested
patch against `7ae2dc479`. Extracting `qualification.tar.zst` reproduced all
83 entries in `contents.sha256`. The `SHA256SUMS` digest is
`d3e23a57f3127da7a0c6ddfb7f209b73834616958db932211439e459fe42158c`.

## Private IPv6 UDP qualification

AArch64 HVF and x86-64 TCG verified `::1` delivery and address reporting,
IPv6 UDP availability after a link change, and delivery after the IPv4
address was removed. The host and both private namespaces used the same
UDP port in both address families. Each private socket reused its
creation namespace after `unshare`. The fixture verified wildcard binds,
connected sender and receiver addresses, refusal of IPv4-mapped and
non-loopback destinations, and the 65,527-byte IPv6 UDP payload limit.
The exact fixture ELFs passed the common cases on the matching Alpine
Linux 6.12.51 kernels with `IPV6_V6ONLY` explicitly enabled.

Both Vinix kernels passed signed stock rootless `crun` create, state,
forced delete and run. The two native churn batches each included 100
IPv4 and 100 IPv6 exchanges with queued records remaining at close. Live
slab objects, large allocation pages and the write-after-free counter
stayed flat. The allocation scan matched all 201 baseline counts and
164 pre-existing allowlist exceptions.

Stopped media readback matched both kernels, both fixture ELFs and the
rootless `crun` runtime and bundle. The Linux initramfs readbacks matched
the same fixture ELFs. The evidence under
`~/.local/state/vinix/section17-private-ipv6-udp.J4T4GW` records the source
patch against `293c64e1c`. Extracting `qualification.tar.zst` reproduced all
56 entries in `contents.sha256`. The `SHA256SUMS` digest is
`441ccfc82518697d93bc390dbbdc384bb8ea5e0928d217ee37b7c8e16be7b673`.

## Private dual-stack UDP qualification

AArch64 HVF and x86-64 TCG passed wildcard and specific-address bind
conflicts in both families. The same dual-stack socket received native
IPv6 and IPv4 UDP and reported the corresponding source addresses and
ports. A socket bound to `::ffff:127.0.0.2` sent from that exact IPv4
address. Connected mapped traffic observed the 65,507-byte IPv4 payload
limit. An inherited dual-stack descriptor kept using its original private
namespace. Mapped non-loopback addresses were rejected, and a mapped
send to a host-only port left the inherited host socket empty. Alpine
Linux 6.12.51 passed the same cases with the identical fixture ELFs and
explicit settings for both `IPV6_V6ONLY` modes. The earlier Vinix AArch64
kernel returned `EOPNOTSUPP` when the fixture tried to enable dual stack.

Signed stock rootless `crun` passed create, state, forced delete and run
on both kernels. Each 200-cycle churn batch included 50 mapped-address
exchanges with unread datagrams left at close. Live slab objects, large
allocation pages and writes after free stayed flat on both architectures.
The allocation scan matched 201 baseline counts and 164 existing
allowlist exceptions.

Stopped media readback matched both kernels, both native and reference
fixture ELFs, and the rootless `crun` runtimes and bundles. The archive
under `~/.local/state/vinix/section17-dual-stack-udp.1ZjGdz` records the
tested source patch against `9c066de12`. Extracting `qualification.tar.zst`
reproduced all 50 entries in `contents.sha256`. The `SHA256SUMS` digest is
`6f0360739d6800cafdb875e879bd992804ec64f22a948aecf789f2e07de00410`.

## Private IPv4 TCP qualification

AArch64 HVF and x86-64 TCG verified private listeners on the same port as
the host and as each other, creation-namespace ownership across `unshare`,
exact local and peer names, and isolation from the host-only listener.
Both kernels passed half-close and EOF, file reads and writes, and a
blocking `MSG_WAITALL` read concurrent with a write through the same open
file. The exact fixture ELFs passed these common cases on AArch64 Alpine
Linux 6.12.51-0-lts and x86-64 Alpine Linux 6.12.51-0-virt.

Both Vinix kernels verified queue wraparound, backpressure and writable
poll recovery. They refused a connection when the listener was full,
reported EOF to an accepted socket after the connecting descriptor closed,
and reset the connecting endpoint when the listener closed with an
unaccepted child or when accept failed with `EMFILE`. Both measured
200-cycle batches left live slab counts, large allocation pages and
writes after free flat on each architecture. The UDP regression and its
retention checks passed. The allocation scan matched 201 baseline counts
and 164 existing exceptions.

Stopped boot media readbacks matched each kernel and fixture ELF. The
x86-64 ISO initramfs preserved the original tar entries and appended its
image marker. Both Linux initramfs readbacks matched the native fixture
ELFs. The archive under
`~/.local/state/vinix/section17-private-ipv4-tcp.X2cjPt` records the source
patch against `78a874f18`. Extracting `qualification.tar.zst` reproduced
all 60 entries in `contents.sha256`. The `SHA256SUMS` digest is
`de665c0af6f368802a41da53d290b52d6a1939297fab3c8151d98ca324eaa2f6`.

## Private TCP procfs qualification

On both Vinix architectures, initial and private listeners used one port
while each open `/proc/net/tcp` showed only its opener's namespace. The
fixture read the files in 53-byte pieces, inherited a private view across
`unshare`, and retained it through `dup` and `fork`. It matched listener
and connected rows to live socket inode numbers, mapped owners, endpoint
names and receive queue sizes. A listener remained visible until its last
descriptor closed. A rejected accept left only the original inode set
and reported the surviving client as closed after the reset was consumed.

The exact fixture ELFs passed the common checks on Alpine Linux
6.12.51-0-lts and 6.12.51-0-virt. Native UDP and TCP regression checks
left all measured live slab classes, large pages and writes after free
flat. The kernel allocation scan retained the prior 201 counts and 164
exceptions.

Stopped boot media matched both kernels and native fixture ELFs. The Linux
initramfs readbacks matched those same fixture ELFs. The archive under
`~/.local/state/vinix/section17-private-tcp-inventory.AlnOsV` records the
source patch against `2a5532edf`. Extracting `qualification.tar.zst`
reproduced all 60 entries in `contents.sha256`. The `SHA256SUMS` digest is
`8a43e346651ff35961e3098b4df415aed57970bd3e490fb888c51b6a787e38a5`.
