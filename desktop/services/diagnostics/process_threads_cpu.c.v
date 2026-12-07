// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import time

const process_threads_cpu_delta_syntax = 'process-threads-cpu-delta-json PID SECONDS'

struct ProcessThreadsCpuReport {
	version int = 1
	pid     int
	threads []ProcessThreadCpuDelta
}

struct ProcessThreadCpuDelta {
	tid        int
	user_ns    u64
	system_ns  u64
	elapsed_ms u64
}

struct ThreadCpuIntervalMember {
	tid        int
	directory  string
	syscall_fd int
mut:
	initial ProcessCpuSample
}

fn (member &ThreadCpuIntervalMember) sample(scope &ProcessThreadScope) !ProcessCpuSample {
	status_fd := open_inspection_entry(scope.proc_fd, member.directory, 'status')!
	defer { C.close(status_fd) }
	stat_fd := open_inspection_entry(scope.proc_fd, member.directory, 'stat')!
	defer { C.close(stat_fd) }
	sample := read_thread_cpu_sample(TaskTarget{pid: scope.pid, tid: member.tid, threaded: true},
		member.syscall_fd, status_fd, stat_fd)!
	if sample.identity != scope.identity { return error('process changed during thread CPU inspection') }
	return sample
}

fn sample_process_threads_cpu(args []string) !ProcessThreadsCpuReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${process_threads_cpu_delta_syntax}') }
	pid := positive_id(args[0])!
	seconds := parse_counter_seconds(args[1], 'thread', 'CPU')!
	scope := open_thread_scope(pid)!
	defer { scope.close() }
	tids := scope.thread_ids()!
	defer { unsafe { tids.free() } }
	mut members := []ThreadCpuIntervalMember{cap: tids.len}
	defer {
		for member in members {
			C.close(member.syscall_fd)
			unsafe { member.directory.free() }
		}
		unsafe { members.free() }
	}
	for tid in tids {
		directory := scope.member_directory(tid)
		// Keep only the identity/permission descriptor for each thread across the interval.
		fd := open_inspection_entry(scope.proc_fd, directory, 'syscall') or {
			unsafe { directory.free() }
			return err
		}
		members << ThreadCpuIntervalMember{tid: tid, directory: directory, syscall_fd: fd}
	}
	for mut member in members { member.initial = member.sample(&scope)! }
	scope.verify_threads(tids)!
	time.sleep(seconds * time.second)
	mut result := []ProcessThreadCpuDelta{cap: members.len}
	mut complete := false
	defer { if !complete { unsafe { result.free() } } }
	for member in members {
		finish := member.sample(&scope)!
		delta := process_cpu_delta(member.initial, finish)!
		result << ProcessThreadCpuDelta{
			tid:        member.tid
			user_ns:    delta.user_ns
			system_ns:  delta.system_ns
			elapsed_ms: delta.elapsed_ms or { return error('thread CPU interval is unavailable') }
		}
	}
	scope.verify_threads(tids)!
	complete = true
	return ProcessThreadsCpuReport{pid: pid, threads: result}
}
