// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module netlink

import errno
import socket.inet

const nlm_f_excl = u16(0x200)

fn attribute_name_is(req voidptr, offset u64, length u64, name string) bool {
	if length != u64(name.len) + 5 { return false }
	bytes := unsafe { &u8(u64(req) + offset + 4) }
	for i in 0 .. name.len {
		if unsafe { bytes[i] } != name[i] { return false }
	}
	return unsafe { bytes[name.len] == 0 }
}

fn loopback_change(kind u16, flags u16, req voidptr, length u64, state &u32) i32 {
	if flags & nlm_f_request == 0 { return -i32(errno.einval) }
	is_link := kind == rtm_newlink || kind == rtm_setlink
	start := if is_link { u64(32) } else { u64(24) }
	if length < start { return -i32(errno.einval) }
	index := read_u32(req, 20)
	if index != 1 && !(is_link && index == 0) { return -enodev }
	mut named := false
	mut addressed := false
	mut offset := start
	for offset < length {
		if length - offset < 4 { return -i32(errno.einval) }
		size := u64(read_u16(req, offset))
		if size < 4 || size > length - offset { return -i32(errno.einval) }
		attribute := read_u16(req, offset + 2)
		if is_link && attribute == ifla_ifname {
			if !attribute_name_is(req, offset, size, 'lo') { return -enodev }
			named = true
		} else if !is_link && attribute == ifa_label {
			if !attribute_name_is(req, offset, size, 'lo') { return -eopnotsupp }
		} else if !is_link && attribute in [ifa_address, ifa_local]! {
			if size != 8 { return -i32(errno.einval) }
			if read_u32(req, offset + 4) != inet.loopback_ipv4_address { return -eopnotsupp }
			addressed = true
		} else {
			return -eopnotsupp
		}
		offset += (size + 3) & ~u64(3)
	}
	if is_link {
		if index == 0 && !named { return -enodev }
		if read_u32(req, 28) != inet.iff_up { return -eopnotsupp }
		if read_u32(req, 24) & inet.iff_up != 0 {
			if unsafe { *state } & inet.iff_up == 0 {
				unsafe { *state = *state | inet.iff_up | inet.loopback_ipv4_configured }
			}
		} else {
			unsafe { *state = *state & ~inet.iff_up }
		}
		return 0
	}
	if !addressed { return -i32(errno.einval) }
	family_prefix := read_u16(req, 16)
	if family_prefix != (u16(8 << 8) | u16(af_inet)) { return -eopnotsupp }
	attributes := read_u16(req, 18)
	if u8(attributes) & ~ifa_f_permanent != 0 || (attributes >> 8) !in [u16(0), u16(rt_scope_host)]! {
		return -eopnotsupp
	}
	configured := unsafe { *state } & inet.loopback_ipv4_configured != 0
	if kind == rtm_deladdr {
		if !configured { return -i32(errno.eaddrnotavail) }
		unsafe { *state = *state & ~inet.loopback_ipv4_configured }
	} else {
		if configured && flags & nlm_f_excl != 0 { return -i32(errno.eexist) }
		unsafe { *state = *state | inet.loopback_ipv4_configured }
	}
	return 0
}
