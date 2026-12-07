// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc
import time

const thread_cpu_syntax = 'thread-cpu-json PID TID'
const thread_cpu_delta_syntax = 'thread-cpu-delta-json PID TID SECONDS'

fn read_thread_cpu_sample(target TaskTarget, syscall_fd int, status_fd int, stat_fd int) !ProcessCpuSample {
	identity := verify_thread_stat_task(target, syscall_fd, status_fd)!
	mut stat := [1024]u8{}
	defer { clear_task_bytes(&stat[0], uint(stat.len)) }
	count := C.diagnostics_pread(stat_fd, &stat[0], stat.len, 0)
	if count < 0 { return task_read_error('thread CPU counters', C.errno) }
	at_ns := time.sys_mono_now()
	if verify_thread_stat_task(target, syscall_fd, status_fd)! != identity {
		return error('thread changed during CPU inspection')
	}
	if count == 0 || count >= stat.len || stat[count - 1] != `\n` {
		return error('thread CPU counters are incomplete')
	}
	accounting := activityproc.parse_process_accounting(unsafe { tos(&stat[0], count) }, target.tid) or {
		return error('invalid thread CPU counters')
	}
	times := accounting.cpu_times or { return error('thread CPU time counters are unavailable') }
	return ProcessCpuSample{
		identity: identity
		at_ns:    at_ns
		report:   ProcessCpuReport{
			pid:       target.pid
			tid:       target.tid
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
