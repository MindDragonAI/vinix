// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import guesthost
import json2
import os
import policyhost
import tarcore
import tarstream
import tools.development.devcore

const usage = 'usage: development-v-module-main [--arch aarch64|x86_64] [--v-makefile GNUmakefile] SDK-ISO SDK-TAR INIT QUALIFIER NEW-STATE'

struct Report {
	schema int
	kernel string
	architecture string
	uid int
	context string
	runner_sha256 string
	requested []string
	complete bool
	all_selected_passed bool
	results []Verdict
}

struct Verdict {
	status string
	commands []Command
}

struct Command {
	argv []string
	executable_sha256 string
	exit_code int
}

fn stage_archive(source string, output string, init string, qualifier string, makefile string) !string {
	mut reader := tarstream.open(source)!
	defer { reader.close() }
	mut writer := tarcore.create_gzip(output)!
	defer { writer.close() }
	mut compiler := ''
	mut has_cc := false
	mut has_gcc := false
	mut has_makefile := false
	for {
		member := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		name := member.name.trim_string_left('./').trim_right('/')
		if name in ['source', 'source.sha256', 'sbin/init', 'usr/bin/v', 'usr/bin/vinix-qualify']
			|| name.starts_with('source/') || name == 'opt/vlang-desktop'
			|| name.starts_with('opt/vlang-desktop/') || name.ends_with('.py')
			|| name.ends_with('.pyc') || name.ends_with('.pyo') {
			continue
		}
		has_cc = has_cc || name in ['usr/bin/cc', 'bin/cc']
		has_gcc = has_gcc || name == 'usr/bin/gcc'
		has_makefile = has_makefile || name == 'usr/lib/vlang/GNUmakefile'
		writer.write(tarcore.header(member)!)!
		if member.regular() {
			if name == 'usr/lib/vlang/v' {
				mut checksum := sha256.new()
				mut buffer := []u8{len: 64 * 1024}
				for {
					count := reader.read(mut buffer)!
					if count == 0 { break }
					checksum.write(buffer[..count])!
					writer.write(buffer[..count])!
				}
				compiler = checksum.sum([]u8{}).hex()
			} else {
				reader.copy_to(mut writer)!
			}
			writer.padding(member.size)!
		}
	}
	if compiler == '' { return error('archive does not contain the native V compiler') }
	if !has_makefile {
		if makefile == '' { return error('archive lacks GNUmakefile; supply the matching V source file with --v-makefile') }
		data := os.read_bytes(makefile)!
		writer.add(tarcore.Member{name: 'usr/lib/vlang/GNUmakefile', size: data.len}, data)!
	}
	if !has_cc {
		if !has_gcc { return error('archive does not contain a native C compiler') }
		writer.add(tarcore.Member{name: 'usr/bin/cc', mode: 0o777, kind: `2`, linkname: 'gcc'}, [])!
	}
	for path, name in {init: 'sbin/init', qualifier: 'usr/bin/vinix-qualify'} {
		data := os.read_bytes(path)!
		writer.add(tarcore.Member{name: name, mode: 0o755, size: data.len}, data)!
	}
	writer.add(tarcore.Member{name: 'usr/bin/v', mode: 0o777, kind: `2`,
		linkname: '../lib/vlang/v'}, [])!
	writer.finish()!
	writer.close_checked()!
	return compiler
}

fn verify(state string, arch string, qualifier_hash string, compiler_hash string) ! {
	lines := os.read_lines(state + '/serial.log')!
	compiler := lines.filter(it.starts_with('V MODULE COMPILER '))
	if compiler.len != 1 || compiler[0].trim_space() != 'V MODULE COMPILER ' + compiler_hash {
		return error('native compiler does not match the archived SDK')
	}
	mut program := ''
	for workspace in ['a', 'b'] {
		prefix := 'V MODULE RECEIPT ${workspace} '
		records := lines.filter(it.starts_with(prefix))
		if records.len != 1 { return error('missing native project receipt') }
		report := json2.decode[Report](records[0].all_after(prefix).trim_space())!
		if report.schema != 1 || report.kernel != 'Vinix' || report.architecture != arch
			|| report.uid != 1000 || report.context != 'vinix-native' || report.runner_sha256 != qualifier_hash
			|| report.requested != ['v-module'] || !report.complete || !report.all_selected_passed
			|| report.results.len != 1 || report.results[0].status != 'passed'
			|| report.results[0].commands.len != 3 {
			return error('invalid native project receipt')
		}
		commands := report.results[0].commands
		test := commands[0].argv
		build := commands[1].argv
		artifact := '/tmp/v-module-${workspace}/v-module/project'
		if commands.any(it.exit_code != 0) || test.len < 4 || build.len < 4
			|| test[test.len - 3..] != ['test', 'calculator', 'app']
			|| build[build.len - 3..] != ['-o', 'project', 'app']
			|| test[..test.len - 3] != build[..build.len - 3]
			|| commands[0].executable_sha256 != compiler_hash
			|| commands[1].executable_sha256 != compiler_hash || commands[2].argv != [artifact] {
			return error('unexpected native compiler, commands or application')
		}
		hash := commands[2].executable_sha256
		if hash.len != 64 || (program != '' && hash != program)
			|| 'V MODULE WORKSPACE ${workspace} ${hash}' !in lines.map(it.trim_space()) {
			return error('native application does not match its execution receipt')
		}
		program = hash
	}
	os.write_file(state + '/verified.txt', 'Compiler ${compiler_hash}\nApplication ${program}\n')!
}

fn run() ! {
	mut args := os.args[1..].clone()
	mut arch := 'aarch64'
	mut makefile := ''
	for args.len >= 2 && args[0].starts_with('--') {
		match args[0] {
			'--arch' { arch = args[1] }
			'--v-makefile' { makefile = os.real_path(args[1]) }
			else { return error(usage) }
		}
		args.delete_many(0, 2)
	}
	if args.len != 5 || arch !in ['aarch64', 'x86_64'] {
		return error(usage)
	}
	inputs := args[..4].map(os.real_path(it))
	mut pins := map[string]string{}
	for path in inputs { pins[path] = devcore.file_hash(path)! }
	if makefile != '' { pins[makefile] = devcore.file_hash(makefile)! }
	devcore.fresh_directory(args[4])!
	state := os.real_path(args[4])
	os.write_file(state + '/inputs.json', json2.encode(pins) + '\n')!
	archive := state + '/initramfs.tar.gz'
	compiler_hash := stage_archive(inputs[1], archive, inputs[2], inputs[3], makefile)!
	config := state + '/limine.conf'
	os.write_file(config, 'timeout: 0\nserial: yes\n\n/Vinix V module qualification\n'
		+ '    protocol: limine\n    kernel_path: boot():/boot/vinix\n'
		+ '    module_path: boot():/boot/initramfs.tar.gz\n    cmdline: vinix.disk=live\n')!
	iso := state + '/test.iso'
	policyhost.inherited(['xorriso', '-return_with', 'FAILURE', '32', '-indev', inputs[0],
		'-outdev', iso, '-map', archive, '/boot/initramfs.tar.gz', '-map', config, '/boot/limine.conf',
		'-boot_image', 'any', 'replay'])!
	os.rm(archive)!
	launch := if arch == 'x86_64' { x86_launch(iso, state)! } else { arm_launch(iso, state)! }
	os.write_file(state + '/qemu.json', json2.encode(launch.command) + '\n')!
	if guesthost.boot(launch.command, launch.env, state, ['V MODULE PASS:'],
		['V MODULE FAIL:', 'KERNEL PANIC', 'FATAL EXCEPTION'], if arch == 'x86_64' { 5400 } else { 1500 }, true)! != 0 {
		return error('native V module qualification failed')
	}
	verify(state, arch, pins[inputs[3]], compiler_hash)!
}

fn x86_launch(iso string, state string) !guesthost.Launch {
	launch := guesthost.x86_iso_launch(iso, state, true)!
	mut command := launch.command.clone()
	command[command.index('-m') + 1] = '3072'
	command[command.index('-smp') + 1] = '4'
	return guesthost.Launch{command, launch.env}
}

fn arm_launch(iso string, state string) !guesthost.Launch {
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64')!
	firmware := os.getenv_opt('VINIX_OVMF_CODE') or { os.dir(os.dir(qemu)) + '/share/qemu/edk2-aarch64-code.fd' }
	accel := if os.uname().sysname == 'Darwin' && os.getenv('USE_TCG') != '1' { ['-accel', 'hvf', '-cpu', 'host'] } else { ['-accel', 'tcg', '-cpu', 'max'] }
	command := [qemu, '-machine', 'virt,gic-version=3', ...accel, '-m', '3072', '-smp', '4',
		'-bios', firmware, '-drive', 'if=none,format=raw,readonly=on,file=' + iso + ',id=guest-iso',
		'-device', 'virtio-blk-device,drive=guest-iso', '-display', 'none', '-serial', 'mon:stdio',
		'-nic', 'none', '-qmp', 'unix:' + state + '/qmp.sock,server=on,wait=off', '-no-reboot']
	return guesthost.Launch{command, policyhost.environment()}
}

fn main() {
	run() or { eprintln(err); exit(1) }
}
