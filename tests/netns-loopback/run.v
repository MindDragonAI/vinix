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
			about: 'loopback configuration and route descriptor lifetime in private namespaces'
			arches: ['aarch64', 'x86_64']
			qemu: ['-smp', '2', '-nic', 'none']
			required: [
				'HWTEST START netns-loopback',
				'HWTEST CASE private loopback flags and addresses',
				'HWTEST CASE route socket retains its network namespace',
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
