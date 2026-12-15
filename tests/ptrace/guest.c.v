// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import encoding.binary
import os

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
fn C._exit(i32)
fn C.kill(i32, i32) i32
fn C.mmap(voidptr, u64, i32, i32, i32, i64) voidptr
fn C.munmap(voidptr, u64) i32
fn C.pause() i32
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) i32
fn C.raise(i32) i32
fn C.reboot(i32) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.sysconf(i32) i64
fn C.syscall(i64, ...voidptr) i64
fn C.waitpid(i32, &i32, i32) i32

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const reg_count = $if arm64 { 34 } $else { 27 }
const pc_index = $if arm64 { 32 } $else { 16 }
const sp_index = $if arm64 { 31 } $else { 19 }
const flags_index = $if arm64 { 33 } $else { 18 }
const status_bit = $if arm64 { u64(0x2000_0000) } $else { u64(1) }
const arg_index = $if arm64 { 0 } $else { 14 }
const stack_arg_index = $if arm64 { 1 } $else { 13 }
const length_arg_index = $if arm64 { 2 } $else { 12 }
const stamp_arg_index = $if arm64 { 3 } $else { 11 }
const edited_first_word = u64(0x5834_7265_6730_1122)
const return_stamp = u64(0xdec0_de51_6e42_8b31)
const trace_me = 0
const trace_peektext = 1
const trace_peekdata = 2
const trace_continue = 7
const trace_attach = 16
const trace_detach = 17
const trace_setoptions = 0x4200
const trace_geteventmsg = 0x4201
const trace_getsiginfo = 0x4202
const trace_getregset = 0x4204
const trace_setregset = 0x4205
const trace_event_exec = 4
const trace_o_traceexec = u64(1) << trace_event_exec
const wait_all = 0x4000_0000
const repeated_stops = 32
const untouched_word = u64(0xfeed_face_dead_beef)
const queued_stop_value = u64(0x5049_5254_5241_4345)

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

struct StopInfo {
mut:
	signal       i32
	error_number i32
	code         i32
	pad0         i32
	pid          i32
	uid          u32
	value        u64
	pad          [96]u8
}

@[typedef]
struct C.pthread_t {}

struct ExecWorker {
	image string
	notify i32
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

fn wait_all_trace_events(serial i32) ! {
	mut status := i32(127)
	require(C.waitpid(-1, &status, C.WNOHANG | wait_all) == -1 && last_error() == C.ECHILD
		&& status == 127, 'waitpid all children before any exist')!
	pid := i32(C.fork())
	require(pid >= 0, 'fork wait-all tracee')!
	if pid == 0 {
		trace_before_exec() or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(124)
		}
		C._exit(54)
	}
	mut event := WaitInfo{}
	require(C.syscall(i64(C.SYS_waitid), C.P_PID, pid, &event,
		C.WSTOPPED | C.WNOWAIT | wait_all, unsafe { nil }) == 0
		&& event.child_pid == pid && event.si_reason == C.CLD_TRAPPED
		&& event.status == C.SIGSTOP, 'waitid all children observes the chosen trace stop')!
	require(C.waitpid(-1, &status, C.WNOHANG | wait_all) == pid && status == stop_status(C.SIGSTOP),
		'waitpid all children consumes the available trace stop')!
	status = 127
	require(C.waitpid(-1, &status, C.WNOHANG | wait_all) == 0 && status == 127,
		'waitpid all children leaves status alone after consuming the stop')!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	process_status(pid, wait_all, 54 << 8)!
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

struct RegisterWords {
mut:
	values [reg_count]u64
}

fn read_register_words(pid i32) !RegisterWords {
	mut words := RegisterWords{}
	mut iov := RegisterIovec{base: unsafe { &words.values[0] }, len: sizeof(RegisterWords)}
	ptrace(trace_getregset, pid, 1, &iov, 0)!
	require(iov.len == sizeof(RegisterWords), 'read the complete stopped register set')!
	return words
}

@[noinline]
fn resumed_registers(exit_code i32, stack_base u64, length u64, stamp u64) {
	mut stack := u64(0)
	$if arm64 {
		asm volatile arm64 {
			mov stack, sp
			; =r (stack)
		}
	} $else {
		asm volatile amd64 {
			mov stack, rsp
			; =r (stack)
		}
	}
	C._exit(if stamp == return_stamp && stack >= stack_base && stack - stack_base < length {
		exit_code
	} else {
		119
	})
}

fn write_register_words(pid i32, reference bool, stack_base u64, page u64) ! {
	initial := read_register_words(pid)!
	ptrace(trace_setregset, pid, 1, unsafe { nil }, C.EFAULT)!
	mut iov := RegisterIovec{base: unsafe { nil }, len: 7}
	ptrace(trace_setregset, pid, 1, &iov, C.EINVAL)!
	iov.len = 8
	ptrace(trace_setregset, pid, 1, &iov, C.EFAULT)!
	require(read_register_words(pid)!.values == initial.values, 'bad register input keeps the stopped context')!
	mut word := edited_first_word
	iov.base = unsafe { &word }
	ptrace(trace_setregset, pid, 1, &iov, 0)!
	mut expected := initial
	expected.values[0] = word
	require(iov.len == 8 && read_register_words(pid)!.values == expected.values,
		'short write changes only its prefix')!

	mut next := expected
	iov = RegisterIovec{base: unsafe { &next.values[0] }, len: sizeof(RegisterWords)}
	if !reference {
		next.values[pc_index] = u64(-1)
		ptrace(trace_setregset, pid, 1, &iov, C.EINVAL)!
		next = expected
		next.values[sp_index] = 0
		ptrace(trace_setregset, pid, 1, &iov, C.EINVAL)!
		next = expected
		$if arm64 { next.values[flags_index] |= 5 } $else { next.values[17] = 0x28 }
		ptrace(trace_setregset, pid, 1, &iov, C.EINVAL)!
		require(read_register_words(pid)!.values == expected.values,
			'invalid return frames leave registers unchanged')!
		next = expected
	}
	next.values[arg_index] = 52
	next.values[stack_arg_index] = stack_base
	next.values[length_arg_index] = page
	next.values[stamp_arg_index] = return_stamp
	next.values[pc_index] = u64(voidptr(resumed_registers))
	next.values[sp_index] = stack_base + page - 64
	$if amd64 { next.values[sp_index] -= 8 }
	next.values[flags_index] ^= status_bit
	expected = next
	if !reference {
		// Preserve the captured privileged bits when masking a requested edit.
		$if arm64 { next.values[flags_index] ^= u64(1) << 7 } $else { next.values[flags_index] ^= u64(1) << 9 }
	}
	iov.len = sizeof(RegisterWords) + 8
	ptrace(trace_setregset, pid, 1, &iov, 0)!
	require(iov.len == sizeof(RegisterWords), 'oversized register iovec is clamped')!
	require(read_register_words(pid)!.values == expected.values, 'full register write and status readback')!
}

fn edit_registers(serial i32, reference bool) ! {
	page := u64(C.sysconf(C._SC_PAGESIZE))
	require(page >= 4096 && page <= 65536, 'get the guest page size')!
	stack := C.mmap(unsafe { nil }, page, C.PROT_READ | C.PROT_WRITE,
		C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
	require(u64(stack) != u64(-1), 'map a replacement child stack')!
	defer { C.munmap(stack, page) }
	pid := i32(C.fork())
	require(pid >= 0, 'fork the register-write tracee')!
	if pid == 0 {
		trace_before_exec() or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(124)
		}
		C._exit(121)
	}
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	write_register_words(pid, reference, u64(stack), page)!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 52 << 8)!
	ptrace(trace_setregset, pid, 1, unsafe { nil }, C.ESRCH)!
}

fn trace_word_child(mapping &u8, page u64) ! {
	require(C.munmap(voidptr(u64(mapping) + 2 * page), page) == 0, 'unmap the last tracee page')!
	unsafe {
		for i in 0 .. int(sizeof(u64)) {
			mapping[i] = 0xff
			mapping[page - 3 + u64(i)] = u8(i + 1)
		}
		mapping[2 * page - 1] = 0x12
	}
	trace_before_exec()!
}

fn peek_words(serial i32) ! {
	page := u64(C.sysconf(C._SC_PAGESIZE))
	require(page >= 4096 && page <= 65536, 'get the guest page size')!
	mapping := unsafe { &u8(C.mmap(nil, 3 * page, C.PROT_READ | C.PROT_WRITE,
		C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)) }
	require(u64(mapping) != u64(-1), 'map private pages for both tracer and tracee')!
	defer { C.munmap(voidptr(mapping), 3 * page) }
	pid := i32(C.fork())
	require(pid >= 0, 'fork the tracee with private data')!
	if pid == 0 {
		trace_word_child(mapping, page) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(124)
		}
		C._exit(44)
	}
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	mut word := untouched_word
	ptrace(trace_peekdata, pid, u64(mapping), &word, 0)!
	require(word == u64(-1) && unsafe { mapping[0] } == 0, 'read every bit of a private tracee word')!
	ptrace(trace_peekdata, pid, u64(mapping) + page - 3, &word, 0)!
	require(word == 0x0807_0605_0403_0201, 'read an unaligned tracee word across two pages')!
	pc := read_program_counter(pid)!
	mut text_word := u64(0)
	unsafe { C.memcpy(&text_word, voidptr(pc), sizeof(text_word)) }
	ptrace(trace_peektext, pid, pc, &word, 0)!
	require(word == text_word, 'read the instruction bytes at the stopped program counter')!
	word = untouched_word
	ptrace(trace_peekdata, pid, u64(mapping) + 2 * page - 1, &word, C.EIO)!
	ptrace(trace_peektext, pid, u64(-4), &word, C.EIO)!
	require(word == untouched_word, 'leave output intact for incomplete or wrapping tracee reads')!
	ptrace(trace_peekdata, pid, u64(mapping), unsafe { nil }, C.EFAULT)!
	ptrace(trace_peektext, pid, pc, unsafe { nil }, C.EFAULT)!
	ptrace(trace_detach, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 44 << 8)!
	ptrace(trace_peekdata, pid, u64(mapping), &word, C.ESRCH)!
	require(word == untouched_word, 'leave output intact after tracee exit')!
}

fn check_stop_info(tracee i32, signal i32, code i32, sender i32, value u64) ! {
	mut info := StopInfo{signal: -1, error_number: -1, pad0: -1}
	for index in 0 .. info.pad.len { info.pad[index] = 0xa5 }
	ptrace(trace_getsiginfo, tracee, 0, &info, 0)!
	require(sizeof(info) == 128 && info.signal == signal && info.error_number == 0 && info.code == code
		&& info.pid == sender && info.uid == 1000 && info.value == value,
		'stop siginfo got signal ${info.signal}, code ${info.code}, PID ${info.pid}, UID ${info.uid}, value ${info.value}')!
	require(info.pad0 == 0, 'clear the siginfo alignment word')!
	for byte in info.pad { require(byte == 0, 'clear the siginfo unused tail')! }
}

fn trace_before_exec() ! {
	ptrace(trace_me, 0, 0, unsafe { nil }, 0)!
	ptrace(trace_me, 0, 0, unsafe { nil }, C.EPERM)!
	require(C.raise(C.SIGSTOP) == 0, 'raise stop before exec')!
}

fn exec_child_image(image string, mode &char) ! {
	mut exec_argv := [unsafe { &char(image.str) }, mode, unsafe { nil }]!
	C.syscall(i64(C.SYS_execve), image.str, unsafe { voidptr(&exec_argv[0]) }, unsafe { nil })
	return error('exec stopped program failed with errno ${last_error()}')
}

fn child_exec(image string) ! {
	trace_before_exec()!
	exec_child_image(image, c'--executed')!
}

fn launch_and_exec(serial i32, reference bool) ! {
	image := if reference { '/sbin/probe' } else { '/sbin/init' }
	pid := i32(C.fork())
	require(pid >= 0, 'fork opted-in child')!
	if pid == 0 {
		child_exec(image) or {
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
	check_stop_info(pid, C.SIGSTOP, C.SI_TKILL, pid, 0)!
	ptrace(trace_getsiginfo, pid, 0, unsafe { nil }, C.EFAULT)!
	if !reference {
		ptrace(trace_getregset, pid, 1, unsafe { nil }, C.EFAULT)!
		ptrace(trace_getregset, pid, 7, unsafe { nil }, C.EINVAL)!
		mut one := u64(0)
		short := RegisterIovec{base: unsafe { &one }, len: 1}
		ptrace(trace_getregset, pid, 1, &short, C.EINVAL)!
		ptrace(trace_continue, pid, 0, voidptr(C.SIGUSR1), C.EINVAL)!
	}
	peer := i32(C.fork())
	require(peer >= 0, 'fork same-UID observer')!
	if peer == 0 {
		ptrace(trace_getregset, pid, 1, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		ptrace(trace_getsiginfo, pid, 0, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		ptrace(trace_peekdata, pid, 0, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		ptrace(trace_setregset, pid, 1, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		ptrace(trace_setoptions, pid, 0, voidptr(trace_o_traceexec), C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		ptrace(trace_geteventmsg, pid, 0, unsafe { nil }, C.ESRCH) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(103)
		}
		C._exit(0)
	}
	process_status(peer, 0, 0)!
	ptrace(trace_setoptions, pid, 0, voidptr(trace_o_traceexec), 0)!
	ptrace(trace_setoptions, pid, 0, unsafe { nil }, 0)!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, stop_status(C.SIGTRAP))!
	check_stop_info(pid, C.SIGTRAP, C.SI_USER, pid, 0)!
	program_counter := read_program_counter(pid)!
	elf := os.read_bytes(image)!
	require(elf.len >= 32 && program_counter == binary.little_endian_u64(elf[24..32]),
		'stop at exact executable entry before userspace')!
	ptrace(trace_detach, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 41 << 8)!
	ptrace(trace_getregset, pid, 1, unsafe { nil }, C.ESRCH)!
	ptrace(trace_getsiginfo, pid, 0, unsafe { nil }, C.ESRCH)!
}

fn exec_worker(context voidptr) voidptr {
	worker := unsafe { &ExecWorker(context) }
	tid := i32(C.syscall(i64(C.SYS_gettid)))
	if C.write(worker.notify, unsafe { &tid }, sizeof(tid)) != sizeof(tid) { C._exit(119) }
	exec_child_image(worker.image, c'--exec-event-stop') or { C._exit(120) }
	return unsafe { nil }
}

fn selected_exec(image string, notify i32, worker_exec bool) ! {
	trace_before_exec()!
	if !worker_exec {
		exec_child_image(image, c'--exec-event-stop')!
		return
	}
	mut worker := ExecWorker{image: image, notify: notify}
	mut handle := C.pthread_t{}
	require(C.pthread_create(&handle, unsafe { nil }, exec_worker, &worker) == 0,
		'start a nonleader to exec the new image')!
	for { C.pause() }
}

fn trace_exec_event(serial i32, reference bool) ! {
	image := if reference { '/sbin/probe' } else { '/sbin/init' }
	mut ready := [2]i32{}
	require(C.pipe(unsafe { &ready[0] }) == 0, 'create the former TID pipe')!
	pid := i32(C.fork())
	require(pid >= 0, 'fork child for TRACEEXEC')!
	if pid == 0 {
		C.close(ready[0])
		selected_exec(image, ready[1], !reference) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(121)
		}
		C._exit(122)
	}
	C.close(ready[1])
	defer { C.close(ready[0]) }
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	mut message := u64(0xffff_ffff_ffff_ffff)
	ptrace(trace_geteventmsg, pid, 0, &message, 0)!
	require(message == 0, 'initial signal stop has no event message')!
	ptrace(trace_setoptions, pid, 0, voidptr(trace_o_traceexec), 0)!
	ptrace(trace_setoptions, pid, 0, voidptr(trace_o_traceexec | (u64(1) << 31)), C.EINVAL)!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	mut former_tid := pid
	if !reference {
		require(C.read(ready[0], &former_tid, sizeof(former_tid)) == sizeof(former_tid)
			&& former_tid > 0 && former_tid != pid, 'read the execing worker TID')!
	}
	exec_code := i32(C.SIGTRAP | (trace_event_exec << 8))
	mut info := WaitInfo{}
	waited := C.syscall(i64(C.SYS_waitid), i32(C.P_PID), pid, &info,
		i32(C.WSTOPPED | C.WNOWAIT), unsafe { nil })
	require(waited == 0 && info.si_signal == C.SIGCHLD && info.si_reason == C.CLD_TRAPPED
		&& info.child_pid == pid && info.child_uid == 1000 && info.status == exec_code,
		'waitid TRACEEXEC got status ${info.status}, expected ${exec_code}')!
	process_status(pid, 0, stop_status(exec_code))!
	check_stop_info(pid, C.SIGTRAP, exec_code, pid, 0)!
	ptrace(trace_geteventmsg, pid, 0, unsafe { nil }, C.EFAULT)!
	ptrace(trace_geteventmsg, pid, 0, &message, 0)!
	require(message == u64(former_tid), 'TRACEEXEC reports former TID ${former_tid}, got ${message}')!
	program_counter := read_program_counter(pid)!
	elf := os.read_bytes(image)!
	require(elf.len >= 32 && program_counter == binary.little_endian_u64(elf[24..32]),
		'TRACEEXEC stops at executable entry')!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	check_stop_info(pid, C.SIGSTOP, C.SI_TKILL, pid, 0)!
	ptrace(trace_geteventmsg, pid, 0, &message, 0)!
	require(message == 0, 'subsequent signal stop clears the exec event message')!
	ptrace(trace_detach, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 43 << 8)!
	ptrace(trace_geteventmsg, pid, 0, &message, C.ESRCH)!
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
	ptrace(trace_setregset, pid, 1, unsafe { nil }, C.ESRCH)!
	ptrace(trace_getsiginfo, pid, 0, unsafe { nil }, C.ESRCH)!
	ptrace(trace_peektext, pid, 0, unsafe { nil }, C.ESRCH)!
	ptrace(trace_attach, pid, 0, unsafe { nil }, C.EIO)!
	require(C.kill(pid, C.SIGCONT) == 0, 'normal group continue')!
	process_status(pid, 0, 23 << 8)!
}

fn queued_stop(serial i32) ! {
	mut readiness := [2]i32{}
	mut release := [2]i32{}
	require(C.pipe(unsafe { &readiness[0] }) == 0 && C.pipe(unsafe { &release[0] }) == 0,
		'create stop coordination pipes')!
	pid := i32(C.fork())
	require(pid >= 0, 'fork child for queued stop')!
	if pid == 0 {
		C.close(readiness[0])
		C.close(release[1])
		ptrace(trace_me, 0, 0, unsafe { nil }, 0) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(115)
		}
		// Let the parent send SIGSTOP after registration. The second stop
		// is a distinct delivery sent by the child with a queued value.
		if C.write(readiness[1], c'x', 1) != 1 { C._exit(116) }
		mut released := u8(0)
		for {
			read := C.read(release[0], &released, 1)
			if read == 1 && released == `x` { break }
			if read != -1 || last_error() != C.EINTR { C._exit(117) }
		}
		self := C.getpid()
		info := StopInfo{signal: C.SIGSTOP, code: C.SI_QUEUE, pid: self, uid: C.getuid(), value: queued_stop_value}
		if C.syscall(i64(C.SYS_rt_sigqueueinfo), self, i32(C.SIGSTOP), &info) != 0 { C._exit(118) }
		C._exit(42)
	}
	C.close(readiness[1])
	C.close(release[0])
	defer {
		C.close(readiness[0])
		C.close(release[1])
	}
	mut ready := u8(0)
	require(C.read(readiness[0], &ready, 1) == 1 && ready == `x`, 'wait for trace registration')!
	require(C.kill(pid, C.SIGSTOP) == 0, 'send stop from parent')!
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	check_stop_info(pid, C.SIGSTOP, C.SI_USER, C.getpid(), 0)!
	ptrace(trace_continue, pid, 0, unsafe { nil }, 0)!
	require(C.write(release[1], c'x', 1) == 1, 'allow the second stop')!
	process_status(pid, 0, stop_status(C.SIGSTOP))!
	check_stop_info(pid, C.SIGSTOP, C.SI_QUEUE, pid, queued_stop_value)!
	ptrace(trace_detach, pid, 0, unsafe { nil }, 0)!
	process_status(pid, 0, 42 << 8)!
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

fn ordinary_suite(serial i32, reference bool) ! {
	require(C.setgid(1000) == 0 && C.setuid(1000) == 0 && C.getuid() == 1000
		&& C.getgid() == 1000, 'switch to ordinary UID/GID 1000')!
	require(C.syscall(i64(C.SYS_prctl), C.PR_SET_DUMPABLE, 1, 0, 0, 0) == 0,
		'restore ordinary dumpability after changing credentials')!
	launch_and_exec(serial, reference)!
	report(serial, 'HWTEST CASE opted-in child stops at SIGSTOP and executable entry')
	wait_all_trace_events(serial)!
	report(serial, 'HWTEST CASE __WALL waits for opted-in child stops and exit')
	queued_stop(serial)!
	report(serial, 'HWTEST CASE trace stop reports the sender and queued value')
	trace_exec_event(serial, reference)!
	report(serial, 'HWTEST CASE TRACEEXEC reports the event code and former TID')
	peek_words(serial)!
	report(serial, 'HWTEST CASE PEEK reads resident tracee text and data')
	edit_registers(serial, reference)!
	report(serial, 'HWTEST CASE SETREGSET edits a stopped child and applies its return frame')
	if reference { return }
	reject_unavailable_child(serial, false)!
	reject_unavailable_child(serial, true)!
	report(serial, 'HWTEST CASE trace access refuses peers and nondumpable children')
	repeated_waits(serial)!
	check_tracer_exit(serial)!
	report(serial, 'HWTEST CASE repeated tracing, SIGKILL and tracer exit')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--executed' { C._exit(41) }
	if os.args.len == 2 && os.args[1] == '--exec-event-stop' {
		if C.raise(C.SIGSTOP) != 0 { C._exit(123) }
		C._exit(43)
	}
	reference := os.args.len == 2 && os.args[1] == '--reference'
	serial := if reference { i32(1) } else { C.open(serial_device, C.O_WRONLY, 0) }
	if serial < 0 { exit(1) }
	report(serial, 'HWTEST START ptrace')
	pid := i32(C.fork())
	if pid == 0 {
		ordinary_suite(serial, reference) or {
			report(serial, if reference { 'LINUX PTRACE FAIL ${err}' } else { 'HWTEST FAIL ${err}' })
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
		if reference {
			report(serial, 'LINUX PTRACE SUMMARY: signal and exec stops, __WALL, PEEK and SETREGSET')
			report(serial, 'LINUX PTRACE REFERENCE: PASS')
		} else {
			report(serial, 'HWTEST PASS ptrace')
		}
	} else {
		report(serial, 'HWTEST FAIL could not fork ordinary debugger')
	}
	C.reboot(C.RB_POWER_OFF)
}
