// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/resource.h>

fn C.getrlimit(int, &C.rlimit) int
fn C.setrlimit(int, &C.rlimit) int

struct C.rlimit {
	rlim_cur u64
	rlim_max u64
}

struct ObservedProcessLimits {
	version             int               @[required]
	pid                 int               @[required]
	open_files          ObservedLimitPair @[required]
	locked_memory_bytes ObservedLimitPair @[required]
	address_space_bytes ObservedLimitPair @[required]
}

struct ObservedLimitPair {
	soft ObservedLimit @[required]
	hard ObservedLimit @[required]
}

struct ObservedLimit {
	value     ?u64
	unlimited bool @[required]
}

fn expected_limit(value u64) ObservedLimit {
	return ObservedLimit{
		value:     if value == max_u64 { none } else { ?u64(value) }
		unlimited: value == max_u64
	}
}

fn get_limit_pair(resource int) !ObservedLimitPair {
	mut limits := C.rlimit{}
	if C.getrlimit(resource, &limits) != 0 { return error('getrlimit could not read resource ${resource}') }
	return ObservedLimitPair{soft: expected_limit(limits.rlim_cur), hard: expected_limit(limits.rlim_max)}
}

fn require_process_limits_report(expected ObservedProcessLimits) ! {
	args := ['process-limits-json', expected.pid.str()]
	direct := run(program, args)
	admin := run(admin_program, ['diagnostics', ...args])
	if direct.exit_code != 0 || admin != direct {
		return error('direct and administrative process limits did not agree: ${direct.output} ${admin.output}')
	}
	report := json2.decode[ObservedProcessLimits](direct.output, strict: true)!
	if report != expected {
		return error('process limits differ from getrlimit: ${direct.output}')
	}
}

fn require_process_limits_match(pid int) ! {
	require_process_limits_report(ObservedProcessLimits{
		version:             1
		pid:                 pid
		open_files:          get_limit_pair(C.RLIMIT_NOFILE)!
		locked_memory_bytes: get_limit_pair(C.RLIMIT_MEMLOCK)!
		address_space_bytes: get_limit_pair(C.RLIMIT_AS)!
	})!
}

fn check_finite_address_space_limit() ! {
	mut ready := [2]i32{}
	mut release := [2]i32{}
	if C.pipe(&ready[0]) != 0 { return error('cannot create the limit fixture readiness pipe') }
	if C.pipe(&release[0]) != 0 {
		C.close(ready[0])
		C.close(ready[1])
		return error('cannot create the limit fixture release pipe')
	}
	address := C.rlimit{rlim_cur: 256 * 1024 * 1024, rlim_max: 512 * 1024 * 1024}
	child := C.fork()
	if child == 0 {
		C.close(ready[0])
		C.close(release[1])
		mut actual := C.rlimit{}
		// Keep the verifying programs outside the process whose address space is capped.
		if C.setrlimit(C.RLIMIT_AS, &address) != 0 || C.getrlimit(C.RLIMIT_AS, &actual) != 0
			|| actual.rlim_cur != address.rlim_cur || actual.rlim_max != address.rlim_max
			|| C.write(ready[1], c'1', 1) != 1 {
			C._exit(1)
			return
		}
		mut byte := u8(0)
		C.read(release[0], &byte, 1)
		C._exit(0)
		return
	}
	C.close(ready[1])
	C.close(release[0])
	defer {
		C.close(ready[0])
		C.close(release[1])
		if child > 0 {
			mut status := 0
			C.waitpid(child, &status, 0)
		}
	}
	mut marker := u8(0)
	if child < 0 || C.read(ready[0], &marker, 1) != 1 || marker != `1` {
		return error('could not set and verify the worker address-space limits')
	}
	require_process_limits_report(ObservedProcessLimits{
		version:             1
		pid:                 child
		open_files:          get_limit_pair(C.RLIMIT_NOFILE)!
		locked_memory_bytes: get_limit_pair(C.RLIMIT_MEMLOCK)!
		address_space_bytes: ObservedLimitPair{soft: expected_limit(address.rlim_cur), hard: expected_limit(address.rlim_max)}
	})!
}

fn check_ordinary_process_limits(foreign int) ! {
	if !ordinary_group_credentials() { return error('cannot switch to the ordinary limits account') }
	check_denied(program, ['process-limits-json', foreign.str()])!
	check_denied(admin_program, ['diagnostics', 'process-limits-json', foreign.str()])!
	pid := int(C.getpid())
	files := C.rlimit{rlim_cur: 73, rlim_max: 149}
	locked := C.rlimit{rlim_cur: 0, rlim_max: max_u64}
	if C.setrlimit(C.RLIMIT_NOFILE, &files) != 0 || C.setrlimit(C.RLIMIT_MEMLOCK, &locked) != 0 {
		return error('could not set ordinary open-file and locked-memory limits')
	}
	files_expected := ObservedLimitPair{soft: expected_limit(files.rlim_cur), hard: expected_limit(files.rlim_max)}
	locked_expected := ObservedLimitPair{soft: expected_limit(locked.rlim_cur), hard: expected_limit(locked.rlim_max)}
	if get_limit_pair(C.RLIMIT_NOFILE)! != files_expected || get_limit_pair(C.RLIMIT_MEMLOCK)! != locked_expected {
		return error('getrlimit did not return the staged open-file and locked-memory limits')
	}
	require_process_limits_match(pid)!
	check_finite_address_space_limit()!
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke resource limit inspection') }
	check_denied(program, ['process-limits-json', pid.str()])!
	check_no_process_counter_report(['process-limits-json', pid.str()])!
}

fn check_bind_mounted_process_limits(pid int) ! {
	path := '/proc/${pid}/limits'
	substitute := '/tmp/vinix-process-limits-fixture'
	os.write_file(substitute, os.read_file(path)!)!
	defer { os.rm(substitute) or {} }
	if C.mount(substitute.str, path.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the process limits fixture to procfs: errno ${C.errno}')
	}
	defer { C.umount2(path.str, 0) }
	check_no_process_counter_report(['process-limits-json', pid.str()])!
}

fn test_process_limits_guest() ! {
	pid := int(C.getpid())
	require_process_limits_match(pid)!
	check_bind_mounted_process_limits(pid)!
	require_process_limits_match(pid)!
	if !run(program, ['help']).output.contains('vinix-diagnostics process-limits-json PID')
		|| !run(admin_program, ['help', 'diagnostics']).output.contains('diagnostics process-limits-json PID') {
		return error('process resource limits missing from command help')
	}
	for invalid in [['process-limits-json'], ['process-limits-json', '0'],
		['process-limits-json', pid.str(), '/tmp/limits']] {
		check_no_process_counter_report(invalid)!
	}
	child := C.fork()
	if child == 0 {
		check_ordinary_process_limits(pid) or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary process limits checks failed')
	}
	check_no_process_counter_report(['process-limits-json', child.str()])!
	report('HWTEST PROCESS LIMITS PASS finite, zero and unlimited limits matched getrlimit under caller inspection permissions')
}
