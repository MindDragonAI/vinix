// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmcore

import crypto.rand
import os
import tools.ovmfboot

struct TemplateLaunch {
	bank string
	sha256 string
	restart bool
}

fn (launch TemplateLaunch) prepare(state string, config Config) !string {
	if config.architecture != 'x86_64' { return error('OVMF template launch requires x86_64') }
	if config.execution_snapshots { return error('OVMF template launch requires raw firmware variables') }
	check_start_snapshot(state)!
	check_working_vars(state + '/vars.fd', false)!
	check_working_vars(state + '/vars.previous.fd', true)!
	staged := state + '/.vars-launch-' + rand.bytes(16)!.hex()
	ovmfboot.prepare_template(launch.bank, launch.sha256, staged)!
	return staged
}

fn (launch TemplateLaunch) install(state string, staged string) ! {
	if cancelled() { return error('template launch interrupted') }
	if ovmfboot.selected_template(launch.bank)!.sha256 != launch.sha256 {
		return error('firmware template selection changed before launch')
	}
	working := state + '/vars.fd'
	previous := state + '/vars.previous.fd'
	check_working_vars(working, false)!
	check_working_vars(previous, true)!
	backup := staged + '.previous'
	os.link(working, backup)!
	defer { os.rm(backup) or {} }
	os.rename(backup, previous)!
	os.rename(staged, working)!
}

fn check_working_vars(path string, may_be_absent bool) ! {
	info := os.lstat(path) or {
		if may_be_absent && err.code() == C.ENOENT { return }
		return err
	}
	if info.get_filetype() != .regular || info.uid != u32(os.getuid()) {
		return error('expected a regular firmware variables file owned by this user: ${path}')
	}
}

fn restore_working_vars(state string) ! {
	os.rename(state + '/vars.previous.fd', state + '/vars.fd')!
}
