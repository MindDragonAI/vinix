// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name: 'ptrace'
		guest: 'tests/ptrace/guest.c.v'
		scenarios: [
			hwhost.Scenario{
				name: 'ptrace'
				about: 'opt-in debugging of an ordinary-account child'
				arches: ['aarch64', 'x86_64']
				qemu: ['-smp', '2']
				required: [
					'HWTEST START ptrace',
					'HWTEST CASE opted-in child stops at SIGSTOP and executable entry',
					'HWTEST CASE __WALL waits for opted-in child stops and exit',
					'HWTEST CASE trace stop reports the sender and queued value',
					'HWTEST CASE TRACEEXEC reports the event code and former TID',
					'HWTEST CASE PEEK reads resident tracee text and data',
					'HWTEST CASE SETREGSET edits a stopped child and applies its return frame',
					'HWTEST CASE trace access refuses peers and nondumpable children',
					'HWTEST CASE repeated tracing, SIGKILL and tracer exit',
					'HWTEST PASS ptrace',
				]
				ending: .poweroff
				timeout: 120
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
