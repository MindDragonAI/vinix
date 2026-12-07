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

fn stage_archive(source string, output string, init string, qualifier string) !string {
	mut reader := tarstream.open_plain(source)!
	defer { reader.close() }
	mut writer := tarcore.create_gzip(output)!
	defer { writer.close() }
	mut compiler := ''
	for {
		member := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		name := member.name.trim_string_left('./').trim_right('/')
		if name in ['source', 'source.sha256', 'sbin/init', 'usr/bin/v', 'usr/bin/vinix-qualify']
			|| name.starts_with('source/') || name.ends_with('.py') || name.ends_with('.pyc')
			|| name.ends_with('.pyo') {
			continue
		}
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

fn verify(state string, qualifier_hash string, compiler_hash string) ! {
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
		if report.schema != 1 || report.kernel != 'Vinix' || report.architecture != 'aarch64'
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
	if os.args.len != 6 {
		return error('usage: development-v-module-main SDK-ISO SDK-TAR INIT QUALIFIER NEW-STATE')
	}
	inputs := os.args[1..5].map(os.real_path(it))
	mut pins := map[string]string{}
	for path in inputs { pins[path] = devcore.file_hash(path)! }
	devcore.fresh_directory(os.args[5])!
	state := os.real_path(os.args[5])
	os.write_file(state + '/inputs.json', json2.encode(pins) + '\n')!
	archive := state + '/initramfs.tar.gz'
	compiler_hash := stage_archive(inputs[1], archive, inputs[2], inputs[3])!
	config := state + '/limine.conf'
	os.write_file(config, 'timeout: 0\nserial: yes\n\n/Vinix V module qualification\n'
		+ '    protocol: limine\n    kernel_path: boot():/boot/vinix\n'
		+ '    module_path: boot():/boot/initramfs.tar.gz\n    cmdline: vinix.disk=live\n')!
	iso := state + '/test.iso'
	policyhost.inherited(['xorriso', '-return_with', 'FAILURE', '32', '-indev', inputs[0],
		'-outdev', iso, '-map', archive, '/boot/initramfs.tar.gz', '-map', config, '/boot/limine.conf',
		'-boot_image', 'any', 'replay'])!
	os.rm(archive)!
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64')!
	firmware := os.getenv_opt('VINIX_OVMF_CODE') or { os.dir(os.dir(qemu)) + '/share/qemu/edk2-aarch64-code.fd' }
	accel := if os.uname().sysname == 'Darwin' && os.getenv('USE_TCG') != '1' { ['-accel', 'hvf', '-cpu', 'host'] } else { ['-accel', 'tcg', '-cpu', 'max'] }
	command := [qemu, '-machine', 'virt,gic-version=3', ...accel, '-m', '3072', '-smp', '4',
		'-bios', firmware, '-drive', 'if=none,format=raw,readonly=on,file=' + iso + ',id=guest-iso',
		'-device', 'virtio-blk-device,drive=guest-iso', '-display', 'none', '-serial', 'mon:stdio',
		'-nic', 'none', '-qmp', 'unix:' + state + '/qmp.sock,server=on,wait=off', '-no-reboot']
	if guesthost.boot(command, policyhost.environment(), state, ['V MODULE PASS:'],
		['V MODULE FAIL:', 'KERNEL PANIC', 'FATAL EXCEPTION'], 1500, true)! != 0 {
		return error('native V module qualification failed')
	}
	verify(state, pins[inputs[3]], compiler_hash)!
}

fn main() {
	run() or { eprintln(err); exit(1) }
}
