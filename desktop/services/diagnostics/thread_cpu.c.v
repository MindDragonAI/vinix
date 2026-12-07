// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import time

const thread_cpu_syntax = 'thread-cpu-json PID TID'
const thread_cpu_delta_syntax = 'thread-cpu-delta-json PID TID SECONDS'

fn read_thread_cpu_sample(target TaskTarget, syscall_fd int, status_fd int, stat_fd int) !ProcessCpuSample {
	snapshot := capture_thread_stat(target, syscall_fd, status_fd, stat_fd, 'CPU')!
	return thread_cpu_sample(snapshot, target.pid, target.tid)
}

fn thread_cpu_sample(snapshot CapturedTaskStat, pid int, tid int) !ProcessCpuSample {
	times := snapshot.accounting.cpu_times or { return error('thread CPU time counters are unavailable') }
	return ProcessCpuSample{
		identity: snapshot.identity
		at_ns:    snapshot.at_ns
		report:   ProcessCpuReport{
			pid:       pid
			tid:       tid
			user_ns:   times.user_ns
			system_ns: times.system_ns
		}
	}
}

fn (reader ThreadStatReader) sample_cpu() !ProcessCpuSample {
	return read_thread_cpu_sample(reader.target, reader.syscall_fd, reader.status_fd, reader.stat_fd)
}

fn read_thread_cpu(args []string) !ProcessCpuReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${thread_cpu_syntax}') }
	reader := open_thread_stat_reader(positive_id(args[0])!, positive_id(args[1])!)!
	defer { reader.close() }
	return reader.sample_cpu()!.report
}

fn sample_thread_cpu(args []string) !ProcessCpuReport {
	if args.len != 3 { return error('usage: vinix-diagnostics ${thread_cpu_delta_syntax}') }
	pid := positive_id(args[0])!
	tid := positive_id(args[1])!
	seconds := parse_counter_seconds(args[2], 'thread', 'CPU')!
	reader := open_thread_stat_reader(pid, tid)!
	defer { reader.close() }
	before := reader.sample_cpu()!
	time.sleep(seconds * time.second)
	after := reader.sample_cpu()!
	return process_cpu_delta(before, after)
}
