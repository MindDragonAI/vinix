// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os
import strconv

#include <signal.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

fn C.signal(i32, fn (i32)) voidptr

enum AbortAction {
	thread_signal
	thread_group_signal
	libc_abort
	handled
	process_signal
	sibling_signal
}

// The no-op after tkill gives the parent an exact saved PC to check.
@[noinline]
fn signal_own_thread_abort() {
	$if arm64 {
		asm volatile arm64 {
			mov x8, 178
			svc 0
			mov x1, 6
			mov x8, 130
			svc 0
			nop
			; ; ; x0
			      x1
			      x8
			      memory
		}
	} $else {
		asm volatile amd64 {
			mov eax, 186
			syscall
			mov edi, eax
			mov esi, 6
			mov eax, 200
			syscall
			nop
			; ; ; rax
			      rcx
			      rdi
			      rsi
			      r11
			      memory
		}
	}
}

fn handle_fixture_abort(_signal i32) {
	C._exit(0)
}

fn wait_for_sibling_abort(context voidptr) voidptr {
	fd := int(isize(context))
	tid := i32(C.syscall(C.SYS_gettid))
	if C.write(fd, &tid, sizeof(tid)) != sizeof(tid) { C._exit(104) }
	for { C.pause() }
	return unsafe { nil }
}

fn signal_sibling_for_abort() ! {
	mut ready := [2]i32{}
	if C.pipe(&ready[0]) != 0 { return error('could not create abort worker pipe') }
	mut worker := C.pthread_t{}
	if C.pthread_create(&worker, unsafe { nil }, wait_for_sibling_abort, voidptr(isize(ready[1]))) != 0 {
		return error('could not start sibling abort receiver')
	}
	tid := awaiting_tid(ready[0])!
	if C.syscall(C.SYS_tgkill, C.getpid(), tid, C.SIGABRT) != 0 {
		return error('could not signal sibling')
	}
	for { C.pause() }
}

fn reap_abort(action AbortAction, dumpable bool) !int {
	pid := C.fork()
	if pid == 0 {
		if C.prctl(C.PR_SET_DUMPABLE, int(dumpable), 0, 0, 0) != 0 { C._exit(101) }
		match action {
			.thread_signal { signal_own_thread_abort() }
			.thread_group_signal {
				C.syscall(C.SYS_tgkill, C.getpid(), C.syscall(C.SYS_gettid), C.SIGABRT)
			}
			.libc_abort { C.abort() }
			.handled {
				if C.signal(C.SIGABRT, handle_fixture_abort) == voidptr(-1) { C._exit(102) }
				signal_own_thread_abort()
			}
			.process_signal { C.kill(C.getpid(), C.SIGABRT) }
			.sibling_signal {
				signal_sibling_for_abort() or {
					report(err.msg())
					C._exit(105)
				}
			}
		}
		C._exit(103)
	}
	mut status := 0
	expected := if action == .handled { 0 } else { C.SIGABRT }
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != expected {
		return error('${action} wait status ${status}, expected ${expected}')
	}
	return pid
}

fn reap_externally_signalled_abort() ! {
	pid := C.fork()
	if pid == 0 {
		for { C.pause() }
	}
	if pid < 0 { return error('could not start externally signalled worker') }
	mut status := 0
	if C.syscall(C.SYS_tgkill, pid, pid, C.SIGABRT) != 0 {
		C.kill(pid, C.SIGKILL)
		C.waitpid(pid, &status, 0)
		return error('could not send SIGABRT to the other process')
	}
	if C.waitpid(pid, &status, 0) != pid || status != C.SIGABRT {
		return error('external SIGABRT wait status ${status}')
	}
}

fn read_abort_stacks(expected []int) ![]ObservedCrash {
	result := run(admin_program, ['diagnostics', 'crashes'])
	if result.exit_code != 0 { return error('could not read crash stacks: ${result.output}') }
	view := json2.decode[ObservedCrashes](result.output, strict: true)!
	if view.version != 1 || view.crashes.len != expected.len {
		return error('wrong count of visible SIGABRT stacks: ${result.output}')
	}
	for index, crash in view.crashes {
		if crash.pid != expected[index] || crash.signal != C.SIGABRT || crash.frames.len == 0
			|| !crash.frames[0].starts_with('0x') {
			return error('wrong SIGABRT stack: ${crash}')
		}
	}
	return view.crashes
}

fn ordinary_self_abort_crashes() ! {
	if !ordinary_group_credentials() { return error('could not switch to the ordinary test account') }
	os.setenv('HOME', private_home, true)
	require_crash_export(run(program, ['export-crashes']), 0)!
	before := run(program, ['export'])
	if before.exit_code != 0 { return error('could not read initial journal export') }
	thread_abort := reap_abort(.thread_signal, true)!
	libc_abort := reap_abort(.libc_abort, true)!
	group_abort := reap_abort(.thread_group_signal, true)!
	reap_abort(.thread_signal, false)!
	reap_abort(.handled, true)!
	reap_abort(.process_signal, true)!
	reap_abort(.sibling_signal, true)!
	reap_externally_signalled_abort()!
	crashes := read_abort_stacks([group_abort, libc_abort, thread_abort])!
	pc := strconv.parse_uint(crashes.last().frames[0][2..], 16, 64)!
	site := u64(voidptr(signal_own_thread_abort))
	if pc < site || pc - site >= 64 { return error('SIGABRT stack missed the tkill return site') }
	$if arm64 {
		if pc & 3 != 0 || unsafe { *&u32(pc) } != 0xd503201f {
			return error('expected the instruction immediately after SVC')
		}
	} $else {
		if unsafe { *&u8(pc) } != 0x90 { return error('expected the instruction immediately after SYSCALL') }
	}
	result := run(program, ['failures'])
	if result.exit_code != 0 { return error('could not read retained exits: ${result.output}') }
	exits := json2.decode[ObservedFailures](result.output)!
	for crash in crashes {
		if !exits.failures.any(it.pid == crash.pid && it.signal == ?int(C.SIGABRT)
			&& it.accounting_id == crash.accounting_id && it.uptime_ms == crash.uptime_ms) {
			return error('SIGABRT stack and retained exit identity differ')
		}
	}
	counts := run(admin_program, ['diagnostics', 'export-crashes'])
	if counts.exit_code != 0 || counts.output.trim_space() != '{"version":1,"signals":[{"signal":6,"count":3}]}' {
		return error('SIGABRT shareable export included unexpected data: ${counts.output}')
	}
	if before != run(program, ['export']) { return error('SIGABRT stacks changed the aggregate journal') }
}

fn test_self_abort_crashes() ! {
	os.chown(private_home, 1000, 1000)!
	foreign := reap_abort(.thread_signal, true)!
	reap_abort(.thread_signal, false)!
	read_abort_stacks([foreign])!
	pid := C.fork()
	if pid == 0 {
		ordinary_self_abort_crashes() or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if pid <= 0 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary-account SIGABRT inspection failed')
	}
	report('HWTEST SELF ABORT CRASH PASS libc abort, exact tkill site, exit identity, dumpability, caller scope and aggregate privacy')
}
