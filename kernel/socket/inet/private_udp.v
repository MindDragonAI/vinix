// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module inet

import errno
import file
import memory
import proc
import resource
import security
import socket.public as sock_pub
import stat

const ipproto_udp = 17
const udp_payload_max = u64(65507)
const udp_queue_max = u64(65536)
const udp_queue_budget = 2 * udp_queue_max
const udp_ephemeral_first = u16(49152)

struct UdpAddress {
	address u32
	port    u16
}

struct UdpPacket {
mut:
	next   &UdpPacket = unsafe { nil }
	source UdpAddress
	length u32
}

// The transport lock serializes binding, delivery and retirement. A private
// socket belongs to its creation namespace for the life of the descriptor.
struct PrivateUdp {
mut:
	network       &proc.Namespace
	socket        &InetSocket
	next_binding  &PrivateUdp = unsafe { nil }
	local         UdpAddress
	peer          UdpAddress
	head          &UdpPacket = unsafe { nil }
	tail          &UdpPacket = unsafe { nil }
	queued_bytes  u64
	queued_charge u64
	pending_error int
	no_read       bool
	no_write      bool
}

pub fn create_user_socket(@type int, protocol int, family int) ?&InetSocket {
	proc.lock_table()
	mut network := current_network_namespace()
	if proc.is_initial_namespace(network) {
		proc.unlock_table()
		return create_family(@type, protocol, family)
	}
	if family != sock_pub.af_inet || @type & sock_pub.sock_type_mask != sock_pub.sock_dgram
		|| (protocol != 0 && protocol != ipproto_udp) {
		proc.unlock_table()
		errno.set(errno.eafnosupport)
		return none
	}
	proc.get_namespace(mut network)
	proc.unlock_table()

	// Cover the socket and its receive queue, including slab rounding.
	charge := proc.reserve_kernel(.socket, udp_queue_budget + 8192) or {
		proc.put_namespace(mut network)
		return none
	}
	mut socket := &InetSocket{
		kernel_charge: charge
		family:        family
		socktype:      sock_pub.sock_dgram
		protocol:      ipproto_udp
		status:        file.pollout
	} @[freed]
	socket.private_udp = &PrivateUdp{
		network: network
		socket:  socket
	} @[freed]
	sockets_lock.acquire()
	socket.stat.ino = socket_inode_counter
	socket_inode_counter++
	sockets_lock.release()
	socket.stat.mode = stat.ifsock | 0o777
	socket.box = &resource.Resource(socket) @[freed]
	return socket
}

fn udp_net_port(port u16) u16 {
	return (port >> 8) | (port << 8)
}

fn (udp &PrivateUdp) loopback_route(address u32) bool {
	state := loopback_state(udp.network)
	return address & 0xff == 127 && state & (iff_up | loopback_ipv4_configured) ==
		(iff_up | loopback_ipv4_configured)
}

fn (udp &PrivateUdp) bound_socket(port u16, address u32) &PrivateUdp {
	mut candidate := unsafe { &PrivateUdp(udp.network.net_udp_bindings) }
	for candidate != unsafe { nil } {
		if candidate.local.port == port
			&& (candidate.local.address == 0 || address == 0 || candidate.local.address == address) {
			return candidate
		}
		candidate = candidate.next_binding
	}
	return unsafe { nil }
}

fn (mut udp PrivateUdp) bind_address(address u32, requested_port u16) int {
	if udp.local.port != 0 { return -int(errno.einval) }
	if address != 0 && (address & 0xff != 127
		|| loopback_state(udp.network) & loopback_ipv4_configured == 0) {
		return -int(errno.eaddrnotavail)
	}
	mut port := requested_port
	if port != 0 {
		if udp.bound_socket(port, address) != unsafe { nil } {
			return -int(errno.eaddrinuse)
		}
	} else {
		for _ in 0 .. (65536 - int(udp_ephemeral_first)) {
			mut next := udp.network.net_udp_next_port
			if next < udp_ephemeral_first { next = udp_ephemeral_first }
			udp.network.net_udp_next_port = next + 1
			candidate := udp_net_port(next)
			if udp.bound_socket(candidate, address) == unsafe { nil } {
				port = candidate
				break
			}
		}
		if port == 0 { return -int(errno.eaddrinuse) }
	}
	udp.local = UdpAddress{ address: address, port: port }
	udp.next_binding = unsafe { &PrivateUdp(udp.network.net_udp_bindings) }
	udp.network.net_udp_bindings = voidptr(udp)
	return 0
}

fn (mut udp PrivateUdp) bind_socket(endpoint &C.vinix_net_endpoint) ? {
	port := udp_net_port(endpoint.port)
	if port != 0 && port < 1024 {
		proc.lock_table()
		allowed := proc.has_namespace_capability(proc.current_thread().process,
			proc.cap_net_bind_service, udp.network.owner_user)
		proc.unlock_table()
		if !allowed {
			security.event(security.event_network, true, u64(port), 'bind')
			errno.set(errno.eacces)
			return none
		}
	}
	net_lock.acquire()
	ret := udp.bind_address(endpoint.words[0], endpoint.port)
	net_lock.release()
	if ret != 0 {
		set_error(ret)
		return none
	}
}

fn (mut udp PrivateUdp) connect_socket(endpoint &C.vinix_net_endpoint) int {
	if endpoint.family == sock_pub.af_unspec {
		udp.peer = UdpAddress{}
		udp.pending_error = 0
		return 0
	}
	address := if endpoint.words[0] == 0 { loopback_ipv4_address } else { endpoint.words[0] }
	if endpoint.port == 0 { return -int(errno.einval) }
	if !udp.loopback_route(address) { return -int(errno.enetunreach) }
	if udp.local.port == 0 {
		ret := udp.bind_address(0, 0)
		if ret != 0 { return ret }
	}
	udp.peer = UdpAddress{ address: address, port: endpoint.port }
	udp.pending_error = 0
	return 0
}

fn (udp &PrivateUdp) socket_name(peer bool, mut endpoint C.vinix_net_endpoint) int {
	mut address := udp.local.address
	mut port := udp.local.port
	if peer {
		if udp.peer.port == 0 { return -int(errno.enotconn) }
		address = udp.peer.address
		port = udp.peer.port
	} else if address == 0 && udp.peer.port != 0 {
		address = loopback_ipv4_address
	}
	endpoint.family = sock_pub.af_inet
	endpoint.words[0] = address
	endpoint.port = port
	return 0
}

fn (mut udp PrivateUdp) take_error() int {
	value := udp.pending_error
	udp.pending_error = 0
	return value
}

fn (mut udp PrivateUdp) send(buffer voidptr, count u64, endpoint &C.vinix_net_endpoint) int {
	if count > udp_payload_max { return -int(errno.emsgsize) }
	if udp.no_write { return -int(errno.epipe) }
	pending := udp.take_error()
	if pending != 0 { return -pending }
	mut destination := udp.peer
	if endpoint != unsafe { nil } {
		if endpoint.port == 0 { return -int(errno.einval) }
		destination = UdpAddress{
			address: if endpoint.words[0] == 0 { loopback_ipv4_address } else { endpoint.words[0] }
			port:    endpoint.port
		}
	}
	if destination.port == 0 { return -int(errno.edestaddrreq) }
	if !udp.loopback_route(destination.address) { return -int(errno.enetunreach) }
	if udp.local.port == 0 {
		ret := udp.bind_address(0, 0)
		if ret != 0 { return -int(errno.enobufs) }
	}
	source := UdpAddress{
		address: if udp.local.address == 0 { loopback_ipv4_address } else { udp.local.address }
		port:    udp.local.port
	}
	mut receiver := udp.bound_socket(destination.port, destination.address)
	if receiver != unsafe { nil } && (receiver.peer.port == 0 || receiver.peer == source) {
		receiver.enqueue(buffer, count, source)
	} else if udp.peer == destination {
		udp.pending_error = int(errno.econnrefused)
	}
	return int(count)
}

fn (mut udp PrivateUdp) enqueue(buffer voidptr, count u64, source UdpAddress) {
	// Store the payload immediately after the header in one allocation.
	size := sizeof(UdpPacket) + count
	if udp.queued_bytes + size > udp_queue_max { return }
	charge := memory.packed_allocation_charge(size)
	if udp.queued_charge + charge > udp_queue_budget { return }
	mut packet := unsafe { &UdpPacket(memory.malloc_packed_fallible(size)) }
	if packet == unsafe { nil } { return }
	unsafe {
		*packet = UdpPacket{ source: source, length: u32(count) }
		if count != 0 {
			C.memcpy(voidptr(u64(packet) + sizeof(UdpPacket)), buffer, count)
		}
	}
	if udp.tail == unsafe { nil } {
		udp.head = packet
	} else {
		udp.tail.next = packet
	}
	udp.tail = packet
	udp.queued_bytes += size
	udp.queued_charge += charge
	udp.socket.refresh_status()
}

fn (mut udp PrivateUdp) discard_head() {
	packet := udp.head
	udp.head = packet.next
	if udp.head == unsafe { nil } { udp.tail = unsafe { nil } }
	size := sizeof(UdpPacket) + packet.length
	udp.queued_bytes -= size
	udp.queued_charge -= memory.packed_allocation_charge(size)
	unsafe { free(packet) }
}

fn (mut udp PrivateUdp) receive(buffer voidptr, count u64, mut endpoint C.vinix_net_endpoint, flags int) int {
	pending := udp.take_error()
	if pending != 0 { return -pending }
	if endpoint != unsafe { nil } {
		endpoint.family = sock_pub.af_inet
		endpoint.port = 0
		endpoint.words[0] = 0
	}
	packet := udp.head
	if packet == unsafe { nil } {
		return if udp.no_read { 0 } else { -int(errno.eagain) }
	}
	length := u64(packet.length)
	copied := if count < length { count } else { length }
	unsafe {
		if copied != 0 {
			C.memcpy(buffer, voidptr(u64(packet) + sizeof(UdpPacket)), copied)
		}
	}
	if endpoint != unsafe { nil } {
		endpoint.words[0] = packet.source.address
		endpoint.port = packet.source.port
	}
	if flags & 2 == 0 { udp.discard_head() }
	return int(if flags & 0x20 != 0 { length } else { copied })
}

fn (udp &PrivateUdp) available() int {
	return if udp.head == unsafe { nil } { 0 } else { int(udp.head.length) }
}

fn (udp &PrivateUdp) readiness() int {
	mut ready := ready_write
	if udp.head != unsafe { nil } || udp.no_read { ready |= ready_read }
	if udp.pending_error != 0 { ready |= ready_error }
	return ready
}

fn (mut udp PrivateUdp) shutdown(how int) int {
	if how < 0 || how > 2 { return -int(errno.einval) }
	if udp.peer.port == 0 { return -int(errno.enotconn) }
	if how != 1 { udp.no_read = true }
	if how != 0 { udp.no_write = true }
	return 0
}

fn (mut udp PrivateUdp) close() {
	net_lock.acquire()
	if udp.local.port != 0 {
		mut previous := unsafe { &PrivateUdp(nil) }
		mut candidate := unsafe { &PrivateUdp(udp.network.net_udp_bindings) }
		for voidptr(candidate) != voidptr(udp) {
			previous = candidate
			candidate = candidate.next_binding
		}
		if previous == unsafe { nil } {
			udp.network.net_udp_bindings = voidptr(udp.next_binding)
		} else {
			previous.next_binding = udp.next_binding
		}
	}
	for udp.head != unsafe { nil } {
		udp.discard_head()
	}
	net_lock.release()
	proc.put_namespace(mut udp.network)
	unsafe { free(udp) }
}
