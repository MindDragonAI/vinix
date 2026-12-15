// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.diagnosticlog
import json2
import time

const observe_threads_syntax = 'observe-threads-summary PID SECONDS'
const hang_report_syntax = 'hang-report PID SECONDS'
const max_thread_observation_seconds = 10

struct ObservedThreadScope {
	tid        int
	directory  string
	syscall_fd int
mut:
	wait_run SleepingSyscallRun
}

struct ThreadObservationSummary {
	version      int = 1
	samples      int
	thread_count int
mut:
	states                                ObservedStateCounts
	threads_with_repeated_sleeping_syscall int
	longest_sleeping_syscall_run           int
}

struct StableThreadWait {
	tid            int
	syscall_number int
}

struct ProcessHangReport {
	version       int = 1
	boot_id       string
	pid           int
	accounting_id string
	samples       int
	thread_count  int
	stable_waits  []StableThreadWait
}

fn parse_thread_observation(args []string) !(int, int) {
	return parse_thread_observation_args(args, observe_threads_syntax)
}

fn parse_thread_observation_args(args []string, syntax string) !(int, int) {
	if args.len != 2 { return error('usage: vinix-diagnostics ${syntax}') }
	pid := positive_id(args[0])!
	duration_error := 'thread observation duration must be 1 to ${max_thread_observation_seconds} seconds'
	seconds := decimal(args[1]) or { return error(duration_error) }
	if seconds < 1 || seconds > max_thread_observation_seconds { return error(duration_error) }
	return pid, seconds
}

fn observe_threads_summary(args []string) !ThreadObservationSummary {
	pid, seconds := parse_thread_observation(args)!
	scope := open_thread_scope(pid)!
	defer { scope.close() }
	summary, waits := observe_thread_scope(scope, seconds, false)!
	unsafe { waits.free() }
	return summary
}

fn hang_report(args []string) !string {
	pid, seconds := parse_thread_observation_args(args, hang_report_syntax)!
	scope := open_thread_scope(pid)!
	defer { scope.close() }
	boot_fd := open_inspection_entry(scope.proc_fd, 'sys/kernel/random', 'boot_id')!
	defer { C.close(boot_fd) }
	boot_id := diagnosticlog.read_boot_id(boot_fd)!
	defer { unsafe { boot_id.free() } }
	summary, waits := observe_thread_scope(scope, seconds, true)!
	defer { unsafe { waits.free() } }
	identity := scope.identity.str()
	defer { unsafe { identity.free() } }
	return json2.encode(ProcessHangReport{
		boot_id: boot_id
		pid: pid
		accounting_id: identity
		samples: summary.samples
		thread_count: summary.thread_count
		stable_waits: waits
	})
}

fn observe_thread_scope(scope ProcessThreadScope, seconds int, include_waits bool) !(ThreadObservationSummary, []StableThreadWait) {
	tids := scope.thread_ids()!
	defer { unsafe { tids.free() } }
	mut threads := []ObservedThreadScope{cap: tids.len}
	defer {
		for member in threads {
			C.close(member.syscall_fd)
			unsafe { member.directory.free() }
		}
		unsafe { threads.free() }
	}
	for tid in tids {
		directory := scope.member_directory(tid)
		// Keep each kernel thread identity pinned across the whole interval.
		// A newly reused TID cannot contribute to the preceding thread's run.
		fd := open_inspection_entry(scope.proc_fd, directory, 'syscall') or {
			unsafe { directory.free() }
			return err
		}
		threads << ObservedThreadScope{tid: tid, directory: directory, syscall_fd: fd}
	}
	mut summary := ThreadObservationSummary{samples: seconds + 1, thread_count: tids.len}
	for step in 0 .. summary.samples {
		if step > 0 { time.sleep(time.second) }
		for mut member in threads {
			sample := scope.sample_thread(member.directory, member.tid, member.syscall_fd)!
			summary.states.include(sample.state)
			member.wait_run.include(sample.state, sample.syscall_number)
		}
		scope.verify_threads(tids)!
	}
	mut waits := []StableThreadWait{}
	for member in threads {
		longest := member.wait_run.longest
		if longest >= 2 { summary.threads_with_repeated_sleeping_syscall++ }
		if longest > summary.longest_sleeping_syscall_run { summary.longest_sleeping_syscall_run = longest }
		if include_waits && longest == summary.samples {
			waits << StableThreadWait{tid: member.tid, syscall_number: member.wait_run.previous}
		}
	}
	return summary, waits
}
