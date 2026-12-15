// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import hwhost
import os

const usage = "Usage: v -path '@vlib|@vmodules|tests/hardware-platform' run " +
	'tests/developer-tools/diff-patch/run.v aarch64|x86_64 KERNEL OVERLAY\n' +
	'OVERLAY contains /usr/bin/diff, /usr/bin/patch and their runtime libraries for the guest.'

fn run_native(arch string, kernel string, overlay string, state string) ! {
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	source := os.join_path(root, 'tests', 'developer-tools', 'diff-patch', 'guest.v')
	guest := hwhost.build_program(host, source, state, 'init', ['tools'])!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:     'native-diff-patch'
		arches:   [arch]
		qemu:     ['-nic', 'none']
		required: ['HWTEST PASS native-diff-patch UID/GID 1000']
		ending:   .running
	}, hwhost.Run{
		kernel:  kernel
		guest:   guest
		extras:  overlay
		state:   os.join_path(state, 'vm')
		timeout: 120
	})
	if !outcome.passed {
		eprintln(outcome.tail.join('\n'))
		return error(outcome.reason)
	}
}

fn run() ! {
	if os.args.len != 4 || os.args[1] !in hwhost.architectures {
		return error(usage)
	}
	arch := os.args[1]
	kernel := os.real_path(os.args[2])
	overlay := os.real_path(os.args[3])
	if !os.is_file(kernel) || !os.is_executable(os.join_path(overlay, 'usr', 'bin', 'diff'))
		|| !os.is_executable(os.join_path(overlay, 'usr', 'bin', 'patch')) {
		return error('expected a kernel and a GNU diff and patch overlay')
	}
	cache := os.join_path(os.home_dir(), '.cache')
	os.mkdir_all(cache)!
	state := os.join_path(cache, 'vinix-diff-patch-vm-${os.getpid()}')
	os.mkdir(state, mode: 0o700)!
	run_native(arch, kernel, overlay, state) or {
		os.rmdir_all(state)!
		return err
	}
	os.rmdir_all(state)!
	println('PASS ${arch} Vinix GNU diff and patch round trip as UID/GID 1000')
}

fn main() {
	hwhost.watch_interrupts()
	run() or {
		eprintln(err)
		exit(1)
	}
}
