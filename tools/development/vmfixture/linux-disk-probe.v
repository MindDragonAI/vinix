// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import time

#include <fcntl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <unistd.h>

fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.syscall(int, ...voidptr) i64
fn C.fsync(int) int
fn C.pread(int, voidptr, usize, i64) i64
fn C.pwrite(int, voidptr, usize, i64) i64
fn C.reboot(int) int
fn C.sync()
fn C.pause() int

const disk_path = '/dev/vda'
const payload = 'vinix-x86-direct'
const sector_size = 512

fn console() ! {
	if C.mount(c'devtmpfs', c'/dev', c'devtmpfs', 0, unsafe { nil }) != 0 {
		return error('mount devtmpfs: ${os.last_error()}')
	}
	fd := C.open(c'/dev/console', C.O_WRONLY | C.O_CLOEXEC, 0)
	if fd < 0 { return error('open Linux console: ${os.last_error()}') }
	defer { if fd > 2 { C.close(fd) } }
	if C.dup2(fd, 1) < 0 || C.dup2(fd, 2) < 0 {
		return error('redirect Linux console: ${os.last_error()}')
	}
}

fn load_disk_driver() ! {
	mut module_file := os.open('/virtio_blk.ko')!
	defer { module_file.close() }
	if unsafe { C.syscall(C.SYS_finit_module, module_file.fd, c'', 0) } != 0 {
		return error('load Alpine VirtIO disk module: ${os.last_error()}')
	}
}

fn exercise_disk() !string {
	for _ in 0 .. 100 {
		if os.exists(disk_path) { break }
		time.sleep(100 * time.millisecond)
	}
	if (os.stat(disk_path)!).get_filetype() != .block_device
		|| os.read_file('/sys/block/vda/size')!.trim_space() != '131072' {
		return error('expected the private 64 MiB VirtIO block device')
	}
	disk := C.open(&char(disk_path.str), C.O_RDWR | C.O_CLOEXEC, 0)
	if disk < 0 { return error('open managed disk: ${os.last_error()}') }
	defer { C.close(disk) }
	mut found := []u8{len: sector_size}
	if C.pread(disk, found.data, sector_size, sector_size) != sector_size {
		return error('read managed disk: ${os.last_error()}')
	}
	mut expected := []u8{len: sector_size}
	copy(mut expected, payload.bytes())
	if found == expected { return 'VM_X86_DIRECT_PERSISTED' }
	if !found.all(it == 0) {
		return error('unexpected data in the managed disk sector')
	}
	if C.pwrite(disk, expected.data, sector_size, sector_size) != sector_size || C.fsync(disk) != 0
		|| C.pread(disk, found.data, sector_size, sector_size) != sector_size || found != expected {
		return error('managed disk write or readback failed')
	}
	return 'VM_X86_DIRECT_BOOTED'
}

fn probe() !string {
	if os.getpid() != 1 || os.uname().sysname != 'Linux' || os.uname().machine != 'x86_64' {
		return error('probe requires Linux x86-64 init')
	}
	console()!
	if C.mount(c'sysfs', c'/sys', c'sysfs', 0, unsafe { nil }) != 0 {
		return error('mount sysfs: ${os.last_error()}')
	}
	load_disk_driver()!
	println('NATIVE VM LINUX DIRECT: ${os.uname().release}, 64 MiB VirtIO disk')
	return exercise_disk()
}

fn main() {
	marker := probe() or {
		eprintln(err)
		'FAILED'
	}
	println('VINIX_NATIVE_${marker}')
	flush_stdout()
	C.sync()
	C.reboot(C.RB_POWER_OFF)
	for { C.pause() }
}
