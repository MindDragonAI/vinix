// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import time

#include <fcntl.h>
#include <sys/mount.h>
#include <sys/syscall.h>
#include <unistd.h>

fn C.dup2(i32, i32) i32
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.fsync(i32) i32
fn C.syscall(i64, ...voidptr) i64

fn connect_console() ! {
	if C.mount(c'devtmpfs', c'/dev', c'devtmpfs', 0, unsafe { nil }) != 0 {
		return error('cannot mount guest devtmpfs')
	}
	fd := C.open(c'/dev/console', C.O_RDWR)
	if fd < 0 { return error('cannot open guest console') }
	for target in 0 .. 3 {
		if C.dup2(fd, i32(target)) < 0 { return error('cannot connect guest console') }
	}
	if fd > 2 { C.close(fd) }
}

fn load_disk_driver() ! {
	for name in ['virtio', 'virtio_ring', 'virtio_mmio', 'virtio_blk'] {
		path := '/modules/${name}.ko'
		if os.exists(path) {
			mut file := os.open(path)!
			defer { file.close() }
			if unsafe { C.syscall(C.SYS_finit_module, file.fd, c'', 0) } != 0 {
				return error('cannot load ${path}: ${os.posix_get_error_msg(C.errno)}')
			}
		}
	}
	for _ in 0 .. 50 {
		if os.exists('/dev/vda') { return }
		time.sleep(100 * time.millisecond)
	}
	return error('managed guest disk is missing')
}

fn write_marker(value u8) ! {
	mut disk := os.open_file('/dev/vda', 'r+')!
	defer { disk.close() }
	disk.write([]u8{len: 512, init: value})!
	if C.fsync(disk.fd) != 0 { return error('cannot sync guest marker') }
}

fn read_marker() !u8 {
	mut disk := os.open('/dev/vda')!
	defer { disk.close() }
	mut data := []u8{len: 512}
	if disk.read(mut data)! != data.len || !data.all(it == data[0]) {
		return error('invalid guest disk marker')
	}
	return data[0]
}

fn run() ! {
	connect_console()!
	load_disk_driver()!
	mut memory := 'initial'
	println('EXECUTION-GUEST READY')
	for {
		match os.input('') {
			'first' {
				write_marker(17)!
				memory = 'saved-memory'
				println('EXECUTION-GUEST SAVED')
			}
			'second' {
				write_marker(34)!
				memory = 'changed-memory'
				println('EXECUTION-GUEST CHANGED')
			}
			'report' {
				println('EXECUTION-GUEST REPORT ${memory} ${read_marker()!}')
			}
			else {}
		}
	}
}

fn main() {
	run() or {
		eprintln('EXECUTION-GUEST ERROR ${err.msg()}')
		for { time.sleep(time.second) }
	}
}
