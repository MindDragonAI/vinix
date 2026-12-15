// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os

#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <signal.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
fn C._exit(i32)
fn C.chmod(&char, u32) i32
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.reboot(i32) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.syscall(i64, ...voidptr) i64
fn C.unlink(&char) i32
fn C.unshare(i32) i32
fn C.waitpid(i32, &i32, i32) i32

const hierarchy = '/tmp/delegation'
const boundary = hierarchy + '/delegated'
const other = hierarchy + '/other'
const left = boundary + '/left'
const right = boundary + '/right'
const members = '/cgroup.procs'
const threads = '/cgroup.threads'
const control = '/cgroup.subtree_control'
const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }

struct CloneArgs {
	flags        u64 = u64(1) << 33 // CLONE_INTO_CGROUP
	pidfd        u64
	child_tid    u64
	parent_tid   u64
	exit_signal  u64 = 17 // SIGCHLD
	stack        u64
	stack_size   u64
	tls          u64
	set_tid      u64
	set_tid_size u64
	cgroup       u64
}

fn last_error() i32 {
	return unsafe { *C.__errno_location() }
}

fn checked(result i32, operation string) ! {
	if result < 0 {
		return error('${operation}: errno ${last_error()}')
	}
}

fn report(serial i32, message string) {
	line := message + '\n'
	C.write(serial, line.str, u32(line.len))
}

fn open_path(path string, flags i32) !i32 {
	fd := C.open(&char(path.str), flags | C.O_CLOEXEC, 0)
	checked(fd, 'open ${path}')!
	return fd
}

fn write_fd(fd i32, value string, expected i32) ! {
	n := C.write(fd, value.str, u32(value.len))
	failure := last_error()
	if (expected == 0 && n != value.len) || (expected != 0 && (n != -1 || failure != expected)) {
		return error('write fd ${fd}: ${n}, errno ${failure}, expected errno ${expected}')
	}
}

fn write_file(path string, value string, expected i32) ! {
	fd := open_path(path, C.O_WRONLY)!
	defer { C.close(fd) }
	write_fd(fd, value, expected) or { return error('${path}: ${err}') }
}

fn check_members(group string, pids []i32) ! {
	lines := os.read_file(group + members)!.split_into_lines()
	if lines.len != pids.len || pids.any(it.str() !in lines) {
		return error('${group}: membership ${lines}, expected ${pids}')
	}
}

fn reap(pid i32, expected i32) ! {
	mut status := i32(0)
	checked(C.waitpid(pid, &status, 0), 'wait for ${pid}')!
	if status != expected << 8 {
		return error('child ${pid}: status ${status}, expected exit ${expected}')
	}
}

fn clone_into(fd i32, expected i32) !i32 {
	args := CloneArgs{cgroup: u64(fd)}
	pid := i32(C.syscall(i64(C.SYS_clone3), &args, u64(sizeof(CloneArgs))))
	failure := last_error()
	if (expected == 0 && pid < 0) || (expected != 0 && (pid != -1 || failure != expected)) {
		if pid == 0 { C._exit(99) }
		return error('clone into fd ${fd}: ${pid}, errno ${failure}, expected errno ${expected}')
	}
	return pid
}

fn worker(serial i32, other_dir i32, root_members i32) ! {
	checked(C.setgid(1000), 'drop GID')!
	checked(C.setuid(1000), 'drop UID')!
	admin_limit := boundary + '/pids.max'
	limit_fd := C.open(&char(admin_limit.str), C.O_WRONLY | C.O_CLOEXEC, 0)
	if limit_fd >= 0 {
		C.close(limit_fd)
		return error('administrator limit is writable after delegation')
	}
	if last_error() != C.EACCES {
		return error('administrator limit admission returned errno ${last_error()}')
	}
	os.mkdir(left)!
	os.mkdir(right)!
	for name in [members, threads, control, '/pids.max'] {
		st := os.stat(left + name)!
		if st.uid != 1000 || st.gid != 1200 {
			return error('${left + name}: owner ${st.uid}:${st.gid}')
		}
	}
	member_path := left + members
	if C.unlink(&char(member_path.str)) != -1 || last_error() != C.EPERM {
		return error('membership interface can be unlinked')
	}
	report(serial, 'HWTEST CASE ordinary delegation creates owned controls')

	pid := C.getpid()
	write_file(left + members, '0', 0)!
	write_file(boundary + control, '+pids', 0)!
	write_file(left + '/pids.max', '1', 0)!
	check_members(left, [pid])!
	check_members(right, [])!
	failed_fork := C.fork()
	if failed_fork == 0 { C._exit(99) }
	if failed_fork != -1 || last_error() != C.EAGAIN {
		return error('fork at delegated leaf task ceiling')
	}
	write_file(right + threads, '0', 0)!
	check_members(left, [])!
	check_members(right, [pid])!

	left_dir := open_path(left, C.O_RDONLY | C.O_DIRECTORY)!
	defer { C.close(left_dir) }
	write_file(left + '/pids.max', 'max', 0)!
	child := clone_into(left_dir, 0)!
	if child == 0 {
		check_members(left, [C.getpid()]) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		grandchild := C.fork()
		if grandchild == 0 { C._exit(99) }
		if grandchild != -1 || last_error() != C.EAGAIN {
			report(serial, 'HWTEST FAIL fork at the ancestor task ceiling')
			C._exit(1)
		}
		clone_into(left_dir, C.EAGAIN) or {
			report(serial, 'HWTEST FAIL direct clone at the ancestor ceiling: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(child, 0)!
	check_members(left, [])!
	report(serial, 'HWTEST CASE internal migration and inherited pids quota enforced')

	write_file(other + members, '0', C.EACCES)!
	write_file(other + threads, '0', C.EACCES)!
	write_fd(root_members, '0', C.EACCES)!
	clone_into(other_dir, C.EACCES)!
	check_members(right, [pid])!
	check_members(other, [])!
	report(serial, 'HWTEST CASE migration and clone stay inside delegation')

	os.rmdir(left)!
	clone_into(left_dir, C.ENOENT)!
	report(serial, 'HWTEST CASE stale directory cannot receive a direct clone')
}

fn delegate(serial i32) ! {
	os.mkdir(hierarchy)!
	checked(C.mount(c'none', &char(hierarchy.str), c'cgroup2', 0, unsafe { nil }), 'mount cgroup2')!
	write_file(hierarchy + control, '+pids', 0)!
	for group in [boundary, other] {
		os.mkdir(group)!
		for path in [group, group + members, group + threads, group + control] {
			checked(C.chown(&char(path.str), 1000, 1200), 'delegate ${path}')!
		}
		checked(C.chmod(&char(group.str), 0o2755), 'setgid delegation root')!
	}
	write_file(boundary + '/pids.max', '2', 0)!
	root_members := open_path(hierarchy + members, C.O_WRONLY)!
	defer { C.close(root_members) }
	other_dir := open_path(other, C.O_RDONLY | C.O_DIRECTORY)!
	defer { C.close(other_dir) }
	boundary_dir := open_path(boundary, C.O_RDONLY | C.O_DIRECTORY)!
	defer { C.close(boundary_dir) }
	child := clone_into(boundary_dir, 0)!
	if child == 0 {
		worker(serial, other_dir, root_members) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(child, 0)!
	check_members(right, [])!
	if os.read_file(boundary + '/pids.current')!.trim_space() != '0' {
		return error('ancestor task charge did not return to zero')
	}

	outside := open_path(other + members, C.O_WRONLY)!
	defer { C.close(outside) }
	namespaced := clone_into(boundary_dir, 0)!
	if namespaced == 0 {
		check_namespace(outside, other_dir) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	reap(namespaced, 0)!
	report(serial, 'HWTEST CASE cgroup namespace rejects outside placement through inherited descriptors')
}

fn check_namespace(outside i32, other_dir i32) ! {
	checked(C.unshare(C.CLONE_NEWCGROUP), 'unshare cgroup namespace')!
	write_fd(outside, '0', C.EACCES)!
	clone_into(other_dir, C.EACCES)!
	check_members(boundary, [C.getpid()])!
}

fn main() {
	serial := C.open(serial_device, C.O_WRONLY, 0)
	if serial < 0 { exit(1) }
	report(serial, 'HWTEST START delegation')
	delegate(serial) or {
		report(serial, 'HWTEST FAIL ${err}')
		C.reboot(C.RB_POWER_OFF)
		return
	}
	report(serial, 'HWTEST PASS delegation')
	C.reboot(C.RB_POWER_OFF)
}
