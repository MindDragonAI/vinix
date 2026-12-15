// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import devcore
import hwhost
import json2
import os
import sourcecommand
import tests.development.referencecore

const size_mib = 192
const first_pass = 'POSTGRESQL PASS transaction, rollback, peer/SCRAM policy and clean stop'
const second_pass = 'POSTGRESQL PASS cold reopen, exact committed row, role restrictions and clean stop'

fn tool(name string, key string) !string {
	return os.find_abs_path_of_executable(os.getenv_opt(key) or { name })
}

fn checked(args []string, log string) !string {
	result := sourcecommand.capture_full(args, os.environ(), 90, 64 * 1024, unsafe { nil })!
	os.write_file(log, result.stdout + result.stderr)!
	if result.status != 0 { return error('${args[0]} exited ${result.status}. See ${log}') }
	return result.stdout
}

fn verify_disk(state string) ! {
	disk := state + '/vm/postgresql.ext2'
	checked([tool('e2fsck', 'VINIX_E2FSCK')!, '-fn', disk], state + '/disk-check.log')!
	debugfs := tool('debugfs', 'VINIX_DEBUGFS')!
	for phase in ['committed', 'reopened'] {
		marker := checked([debugfs, '-R', 'cat /fixture/${phase}', disk], state + '/readback-${phase}.log')!
		if marker != '42|durable\n' {
			return error('missing exact ${phase} receipt on the stopped disk')
		}
	}
	for phase in ['first', 'second'] {
		log := checked([debugfs, '-R', 'cat /fixture/${phase}.log', disk], state + '/readback-${phase}.log')!
		if !log.contains('database system is ready to accept connections') || !log.contains('database system is shut down') {
			return error('missing PostgreSQL startup or shutdown in the ${phase} stopped-disk log')
		}
	}
	for log_name, marker in {
		'serial.log':   first_pass
		'serial-2.log': second_pass
	} {
		if !os.read_file(state + '/vm/' + log_name)!.contains(marker) {
			return error('missing expected verdict in ${log_name}')
		}
	}
	println('Verified PostgreSQL transactions and protected local connections across both cold boots')
}

fn run() ! {
	if os.args.len != 7 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('Usage: run.v ARCH KERNEL KERNEL_SHA256 OVERLAY OVERLAY_SHA256 FRESH_STATE')
	}
	arch := os.args[1]
	kernel := devcore.Pin{os.real_path(os.args[2]), os.args[3]}
	overlay := devcore.Pin{os.real_path(os.args[4]), os.args[5]}
	if !os.is_file(kernel.path) || !os.is_dir(overlay.path) {
		return error('expected a kernel file and an Alpine PostgreSQL overlay directory')
	}
	for pin in [kernel, overlay] { devcore.verify(pin)! }
	referencecore.elf(kernel.path, arch)!
	for program in ['initdb', 'postgres', 'psql'] {
		referencecore.elf(overlay.path + '/usr/libexec/postgresql18/' + program, arch)!
	}
	state := os.abs_path(os.args[6])
	devcore.fresh_directory(state)!
	os.write_file(state + '/input-pins.json', json2.encode([kernel, overlay], prettify: true) + '\n')!
	blank := state + '/blank.ext2'
	os.write_file(blank, '')!
	os.truncate(blank, u64(size_mib) * 1024 * 1024)!
	checked([tool('mke2fs', 'VINIX_MKE2FS')!, '-q', '-F', '-t', 'ext2', blank], state + '/format.log')!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	guest := hwhost.build_program(host, root + '/tests/development/postgresql/guest.v', state + '/program', 'init', ['tools'])!
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:         'native-postgresql'
		about:        'ordinary-account database transactions, access policy and disk persistence'
		arches:       [arch]
		qemu:         ['-nic', 'none', '-drive', 'if=none,id=db,format=raw,file={state}/postgresql.ext2']
		qemu_aarch64: ['-device', 'virtio-blk-device,drive=db']
		qemu_x86_64:  ['-device', 'ide-hd,bus=ide.0,drive=db']
		disks:        [hwhost.Disk{ name: 'postgresql.ext2', size_mib: size_mib, image: blank }]
		required:     ['POSTGRESQL UID/GID 1000 postgres (PostgreSQL) 18.', first_pass, second_pass,
			'HWTEST END native-postgresql']
		forbidden:    ['POSTGRESQL FAIL', 'KERNEL PANIC', 'FATAL EXCEPTION']
		ending:       .poweroff
		reboots:      [hwhost.Reboot{}]
	}, hwhost.Run{
		kernel:     kernel.path
		guest:      guest
		extras:     overlay.path
		state:      state + '/vm'
		timeout:    1200
		memory_mib: 1536
		keep:       true
	})
	println(outcome.tail.join('\n'))
	if !outcome.passed { return error(outcome.reason) }
	verify_disk(state)!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
