// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import encoding.binary
import os
import strconv

#include <alloca.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <poll.h>
#include <sched.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
fn C.alloca(u64) voidptr
fn C._exit(i32)
fn C.reboot(i32) i32
fn C.setgroups(usize, voidptr) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.getuid() u32
fn C.unshare(i32) i32
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.prctl(i32, ...voidptr) i32
fn C.syscall(i64, ...voidptr) i64
fn C.ioctl(i32, u64, ...voidptr) i32
fn C.socket(i32, i32, i32) i32
fn C.bind(i32, voidptr, u32) i32
fn C.connect(i32, voidptr, u32) i32
fn C.listen(i32, i32) i32
fn C.accept4(i32, voidptr, voidptr, i32) i32
fn C.shutdown(i32, i32) i32
fn C.getsockname(i32, voidptr, &u32) i32
fn C.getpeername(i32, voidptr, &u32) i32
fn C.htonl(u32) u32
fn C.htons(u16) u16
fn C.ntohs(u16) u16
fn C.sendto(i32, voidptr, uint, i32, voidptr, u32) i64
fn C.recvfrom(i32, voidptr, uint, i32, voidptr, voidptr) i64
fn C.recvmsg(i32, &C.msghdr, i32) i64
fn C.poll(&C.pollfd, uint, i32) i32
fn C.send(i32, voidptr, usize, i32) i64
fn C.recv(i32, voidptr, usize, i32) i64
fn C.pread(i32, voidptr, uint, i64) i64
fn C.sleep(u32) u32
fn C.getsockopt(i32, i32, i32, voidptr, &u32) i32
fn C.setsockopt(i32, i32, i32, voidptr, u32) i32
fn C.waitpid(i32, &i32, i32) i32
fn C.fcntl(i32, i32, ...voidptr) i32
fn C.pipe(voidptr) i32
fn C.getrlimit(i32, &C.rlimit) i32
fn C.setrlimit(i32, &C.rlimit) i32
fn C.fstat(i32, &C.stat) i32

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const change_link = u16(16)
const query_link = u16(18)
const add_addr = u16(20)
const delete_addr = u16(21)
const query_addr = u16(22)
const ack = u16(4)
const seq = u32(41)
const if_up = u32(1)
const cap_net_admin = u32(1) << 12

struct C.in_addr {
mut:
	s_addr u32
}

struct C.sockaddr_in {
mut:
	sin_family u16
	sin_port   u16
	sin_addr   C.in_addr
}

struct C.in6_addr {
mut:
	s6_addr [16]u8
}

struct C.sockaddr_in6 {
mut:
	sin6_family   u16
	sin6_port     u16
	sin6_addr     C.in6_addr
	sin6_scope_id u32
}

struct C.pollfd {
mut:
	fd      i32
	events  i16
	revents i16
}

struct C.timeval {
	tv_sec i64
	tv_usec i64
}

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

struct C.stat {
mut:
	st_ino u64
	st_uid u32
}

struct TcpInventory {
	host  i32
	first i32
}

struct C.iovec {
	iov_base voidptr
	iov_len  u64
}

struct C.msghdr {
	msg_iov    &C.iovec
	msg_iovlen u64
mut:
	msg_flags i32
}

struct IfQuery {
	name [16]u8 = [u8(`l`), `o`, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
mut:
	data [24]u8
}

fn errnum() i32 { return unsafe { *C.__errno_location() } }

fn report(serial i32, message string) {
	line := message + '\n'
	C.write(serial, line.str, line.len)
}

fn require(ok bool, description string) ! {
	if !ok { return error('${description} (errno ${errnum()})') }
}

fn route_socket() !i32 {
	fd := C.socket(16, C.SOCK_RAW, 0) // AF_NETLINK, NETLINK_ROUTE
	require(fd >= 0, 'NETLINK_ROUTE socket')!
	return fd
}

fn header(kind u16, flags u16, size int) []u8 {
	mut result := []u8{len: size}
	binary.little_endian_put_u32(mut result, u32(size))
	binary.little_endian_put_u16(mut result[4..], kind)
	binary.little_endian_put_u16(mut result[6..], u16(1) | flags) // NLM_F_REQUEST
	binary.little_endian_put_u32(mut result[8..], seq)
	return result
}

fn link_request(kind u16, flags u16) []u8 {
	mut result := header(kind, flags, 32)
	binary.little_endian_put_u32(mut result[20..], 1)
	return result
}

fn push(fd i32, request []u8) ! {
	require(C.send(fd, request.data, request.len, 0) == request.len, 'netlink send')!
}

fn reply(fd i32) ![]u8 {
	mut buffer := []u8{len: 4096}
	n := C.recv(fd, buffer.data, buffer.len, 0)
	require(n >= 16, 'netlink reply header')!
	return buffer[..int(n)]
}

fn check_ack(fd i32, request []u8, code i32) ! {
	push(fd, request)!
	result := reply(fd)!
	require(result.len >= 20 && binary.little_endian_u16(result[4..]) == 2
		&& binary.little_endian_u32(result[8..]) == seq, 'netlink ACK framing')!
	actual := i32(binary.little_endian_u32(result[16..]))
	require(actual == code, 'netlink ACK expected ${code}, got ${actual}')!
}

fn set_link(up bool) []u8 {
	mut request := link_request(change_link, ack)
	binary.little_endian_put_u32(mut request[24..], if up { if_up } else { u32(0) })
	binary.little_endian_put_u32(mut request[28..], if_up)
	return request
}

fn check_flags(fd i32, up bool) ! {
	push(fd, link_request(query_link, 0))!
	result := reply(fd)!
	mut query := IfQuery{}
	require(unsafe { C.ioctl(fd, 0x8913, &query) } == 0, 'SIOCGIFFLAGS on lo')!
	require(result.len >= 32 && binary.little_endian_u16(result[4..]) == change_link
		&& binary.little_endian_u32(result[8..]) == seq
		&& (binary.little_endian_u32(result[24..]) & if_up != 0) == up
		&& (u32(query.data[0]) & if_up != 0) == up, 'lo IFF_UP expected ${up}')!
}

fn set_udp_link(fd i32, up bool, expected_error i32) ! {
	mut request := IfQuery{}
	request.data[0] = if up { u8(if_up) } else { u8(0) }
	result := unsafe { C.ioctl(fd, 0x8914, &request) } // SIOCSIFFLAGS
	if expected_error != 0 {
		require(result == -1 && errnum() == expected_error, 'SIOCSIFFLAGS requires namespace capability')!
	} else {
		require(result == 0, 'set lo IFF_UP on private UDP socket')!
	}
}

fn ipv4_request(kind u16) []u8 {
	flags := if kind == add_addr { ack | 0x600 } else { ack } // NLM_F_CREATE | NLM_F_EXCL
	mut request := header(kind, flags, 40)
	request[16] = 2 // AF_INET
	request[17] = 8 // Prefix length
	request[18] = 0x80 // IFA_F_PERMANENT
	request[19] = 254 // RT_SCOPE_HOST
	binary.little_endian_put_u32(mut request[20..], 1)
	for index, attribute in [u16(2), 1]! {
		start := 24 + 8 * index
		binary.little_endian_put_u16(mut request[start..], 8)
		binary.little_endian_put_u16(mut request[start + 2..], attribute)
		binary.little_endian_put_u32(mut request[start + 4..], 0x0100007f)
	}
	return request
}

fn address_matches(message []u8, family u8) !bool {
	mut attribute := 24
	for attribute + 4 <= message.len {
		len := int(binary.little_endian_u16(message[attribute..]))
		require(len >= 4 && attribute + len <= message.len, 'address attribute framing')!
		kind := binary.little_endian_u16(message[attribute + 2..])
		if kind in [u16(1), 2]! {
			data := message[attribute + 4..attribute + len]
			if family == 2 && len == 8 && message[17] == 8 && binary.little_endian_u32(data) == 0x0100007f {
				return true
			}
			if family == 10 && len == 20 && message[17] == 128
				&& binary.big_endian_u64(data) == 0 && binary.big_endian_u64(data[8..]) == 1 {
				return true
			}
		}
		attribute += (len + 3) & ~3
	}
	return false
}

fn check_address(fd i32, family u8, present bool) ! {
	mut request := header(query_addr, 0x300, 24) // NLM_F_DUMP
	request[16] = family
	push(fd, request)!
	mut found := false
	for _ in 0 .. 4 {
		datagram := reply(fd)!
		mut offset := 0
		for offset + 16 <= datagram.len {
			message := datagram[offset..]
			size := int(binary.little_endian_u32(message))
			require(size >= 16 && size <= message.len && binary.little_endian_u32(message[8..]) == seq,
				'address dump reply framing')!
			kind := binary.little_endian_u16(message[4..])
			if kind == 3 { // NLMSG_DONE
				require(found == present, 'loopback address family ${family} present expected ${present}')!
				return
			}
			require(kind == add_addr && size >= 24 && message[16] == family
				&& binary.little_endian_u32(message[20..]) == 1, 'address dump contains only lo')!
			if address_matches(message[..size], family)! { found = true }
			offset += (size + 3) & ~3
		}
	}
	return error('address dump did not finish')
}

fn write_map(path &char, value string) ! {
	fd := C.open(path, C.O_WRONLY, 0)
	require(fd >= 0, 'open identity map')!
	defer { C.close(fd) }
	require(C.write(fd, value.str, value.len) == value.len, 'write identity map')!
}

fn set_admin(enabled bool) ! {
	mut capheader := [u32(0x20080522), 0]!
	mut caps := [6]u32{}
	require(unsafe { C.syscall(C.SYS_capget, &capheader[0], &caps[0]) } == 0, 'capget')!
	caps[0] = if enabled { caps[0] | cap_net_admin } else { caps[0] & ~cap_net_admin }
	require(unsafe { C.syscall(C.SYS_capset, &capheader[0], &caps[0]) } == 0, 'capset')!
}

fn check_reply_capacity(fd i32) ! {
	mut limit := i32(2048)
	require(unsafe { C.setsockopt(fd, C.SOL_SOCKET, C.SO_RCVBUF, &limit, 4) } == 0, 'set reply capacity')!
	request := link_request(query_link, 0)
	mut queued := 0
	for _ in 0 .. 8 {
		sent := C.send(fd, request.data, request.len, 0)
		if sent < 0 && errnum() == C.ENOBUFS { break }
		require(sent == request.len, 'queue ordinary link read')!
		queued++
	}
	require(queued > 0 && queued < 8, 'fill reply queue')!
	down := set_link(false)
	require(C.send(fd, down.data, down.len, 0) == -1 && errnum() == C.ENOBUFS,
		'reject link change when reply cannot fit')!
	for _ in 0 .. queued { reply(fd)! }
	check_flags(fd, true)!
}

fn udp_socket(protocol i32) !i32 {
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM | C.SOCK_CLOEXEC, protocol)
	require(fd >= 0, 'IPv4 UDP socket')!
	return fd
}

fn udp_loopback(port u16) C.sockaddr_in {
	return C.sockaddr_in{
		sin_family: u16(C.AF_INET)
		sin_port:   port
		sin_addr:   C.in_addr{ s_addr: C.htonl(0x7f000001) }
	}
}

fn udp_name(fd i32, peer bool) !C.sockaddr_in {
	mut address := C.sockaddr_in{}
	mut size := u32(sizeof(C.sockaddr_in))
	result := if peer {
		C.getpeername(fd, voidptr(&address), &size)
	} else {
		C.getsockname(fd, voidptr(&address), &size)
	}
	require(result == 0 && size == sizeof(C.sockaddr_in) && address.sin_family == C.AF_INET,
		'IPv4 socket name')!
	return address
}

fn udp_send(fd i32, address &C.sockaddr_in, data string) i64 {
	return C.sendto(fd, data.str, data.len, 0, voidptr(address), sizeof(C.sockaddr_in))
}

fn udp_readable(fd i32) ! {
	mut pending := C.pollfd{ fd: fd, events: i16(C.POLLIN) }
	require(C.poll(&pending, 1, 1000) == 1 && pending.revents & i16(C.POLLIN) != 0,
		'queued UDP datagram is readable')!
}

fn udp_receive(fd i32, data string) !C.sockaddr_in {
	return udp_receive_from(fd, data, 0x7f000001)
}

fn udp_receive_from(fd i32, data string, host u32) !C.sockaddr_in {
	udp_readable(fd)!
	mut packet := [64]u8{}
	mut source := C.sockaddr_in{}
	mut size := u32(sizeof(C.sockaddr_in))
	n := C.recvfrom(fd, &packet[0], packet.len, C.MSG_DONTWAIT, voidptr(&source), &size)
	require(n == data.len && size == sizeof(C.sockaddr_in) && source.sin_family == C.AF_INET
		&& source.sin_port != 0 && source.sin_addr.s_addr == C.htonl(host),
		'UDP datagram length and loopback source')!
	for index, byte in data {
		require(packet[index] == byte, 'UDP datagram bytes')!
	}
	return source
}

fn udp_empty(fd i32) ! {
	mut byte := u8(0)
	require(C.recv(fd, &byte, 1, C.MSG_DONTWAIT) == -1 && errnum() == C.EAGAIN,
		'UDP receive queue is empty')!
}

fn check_udp_recvmsg(fd i32, message string) ! {
	mut byte := u8(0)
	vector := C.iovec{ iov_base: &byte, iov_len: 1 }
	mut datagram := C.msghdr{ msg_iov: &vector, msg_iovlen: 1 }
	flags := C.MSG_PEEK | C.MSG_DONTWAIT
	require(C.recvmsg(fd, &datagram, flags) == 1 && datagram.msg_flags == C.MSG_TRUNC && byte == message[0],
		'short UDP recvmsg reports bytes copied and output MSG_TRUNC')!
	byte = 0
	datagram.msg_flags = 0
	require(C.recvmsg(fd, &datagram, flags | C.MSG_TRUNC) == message.len && datagram.msg_flags == C.MSG_TRUNC
		&& byte == message[0], 'UDP recvmsg with input MSG_TRUNC reports datagram length')!
}

fn udp_datagrams(receiver i32, sender i32, address &C.sockaddr_in) ! {
	message := 'first namespace'
	require(udp_send(sender, address, message) == message.len, 'send UDP payload')!
	require(udp_send(sender, address, '') == 0, 'send empty UDP datagram')!
	udp_readable(receiver)!
	mut byte := u8(0)
	require(C.recvfrom(receiver, &byte, 1, C.MSG_PEEK | C.MSG_TRUNC | C.MSG_DONTWAIT,
		unsafe { nil }, unsafe { nil }) == message.len && byte == message[0],
		'peek at truncated UDP datagram without consuming it')!
	check_udp_recvmsg(receiver, message)!
	source := udp_receive(receiver, message)!
	local := udp_name(sender, false)!
	require(source.sin_port == local.sin_port, 'UDP sender autobinds to the reported source port')!
	empty_source := udp_receive(receiver, '')!
	require(empty_source.sin_port == local.sin_port, 'empty UDP datagram retains source port')!
	udp_empty(receiver)!
	// A UDP connection chooses a default destination and filters received peers.
	require(C.connect(sender, voidptr(address), sizeof(C.sockaddr_in)) == 0, 'connect UDP sender')!
	peer := udp_name(sender, true)!
	require(peer.sin_port == address.sin_port && peer.sin_addr.s_addr == address.sin_addr.s_addr,
		'connected UDP peer name')!
	require(C.connect(receiver, voidptr(&source), sizeof(C.sockaddr_in)) == 0, 'connect UDP receiver')!
	other := udp_socket(C.IPPROTO_UDP)!
	defer { C.close(other) }
	require(udp_send(other, address, 'wrong peer') == 10, 'send UDP from a different peer')!
	udp_empty(receiver)!
	require(C.write(sender, message.str, message.len) == message.len, 'write connected UDP payload')!
	udp_readable(receiver)!
	mut packet := [64]u8{}
	require(C.read(receiver, &packet[0], packet.len) == message.len, 'read connected UDP payload')!
	for index, expected in message {
		require(packet[index] == expected, 'connected UDP datagram bytes')!
	}
	udp_empty(receiver)!
}

fn udp_queue_limit(receiver i32, sender i32, address &C.sockaddr_in, reference bool) ! {
	maximum := 65507
	buffer := C.alloca(u64(maximum + 1))
	unsafe { C.memset(buffer, `q`, maximum + 1) }
	peer := voidptr(address)
	address_size := u32(sizeof(C.sockaddr_in))
	read_flags := C.MSG_TRUNC | C.MSG_DONTWAIT
	mut byte := u8(0)
	require(C.sendto(sender, buffer, maximum + 1, 0, peer, address_size) == -1
		&& errnum() == C.EMSGSIZE, 'reject a datagram above the IPv4 UDP size limit')!
	require(C.sendto(sender, buffer, maximum, 0, peer, address_size) == maximum,
		'send a maximum-sized UDP datagram')!
	udp_readable(receiver)!
	require(C.recvfrom(receiver, &byte, 1, read_flags, unsafe { nil }, unsafe { nil }) == maximum
		&& byte == `q`, 'receive a maximum-sized UDP datagram')!
	if reference { return }
	// Each of these allocations crosses a small-object size boundary. With
	// the metadata page counted the 128 KiB reservation fills first.
	packet_size := $if arm64 { 13000 } $else { 2100 }
	expected := $if arm64 { 4 } $else { 16 }
	for _ in 0 .. 32 {
		require(C.sendto(sender, buffer, packet_size, 0, peer, address_size) == packet_size,
			'UDP send succeeds when a full receive queue drops the datagram')!
	}
	for _ in 0 .. expected {
		require(C.recvfrom(receiver, &byte, 1, read_flags, unsafe { nil }, unsafe { nil }) == packet_size,
			'read every admitted UDP datagram')!
	}
	udp_empty(receiver)!
	require(udp_send(sender, address, 'space recovered') == 15, 'send after draining the queue')!
	udp_receive(receiver, 'space recovered')!
}

fn udp6_v6only(fd i32, value i32) i32 {
	return C.setsockopt(fd, C.IPPROTO_IPV6, C.IPV6_V6ONLY, voidptr(&value), sizeof(i32))
}

fn check_udp6_v6only(fd i32, expected i32) ! {
	mut value := i32(-1)
	mut size := u32(sizeof(i32))
	require(C.getsockopt(fd, C.IPPROTO_IPV6, C.IPV6_V6ONLY, voidptr(&value), &size) == 0
		&& size == sizeof(i32) && value == expected, 'IPv6 mode matches IPV6_V6ONLY')!
}

fn udp6_socket(default_v6only bool) !i32 {
	fd := C.socket(C.AF_INET6, C.SOCK_DGRAM | C.SOCK_CLOEXEC, C.IPPROTO_UDP)
	require(fd >= 0, 'IPv6 UDP socket')!
	if default_v6only {
		check_udp6_v6only(fd, 1)!
	}
	require(udp6_v6only(fd, 1) == 0, 'select IPv6-only UDP before binding')!
	return fd
}

fn udp_dual_socket() !i32 {
	fd := udp6_socket(false)!
	require(udp6_v6only(fd, 0) == 0, 'select IPv6 dual-stack UDP before binding')!
	check_udp6_v6only(fd, 0)!
	return fd
}

fn udp6_address(port u16, loopback bool) C.sockaddr_in6 {
	mut address := C.sockaddr_in6{ sin6_family: u16(C.AF_INET6), sin6_port: port }
	if loopback {
		address.sin6_addr.s6_addr[15] = 1
	}
	return address
}

fn udp_mapped_address(port u16, host u32) C.sockaddr_in6 {
	mut address := udp6_address(port, false)
	address.sin6_addr.s6_addr[10] = 0xff
	address.sin6_addr.s6_addr[11] = 0xff
	for index in 0 .. 4 {
		address.sin6_addr.s6_addr[12 + index] = u8(host >> (24 - index * 8))
	}
	return address
}

fn check_udp6_endpoint(address &C.sockaddr_in6, size u32, expected &C.sockaddr_in6) ! {
	require(size == sizeof(C.sockaddr_in6) && address.sin6_family == C.AF_INET6
		&& address.sin6_port == expected.sin6_port && address.sin6_scope_id == 0,
		'IPv6 address family, port and scope')!
	for index in 0 .. 16 {
		require(address.sin6_addr.s6_addr[index] == expected.sin6_addr.s6_addr[index],
			'IPv6 sockaddr contains the exact address')!
	}
}

fn udp6_check_name(address &C.sockaddr_in6, size u32, port u16, loopback bool) ! {
	expected := udp6_address(port, loopback)
	check_udp6_endpoint(address, size, &expected)!
}

fn check_udp6_socket_name(fd i32, peer bool, expected &C.sockaddr_in6) ! {
	mut address := C.sockaddr_in6{}
	mut size := u32(sizeof(C.sockaddr_in6))
	result := if peer { C.getpeername(fd, voidptr(&address), &size) } else { C.getsockname(fd, voidptr(&address), &size) }
	require(result == 0, 'read IPv6 socket name')!
	check_udp6_endpoint(&address, size, expected)!
}

fn udp6_send(fd i32, address &C.sockaddr_in6, data string) i64 {
	return C.sendto(fd, data.str, data.len, 0, voidptr(address), sizeof(C.sockaddr_in6))
}

fn udp6_receive(fd i32, payload string) !C.sockaddr_in6 {
	return udp6_receive_from(fd, payload, false)
}

fn udp6_receive_from(fd i32, payload string, mapped bool) !C.sockaddr_in6 {
	udp_readable(fd)!
	mut packet := [40]u8{}
	mut address := C.sockaddr_in6{}
	mut size := u32(sizeof(C.sockaddr_in6))
	n := C.recvfrom(fd, &packet[0], packet.len, C.MSG_DONTWAIT, voidptr(&address), &size)
	require(n == payload.len && address.sin6_port != 0, 'IPv6 datagram length and source port')!
	expected := if mapped { udp_mapped_address(address.sin6_port, 0x7f000001) } else { udp6_address(address.sin6_port, true) }
	check_udp6_endpoint(&address, size, &expected)!
	for index, byte in payload {
		require(packet[index] == byte, 'IPv6 datagram bytes')!
	}
	return address
}

fn udp6_connect(receiver i32, sender i32, address &C.sockaddr_in6, reference bool) ! {
	mapped := udp_mapped_address(address.sin6_port, 0x7f000001)
	address_size := u32(sizeof(C.sockaddr_in6))
	require(C.connect(sender, voidptr(&mapped), address_size) == -1 && errnum() == C.ENETUNREACH,
		'IPv6-only UDP refuses an IPv4-mapped peer')!
	mut outside := udp6_address(address.sin6_port, false)
	outside.sin6_addr.s6_addr[0] = 0x20
	outside.sin6_addr.s6_addr[1] = 0x01
	outside.sin6_addr.s6_addr[2] = 0x0d
	outside.sin6_addr.s6_addr[3] = 0xb8
	outside.sin6_addr.s6_addr[15] = 1
	require(udp6_send(sender, &outside, 'outside') == -1 && errnum() == C.ENETUNREACH,
		'private IPv6 has no route to non-loopback unicast')!
	if !reference {
		mut multicast := udp6_address(address.sin6_port, true)
		multicast.sin6_addr.s6_addr[0] = 0xff
		multicast.sin6_addr.s6_addr[1] = 1
		require(udp6_send(sender, &multicast, 'group') == -1 && errnum() == C.ENETUNREACH,
			'private IPv6 has no multicast route')!
	}
	require(C.connect(sender, voidptr(address), address_size) == 0, 'connect IPv6 UDP to loopback')!
	mut peer := C.sockaddr_in6{}
	mut size := address_size
	require(C.getpeername(sender, voidptr(&peer), &size) == 0, 'read connected IPv6 peer')!
	udp6_check_name(&peer, size, address.sin6_port, true)!
	require(C.send(sender, c'ipv6', 4, 0) == 4, 'send connected IPv6 UDP payload')!
	source := udp6_receive(receiver, 'ipv6')!
	size = address_size
	require(C.getsockname(sender, voidptr(&peer), &size) == 0, 'read connected IPv6 local address')!
	udp6_check_name(&peer, size, source.sin6_port, true)!
}

fn udp6_maximum(receiver i32, sender i32, address &C.sockaddr_in6) ! {
	maximum := 65527
	buffer := C.alloca(u64(maximum + 1))
	unsafe { C.memset(buffer, `v`, maximum + 1) }
	peer := voidptr(address)
	address_size := u32(sizeof(C.sockaddr_in6))
	require(C.sendto(sender, buffer, maximum + 1, 0, peer, address_size) == -1
		&& errnum() == C.EMSGSIZE, 'reject a datagram above the IPv6 UDP size limit')!
	require(C.sendto(sender, buffer, maximum, 0, peer, address_size) == maximum,
		'send maximum-sized IPv6 UDP payload')!
	udp_readable(receiver)!
	mut byte := u8(0)
	require(C.recvfrom(receiver, &byte, 1, C.MSG_TRUNC | C.MSG_DONTWAIT, unsafe { nil }, unsafe { nil }) == maximum
		&& byte == `v`, 'read maximum-sized IPv6 UDP payload length and first byte')!
}

fn bind_dual_wildcard(port u16) !i32 {
	fd := udp_dual_socket()!
	address := udp6_address(port, false)
	require(C.bind(fd, voidptr(&address), sizeof(C.sockaddr_in6)) == 0, 'bind dual-stack UDP wildcard')!
	check_udp6_socket_name(fd, false, &address)!
	require(udp6_v6only(fd, 1) == -1 && errnum() == C.EINVAL, 'UDP mode is fixed after dual-stack bind')!
	check_udp6_v6only(fd, 0)!
	return fd
}

fn udp_dual_conflicts(port u16) ! {
	v4 := udp_socket(0)!
	defer { C.close(v4) }
	dual := udp_dual_socket()!
	defer { C.close(dual) }
	v6 := udp6_socket(false)!
	defer { C.close(v6) }
	v4_address := udp_loopback(port)
	v6_address := udp6_address(port, true)
	size6 := u32(sizeof(C.sockaddr_in6))
	require(C.bind(v4, voidptr(&v4_address), sizeof(C.sockaddr_in)) == -1 && errnum() == C.EADDRINUSE,
		'dual-stack wildcard reserves IPv4 port')!
	require(C.bind(v6, voidptr(&v6_address), size6) == -1 && errnum() == C.EADDRINUSE,
		'dual-stack wildcard reserves IPv6 port')!
	local4 := udp_loopback(0)
	require(C.bind(v4, voidptr(&local4), sizeof(C.sockaddr_in)) == 0, 'bind separate IPv4 UDP port')!
	name4 := udp_name(v4, false)!
	wildcard := udp6_address(name4.sin_port, false)
	require(C.bind(dual, voidptr(&wildcard), size6) == -1 && errnum() == C.EADDRINUSE,
		'IPv4 bind reserves against a subsequent dual-stack wildcard')!
	check_udp6_v6only(dual, 0)!
	mapped := udp_mapped_address(name4.sin_port, 0x7f000001)
	require(C.bind(dual, voidptr(&mapped), size6) == -1 && errnum() == C.EADDRINUSE,
		'mapped bind collides with its exact IPv4 address')!
	require(C.bind(v6, voidptr(&mapped), size6) == -1 && errnum() == C.EINVAL,
		'IPv6-only bind refuses a mapped address')!
	mapped_alias := udp_mapped_address(name4.sin_port, 0x7f000002)
	require(C.bind(dual, voidptr(&mapped_alias), size6) == 0, 'bind a different mapped IPv4 loopback address')!
	check_udp6_socket_name(dual, false, &mapped_alias)!
	native6 := udp6_address(name4.sin_port, true)
	require(udp6_v6only(v6, 0) == 0 && C.bind(v6, voidptr(&native6), size6) == 0,
		'native IPv6 loopback bind shares port with IPv4 and mapped binds')!
	check_udp6_v6only(v6, 1)!
	require(udp6_send(v6, &mapped_alias, 'v6 only') == -1 && errnum() == C.ENETUNREACH,
		'IPv6 loopback bind confines the socket to native IPv6')!
	alias4 := C.sockaddr_in{
		sin_family: u16(C.AF_INET)
		sin_port: name4.sin_port
		sin_addr: C.in_addr{ s_addr: C.htonl(0x7f000002) }
	}
	require(udp_send(v4, &alias4, 'alias') == 5, 'deliver IPv4 datagram to its exact mapped address')!
	udp6_receive_from(dual, 'alias', true)!
	udp_empty(v4)!
	require(udp6_send(dual, &mapped, 'alias reply') == 11, 'send from a specifically bound mapped address')!
	source := udp_receive_from(v4, 'alias reply', 0x7f000002)!
	require(source.sin_port == name4.sin_port, 'IPv4 receiver observes the mapped socket bound port')!
}

fn udp_dual_exchange(receiver i32, v4 i32, port u16, host_only u16) ! {
	v4_address := udp_loopback(port)
	v6_address := udp6_address(port, true)
	sender := udp_dual_socket()!
	defer { C.close(sender) }
	size6 := u32(sizeof(C.sockaddr_in6))
	require(udp6_send(sender, &v6_address, 'native') == 6, 'send native IPv6 to dual socket')!
	udp6_receive(receiver, 'native')!
	require(udp_send(v4, &v4_address, 'ipv4') == 4, 'send IPv4 to dual socket')!
	source := udp6_receive_from(receiver, 'ipv4', true)!
	name4 := udp_name(v4, false)!
	require(source.sin6_port == name4.sin_port, 'mapped source keeps the IPv4 sender port')!
	require(udp6_v6only(sender, 1) == -1 && errnum() == C.EINVAL,
		'UDP mode is fixed after autobind')!
	outside := udp_mapped_address(port, 0xc0000201)
	probe := udp_dual_socket()!
	defer { C.close(probe) }
	require(C.bind(probe, voidptr(&outside), size6) == -1 && errnum() == C.EADDRNOTAVAIL,
		'dual socket cannot bind a mapped non-loopback address')!
	require(udp6_send(sender, &outside, 'unroutable') == -1 && errnum() == C.ENETUNREACH,
		'dual socket cannot route to a mapped non-loopback destination')!
	host_target := udp_mapped_address(host_only, 0x7f000001)
	require(udp6_send(sender, &host_target, 'host only') == 9, 'send mapped UDP to an unbound local port')!
	udp_empty(receiver)!
	require(C.connect(receiver, voidptr(&source), size6) == 0, 'connect dual socket to mapped IPv4 sender')!
	check_udp6_socket_name(receiver, true, &source)!
	local := udp_mapped_address(port, 0x7f000001)
	check_udp6_socket_name(receiver, false, &local)!
	require(C.send(receiver, c'mapped reply', 12, 0) == 12, 'reply to a connected mapped sender')!
	peer := udp_receive(v4, 'mapped reply')!
	require(peer.sin_port == port, 'IPv4 receiver observes dual socket source port')!
	buffer := C.alloca(65508)
	unsafe { C.memset(buffer, `q`, 65508) }
	require(C.send(receiver, buffer, 65508, 0) == -1 && errnum() == C.EMSGSIZE,
		'mapped send observes the IPv4 UDP payload limit')!
	require(udp6_send(sender, &v6_address, 'wrong family') == 12, 'send native IPv6 to mapped-connected port')!
	udp_empty(receiver)!
	require(udp_send(v4, &v4_address, 'connected') == 9, 'send from mapped peer to connected dual socket')!
	udp6_receive_from(receiver, 'connected', true)!
}

fn tcp_socket() !i32 {
	fd := C.socket(C.AF_INET, C.SOCK_STREAM | C.SOCK_NONBLOCK | C.SOCK_CLOEXEC, C.IPPROTO_TCP)
	require(fd >= 0, 'open IPv4 TCP socket')!
	return fd
}

fn tcp_listener(address &C.sockaddr_in, backlog int) !i32 {
	fd := tcp_socket()!
	if C.bind(fd, voidptr(address), sizeof(C.sockaddr_in)) != 0 || C.listen(fd, backlog) != 0 {
		code := errnum()
		C.close(fd)
		return error('bind and listen on IPv4 TCP socket (errno=${code})')
	}
	return fd
}

fn tcp_poll(fd i32, flags i16, timeout int, want bool) ! {
	mut pending := C.pollfd{ fd: fd, events: flags }
	result := C.poll(&pending, 1, timeout)
	require(if want { result == 1 && pending.revents & flags == flags } else { result == 0 },
		'TCP poll readiness')!
}

fn tcp_connect(fd i32, destination &C.sockaddr_in) ! {
	tcp_connect_address(fd, voidptr(destination), sizeof(C.sockaddr_in))!
}

fn tcp_connect_address(fd i32, destination voidptr, length u32) ! {
	if C.connect(fd, destination, length) != 0 {
		require(errnum() == C.EINPROGRESS, 'start TCP connection')!
	}
	tcp_poll(fd, i16(C.POLLOUT), 1000, true)!
	mut status := i32(-1)
	mut size := u32(sizeof(i32))
	require(C.getsockopt(fd, C.SOL_SOCKET, C.SO_ERROR, &status, &size) == 0 && status == 0,
		'finish TCP connection')!
}

fn tcp_connect_refused(fd i32, destination voidptr, length u32) ! {
	result := C.connect(fd, destination, length)
	if result == -1 && errnum() == C.EINPROGRESS {
		mut pending := C.pollfd{fd: fd, events: i16(C.POLLOUT)}
		mut status := i32(0)
		mut size := u32(sizeof(i32))
		require(C.poll(&pending, 1, 1000) == 1
			&& C.getsockopt(fd, C.SOL_SOCKET, C.SO_ERROR, &status, &size) == 0
			&& status == C.ECONNREFUSED, 'TCP connect to an unbound namespace port is refused')!
	} else {
		require(result == -1 && errnum() == C.ECONNREFUSED,
			'TCP connect to an unbound namespace port is refused')!
	}
}

fn tcp_accept(fd i32) !i32 {
	tcp_poll(fd, i16(C.POLLIN), 1000, true)!
	child := C.accept4(fd, unsafe { nil }, unsafe { nil }, C.SOCK_NONBLOCK | C.SOCK_CLOEXEC)
	require(child >= 0, 'accept queued TCP connection')!
	return child
}

fn tcp_receive(fd i32, data string, flags i32) ! {
	tcp_poll(fd, i16(C.POLLIN), 1000, true)!
	mut packet := [64]u8{}
	require(data.len <= packet.len && C.recv(fd, &packet[0], data.len, flags) == data.len,
		'receive expected TCP byte count')!
	for index, byte in data {
		require(packet[index] == byte, 'receive expected TCP byte sequence')!
	}
}

fn tcp_backpressure(client i32, peer i32) ! {
	mut packet := [16384]u8{}
	for index in 0 .. packet.len {
		packet[index] = u8(index % 251)
	}
	require(C.send(client, &packet[0], packet.len, C.MSG_DONTWAIT) == packet.len,
		'fill bounded TCP stream queue')!
	tcp_poll(client, i16(C.POLLOUT), 0, false)!
	require(C.send(client, &packet[0], 1, C.MSG_DONTWAIT) == -1 && errnum() == C.EAGAIN,
		'full stream refuses nonblocking write')!
	mut received := [16384]u8{}
	offset := 8193
	require(C.recv(peer, &received[0], offset, C.MSG_DONTWAIT) == offset,
		'drain partial TCP queue')!
	for index in 0 .. offset {
		require(received[index] == packet[index], 'TCP byte order before wrap')!
	}
	tcp_poll(client, i16(C.POLLOUT), 0, true)!
	require(C.send(client, &packet[0], offset, C.MSG_DONTWAIT) == offset, 'reuse freed stream capacity')!
	require(C.recv(peer, &received[0], received.len, C.MSG_DONTWAIT) == received.len,
		'read TCP queue across the wrap')!
	for index in 0 .. received.len {
		require(received[index] == packet[(index + offset) % packet.len], 'TCP byte order across wrap')!
	}
}

fn tcp_exchange(client i32, peer i32, target &C.sockaddr_in, reference bool) ! {
	client_local := udp_name(client, false)!
	client_remote := udp_name(client, true)!
	peer_local := udp_name(peer, false)!
	peer_remote := udp_name(peer, true)!
	require(client_local.sin_addr.s_addr == C.htonl(0x7f000002) && client_local.sin_port != 0
		&& client_remote.sin_addr.s_addr == target.sin_addr.s_addr && client_remote.sin_port == target.sin_port
		&& peer_local.sin_addr.s_addr == target.sin_addr.s_addr && peer_local.sin_port == target.sin_port
		&& peer_remote.sin_addr.s_addr == client_local.sin_addr.s_addr && peer_remote.sin_port == client_local.sin_port,
		'connected TCP endpoint names in both directions')!
	tcp_stream_exchange(client, peer, reference)!
}

fn tcp_stream_exchange(client i32, peer i32, reference bool) ! {
	mut byte := u8(0)
	result := C.recv(peer, &byte, 1, C.MSG_DONTWAIT)
	if result != -1 || errnum() != C.EAGAIN {
		return error('empty connected TCP receive returned ${result} (errno=${errnum()})')
	}
	if !reference { tcp_backpressure(client, peer)! }
	require(C.send(client, c'first ', 6, 0) == 6 && C.send(client, c'second', 6, 0) == 6,
		'write two TCP stream fragments')!
	require(C.shutdown(client, C.SHUT_WR) == 0, 'half close client send direction')!
	// Reaching read-half-close proves both fragments arrived even with delayed
	// acknowledgments on the Linux reference.
	tcp_poll(peer, i16(C.POLLRDHUP), 1000, true)!
	tcp_receive(peer, 'first', C.MSG_PEEK)!
	require(C.read(peer, &byte, 1) == 1 && byte == `f`, 'read TCP stream through file descriptor')!
	tcp_receive(peer, 'irst second', C.MSG_WAITALL)!
	require(C.recv(peer, &byte, 1, 0) == 0, 'TCP drains queued data before EOF')!
	require(C.send(client, c'x', 1, C.MSG_NOSIGNAL) == -1 && errnum() == C.EPIPE,
		'shut-down sender rejects later writes')!
	require(C.send(peer, c'reply', 5, 0) == 5 && C.shutdown(peer, C.SHUT_WR) == 0,
		'other direction remains writable until its own shutdown')!
	tcp_receive(client, 'reply', C.MSG_WAITALL)!
	tcp_poll(client, i16(C.POLLRDHUP), 1000, true)!
	require(C.recv(client, &byte, 1, 0) == 0, 'client observes reverse EOF')!
}

fn tcp_duplex(listener i32, target &C.sockaddr_in) ! {
	client := tcp_socket()!
	defer { C.close(client) }
	tcp_connect(client, target)!
	server := tcp_accept(listener)!
	defer { C.close(server) }
	timeout := C.timeval{ tv_sec: 2 }
	require(C.setsockopt(client, C.SOL_SOCKET, C.SO_RCVTIMEO, &timeout, sizeof(C.timeval)) == 0
		&& C.fcntl(client, C.F_SETFL, 0) == 0, 'use bounded blocking TCP receive on shared descriptor')!
	mut ready := [2]i32{}
	require(C.pipe(&ready[0]) == 0, 'create TCP reader barrier')!
	defer {
		C.close(ready[0])
		C.close(ready[1])
	}
	child := i32(C.fork())
	require(child >= 0, 'fork TCP reader sharing the client file')!
	if child == 0 {
		C.close(ready[0])
		mut response := [2]u8{}
		ok := C.write(ready[1], c'x', 1) == 1
			&& C.recv(client, &response[0], response.len, C.MSG_WAITALL) == response.len
			&& response[0] == `r` && response[1] == `s`
		C._exit(if ok { 0 } else { 1 })
	}
	C.close(ready[1])
	ready[1] = -1
	mut status := i32(-1)
	mut reaped := false
	defer { if !reaped { C.waitpid(child, &status, 0) } }
	mut byte := u8(0)
	require(C.read(ready[0], &byte, 1) == 1 && C.usleep(100000) == 0,
		'allow child to block in TCP receive')!
	require(C.write(client, c'q', 1) == 1, 'write through the same descriptor while child receives')!
	tcp_receive(server, 'q', 0)!
	require(C.send(server, c'r', 1, 0) == 1 && C.usleep(100000) == 0 && C.send(server, c's', 1, 0) == 1,
		'reply in two writes to the blocked wait-all read')!
	reaped = C.waitpid(child, &status, 0) == child
	require(reaped && status == 0, 'blocked child received exact TCP reply')!
}

fn tcp_inventory_open() !i32 {
	fd := C.open(c'/proc/net/tcp', C.O_RDONLY | C.O_CLOEXEC, 0)
	require(fd >= 0, 'open IPv4 TCP inventory')!
	return fd
}

fn tcp_inventory_rows(fd i32) !map[u64][]string {
	mut part := [53]u8{}
	mut bytes := []u8{cap: 1024}
	for bytes.len < 65536 {
		count := C.pread(fd, &part[0], part.len, bytes.len)
		require(count >= 0 && count <= part.len, 'read TCP inventory in pieces')!
		if count == 0 { break }
		for index in 0 .. count { bytes << part[index] }
	}
	text := bytes.bytestr()
	require(text.starts_with('  sl') && text.contains('local_address') && text.contains('inode')
		&& text.ends_with('\n') && bytes.len < 65536, 'read complete TCP inventory')!
	mut rows := map[u64][]string{}
	for line in text.split_into_lines()[1..] {
		fields := line.fields()
		require(fields.len >= 10, 'complete TCP inventory row')!
		inode := strconv.parse_uint(fields[9], 10, 64)!
		// Linux can list TCP states whose sockets have no file inode.
		if inode != 0 {
			require(inode !in rows, 'unique socket inode in TCP inventory')!
			rows[inode] = fields
		}
	}
	return rows
}

fn tcp_inventory_stat(fd i32) !C.stat {
	mut snapshot := C.stat{}
	require(C.fstat(fd, &snapshot) == 0 && snapshot.st_ino != 0, 'stat TCP socket inode')!
	return snapshot
}

fn tcp_inventory_name(name C.sockaddr_in) string {
	port := C.ntohs(name.sin_port)
	return '${name.sin_addr.s_addr:08x}:${port:04x}'
}

fn tcp_inventory_entry(rows map[u64][]string, fd i32, state string, received int, owner bool) !u64 {
	snapshot := tcp_inventory_stat(fd)!
	entry := rows[snapshot.st_ino] or { return error('TCP inventory misses socket inode ${snapshot.st_ino}') }
	expected_local := tcp_inventory_name(udp_name(fd, false)!)
	expected_remote := if state == '0a' { '00000000:0000' } else { tcp_inventory_name(udp_name(fd, true)!) }
	require(entry[1].to_lower() == expected_local && entry[2].to_lower() == expected_remote
		&& entry[3].to_lower() == state, 'TCP inventory reports exact addresses, ports and state')!
	require(entry[4].to_lower() == '00000000:${received:08x}', 'TCP inventory reports receive queue size')!
	if owner {
		require(entry[7].u32() == snapshot.st_uid, 'TCP inventory uid matches the socket inode owner')!
	}
	return snapshot.st_ino
}

fn tcp_inventory_fork(view i32, inode u64) ! {
	duplicate := C.dup(view)
	require(duplicate >= 0, 'duplicate inherited TCP inventory file')!
	defer { C.close(duplicate) }
	child := i32(C.fork())
	require(child >= 0, 'fork with duplicated TCP inventory file')!
	if child == 0 {
		rows := tcp_inventory_rows(duplicate) or {
			C._exit(1)
			return
		}
		C._exit(if inode in rows { 0 } else { 1 })
	}
	mut status := i32(-1)
	require(C.waitpid(child, &status, 0) == child && status == 0,
		'duplicated file retains its opener view across fork')!
}

fn tcp_inventory_closed(view i32) ! {
	address := udp_loopback(0)
	socket := tcp_listener(&address, 4)!
	duplicate := C.dup(socket)
	require(duplicate >= 0 && C.close(socket) == 0, 'retain temporary listener through duplicate')!
	rows := tcp_inventory_rows(view)!
	inode := tcp_inventory_entry(rows, duplicate, '0a', 0, true)!
	require(C.close(duplicate) == 0, 'close final descriptor for temporary listener')!
	remaining := tcp_inventory_rows(view)!
	require(inode !in remaining, 'closed socket leaves TCP inventory after fresh read')!
}

fn tcp6_socket(protocol int) !i32 {
	fd := C.socket(C.AF_INET6, C.SOCK_STREAM | C.SOCK_NONBLOCK | C.SOCK_CLOEXEC, protocol)
	require(fd >= 0, 'open IPv6 TCP socket')!
	return fd
}

fn tcp6_listen(fd i32, address &C.sockaddr_in6, backlog int) ! {
	require(C.bind(fd, voidptr(address), sizeof(C.sockaddr_in6)) == 0 && C.listen(fd, backlog) == 0,
		'bind and listen on IPv6 TCP socket')!
}

fn tcp_dual_socket() !i32 {
	fd := tcp6_socket(C.IPPROTO_TCP)!
	require(udp6_v6only(fd, 0) == 0, 'select dual-stack TCP before binding')!
	return fd
}

fn tcp6_inventory_open() !i32 {
	fd := C.open(c'/proc/net/tcp6', C.O_RDONLY | C.O_CLOEXEC, 0)
	require(fd >= 0, 'open IPv6 TCP inventory')!
	return fd
}

fn tcp6_local_port(fd i32) !u16 {
	mut address := C.sockaddr_in6{}
	mut size := u32(sizeof(C.sockaddr_in6))
	require(C.getsockname(fd, voidptr(&address), &size) == 0 && size == sizeof(C.sockaddr_in6)
		&& address.sin6_port != 0, 'read IPv6 TCP local port')!
	return address.sin6_port
}

fn tcp6_inventory_name(name &C.sockaddr_in6) string {
	mut address := ''
	for index in [0, 4, 8, 12]! {
		bytes := name.sin6_addr.s6_addr
		word := u32(bytes[index]) | (u32(bytes[index + 1]) << 8) | (u32(bytes[index + 2]) << 16)
			| (u32(bytes[index + 3]) << 24)
		address += '${word:08x}'
	}
	return '${address}:${C.ntohs(name.sin6_port):04x}'
}

fn tcp6_inventory_entry(rows map[u64][]string, fd i32, local &C.sockaddr_in6, remote &C.sockaddr_in6, state string) !u64 {
	snapshot := tcp_inventory_stat(fd)!
	row := rows[snapshot.st_ino] or { return error('IPv6 TCP inventory misses socket inode') }
	require(row[1].to_lower() == tcp6_inventory_name(local)
		&& row[2].to_lower() == tcp6_inventory_name(remote) && row[3].to_lower() == state,
		'IPv6 TCP inventory reports the exact addresses, ports and state')!
	return snapshot.st_ino
}

fn tcp6_inventory_listener(rows map[u64][]string, fd i32, target &C.sockaddr_in6) !u64 {
	any := udp6_address(0, false)
	return tcp6_inventory_entry(rows, fd, target, &any, '0a')
}

fn tcp6_check_connection(client i32, child i32, target &C.sockaddr_in6, view i32, reference bool) ! {
	local := udp6_address(tcp6_local_port(client)!, true)
	check_udp6_socket_name(client, false, &local)!
	check_udp6_socket_name(client, true, target)!
	check_udp6_socket_name(child, false, target)!
	check_udp6_socket_name(child, true, &local)!
	check_udp6_v6only(child, 1)!
	rows := tcp_inventory_rows(view)!
	tcp6_inventory_entry(rows, client, &local, target, '01')!
	tcp6_inventory_entry(rows, child, target, &local, '01')!
	tcp_stream_exchange(client, child, reference)!
}

fn tcp6_isolation(serial i32, host i32, first i32, first_client i32, target &C.sockaddr_in6,
	reference bool, inventory TcpInventory) ! {
	second := tcp6_socket(C.IPPROTO_TCP)!
	defer { C.close(second) }
	require(udp6_v6only(second, 1) == 0, 'select IPv6-only TCP on the second listener')!
	wildcard := udp6_address(target.sin6_port, false)
	tcp6_listen(second, &wildcard, 4)!
	check_udp6_socket_name(second, false, &wildcard)!
	require(udp6_v6only(second, 1) == -1 && errnum() == C.EINVAL,
		'IPv6-only TCP setting is fixed after binding')!
	mut second4_address := udp_loopback(target.sin6_port)
	second4_address.sin_addr.s_addr = 0
	second4 := tcp_listener(&second4_address, 4)!
	defer { C.close(second4) }
	view := tcp6_inventory_open()!
	defer { C.close(view) }
	view4 := tcp_inventory_open()!
	defer { C.close(view4) }
	rows4 := tcp_inventory_rows(view4)!
	host_rows := tcp_inventory_rows(inventory.host)!
	first_rows := tcp_inventory_rows(inventory.first)!
	second_rows := tcp_inventory_rows(view)!
	host_inode := tcp6_inventory_listener(host_rows, host, target)!
	first_inode := tcp6_inventory_listener(first_rows, first, target)!
	second_inode := tcp6_inventory_listener(second_rows, second, &wildcard)!
	v4_inode := tcp_inventory_stat(second4)!.st_ino
	require(first_inode !in host_rows && second_inode !in host_rows && host_inode !in first_rows
		&& second_inode !in first_rows && host_inode !in second_rows && first_inode !in second_rows
		&& v4_inode !in second_rows && second_inode !in rows4 && v4_inode in rows4,
		'IPv6 TCP inventory respects both opener namespace and address family')!
	tcp_inventory_fork(inventory.first, first_inode)!
	second_client := tcp6_socket(0)!
	defer { C.close(second_client) }
	require(udp6_v6only(second_client, 1) == 0, 'select IPv6-only TCP for outbound stream')!
	if !reference {
		mode := i32(1)
		require(C.setsockopt(second_client, C.IPPROTO_IPV6, C.IPV6_JOIN_GROUP, &mode, sizeof(i32)) == -1
			&& errnum() == C.ENOPROTOOPT, 'private TCP refuses structured multicast options')!
	}
	check_udp6_v6only(second_client, 1)!
	conflict := tcp6_socket(C.IPPROTO_TCP)!
	defer { C.close(conflict) }
	require(udp6_v6only(conflict, 1) == 0, 'reserve an IPv6-only bind probe')!
	size := u32(sizeof(C.sockaddr_in6))
	require(C.bind(conflict, voidptr(target), size) == -1 && errnum() == C.EADDRINUSE,
		'IPv6 TCP wildcard reserves ::1 in the same namespace')!
	mapped := udp_mapped_address(target.sin6_port, 0x7f000001)
	require(C.connect(second_client, voidptr(&mapped), size) == -1 && errnum() == C.ENETUNREACH,
		'IPv6-only TCP refuses an IPv4-mapped peer')!
	mut outside := udp6_address(target.sin6_port, true)
	outside.sin6_addr.s6_addr[0] = 0x20
	outside.sin6_addr.s6_addr[1] = 0x01
	outside.sin6_addr.s6_addr[2] = 0x0d
	outside.sin6_addr.s6_addr[3] = 0xb8
	require(C.bind(conflict, voidptr(&outside), size) == -1 && errnum() == C.EADDRNOTAVAIL,
		'private IPv6 TCP cannot bind a non-local address')!
	require(C.connect(second_client, voidptr(&outside), size) == -1 && errnum() == C.ENETUNREACH,
		'private IPv6 TCP cannot connect outside loopback')!
	tcp_connect_address(first_client, voidptr(target), size)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	tcp_poll(second, i16(C.POLLIN), 0, false)!
	first_peer := tcp_accept(first)!
	defer { C.close(first_peer) }
	tcp_connect_address(second_client, voidptr(&wildcard), size)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	tcp_poll(first, i16(C.POLLIN), 0, false)!
	tcp_poll(second4, i16(C.POLLIN), 0, false)!
	second_peer := tcp_accept(second)!
	tcp6_check_connection(first_client, first_peer, target, inventory.first, reference)!
	tcp6_check_connection(second_client, second_peer, target, view, reference)!
	child_inode := tcp_inventory_stat(second_peer)!.st_ino
	require(C.close(second_peer) == 0, 'close accepted IPv6 TCP socket')!
	remaining := tcp_inventory_rows(view)!
	require(child_inode !in remaining, 'closed accepted IPv6 socket leaves its procfs view')!
	report(serial, 'HWTEST CASE private IPv6 TCP streams, half close and namespace isolation')
	report(serial, 'HWTEST CASE IPv6 TCP procfs inventory retains its opener and releases inodes')
}

fn tcp_dual_conflicts(port u16, reference bool) ! {
	v4 := tcp_socket()!
	defer { C.close(v4) }
	v6 := tcp_dual_socket()!
	defer { C.close(v6) }
	mapped := tcp_dual_socket()!
	defer { C.close(mapped) }
	v4_address := udp_loopback(port)
	v6_address := udp6_address(port, true)
	size6 := u32(sizeof(C.sockaddr_in6))
	require(C.bind(v4, voidptr(&v4_address), sizeof(C.sockaddr_in)) == -1 && errnum() == C.EADDRINUSE,
		'dual-stack TCP wildcard reserves the IPv4 port')!
	require(C.bind(v6, voidptr(&v6_address), size6) == -1 && errnum() == C.EADDRINUSE,
		'dual-stack TCP wildcard reserves the IPv6 port')!
	local4 := udp_loopback(0)
	require(C.bind(v4, voidptr(&local4), sizeof(C.sockaddr_in)) == 0, 'bind a different IPv4 TCP port')!
	name4 := udp_name(v4, false)!
	wildcard := udp6_address(name4.sin_port, false)
	require(C.bind(v6, voidptr(&wildcard), size6) == -1 && errnum() == C.EADDRINUSE,
		'IPv4 TCP bind blocks a later dual-stack wildcard')!
	mapped_same := udp_mapped_address(name4.sin_port, 0x7f000001)
	require(C.bind(mapped, voidptr(&mapped_same), size6) == -1 && errnum() == C.EADDRINUSE,
		'mapped TCP bind overlaps the exact IPv4 address')!
	mapped_alias := udp_mapped_address(name4.sin_port, 0x7f000002)
	tcp6_listen(mapped, &mapped_alias, 4)!
	check_udp6_socket_name(mapped, false, &mapped_alias)!
	native6 := udp6_address(name4.sin_port, true)
	tcp6_listen(v6, &native6, 4)!
	check_udp6_v6only(v6, 1)!
	view := tcp6_inventory_open()!
	defer { C.close(view) }
	rows := tcp_inventory_rows(view)!
	tcp6_inventory_listener(rows, mapped, &mapped_alias)!
	tcp6_inventory_listener(rows, v6, &native6)!
	alias4 := C.sockaddr_in{
		sin_family: u16(C.AF_INET)
		sin_port: name4.sin_port
		sin_addr: C.in_addr{s_addr: C.htonl(0x7f000002)}
	}
	alias_client := tcp_socket()!
	defer { C.close(alias_client) }
	tcp_connect(alias_client, &alias4)!
	tcp_poll(v6, i16(C.POLLIN), 0, false)!
	alias_peer := tcp_accept(mapped)!
	defer { C.close(alias_peer) }
	check_udp6_socket_name(alias_peer, false, &mapped_alias)!
	probe := tcp_dual_socket()!
	defer { C.close(probe) }
	absent := udp_mapped_address(0, 0xc0000201)
	require(C.bind(probe, voidptr(&absent), size6) == -1 && errnum() == C.EADDRNOTAVAIL,
		'dual-stack TCP cannot bind a mapped non-loopback address')!
	source := udp_mapped_address(0, 0x7f000001)
	require(C.bind(probe, voidptr(&source), size6) == 0, 'prebind a mapped TCP client for family check')!
	require(C.connect(probe, voidptr(&native6), size6) == -1
		&& (if reference { errnum() in [C.ENETUNREACH, C.EAFNOSUPPORT, C.EINVAL]! } else { errnum() == C.ENETUNREACH }),
		'mapped-bound TCP client cannot connect to native IPv6')!
	tcp_poll(v6, i16(C.POLLIN), 0, false)!
	native_probe := tcp_dual_socket()!
	defer { C.close(native_probe) }
	local6 := udp6_address(0, true)
	require(C.bind(native_probe, voidptr(&local6), size6) == 0, 'prebind a native TCP client for family check')!
	require(C.connect(native_probe, voidptr(&mapped_alias), size6) == -1 && errnum() == C.ENETUNREACH,
		'native-bound TCP client cannot connect to an IPv4-mapped peer')!
	tcp_poll(mapped, i16(C.POLLIN), 0, false)!
}

fn tcp6_accept_name(listener i32, expected &C.sockaddr_in6) !i32 {
	tcp_poll(listener, i16(C.POLLIN), 1000, true)!
	mut address := C.sockaddr_in6{}
	mut size := u32(sizeof(C.sockaddr_in6))
	peer := C.accept4(listener, voidptr(&address), &size, C.SOCK_NONBLOCK | C.SOCK_CLOEXEC)
	require(peer >= 0, 'accept IPv6 or mapped TCP peer with address')!
	check_udp6_endpoint(&address, size, expected)!
	return peer
}

fn tcp_dual_incoming(listener i32, port u16, ipv4 bool, reference bool) ! {
	client := if ipv4 { tcp_socket()! } else { tcp_dual_socket()! }
	defer { C.close(client) }
	target6 := if ipv4 { udp_mapped_address(port, 0x7f000001) } else { udp6_address(port, true) }
	size6 := u32(sizeof(C.sockaddr_in6))
	if ipv4 {
		target4 := udp_loopback(port)
		tcp_connect(client, &target4)!
	} else {
		tcp_connect_address(client, voidptr(&target6), size6)!
	}
	source6 := if ipv4 {
		source4 := udp_name(client, false)!
		require(source4.sin_addr.s_addr == C.htonl(0x7f000001), 'IPv4 TCP chooses the loopback source')!
		udp_mapped_address(source4.sin_port, 0x7f000001)
	} else {
		udp6_address(tcp6_local_port(client)!, true)
	}
	peer := tcp6_accept_name(listener, &source6)!
	defer { C.close(peer) }
	check_udp6_socket_name(peer, false, &target6)!
	check_udp6_socket_name(peer, true, &source6)!
	check_udp6_v6only(peer, 0)!
	view6 := tcp6_inventory_open()!
	defer { C.close(view6) }
	view4 := tcp_inventory_open()!
	defer { C.close(view4) }
	rows6 := tcp_inventory_rows(view6)!
	rows4 := tcp_inventory_rows(view4)!
	wildcard := udp6_address(port, false)
	listener_inode := tcp6_inventory_listener(rows6, listener, &wildcard)!
	child_inode := tcp6_inventory_entry(rows6, peer, &target6, &source6, '01')!
	require(listener_inode !in rows4 && child_inode !in rows4, 'IPv6 listener and child appear only in tcp6')!
	if ipv4 {
		client_inode := tcp_inventory_entry(rows4, client, '01', 0, true)!
		require(client_inode !in rows6, 'IPv4 client appears only in tcp')!
	} else {
		client_inode := tcp6_inventory_entry(rows6, client, &source6, &target6, '01')!
		require(client_inode !in rows4, 'native IPv6 client appears only in tcp6')!
	}
	tcp_stream_exchange(client, peer, reference)!
}

fn tcp_dual_outgoing(listener i32, client i32, port u16, inspect bool, reference bool) ! {
	// The descriptors may be inherited from a different namespace.
	source := udp_mapped_address(0, 0x7f000002)
	size6 := u32(sizeof(C.sockaddr_in6))
	require(C.bind(client, voidptr(&source), size6) == 0, 'bind the mapped TCP client to an IPv4 loopback alias')!
	target := udp_mapped_address(port, 0x7f000001)
	tcp_connect_address(client, voidptr(&target), size6)!
	peer := tcp_accept(listener)!
	defer { C.close(peer) }
	source_name := udp_mapped_address(tcp6_local_port(client)!, 0x7f000002)
	check_udp6_socket_name(client, false, &source_name)!
	check_udp6_socket_name(client, true, &target)!
	server := udp_name(peer, false)!
	client_name := udp_name(peer, true)!
	require(server.sin_addr.s_addr == C.htonl(0x7f000001) && server.sin_port == port
		&& client_name.sin_addr.s_addr == C.htonl(0x7f000002) && client_name.sin_port == source_name.sin6_port,
		'IPv4 server sees the mapped client address and port as IPv4')!
	if inspect {
		view6 := tcp6_inventory_open()!
		defer { C.close(view6) }
		view4 := tcp_inventory_open()!
		defer { C.close(view4) }
		rows6 := tcp_inventory_rows(view6)!
		rows4 := tcp_inventory_rows(view4)!
		client_inode := tcp6_inventory_entry(rows6, client, &source_name, &target, '01')!
		peer_inode := tcp_inventory_entry(rows4, peer, '01', 0, true)!
		require(client_inode !in rows4 && peer_inode !in rows6,
			'mapped client and IPv4 child appear only in their descriptor family tables')!
	}
	tcp_stream_exchange(client, peer, reference)!
}

fn tcp_dual_stacks(serial i32, host i32, first i32, first_client i32, port u16, host_only u16, reference bool) ! {
	listener := tcp_dual_socket()!
	defer { C.close(listener) }
	wildcard := udp6_address(port, false)
	tcp6_listen(listener, &wildcard, 4)!
	check_udp6_v6only(listener, 0)!
	require(udp6_v6only(listener, 1) == -1 && errnum() == C.EINVAL, 'TCP mode is fixed after a wildcard bind')!
	tcp_dual_conflicts(port, reference)!
	report(serial, 'HWTEST CASE dual-stack TCP wildcard and specific bind conflicts')
	tcp_dual_outgoing(first, first_client, port, false, reference)!
	tcp_poll(listener, i16(C.POLLIN), 0, false)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	tcp_dual_incoming(listener, port, true, reference)!
	tcp_dual_incoming(listener, port, false, reference)!
	tcp_poll(first, i16(C.POLLIN), 0, false)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	unused := udp_loopback(0)
	v4 := tcp_listener(&unused, 4)!
	defer { C.close(v4) }
	v4_name := udp_name(v4, false)!
	client := tcp_dual_socket()!
	defer { C.close(client) }
	probe := tcp_dual_socket()!
	defer { C.close(probe) }
	host_target := udp_mapped_address(host_only, 0x7f000001)
	tcp_connect_refused(probe, voidptr(&host_target), sizeof(C.sockaddr_in6))!
	if !reference {
		outside := udp_mapped_address(port, 0xc0000201)
		require(C.connect(probe, voidptr(&outside), sizeof(C.sockaddr_in6)) == -1 && errnum() == C.ENETUNREACH,
			'private TCP has no external route through a mapped address')!
	}
	tcp_dual_outgoing(v4, client, v4_name.sin_port, true, reference)!
	report(serial, 'HWTEST CASE dual-stack TCP names, proc inventories and namespace isolation')
}

fn tcp_isolation(serial i32, host i32, first i32, first_client i32, target &C.sockaddr_in, host_only &C.sockaddr_in, reference bool, inventory TcpInventory) ! {
	second := tcp_listener(target, 4)!
	defer { C.close(second) }
	second_view := tcp_inventory_open()!
	defer { C.close(second_view) }
	host_rows := tcp_inventory_rows(inventory.host)!
	first_rows := tcp_inventory_rows(inventory.first)!
	second_rows := tcp_inventory_rows(second_view)!
	host_inode := tcp_inventory_entry(host_rows, host, '0a', 0, false)!
	first_inode := tcp_inventory_entry(first_rows, first, '0a', 0, true)!
	second_inode := tcp_inventory_entry(second_rows, second, '0a', 0, true)!
	require(first_inode !in host_rows && second_inode !in host_rows && host_inode !in first_rows
		&& second_inode !in first_rows && first_inode !in second_rows && host_inode !in second_rows,
		'each open TCP inventory shows only its creation namespace')!
	tcp_inventory_fork(inventory.first, first_inode)!
	tcp_inventory_closed(second_view)!
	second_client := tcp_socket()!
	defer { C.close(second_client) }
	mut alias := udp_loopback(0)
	alias.sin_addr.s_addr = C.htonl(0x7f000002)
	require(C.bind(second_client, voidptr(&alias), sizeof(C.sockaddr_in)) == 0, 'bind TCP client alias')!
	conflict := tcp_socket()!
	defer { C.close(conflict) }
	require(C.bind(conflict, voidptr(target), sizeof(C.sockaddr_in)) == -1 && errnum() == C.EADDRINUSE,
		'IPv4 TCP listener reserves its address in the same namespace')!
	tcp_connect(first_client, target)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	tcp_poll(second, i16(C.POLLIN), 0, false)!
	first_peer := tcp_accept(first)!
	defer { C.close(first_peer) }
	tcp_connect(second_client, target)!
	tcp_poll(first, i16(C.POLLIN), 0, false)!
	tcp_poll(host, i16(C.POLLIN), 0, false)!
	second_peer := tcp_accept(second)!
	defer { C.close(second_peer) }
	new_first_rows := tcp_inventory_rows(inventory.first)!
	new_second_rows := tcp_inventory_rows(second_view)!
	first_client_inode := tcp_inventory_entry(new_first_rows, first_client, '01', 0, true)!
	second_client_inode := tcp_inventory_entry(new_second_rows, second_client, '01', 0, true)!
	tcp_inventory_entry(new_second_rows, second_peer, '01', 0, true)!
	require(first_client_inode !in new_second_rows && second_client_inode !in new_first_rows,
		'connected socket inodes stay in their creation namespace')!
	require(C.send(first_client, c'inventory', 9, 0) == 9, 'queue nine bytes for TCP inventory')!
	tcp_poll(first_peer, i16(C.POLLIN), 1000, true)!
	queued := tcp_inventory_rows(inventory.first)!
	tcp_inventory_entry(queued, first_peer, '01', 9, true)!
	tcp_receive(first_peer, 'inventory', 0)!
	report(serial, 'HWTEST CASE TCP procfs inventory captures namespaces, socket inodes, receive queues and final close')
	tcp_exchange(first_client, first_peer, target, reference)!
	tcp_exchange(second_client, second_peer, target, reference)!
	probe := tcp_socket()!
	defer { C.close(probe) }
	tcp_connect_refused(probe, voidptr(host_only), sizeof(C.sockaddr_in))!
	if !reference {
		mut external := udp_loopback(target.sin_port)
		external.sin_addr.s_addr = C.htonl(0xc0000201)
		require(C.connect(probe, voidptr(&external), sizeof(C.sockaddr_in)) == -1 && errnum() == C.ENETUNREACH,
			'private TCP has no external route')!
	}
	report(serial, 'HWTEST CASE private IPv4 TCP byte streams, half close and namespace isolation')
	tcp_duplex(second, target)!
	report(serial, 'HWTEST CASE blocked TCP read allows writes through the same file')
}

fn tcp_churn() ! {
	address := unsafe { &C.sockaddr_in(C.alloca(sizeof(C.sockaddr_in))) }
	unsafe { *address = udp_loopback(C.htons(28741)) }
	listener := tcp_listener(address, 0)!
	client := tcp_socket()!
	defer { C.close(client) }
	pending := tcp_socket()!
	defer { C.close(pending) }
	tcp_connect(client, address)!
	require(C.connect(pending, voidptr(address), sizeof(C.sockaddr_in)) == -1 && errnum() == C.ECONNREFUSED,
		'full listener queue refuses extra connection')!
	peer := tcp_accept(listener)!
	defer { C.close(peer) }
	departed := tcp_socket()!
	tcp_connect(departed, address) or {
		C.close(departed)
		return err
	}
	require(C.close(departed) == 0, 'close client before accept')!
	from_departed := tcp_accept(listener)!
	// The byte is output-only. Keep it out of the fixture's libc heap so
	// mapping more heap pages cannot affect the kernel allocation sample.
	byte := unsafe { &u8(C.alloca(sizeof(u8))) }
	closed_read := C.recv(from_departed, byte, 1, 0)
	C.close(from_departed)
	require(closed_read == 0, 'accept child after client departure and read EOF')!
	tcp_connect(pending, address)!
	require(C.send(client, c'outgoing', 8, 0) == 8 && C.send(peer, c'incoming', 8, 0) == 8,
		'queue unread bytes in both stream rings')!
	require(C.send(pending, c'unaccepted', 10, 0) == 10, 'queue unread bytes before accept')!
	require(C.close(listener) == 0, 'retire listener with pending connection')!
	tcp_poll(pending, i16(C.POLLERR), 0, true)!
	require(C.recv(pending, byte, 1, 0) == -1 && errnum() == C.ECONNRESET,
		'retiring listener resets its unaccepted connection')!
}

fn tcp6_churn(mapped bool) ! {
	address := unsafe { &C.sockaddr_in6(C.alloca(sizeof(C.sockaddr_in6))) }
	port := C.htons(28741)
	unsafe { *address = udp6_address(port, !mapped) }
	listener := if mapped { tcp_dual_socket()! } else { tcp6_socket(C.IPPROTO_TCP)! }
	tcp6_listen(listener, address, 0)!
	client := if mapped { tcp_socket()! } else { tcp6_socket(C.IPPROTO_TCP)! }
	defer { C.close(client) }
	pending := if mapped { tcp_dual_socket()! } else { tcp6_socket(C.IPPROTO_TCP)! }
	defer { C.close(pending) }
	size := u32(sizeof(C.sockaddr_in6))
	if mapped {
		// Like the other churn paths, keep syscall addresses on the stack.
		v4 := unsafe { &C.sockaddr_in(C.alloca(sizeof(C.sockaddr_in))) }
		unsafe {
			*v4 = udp_loopback(port)
			*address = udp_mapped_address(port, 0x7f000001)
		}
		tcp_connect(client, v4)!
	} else {
		tcp_connect_address(client, voidptr(address), size)!
	}
	peer := tcp_accept(listener)!
	defer { C.close(peer) }
	tcp_connect_address(pending, voidptr(address), size)!
	require(C.send(client, c'outgoing', 8, 0) == 8 && C.send(peer, c'incoming', 8, 0) == 8
		&& C.send(pending, c'unaccepted', 10, 0) == 10, 'queue unread IPv6 TCP payloads before teardown')!
	require(C.close(listener) == 0, 'retire IPv6 listener with pending connection')!
	tcp_poll(pending, i16(C.POLLERR), 0, true)!
	byte := unsafe { &u8(C.alloca(sizeof(u8))) }
	require(C.recv(pending, byte, 1, 0) == -1 && errnum() == C.ECONNRESET,
		'retiring IPv6 listener resets its unaccepted connection')!
}

fn tcp_failed_accept(serial i32) ! {
	address := unsafe { &C.sockaddr_in(C.alloca(sizeof(C.sockaddr_in))) }
	unsafe { *address = udp_loopback(C.htons(28742)) }
	view := tcp_inventory_open()!
	defer { C.close(view) }
	listener := tcp_listener(address, 0)!
	defer { C.close(listener) }
	client := tcp_socket()!
	defer { C.close(client) }
	tcp_connect(client, address)!
	require(C.send(client, c'unread', 6, 0) == 6, 'queue input before descriptor allocation failure')!
	before := tcp_inventory_rows(view)!
	tcp_inventory_entry(before, listener, '0a', 0, true)!
	tcp_inventory_entry(before, client, '01', 0, true)!
	mut saved := C.rlimit{}
	require(C.getrlimit(C.RLIMIT_NOFILE, &saved) == 0, 'read descriptor limit')!
	limited := C.rlimit{ rlim_max: saved.rlim_max }
	require(C.setrlimit(C.RLIMIT_NOFILE, &limited) == 0, 'prevent descriptor allocation during accept')!
	accepted := C.accept4(listener, unsafe { nil }, unsafe { nil }, C.SOCK_NONBLOCK)
	code := errnum()
	require(C.setrlimit(C.RLIMIT_NOFILE, &saved) == 0, 'restore descriptor limit')!
	if accepted >= 0 { C.close(accepted) }
	require(accepted == -1 && code == C.EMFILE, 'accept reports descriptor allocation failure')!
	tcp_poll(listener, i16(C.POLLIN), 0, false)!
	tcp_poll(client, i16(C.POLLERR), 0, true)!
	mut byte := u8(0)
	require(C.recv(client, &byte, 1, 0) == -1 && errnum() == C.ECONNRESET,
		'failed accept retires the dequeued peer and its unread input')!
	after := tcp_inventory_rows(view)!
	require(after.len == before.len, 'failed accept leaves no extra inventory row')!
	for inode, _ in after {
		require(inode in before, 'failed accept leaves only the original socket inodes')!
	}
	tcp_inventory_entry(after, client, '07', 0, true)!
	report(serial, 'HWTEST CASE TCP descriptor allocation failure retires accepted peer')
}

fn tcp_churn_all(count int) ! {
	for _ in 0 .. count {
		tcp_churn()!
		tcp6_churn(false)!
		tcp6_churn(true)!
	}
}

fn exercise_tcp_churn(serial i32) ! {
	tcp_failed_accept(serial)!
	tcp_churn_all(10)!
	fd := C.open(c'/proc/slabinfo', C.O_RDONLY | C.O_CLOEXEC, 0)
	require(fd >= 0, 'open slab counters for TCP churn')!
	defer { C.close(fd) }
	report_slabs(serial, fd, 'HWTEST TCP SLABS BEFORE')!
	tcp_churn_all(200)!
	report_slabs(serial, fd, 'HWTEST TCP SLABS AFTER')!
	tcp_churn_all(200)!
	report_slabs(serial, fd, 'HWTEST TCP SLABS REPEAT')!
	report(serial, 'HWTEST CASE TCP listener, pending and accepted sockets retire over 400 cycles')
	report(serial, 'HWTEST CASE IPv6 TCP listener, pending and accepted sockets retire over 400 cycles')
	report(serial, 'HWTEST CASE dual-stack TCP listener, pending and accepted sockets retire over 400 cycles')
}

fn udp_churn() ! {
	receiver := udp_socket(0)!
	defer { C.close(receiver) }
	sender := udp_socket(0)!
	defer { C.close(sender) }
	// The syscalls copy their sockaddr immediately. Frame storage avoids
	// user-heap growth that would appear in the kernel slab counters.
	endpoint := unsafe { &C.sockaddr_in(C.alloca(sizeof(C.sockaddr_in))) }
	unsafe { *endpoint = udp_loopback(0) }
	require(C.bind(receiver, voidptr(endpoint), sizeof(C.sockaddr_in)) == 0,
		'bind transient UDP receiver')!
	address := udp_name(receiver, false)!
	unsafe { *endpoint = address }
	packet := 'release queued datagram on final close'
	for _ in 0 .. 3 {
		require(udp_send(sender, endpoint, packet) == packet.len, 'queue transient UDP packet')!
	}
	udp_receive(receiver, packet)!
}

fn udp6_churn(dual bool) ! {
	receiver := if dual { udp_dual_socket()! } else { udp6_socket(false)! }
	defer { C.close(receiver) }
	sender := if dual { udp_dual_socket()! } else { udp6_socket(false)! }
	defer { C.close(sender) }
	mut endpoint := unsafe { &C.sockaddr_in6(C.alloca(sizeof(C.sockaddr_in6))) }
	address_size := u32(sizeof(C.sockaddr_in6))
	unsafe { *endpoint = if dual { udp_mapped_address(0, 0x7f000001) } else { udp6_address(0, true) } }
	require(C.bind(receiver, voidptr(endpoint), address_size) == 0, 'bind transient IPv6 UDP receiver')!
	size := unsafe { &u32(C.alloca(sizeof(u32))) }
	unsafe { *size = address_size }
	require(C.getsockname(receiver, voidptr(endpoint), size) == 0 && unsafe { *size } == address_size,
		'get transient IPv6 UDP port')!
	packet := 'release queued datagram on final close'
	for _ in 0 .. 3 {
		require(udp6_send(sender, endpoint, packet) == packet.len, 'queue transient IPv6 UDP packet')!
	}
	udp6_receive_from(receiver, packet, dual)!
}

fn udp_churn_batch(pairs int) ! {
	for index in 0 .. pairs {
		udp_churn()!
		udp6_churn(index % 2 == 0)!
	}
}

fn report_slabs(serial i32, fd i32, label string) ! {
	// Let the kernel's five-second retirement grace period elapse equally
	// before each observation.
	require(C.sleep(6) == 0, 'settle deferred kernel releases before slab snapshot')!
	mut buffer := [4096]u8{}
	count := C.pread(fd, &buffer[0], buffer.len, 0)
	require(count > 0 && count < buffer.len, 'read complete slab snapshot')!
	report(serial, label)
	require(C.write(serial, &buffer[0], count) == count, 'report slab snapshot')!
}

fn exercise_udp_churn(serial i32, reference bool) ! {
	if reference {
		udp_churn_batch(100)!
	} else {
		udp_churn_batch(10)!
		fd := C.open(c'/proc/slabinfo', C.O_RDONLY | C.O_CLOEXEC, 0)
		require(fd >= 0, 'open slab counters for UDP churn')!
		defer { C.close(fd) }
		report_slabs(serial, fd, 'HWTEST UDP SLABS BEFORE')!
		udp_churn_batch(100)!
		report_slabs(serial, fd, 'HWTEST UDP SLABS AFTER')!
		udp_churn_batch(100)!
		report_slabs(serial, fd, 'HWTEST UDP SLABS REPEAT')!
	}
	report(serial, 'HWTEST CASE UDP open send and close over 200 cycles')
}

fn exercise(serial i32, reference bool) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0
		&& C.getuid() == 1000 && C.getgid() == 1000, 'ordinary credentials')!
	// Match an ordinary exec's procfs ownership after dropping credentials.
	require(C.prctl(C.PR_SET_DUMPABLE, voidptr(1), voidptr(0), voidptr(0), voidptr(0)) == 0, 'ordinary process dumpability')!
	host_udp := udp_socket(0)!
	defer { C.close(host_udp) }
	initial_address := udp_loopback(0)
	require(C.bind(host_udp, voidptr(&initial_address), sizeof(C.sockaddr_in)) == 0, 'bind host UDP receiver')!
	address := udp_name(host_udp, false)!
	require(address.sin_port != 0 && address.sin_addr.s_addr == initial_address.sin_addr.s_addr,
		'host UDP loopback address and ephemeral port')!
	host_udp6 := udp6_socket(false)!
	defer { C.close(host_udp6) }
	address6 := udp6_address(address.sin_port, true)
	address_size6 := u32(sizeof(C.sockaddr_in6))
	require(C.bind(host_udp6, voidptr(&address6), address_size6) == 0, 'bind host IPv6 receiver at the IPv4 port')!
	host_dual_slot := udp_socket(0)!
	defer { C.close(host_dual_slot) }
	require(C.bind(host_dual_slot, voidptr(&initial_address), sizeof(C.sockaddr_in)) == 0, 'bind second host IPv4 receiver')!
	dual_port := udp_name(host_dual_slot, false)!.sin_port
	host_only := udp_socket(0)!
	defer { C.close(host_only) }
	host_only_target := udp_loopback(C.htons(23456))
	require(C.bind(host_only, voidptr(&host_only_target), sizeof(C.sockaddr_in)) == 0, 'bind host-only IPv4 receiver')!
	host_tcp := tcp_listener(&initial_address, 4)!
	defer { C.close(host_tcp) }
	host_tcp_view := tcp_inventory_open()!
	defer { C.close(host_tcp_view) }
	tcp_target := udp_name(host_tcp, false)!
	tcp6_target := udp6_address(tcp_target.sin_port, true)
	host_tcp6 := tcp6_socket(C.IPPROTO_TCP)!
	defer { C.close(host_tcp6) }
	require(udp6_v6only(host_tcp6, 1) == 0, 'select IPv6-only TCP for host listener')!
	tcp6_listen(host_tcp6, &tcp6_target, 4)!
	host_tcp6_view := tcp6_inventory_open()!
	defer { C.close(host_tcp6_view) }
	host_tcp_only := tcp_listener(&initial_address, 4)!
	defer { C.close(host_tcp_only) }
	tcp_host_only := udp_name(host_tcp_only, false)!
	host_tcp_dual_slot := tcp_listener(&initial_address, 4)!
	defer { C.close(host_tcp_dual_slot) }
	dual_tcp_target := udp_name(host_tcp_dual_slot, false)!
	require(C.unshare(C.CLONE_NEWUSER | C.CLONE_NEWNET) == 0, 'create private user and network namespaces')!
	first := route_socket()!
	defer { C.close(first) }
	check_flags(first, false)!
	check_address(first, 2, false)!
	check_address(first, 10, false)!
	first_udp6 := udp6_socket(!reference)!
	defer { C.close(first_udp6) }
	first_tcp6 := tcp6_socket(C.IPPROTO_TCP)!
	defer { C.close(first_tcp6) }
	if !reference { check_udp6_v6only(first_tcp6, 1)! }
	require(udp6_v6only(first_tcp6, 1) == 0, 'select IPv6-only TCP before lo comes up')!
	require(C.bind(first_tcp6, voidptr(&tcp6_target), address_size6) == -1 && errnum() == C.EADDRNOTAVAIL,
		'::1 cannot bind to a TCP socket while lo is down')!
	require(C.bind(first_udp6, voidptr(&address6), address_size6) == -1 && errnum() == C.EADDRNOTAVAIL,
		'IPv6 socket can open before lo is up, but ::1 cannot bind')!
	// Bubblewrap configures the address and link before writing its ID maps.
	check_ack(first, ipv4_request(add_addr), 0)!
	check_address(first, 2, true)!
	check_ack(first, set_link(true), 0)!
	write_map(c'/proc/self/uid_map', '0 1000 1\n')!
	write_map(c'/proc/self/setgroups', 'deny\n')!
	write_map(c'/proc/self/gid_map', '0 1000 1\n')!
	check_flags(first, true)!
	check_address(first, 10, true)!
	require(C.bind(first_udp6, voidptr(&address6), address_size6) == 0, 'bind first private IPv6 receiver')!
	require(udp6_v6only(first_udp6, 1) == -1 && errnum() == C.EINVAL, 'IPv6-only setting is fixed after bind')!
	first_sender6 := udp6_socket(!reference)!
	defer { C.close(first_sender6) }
	udp6_connect(first_udp6, first_sender6, &address6, reference)!
	udp_empty(host_udp6)!
	check_ack(first, set_link(false), 0)!
	check_flags(first, false)!
	check_address(first, 2, true)!
	if !reference {
		check_address(first, 10, false)!
		require(udp6_send(first_sender6, &address6, 'down') == -1 && errnum() == C.ENETUNREACH,
			'IPv6 sends stop when lo goes down')!
	}
	check_ack(first, ipv4_request(delete_addr), 0)!
	check_address(first, 2, false)!
	check_ack(first, set_link(true), 0)!
	check_address(first, 2, true)!
	check_ack(first, ipv4_request(delete_addr), 0)!
	check_ack(first, set_link(true), 0)!
	check_address(first, 2, false)!
	require(udp6_send(first_sender6, &address6, 'no ipv4') == 7, 'IPv6 sends with the IPv4 address removed')!
	udp6_receive(first_udp6, 'no ipv4')!
	check_ack(first, ipv4_request(add_addr), 0)!
	report(serial, 'HWTEST CASE IPv6 UDP ::1 availability follows the namespace link')
	report(serial, 'HWTEST CASE private loopback flags and addresses')
	first_udp := udp_socket(0)!
	defer { C.close(first_udp) }
	first_sender := udp_socket(C.IPPROTO_UDP)!
	defer { C.close(first_sender) }
	require(C.bind(first_udp, voidptr(&address), sizeof(C.sockaddr_in)) == 0, 'bind first private UDP receiver')!
	udp_datagrams(first_udp, first_sender, &address)!
	udp_empty(host_udp)!
	report(serial, 'HWTEST CASE UDP loopback datagrams and connected peer filtering')
	first_dual := bind_dual_wildcard(dual_port)!
	defer { C.close(first_dual) }
	first_tcp := tcp_listener(&tcp_target, 4)!
	defer { C.close(first_tcp) }
	tcp6_listen(first_tcp6, &tcp6_target, 4)!
	first_tcp6_view := tcp6_inventory_open()!
	defer { C.close(first_tcp6_view) }
	first_tcp6_client := tcp6_socket(C.IPPROTO_TCP)!
	defer { C.close(first_tcp6_client) }
	require(udp6_v6only(first_tcp6_client, 1) == 0, 'select IPv6-only TCP for inherited client')!
	first_tcp_view := tcp_inventory_open()!
	defer { C.close(first_tcp_view) }
	first_tcp_client := tcp_socket()!
	defer { C.close(first_tcp_client) }
	first_tcp_dual_slot := tcp_listener(&dual_tcp_target, 4)!
	defer { C.close(first_tcp_dual_slot) }
	first_dual_tcp_client := tcp_dual_socket()!
	defer { C.close(first_dual_tcp_client) }
	mut tcp_alias := udp_loopback(0)
	tcp_alias.sin_addr.s_addr = C.htonl(0x7f000002)
	require(C.bind(first_tcp_client, voidptr(&tcp_alias), sizeof(C.sockaddr_in)) == 0,
		'bind inherited TCP client loopback alias')!

	require(C.unshare(C.CLONE_NEWNET) == 0, 'create second private network namespace')!
	second := route_socket()!
	defer { C.close(second) }
	check_flags(first, true)!
	check_flags(second, false)!
	second_udp := udp_socket(0)!
	defer { C.close(second_udp) }
	set_admin(false)!
	set_udp_link(second_udp, true, C.EPERM)!
	check_flags(second, false)!
	set_admin(true)!
	set_udp_link(second_udp, true, 0)!
	check_flags(second, true)!
	report(serial, 'HWTEST CASE UDP ioctl changes loopback with namespace capability')
	second_udp6 := udp6_socket(!reference)!
	defer { C.close(second_udp6) }
	wildcard6 := udp6_address(address.sin_port, false)
	require(C.bind(second_udp6, voidptr(&wildcard6), address_size6) == 0,
		'bind IPv6 wildcard at the same port in a second private namespace')!
	mut name6 := C.sockaddr_in6{}
	mut size6 := address_size6
	require(C.getsockname(second_udp6, voidptr(&name6), &size6) == 0, 'read bound IPv6 wildcard address')!
	udp6_check_name(&name6, size6, address.sin_port, false)!
	second_sender6 := udp6_socket(!reference)!
	defer { C.close(second_sender6) }
	require(C.bind(second_sender6, voidptr(&address6), address_size6) == -1 && errnum() == C.EADDRINUSE,
		'IPv6 wildcard conflicts with a same-namespace IPv6 loopback bind')!
	check_ack(first, set_link(false), 0)!
	check_flags(first, false)!
	check_flags(second, true)!
	report(serial, 'HWTEST CASE route socket retains its network namespace')
	second_sender := udp_socket(0)!
	defer { C.close(second_sender) }
	require(C.bind(second_udp, voidptr(&address), sizeof(C.sockaddr_in)) == 0, 'bind second private UDP receiver at the same port')!
	require(udp6_send(second_sender6, &address6, 'second v6') == 9, 'send IPv6 UDP in the second namespace')!
	udp6_receive(second_udp6, 'second v6')!
	udp_empty(second_udp)!
	udp_empty(first_udp6)!
	udp_empty(host_udp6)!
	udp6_maximum(second_udp6, second_sender6, &address6)!
	require(C.bind(second_sender, voidptr(&address), sizeof(C.sockaddr_in)) == -1 && errnum() == C.EADDRINUSE,
		'duplicate UDP bind conflicts in the same namespace')!
	require(udp_send(second_sender, &address, 'second') == 6, 'send in second network namespace')!
	udp_receive(second_udp, 'second')!
	udp_queue_limit(second_udp, second_sender, &address, reference)!
	report(serial, 'HWTEST CASE UDP maximum datagram and receive queue budget')
	udp_empty(first_udp)!
	udp_empty(host_udp)!
	if !reference {
		require(udp_send(first_sender, &address, 'down') == -1 && errnum() == C.ENETUNREACH,
			'first UDP descriptor follows its namespace link down')!
		require(C.connect(first_tcp6_client, voidptr(&tcp6_target), address_size6) == -1
			&& errnum() == C.ENETUNREACH, 'inherited IPv6 TCP descriptor follows its namespace link down')!
	}
	check_ack(first, set_link(true), 0)!
	if !reference {
		check_ack(first, ipv4_request(delete_addr), 0)!
		require(udp_send(first_sender, &address, 'unassigned') == -1 && errnum() == C.ENETUNREACH,
			'first UDP descriptor requires a configured IPv4 address')!
		check_ack(first, ipv4_request(add_addr), 0)!
	}
	require(udp_send(first_sender, &address, 'first') == 5, 'first UDP descriptor follows its namespace link up')!
	udp_receive(first_udp, 'first')!
	require(udp6_send(first_sender6, &address6, 'first v6') == 8, 'first IPv6 descriptor follows its namespace link up')!
	udp6_receive(first_udp6, 'first v6')!
	udp_empty(second_udp6)!
	udp_empty(host_udp6)!
	udp_empty(second_udp)!
	udp_empty(host_udp)!
	mut outside := address
	outside.sin_addr.s_addr = C.htonl(0xc0000201)
	require(udp_send(second_sender, &outside, 'unroutable') == -1 && errnum() == C.ENETUNREACH,
		'private UDP has no route to a non-loopback address')!
	require(udp_send(host_udp, &address, 'host') == 4, 'inherited host descriptor sends to host loopback')!
	udp_receive(host_udp, 'host')!
	udp_empty(first_udp)!
	udp_empty(second_udp)!
	require(udp6_send(host_udp6, &address6, 'host v6') == 7, 'inherited host IPv6 descriptor uses its own network')!
	udp6_receive(host_udp6, 'host v6')!
	udp_empty(first_udp6)!
	udp_empty(second_udp6)!
	report(serial, 'HWTEST CASE IPv6 UDP isolates ports by family and creation namespace')
	report(serial, 'HWTEST CASE UDP sockets retain their network namespace and isolate ports')
	second_dual := bind_dual_wildcard(dual_port)!
	defer { C.close(second_dual) }
	udp_dual_conflicts(dual_port)!
	report(serial, 'HWTEST CASE dual-stack UDP wildcard and specific bind conflicts')
	dual_target := udp_mapped_address(dual_port, 0x7f000001)
	require(udp6_send(first_dual, &dual_target, 'first dual') == 10, 'inherited dual descriptor sends in its original namespace')!
	udp6_receive_from(first_dual, 'first dual', true)!
	udp_empty(second_dual)!
	udp_dual_exchange(second_dual, second_sender, dual_port, host_only_target.sin_port)!
	udp_empty(first_dual)!
	udp_empty(host_dual_slot)!
	udp_empty(host_only)!
	report(serial, 'HWTEST CASE dual-stack UDP source names, payload limits and namespace isolation')
	check_ack(second, ipv4_request(delete_addr), 0)!
	tcp6_isolation(serial, host_tcp6, first_tcp6, first_tcp6_client, &tcp6_target, reference,
		TcpInventory{host: host_tcp6_view, first: first_tcp6_view})!
	check_ack(second, ipv4_request(add_addr), 0)!
	tcp_isolation(serial, host_tcp, first_tcp, first_tcp_client, &tcp_target, &tcp_host_only, reference,
		TcpInventory{host: host_tcp_view, first: first_tcp_view})!
	tcp_dual_stacks(serial, host_tcp_dual_slot, first_tcp_dual_slot, first_dual_tcp_client, dual_tcp_target.sin_port,
		tcp_host_only.sin_port, reference)!
	exercise_udp_churn(serial, reference)!
	if !reference { exercise_tcp_churn(serial)! }

	set_admin(false)!
	check_ack(second, set_link(false), -C.EPERM)!
	reader := route_socket()!
	defer { C.close(reader) }
	set_admin(true)!
	check_ack(reader, set_link(false), -C.EPERM)!
	check_flags(second, true)!
	report(serial, 'HWTEST CASE loopback changes require opener and caller capability')
	if !reference {
		check_reply_capacity(second)!
		report(serial, 'HWTEST CASE a full reply queue leaves loopback unchanged')
	}
}

fn configure_reference_host() ! {
	fd := route_socket()!
	defer { C.close(fd) }
	check_ack(fd, set_link(true), 0)!
}

fn main() {
	reference := os.args.contains('--reference')
	serial := if reference { i32(1) } else { C.open(serial_device, C.O_WRONLY, 0) }
	if serial < 0 { exit(1) }
	report(serial, 'HWTEST START netns-loopback')
	if unsafe { C.mount(c'proc', c'/proc', c'proc', 0, nil) } != 0 && errnum() != C.EBUSY {
		report(serial, 'HWTEST FAIL could not mount procfs (${errnum()})')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	if reference {
		configure_reference_host() or {
			report(serial, 'HWTEST FAIL initial Linux loopback ${err}')
			C.reboot(C.RB_POWER_OFF)
			return
		}
	}
	child := i32(C.fork())
	if child == 0 {
		exercise(serial, reference) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := i32(-1)
	if child > 0 && unsafe { C.waitpid(child, &status, 0) } == child && status == 0 {
		report(serial, 'HWTEST PASS netns-loopback')
	} else {
		report(serial, 'HWTEST FAIL loopback child status ${status}')
	}
	C.reboot(C.RB_POWER_OFF)
}
