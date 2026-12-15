// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module installedproof

pub const fixture_root = '/usr/share/vinix-installed-development'
pub const developer_home = '/home/developer'
pub const combined_marker = fixture_root + '/combined'
pub const combined_desktop_v = '/opt/vlang-desktop/v'

pub enum WorkloadKind {
	lscpu
	kernel
	userland
	desktop
}

pub const combined_workloads = [WorkloadKind.kernel, .userland, .desktop]

pub struct Workload {
pub:
	plan   string
	output string
}

pub fn workload(kind WorkloadKind) Workload {
	return match kind {
		.lscpu { Workload{fixture_root + '/plan.json', developer_home + '/lscpu-build'} }
		.kernel { Workload{fixture_root + '/kernel-plan.json', developer_home + '/kernel-build'} }
		.userland { Workload{userland_plan, userland_output} }
		.desktop { Workload{fixture_root + '/desktop-plan.json', desktop_output} }
	}
}
