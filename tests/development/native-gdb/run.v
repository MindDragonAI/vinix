// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import devcore
import hwhost
import json2
import os
import sourcecommand
import tests.development.referencecore

fn checked(args []string, directory string, log string) ! {
	result := sourcecommand.run_logged_owned(args, os.environ(), unsafe { nil }, log, false,
		directory, unsafe { nil }, unsafe { nil }, 1)!
	if result.status != 0 { return error('${args[0]} exited ${result.status}. See ${log}') }
}

fn build_dwarf(host hwhost.Host, dir string, output string, state string) ! {
	c_file := state + '/dwarf-probe.c'
	v_arch := if host.arch == 'aarch64' { 'arm64' } else { 'amd64' }
	checked([host.v, '-os', 'linux', '-arch', v_arch, '-gc', 'none', '-g', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-o', c_file, dir + '/dwarf.v'], state,
		state + '/dwarf-generate.log')!
	checked(['${host.arch}-linux-musl-gcc', '-static', '-g3', '-O0', '-w', '-fpermissive',
		'-D_GNU_SOURCE', '-fdebug-prefix-map=${dir}=/debug/source', '-o', output, c_file, '-lm',
		'-lpthread'], state, state + '/dwarf-compile.log')!
	referencecore.elf(output, host.arch)!
}

fn verify_media(arch string, vm string, state string, kernel devcore.Pin, init string,
	overlay string) ! {
	readback := state + '/readback'
	os.mkdir_all(readback + '/boot')!
	if arch == 'aarch64' {
		for file in ['vinix', 'initramfs.tar'] {
			checked(['mcopy', '-i', vm + '/boot.img', '::/boot/' + file, readback + '/boot/' + file],
				state, state + '/media-' + file + '.log')!
		}
	} else {
		checked(['bsdtar', '-xf', vm + '/test.iso', '-C', readback, 'boot/vinix',
			'boot/initramfs.tar.gz'], state, state + '/media-iso.log')!
		checked(['gzip', '-dk', readback + '/boot/initramfs.tar.gz'], state,
			state + '/media-gzip.log')!
	}
	boot := readback + '/boot'
	pairs := {
		'./debug/core':          overlay + '/debug/core'
		'./debug/core-inferior': overlay + '/debug/core-inferior'
		'./debug/dwarf-probe':   overlay + '/debug/dwarf-probe'
		'./debug/source/dwarf.v': overlay + '/debug/source/dwarf.v'
		'./sbin/init':           init
		'./usr/bin/gdb':         overlay + '/usr/bin/gdb'
	}
	archive := boot + '/initramfs.tar'
	checked(['bsdtar', '-xf', archive, '-C', readback, ...pairs.keys()], state,
		state + '/media-initramfs.log')!
	mut boot_pins := [devcore.Pin{boot + '/vinix', kernel.sha256}]
	if arch == 'aarch64' {
		boot_pins << devcore.Pin{archive, devcore.file_hash(vm + '/initramfs.tar')!}
	}
	for path, original in pairs {
		boot_pins << devcore.Pin{readback + path[1..], devcore.file_hash(original)!}
	}
	for pin in boot_pins { devcore.verify(pin)! }
	os.write_file(state + '/boot-pins.json', json2.encode(boot_pins, prettify: true) + '\n')!
	println('Verified the boot media kernel, initramfs, debugger and probe inputs')
}

fn run() ! {
	if os.args.len != 11 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('Usage: run.v ARCH KERNEL KERNEL_SHA256 STAGE STAGE_SHA256 CORE CORE_SHA256 INFERIOR INFERIOR_SHA256 NEW_STATE')
	}
	arch := os.args[1]
	kernel := devcore.Pin{os.real_path(os.args[2]), os.args[3]}
	stage := devcore.Pin{os.real_path(os.args[4]), os.args[5]}
	core := devcore.Pin{os.real_path(os.args[6]), os.args[7]}
	inferior := devcore.Pin{os.real_path(os.args[8]), os.args[9]}
	if !os.is_dir(stage.path) || [kernel, core, inferior].any(!os.is_file(it.path)) {
		return error('expected an overlay directory and three pinned ELF files')
	}
	for pin in [kernel, stage, core, inferior] { devcore.verify(pin)! }
	for path in [kernel.path, stage.path + '/usr/bin/gdb', core.path, inferior.path] {
		referencecore.elf(path, arch)!
	}
	state := os.abs_path(os.args[10])
	devcore.fresh_directory(state)!
	os.write_file(state + '/input-pins.json', json2.encode([kernel, stage, core, inferior],
		prettify: true) + '\n')!
	overlay := state + '/overlay'
	devcore.copy_tree(stage.path, overlay)!
	devcore.verify(devcore.Pin{overlay, stage.sha256})!
	os.mkdir_all(overlay + '/debug/source')!
	for path, pin in {'core': core, 'core-inferior': inferior} {
		target := overlay + '/debug/' + path
		os.cp(pin.path, target)!
		os.chmod(target, 0o644)!
		devcore.verify(devcore.Pin{target, pin.sha256})!
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	dir := root + '/tests/development/native-gdb'
	os.cp(dir + '/dwarf.v', overlay + '/debug/source/dwarf.v')!
	guest := hwhost.build_program(host, dir + '/guest.v', state + '/program', 'init', ['tools'])!
	build_dwarf(host, dir, overlay + '/debug/dwarf-probe', state)!
	vm := state + '/vm'
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'native-gdb'
		about:     'offline debugger CLI core analysis and IDE machine-interface source lookup'
		arches:    [arch]
		qemu:      ['-nic', 'none']
		required:  ['NATIVE GDB UID/GID 1000 GNU GDB 16.3',
			'NATIVE GDB PASS register core, V source DWARF and MI2', 'HWTEST END native-gdb']
		forbidden: ['NATIVE GDB FAIL', 'KERNEL PANIC', 'FATAL EXCEPTION']
		ending:    .poweroff
	}, hwhost.Run{
		kernel:     kernel.path
		guest:      guest
		extras:     overlay
		state:      vm
		timeout:    240
		memory_mib: 768
		keep:       true
	})
	println(outcome.tail.join('\n'))
	if !outcome.passed { return error(outcome.reason) }
	verify_media(arch, vm, state, kernel, guest, overlay)!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
