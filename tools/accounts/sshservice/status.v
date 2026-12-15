// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module sshservice

struct ListenerStatus {
	version              int = 1
	running              bool
	boot_profile_present bool
}

struct ListenerStatusExport {
	version              int = 1
	running              bool
	boot_profile_present bool
}

fn (status ListenerStatus) exported() ListenerStatusExport {
	return ListenerStatusExport{
		running:              status.running
		boot_profile_present: status.boot_profile_present
	}
}
