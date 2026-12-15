// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name: 'cgroup-delegation'
		guest: 'tests/resource-groups/delegation/guest.c.v'
		scenarios: [
			hwhost.Scenario{
				name: 'delegation'
				about: 'ordinary-account cgroup delegation and placement boundaries'
				arches: ['aarch64', 'x86_64']
				qemu: ['-smp', '2']
				required: [
					'HWTEST START delegation',
					'HWTEST CASE ordinary delegation creates owned controls',
					'HWTEST CASE internal migration and inherited pids quota enforced',
					'HWTEST CASE migration and clone stay inside delegation',
					'HWTEST CASE stale directory cannot receive a direct clone',
					'HWTEST CASE cgroup namespace rejects outside placement through inherited descriptors',
					'HWTEST PASS delegation',
				]
				ending: .poweroff
				timeout: 90
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
