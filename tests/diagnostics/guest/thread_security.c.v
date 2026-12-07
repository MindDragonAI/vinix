// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <pthread.h>
#include <sys/mount.h>
#include <sys/prctl.h>

struct ObservedThreadSecurity {
	version              int    @[required]
	pid                  int    @[required]
	tid                  int    @[required]
	no_new_privileges    bool   @[required]
	seccomp_mode         string @[required]
	seccomp_filter_count u64    @[required]
}

fn security_fixture_worker(context voidptr) voidptr {
	reader := unsafe { *(&Reader(context)) }
	// Stack two allow-all filters to exercise accounting without restricting any syscall.
	filter := SockFilter{code: 0x06, k: 0x7fff0000}
	program_filter := SockFprog{len: 1, filter: unsafe { &filter }}
	if C.prctl(C.PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0
		|| C.prctl(C.PR_SET_SECCOMP, 2, &program_filter, 0, 0) != 0
		|| C.prctl(C.PR_SET_SECCOMP, 2, &program_filter, 0, 0) != 0
		|| C.prctl(C.PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) != 1
		|| C.prctl(C.PR_GET_SECCOMP, 0, 0, 0, 0) != 2 {
		C._exit(2)
		return unsafe { nil }
	}
	if observed_wait(reader) != `x` { C._exit(2) }
	return unsafe { nil }
}

fn check_thread_security(expected ObservedThreadSecurity) ! {
	args := ['thread-security-json', expected.pid.str(), expected.tid.str()]
	direct := run(program, args)
	admin := run(admin_program, ['diagnostics', ...args])
	if direct.exit_code != 0 || admin != direct {
		return error('direct and administrative thread security reports did not agree: ${direct.output} ${admin.output}')
	}
	actual := json2.decode[ObservedThreadSecurity](direct.output, strict: true)!
	if actual != expected { return error('thread security report did not match kernel task state: ${direct.output}') }
}

fn check_unfiltered_thread(pid int) ! {
	if C.prctl(C.PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) != 0
		|| C.prctl(C.PR_GET_SECCOMP, 0, 0, 0, 0) != 0 {
		return error('fixture leader already has a security policy')
	}
	check_thread_security(ObservedThreadSecurity{
		version:              1
		pid:                  pid
		tid:                  pid
		no_new_privileges:    false
		seccomp_mode:         'disabled'
		seccomp_filter_count: 0
	})!
}

fn check_substituted_thread_security(pid int) ! {
	path := '/proc/${pid}/task/${pid}/status'
	substitute := '/tmp/vinix-thread-security-fixture'
	os.write_file(substitute, os.read_file(path)!)!
	defer { os.rm(substitute) or {} }
	if C.mount(substitute.str, path.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the thread status fixture to procfs: errno ${C.errno}')
	}
	defer { C.umount2(path.str, 0) }
	check_no_process_counter_report(['thread-security-json', pid.str(), pid.str()])!
}

fn check_ordinary_thread_security(foreign int) ! {
	if !ordinary_group_credentials() { return error('cannot switch to the ordinary thread security account') }
	foreign_args := ['thread-security-json', foreign.str(), foreign.str()]
	check_denied(program, foreign_args)!
	check_denied(admin_program, ['diagnostics', ...foreign_args])!
	mut gate := [2]i32{}
	mut ready := [2]i32{}
	if C.pipe(&gate[0]) != 0 { return error('could not open the security worker gate') }
	defer { for fd in gate { C.close(fd) } }
	if C.pipe(&ready[0]) != 0 { return error('could not open the security worker readiness pipe') }
	defer { for fd in ready { C.close(fd) } }
	mut worker := C.pthread_t{}
	reader := Reader{gate[0], ready[1]}
	if C.pthread_create(&worker, unsafe { nil }, security_fixture_worker, unsafe { &reader }) != 0 {
		return error('could not start the security fixture worker')
	}
	pid := int(C.getpid())
	tid := awaiting_tid(ready[0])!
	if pid == tid { return error('the security worker has no separate thread ID') }
	check_unfiltered_thread(pid)!
	check_thread_security(ObservedThreadSecurity{
		version:              1
		pid:                  pid
		tid:                  tid
		no_new_privileges:    true
		seccomp_mode:         'filter'
		seccomp_filter_count: 2
	})!
	check_no_process_counter_report(['thread-security-json', pid.str(), foreign.str()])!
	args := ['thread-security-json', pid.str(), tid.str()]
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke thread security inspection') }
	check_denied(admin_program, ['diagnostics', ...args])!
	check_no_process_counter_report(args)!
	if C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) != 0 { return error('could not restore thread security inspection') }
	release_wait(gate[1], `x`)!
	if C.pthread_join(worker, unsafe { nil }) != 0 { return error('could not join the security fixture worker') }
	check_no_process_counter_report(args)!
}

fn test_thread_security_guest() ! {
	pid := int(C.getpid())
	check_unfiltered_thread(pid)!
	check_substituted_thread_security(pid)!
	if !run(program, ['help']).output.contains('vinix-diagnostics thread-security-json PID TID')
		|| !run(admin_program, ['help', 'diagnostics']).output.contains('diagnostics thread-security-json PID TID') {
		return error('thread security state missing from command help')
	}
	check_no_process_counter_report(['thread-security-json', pid.str()])!
	child := C.fork()
	if child == 0 {
		check_ordinary_thread_security(pid) or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary thread security checks failed')
	}
	report('HWTEST THREAD SECURITY PASS sibling policies, stacked filters and protected task inspection')
}
