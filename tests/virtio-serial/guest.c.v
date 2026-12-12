// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import time

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <poll.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

struct C.pollfd {
mut:
	fd i32
	events i16
	revents i16
}

fn C.__errno_location() &i32
fn C.poll(&C.pollfd, usize, int) int
fn C.pread(i32, voidptr, usize, i64) isize
fn C.reboot(int) int
fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.sleep(u32) u32
fn C.waitpid(int, &int, int) int
fn C._exit(int)

const port = c'/dev/vinix-qga'
const open_flags = C.O_RDWR | C.O_CLOEXEC | C.O_NONBLOCK
const payload_length = 5000

fn last_error() int { return unsafe { *C.__errno_location() } }

fn report(serial int, message string) {
	line := message + '\n'
	C.write(serial, line.str, u32(line.len))
}

fn check_permission() ! {
	info := os.stat('/dev/vinix-qga')!
	if info.uid != 0 || info.gid != 0 || info.mode & 0o177777 != 0o20600 {
		return error('guest-agent device has unexpected mode or ownership')
	}
	child := C.fork()
	if child < 0 { return error('could not fork unprivileged opener') }
	if child == 0 {
		if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
			C._exit(2)
		}
		opened := C.open(port, open_flags, 0)
		C._exit(if opened < 0 && last_error() == C.EACCES { 0 } else { 3 })
	}
	mut status := 0
	if C.waitpid(child, &status, 0) != child || status != 0 {
		return error('unprivileged port open was not denied: status ${status}')
	}
}

fn open_port() !int {
	fd := C.open(port, open_flags, 0)
	if fd < 0 { return error('could not open guest-agent channel: ${last_error()}') }
	return fd
}

fn check_exclusive() !int {
	fd := open_port()!
	duplicated := C.dup(fd)
	closed := C.close(fd)
	if duplicated < 0 { return error('could not duplicate the guest-agent channel') }
	mut transferred := false
	defer { if !transferred { C.close(duplicated) } }
	if closed != 0 { return error('could not close original guest-agent descriptor') }
	second := C.open(port, open_flags, 0)
	if second >= 0 { C.close(second) }
	if second != -1 || last_error() != C.EBUSY {
		return error('duplicate did not hold exclusive open')
	}
	transferred = true
	return duplicated
}

fn ready(fd int, requested i16, timeout int) !i16 {
	mut item := C.pollfd{fd: fd, events: requested}
	if C.poll(&item, 1, timeout) < 0 { return error('poll failed: ${last_error()}') }
	return item.revents
}

fn wait_for(fd int, requested i16) ! {
	deadline := time.sys_mono_now() + u64(12 * time.second)
	for time.sys_mono_now() < deadline {
		status := ready(fd, requested, 100)!
		if status & C.POLLERR != 0 { return error('port reported error while waiting') }
		if status & requested != 0 { return }
		time.sleep(5 * time.millisecond)
	}
	return error('port readiness deadline expired for mask ${requested}')
}

fn check_offline(fd int) ! {
	wait_for(fd, C.POLLHUP)!
	mut byte := u8(0)
	if C.read(fd, &byte, 1) != 0 || C.write(fd, &byte, 1) != -1 || last_error() != C.ENOTCONN {
		return error('disconnected stream did not return EOF and ENOTCONN')
	}
	if C.read(fd, &byte, 0) != 0 || C.write(fd, &byte, 0) != 0 {
		return error('zero-length I/O changed the stream')
	}
}

fn payload(seed u8) []u8 {
	return []u8{len: payload_length, init: u8(index + int(seed))}
}

fn exchange(serial int, fd int, seed u8) ! {
	wait_for(fd, C.POLLOUT)!
	mut byte := u8(0)
	if C.read(fd, &byte, 1) != -1 || last_error() != C.EAGAIN {
		return error('connected stream without input did not return EAGAIN')
	}
	report(serial, 'HWTEST VIRTIO SERIAL ONLINE ${seed}')
	mut bytes := []u8{len: payload_length}
	mut offset := 0
	for offset < bytes.len {
		wait_for(fd, C.POLLIN)!
		// Force reads which only consume part of a received DMA buffer.
		limit := if bytes.len - offset < 257 { bytes.len - offset } else { 257 }
		count := C.read(fd, unsafe { &bytes[offset] }, u32(limit))
		if count <= 0 { return error('could not receive data: ${count}, errno ${last_error()}') }
		offset += int(count)
	}
	if bytes != payload(seed) { return error('receive bytes changed across reads') }
	answer := payload(seed ^ 0xa5)
	offset = 0
	for offset < answer.len {
		wait_for(fd, C.POLLOUT)!
		count := C.write(fd, unsafe { &answer[offset] }, u32(answer.len - offset))
		if count <= 0 { return error('could not transmit data: ${count}, errno ${last_error()}') }
		offset += int(count)
	}
}

struct SlabSnapshot {
mut:
	bytes [4096]u8
	length int
}

fn sample_allocations(fd int, mut snapshot SlabSnapshot) ! {
	// Use the same open description each time and give deferred file retirement
	// its full five-second grace period before the observation.
	if C.sleep(6) != 0 { return error('slab settle interval was interrupted') }
	count := C.pread(fd, unsafe { &snapshot.bytes[0] }, usize(snapshot.bytes.len), 0)
	if count <= 0 || count == snapshot.bytes.len { return error('could not read complete slab counters') }
	snapshot.length = int(count)
}

fn live_allocations(snapshot &SlabSnapshot) ![]string {
	mut values := []string{}
	text := unsafe { tos(&snapshot.bytes[0], snapshot.length) }
	for line in text.split_into_lines() {
		fields := line.fields()
		if fields.len == 4 && fields[0].starts_with('size-') {
			values << '${fields[0]} ${fields[2]}'
		} else if fields.len == 4 && fields[0] == 'large' {
			values << 'large ${fields[3]}'
		} else if line.starts_with('# written after free ') {
			values << line
		}
	}
	if values.len < 16 { return error('incomplete /proc/slabinfo counters') }
	return values
}

fn churn(count int) ! {
	for _ in 0 .. count {
		fd := open_port()!
		if C.close(fd) != 0 { return error('could not retire guest-agent description') }
	}
}

fn exercise(serial int) ! {
	if os.read_file('/etc/hwtest-scenario')!.trim_space() == 'unrecognized-port' {
		if C.open(port, open_flags, 0) != -1 || last_error() != C.ENOENT {
			return error('an unrecognized port name exposed a guest-agent node')
		}
		return
	}
	check_permission()!
	fd := check_exclusive()!
	check_offline(fd)!
	report(serial, 'HWTEST VIRTIO SERIAL LISTENING')
	exchange(serial, fd, 31)!
	check_offline(fd)!
	report(serial, 'HWTEST VIRTIO SERIAL DISCONNECTED')
	exchange(serial, fd, 53)!
	check_offline(fd)!
	if C.close(fd) != 0 { return error('could not close the guest-agent channel') }
	slabs := C.open(c'/proc/slabinfo', C.O_RDONLY | C.O_CLOEXEC, 0)
	if slabs < 0 { return error('could not open slab counters') }
	defer { C.close(slabs) }
	// Retain the raw observations on the stack. Parsing them between samples
	// can grow the probe's own heap and perturb the kernel's counters.
	mut first_sample := SlabSnapshot{}
	mut second_sample := SlabSnapshot{}
	mut third_sample := SlabSnapshot{}
	churn(64)!
	sample_allocations(slabs, mut first_sample)!
	churn(200)!
	sample_allocations(slabs, mut second_sample)!
	churn(200)!
	sample_allocations(slabs, mut third_sample)!
	before := live_allocations(&first_sample)!
	after := live_allocations(&second_sample)!
	repeat := live_allocations(&third_sample)!
	if after != before { return error('slab counts changed in first 200 open/close cycles: ${before} -> ${after}') }
	if repeat != before { return error('slab counts changed in second 200 open/close cycles: ${before} -> ${repeat}') }
	report(serial, 'HWTEST VIRTIO SERIAL CHURN PASS')
}

fn main() {
	name := $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
	serial := C.open(name, C.O_WRONLY, 0)
	if serial < 0 { exit(1) }
	exercise(serial) or {
		report(serial, 'HWTEST FAIL virtio-serial ${err.msg()}')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	report(serial, 'HWTEST PASS virtio-serial')
	C.reboot(C.RB_POWER_OFF)
}
