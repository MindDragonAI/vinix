// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:      'signal-sender-uid'
		guest:     'tests/signal-sender-uid/guest.c.v'
		scenarios: [
			hwhost.Scenario{
				name:     'signal-sender-uid'
				about:    'sender UID through nested user namespace maps'
				arches:   ['aarch64', 'x86_64']
				qemu:     ['-smp', '2']
				required: [
					'HWTEST START signal-sender-uid',
					'HWTEST CASE initial namespace preserves ordinary UID 1000',
					'HWTEST CASE nested receiver maps kernel senders to UID 42',
					'HWTEST CASE nested message queue notification reports sender UID 42',
					'HWTEST CASE nested receiver reports unmapped sender UID 65534',
					'HWTEST CASE caller-supplied siginfo fields survive unchanged',
					'HWTEST PASS signal-sender-uid',
				]
				ending:   .poweroff
				timeout:  90
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
