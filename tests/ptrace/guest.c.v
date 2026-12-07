// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import encoding.binary
import os

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
fn C._exit(i32)
fn C.kill(i32, i32) i32
fn C.raise(i32) i32
fn C.reboot(i32) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.syscall(i64, ...voidptr) i64
fn C.waitpid(i32, &i32, i32) i32

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const reg_count = $if arm64 { 34 } $else { 27 }
const pc_index = $if arm64 { 32 } $else { 16 }
const sp_index = $if arm64 { 31 } $else { 19 }
const trace_me = 0
const trace_continue = 7
const trace_attach = 16
const trace_detach = 17
const trace_getregset = 0x4204
const repeated_stops = 32

struct RegisterIovec {
mut:
	base voidptr
	len  u64
}

struct WaitInfo {
mut:
	si_signal i32
	si_error  i32
	si_reason i32
	pad0      i32
	child_pid i32
	child_uid u32
	status    i32
	pad       [100]u8
}

fn last_error() i32 {
	return unsafe { *C.__errno_location() }
}

fn require(condition bool, context string) ! {
	if !condition { return error('${context} (errno ${last_error()})') }
}

fn report(serial i32, message string) {
	line := message + '\n'
	C.write(serial, line.str, u32(line.len))
}

fn ptrace(request i32, pid i32, address u64, data voidptr, expected i32) ! {
	result := C.syscall(i64(C.SYS_ptrace), request, pid, address, data)
	require(if expected == 0 { result == 0 } else { result == -1 && last_error() == expected },
		'ptrace ${request} for ${pid} returned ${result}, expected errno ${expected}')!
}

fn process_status(pid i32, flags i32, expected i32) ! {
	mut status := i32(0)
	child := C.waitpid(pid, &status, flags)
	require(child == pid && status == expected,
		'waitpid ${pid} got ${child}/${status}, expected ${expected}')!
}

fn stop_status(signal i32) i32 {
	return (signal << 8) | 127
}

fn read_program_counter(pid i32) !u64 {
	mut registers := [reg_count]u64{}
	mut iov := RegisterIovec{base: unsafe { &registers[0] }, len: sizeof(registers) + 8}
	ptrace(trace_getregset, pid, 1, &iov, 0)!
	require(iov.len == sizeof(registers) && registers[pc_index] != 0
		&& registers[sp_index] != 0, 'complete register layout')!
	mut first := u64(0)
	iov = RegisterIovec{base: unsafe { &first }, len: 8}
	ptrace(trace_getregset, pid, 1, &iov, 0)!
	require(iov.len == 8 && registers[0] == first, 'stable short register prefix')!
	return registers[pc_index]
}

fn child_exec() ! {
	ptrace(trace_me, 0, 0, unsafe { nil }, 0)!
	ptrace(trace_me, 0, 0, unsafe { nil }, C.EPERM)!
	require(C.raise(C.SIGSTOP) == 0, 'raise stop before exec')!
	mut exec_argv := [c'/sbin/init', c'--executed', unsafe { nil }]!
	C.syscall(i64(C.SYS_execve), c'/sbin/init', unsafe { voidptr(&exec_argv[0]) }, unsafe { nil })
	return error('exec stopped program failed with errno ${last_error()}')
}

fn launch_and_exec(serial i32) ! {
	pid := i32(C.fork())
	require(pid >= 0, 'fork opted-in child')!
	if pid == 0 {
		child_exec() or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(101)
		}
		C._exit(102)
	}
	mut info := WaitInfo{}
	waited := C.syscall(i64(C.SYS_waitid), i32(C.P_PID), pid, &info,
		i32(C.WSTOPPED | C.WNOWAIT), unsafe { nil })
	require(waited == 0 && info.si_signal == C.SIGCHLD && info.si_reason == C.CLD_TRAPPED
		&& info.child_pid == pid && info.child_uid == 1000 && info.status == C.SIGSTOP,
		'waitid traced stop')!
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	_ := read_program_counter(pid)!
	ptrace(trace_getregset, pid, 1, unsafe { nil }, C.EFAULT)!
	ptrace(trace_getregset, pid, 7, unsafe { nil }, C.EINVAL)!
	mut one := u64(0)
	short := RegisterIovec{base: unsafe { &one }, len: 1}
	ptrace(trace_getregset, pid, 1, &short, C.EINVAL)!
	ptrace(trace_continue, pid, 0, voidptr(C.SIGUSR1), C.EINVAL)!
	peer := i32(C.fork())
	require(peer >= 0, 'fork same-UID observer')!
	if peer == 0 {
		ptrace(trace_getregset, pid, 1, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		C._exit(0)
	}
	process_status(peer, 0, 0)!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, stop_status(C.SIGTRAP))!
	program_counter := read_program_counter(pid)!
	elf := os.read_bytes('/sbin/init')!
	require(elf.len >= 32 && program_counter == binary.little_endian_u64(elf[24..32]),
		'stop at exact executable entry before userspace')!
	ptrace(trace_detach, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 41 << 8)!
	ptrace(trace_getregset, pid, 1, unsafe { nil }, C.ESRCH)!
}

fn reject_unavailable_child(serial i32, opt_in bool) ! {
	pid := i32(C.fork())
	require(pid >= 0, 'fork inaccessible child')!
	if pid == 0 {
		if opt_in {
			ptrace(trace_me, 0, 0, unsafe { nil }, 0) or {
				report(serial, 'HWTEST FAIL ${err}')
				C._exit(104)
			}
			if C.syscall(i64(C.SYS_prctl), C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 {
				C._exit(105)
			}
		}
		if C.raise(C.SIGSTOP) != 0 { C._exit(106) }
		C._exit(23)
	}
	process_status(pid, C.WUNTRACED, stop_status(C.SIGSTOP))!
	ptrace(trace_getregset, pid, 1, unsafe { nil }, C.ESRCH)!
	ptrace(trace_attach, pid, 0, unsafe { nil }, C.EIO)!
	require(C.kill(pid, C.SIGCONT) == 0, 'normal group continue')!
	process_status(pid, 0, 23 << 8)!
}

fn repeated_waits(serial i32) ! {
	pid := i32(C.fork())
	require(pid >= 0, 'fork repeated-stop child')!
	if pid == 0 {
		ptrace(trace_me, 0, 0, unsafe { nil }, 0) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(107)
		}
		for _ in 0 .. repeated_stops {
			if C.raise(C.SIGSTOP) != 0 { C._exit(108) }
		}
		C._exit(109)
	}
	for index in 0 .. repeated_stops {
		process_status(pid, 0, stop_status(C.SIGSTOP))!
		_ := read_program_counter(pid)!
		mut status := i32(0)
		require(C.waitpid(pid, &status, C.WNOHANG) == 0, 'consumed stop is not delivered twice')!
		if index + 1 == repeated_stops {
			require(C.kill(pid, C.SIGKILL) == 0, 'fatal signal for stopped child')!
		} else {
			ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
		}
	}
	process_status(pid, 0, C.SIGKILL)!
}

fn check_tracer_exit(serial i32) ! {
	require(C.syscall(i64(C.SYS_prctl), C.PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0) == 0,
		'become the orphan reaper')!
	mut descriptors := [2]i32{}
	require(C.pipe(unsafe { &descriptors[0] }) == 0, 'create the child identity pipe')!
	tracer := i32(C.fork())
	require(tracer >= 0, 'fork temporary tracer')!
	if tracer == 0 {
		C.close(descriptors[0])
		child := i32(C.fork())
		if child < 0 { C._exit(110) }
		if child == 0 {
			C.close(descriptors[1])
			ptrace(trace_me, 0, 0, unsafe { nil }, 0) or {
				report(serial, 'HWTEST FAIL ${err}')
				C._exit(111)
			}
			if C.raise(C.SIGSTOP) != 0 { C._exit(112) }
			C._exit(37)
		}
		process_status(child, 0, stop_status(C.SIGSTOP)) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(113)
		}
		if C.write(descriptors[1], unsafe { &child }, sizeof(child)) != sizeof(child) {
			C._exit(114)
		}
		C._exit(19)
	}
	C.close(descriptors[1])
	defer { C.close(descriptors[0]) }
	process_status(tracer, 0, 19 << 8)!
	mut child := i32(0)
	require(C.read(descriptors[0], &child, sizeof(child)) == sizeof(child) && child > 0,
		'read the stopped child identity')!
	process_status(child, 0, 37 << 8)!
}

fn ordinary_suite(serial i32) ! {
	require(C.setgid(1000) == 0 && C.setuid(1000) == 0 && C.getuid() == 1000
		&& C.getgid() == 1000, 'switch to ordinary UID/GID 1000')!
	require(C.syscall(i64(C.SYS_prctl), C.PR_SET_DUMPABLE, 1, 0, 0, 0) == 0,
		'restore ordinary dumpability after changing credentials')!
	launch_and_exec(serial)!
	report(serial, 'HWTEST CASE opted-in child stops at SIGSTOP and executable entry')
	reject_unavailable_child(serial, false)!
	reject_unavailable_child(serial, true)!
	report(serial, 'HWTEST CASE trace access refuses peers and nondumpable children')
	repeated_waits(serial)!
	check_tracer_exit(serial)!
	report(serial, 'HWTEST CASE repeated tracing, SIGKILL and tracer exit')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--executed' { C._exit(41) }
	serial := C.open(serial_device, C.O_WRONLY, 0)
	if serial < 0 { exit(1) }
	report(serial, 'HWTEST START ptrace')
	pid := i32(C.fork())
	if pid == 0 {
		ordinary_suite(serial) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	if pid > 0 {
		process_status(pid, 0, 0) or {
			report(serial, 'HWTEST FAIL ${err}')
			C.reboot(C.RB_POWER_OFF)
			return
		}
		report(serial, 'HWTEST PASS ptrace')
	} else {
		report(serial, 'HWTEST FAIL could not fork ordinary debugger')
	}
	C.reboot(C.RB_POWER_OFF)
}
