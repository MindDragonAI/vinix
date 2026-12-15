// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module sshservice

import json2

fn test_ssh_status_export_projects_only_the_two_observations() {
	for running in [false, true]! {
		for profile_present in [false, true]! {
			status := ListenerStatus{
				version:              7
				running:              running
				boot_profile_present: profile_present
			}
			assert json2.encode(status.exported()) == '{"version":1,"running":${running},"boot_profile_present":${profile_present}}'
		}
	}
}
