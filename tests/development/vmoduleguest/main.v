// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import os
import serialcore as _

#include <grp.h>
#include <sys/mount.h>
#include <unistd.h>

fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.setgroups(u64, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.pause() int

fn fingerprint(path string) !string {
	return sha256.sum(os.read_bytes(path)!).hex()
}

fn qualify() ! {
	os.mkdir_all('/proc')!
	unsafe { C.mount(c'proc', c'/proc', c'proc', 0, nil) }
	if os.uname().sysname != 'Vinix' || !os.is_dir('/proc/self') {
		return error('expected native Vinix and available procfs')
	}
	os.mkdir_all('/tmp')!
	os.chmod('/tmp', 0o1777)!
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.getgid() != 1000 {
		return error('cannot enter the ordinary developer account')
	}
	os.setenv('PATH', '/usr/bin:/bin', true)
	os.setenv('VINIX_QUALIFY_TIMEOUT_SECONDS', '600', true)
	println('V MODULE COMPILER ' + fingerprint('/usr/lib/vlang/v')!)
	mut output_sha := ''
	for name in ['a', 'b'] {
		output := '/tmp/v-module-' + name
		mut child := os.new_process('/usr/bin/vinix-qualify')
		child.set_args(['--require-vinix', output, 'v-module'])
		child.wait()
		status := child.code
		child.close()
		for index in 0 .. 3 {
			path := output + '/v-module/command-${index}.log'
			if os.is_file(path) {
				println('V MODULE LOG ${name} ${index}')
				println(os.read_file(path)!)
			}
		}
		if status != 0 {
			return error('qualifier exited ${status}')
		}
		project := output + '/v-module/project'
		hash := fingerprint(project)!
		if os.read_file(output + '/v-module/project.data')! != '42'
			|| (output_sha != '' && output_sha != hash) {
			return error('project binary or readback changed across fresh workspaces')
		}
		output_sha = hash
		println('V MODULE WORKSPACE ${name} ${hash}')
		println('V MODULE RECEIPT ${name} ' + os.read_file(output + '/report.json')!.replace('\n', ''))
	}
	println('V MODULE PASS: UID/GID 1000, two fresh workspaces, real V tests, matching application')
}

fn main() {
	qualify() or { eprintln('V MODULE FAIL: ' + err.msg()) }
	for { C.pause() }
}
