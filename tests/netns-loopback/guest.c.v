// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import encoding.binary
import os

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <sched.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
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
fn C.send(i32, voidptr, usize, i32) i64
fn C.recv(i32, voidptr, usize, i32) i64
fn C.setsockopt(i32, i32, i32, voidptr, u32) i32
fn C.waitpid(i32, &i32, i32) i32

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

fn exercise(serial i32, reference bool) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0
		&& C.getuid() == 1000 && C.getgid() == 1000, 'ordinary credentials')!
	// Match an ordinary exec's procfs ownership after dropping credentials.
	require(C.prctl(C.PR_SET_DUMPABLE, voidptr(1), voidptr(0), voidptr(0), voidptr(0)) == 0, 'ordinary process dumpability')!
	require(C.unshare(C.CLONE_NEWUSER | C.CLONE_NEWNET) == 0, 'create private user and network namespaces')!
	first := route_socket()!
	defer { C.close(first) }
	check_flags(first, false)!
	check_address(first, 2, false)!
	// Bubblewrap configures the address and link before writing its ID maps.
	check_ack(first, ipv4_request(add_addr), 0)!
	check_address(first, 2, true)!
	check_ack(first, set_link(true), 0)!
	write_map(c'/proc/self/uid_map', '0 1000 1\n')!
	write_map(c'/proc/self/setgroups', 'deny\n')!
	write_map(c'/proc/self/gid_map', '0 1000 1\n')!
	check_flags(first, true)!
	check_address(first, 10, true)!
	check_ack(first, set_link(false), 0)!
	check_flags(first, false)!
	check_address(first, 2, true)!
	check_ack(first, ipv4_request(delete_addr), 0)!
	check_address(first, 2, false)!
	check_ack(first, set_link(true), 0)!
	check_address(first, 2, true)!
	check_ack(first, ipv4_request(delete_addr), 0)!
	check_ack(first, set_link(true), 0)!
	check_address(first, 2, false)!
	check_ack(first, ipv4_request(add_addr), 0)!
	report(serial, 'HWTEST CASE private loopback flags and addresses')

	require(C.unshare(C.CLONE_NEWNET) == 0, 'create second private network namespace')!
	second := route_socket()!
	defer { C.close(second) }
	check_flags(first, true)!
	check_flags(second, false)!
	check_ack(second, set_link(true), 0)!
	check_ack(first, set_link(false), 0)!
	check_flags(first, false)!
	check_flags(second, true)!
	report(serial, 'HWTEST CASE route socket retains its network namespace')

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
