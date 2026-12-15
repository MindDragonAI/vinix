// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name: 'netns-loopback'
		guest: 'tests/netns-loopback/guest.c.v'
		scenarios: [hwhost.Scenario{
			name: 'netns-loopback'
			about: 'loopback configuration, UDP delivery, TCP streams and socket ownership in private namespaces'
			arches: ['aarch64', 'x86_64']
			qemu: ['-smp', '2', '-nic', 'none']
			required: [
				'HWTEST START netns-loopback',
				'HWTEST CASE private loopback flags and addresses',
				'HWTEST CASE IPv6 UDP ::1 availability follows the namespace link',
				'HWTEST CASE UDP loopback datagrams and connected peer filtering',
				'HWTEST CASE UDP ioctl changes loopback with namespace capability',
				'HWTEST CASE route socket retains its network namespace',
				'HWTEST CASE UDP sockets retain their network namespace and isolate ports',
				'HWTEST CASE IPv6 UDP isolates ports by family and creation namespace',
				'HWTEST CASE dual-stack UDP wildcard and specific bind conflicts',
				'HWTEST CASE dual-stack UDP source names, payload limits and namespace isolation',
				'HWTEST CASE UDP maximum datagram and receive queue budget',
				'HWTEST CASE private IPv4 TCP byte streams, half close and namespace isolation',
				'HWTEST CASE TCP procfs inventory captures namespaces, socket inodes, receive queues and final close',
				'HWTEST CASE private IPv6 TCP streams, half close and namespace isolation',
				'HWTEST CASE IPv6 TCP procfs inventory retains its opener and releases inodes',
				'HWTEST CASE dual-stack TCP wildcard and specific bind conflicts',
				'HWTEST CASE dual-stack TCP names, proc inventories and namespace isolation',
				'HWTEST CASE blocked TCP read allows writes through the same file',
				'HWTEST UDP SLABS BEFORE',
				'HWTEST UDP SLABS AFTER',
				'HWTEST UDP SLABS REPEAT',
				'HWTEST CASE UDP open send and close over 200 cycles',
				'HWTEST CASE TCP descriptor allocation failure retires accepted peer',
				'HWTEST TCP SLABS BEFORE',
				'HWTEST TCP SLABS AFTER',
				'HWTEST TCP SLABS REPEAT',
				'HWTEST CASE TCP listener, pending and accepted sockets retire over 400 cycles',
				'HWTEST CASE IPv6 TCP listener, pending and accepted sockets retire over 400 cycles',
				'HWTEST CASE dual-stack TCP listener, pending and accepted sockets retire over 400 cycles',
				'HWTEST CASE loopback changes require opener and caller capability',
				'HWTEST CASE a full reply queue leaves loopback unchanged',
				'HWTEST PASS netns-loopback',
			]
			ending: .poweroff
			timeout: 120
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
