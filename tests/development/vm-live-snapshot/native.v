// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import devcore
import json2
import os
import serialcore as _

#include <grp.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() int
fn C.waitpid(i32, &i32, i32) i32
fn C._exit(int)
fn C.setgroups(u64, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.reboot(int) int
fn C.sync()

const prefix = 'VINIX INSTALLED DEVELOPMENT:'
const home = '/home/developer'
const work = home + '/execution-snapshot'
const config = '/opt/execution.json'
const installed = '/opt/execution-installed'
const test_runner = '/usr/bin/vinix-execution-test'
const manager = '/usr/bin/vinix-vm'
const architecture = $if amd64 { 'x86_64' } $else { 'aarch64' }
const qemu = '/opt/qemu/qemu-system-${architecture}'
const verdict = 'EXECUTION SNAPSHOT PASS ${architecture}'

struct Executable {
	architecture string
	qemu devcore.Pin
}

fn approve_qemu() ! {
	input := json2.decode[Executable](os.read_file(config)!)!
	if input.architecture != architecture || input.qemu.path != qemu {
		return error('unexpected native QEMU architecture or path')
	}
	devcore.verify(input.qemu)!
	if C.mount(c'/opt/qemu', c'/opt/qemu', c'', u64(C.MS_BIND), unsafe { nil }) != 0
		|| C.mount(c'none', c'/opt/qemu', c'', u64(C.MS_REMOUNT | C.MS_BIND | C.MS_RDONLY
		| C.MS_NOSUID | C.MS_NODEV), c'wxallowed') != 0 {
		return error('could not approve the pinned native QEMU mount')
	}
}

fn workload() ! {
	if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.getgid() != 1000 || os.geteuid() != 1000 || os.getegid() != 1000 {
		return error('native execution snapshot requires UID/GID 1000')
	}
	os.setenv('HOME', home, true)
	os.setenv('PATH', '/usr/bin:/bin', true)
	version := os.exec_opt([qemu, '--version'])!
	println('NATIVE EXECUTION SNAPSHOT UID/GID 1000: ${version.output.trim_space()}')
	result := os.exec([test_runner, '--prepared', config, work])
	os.write_file(home + '/execution-result.log', result.output)!
	print(result.output)
	if result.exit_code != 0 || !result.output.contains(verdict) {
		return error('native execution snapshot checks failed: ${result.exit_code}')
	}
}

fn run() !string {
	mounts := os.read_lines('/proc/mounts')!.filter(it.starts_with('/dev/root / ext2 '))
	if mounts.len == 0 { return 'REFUSED LIVE ROOT' }
	println('${prefix} MOUNT ${mounts[0]}')
	device := (os.stat('/')!).dev
	for path in [manager, test_runner, config, qemu, '/opt/execution-linux-kernel', '/opt/execution-linux-initrd'] {
		info := os.lstat(path)!
		if info.dev != device || info.uid != 0 || info.get_filetype() != .regular || info.mode & 0o022 != 0 {
			return error('expected a private installed test input: ${path}')
		}
	}
	if !os.exists(installed) {
		os.mkdir_all(home)!
		os.chown(home, 1000, 1000)!
		os.chmod(home, 0o700)!
		os.write_file(installed, architecture + '\n')!
		return 'INSTALLED ROOT'
	}
	if os.exists(home + '/execution-result.log') {
		result := os.read_file(home + '/execution-result.log')!
		if !result.contains(verdict) { return error('missing native execution result') }
		println('NATIVE EXECUTION SNAPSHOT: cold host readback preserved all guest verdicts')
		return 'PASS'
	}
	approve_qemu()!
	pid := i32(C.fork())
	if pid < 0 { return error('could not start the ordinary account') }
	if pid == 0 {
		workload() or {
			eprintln('${prefix} FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := i32(0)
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary execution snapshot checks failed with wait status ${status}')
	}
	return 'BUILT'
}

fn main() {
	message := run() or {
		eprintln('${prefix} FAIL ${err}')
		return
	}
	C.sync()
	println('${prefix} ${message}')
	if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('${prefix} FAIL power off') }
}
