// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc
import time

const thread_cpu_syntax = 'thread-cpu-json PID TID'
const thread_cpu_delta_syntax = 'thread-cpu-delta-json PID TID SECONDS'

struct ThreadCpuReader {
	target     TaskTarget
	syscall_fd int
	status_fd  int
	stat_fd    int
}

fn open_thread_cpu_reader(pid int, tid int) !ThreadCpuReader {
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	directory := '${pid}/task/${tid}'
	defer { unsafe { directory.free() } }
	mut opened := false
	// The protected syscall descriptor pins the selected thread across reads.
	syscall_fd := open_inspection_entry(proc_fd, directory, 'syscall')!
	defer { if !opened { C.close(syscall_fd) } }
	status_fd := open_inspection_entry(proc_fd, directory, 'status')!
	defer { if !opened { C.close(status_fd) } }
	stat_fd := open_inspection_entry(proc_fd, directory, 'stat')!
	opened = true
	return ThreadCpuReader{TaskTarget{pid: pid, tid: tid, threaded: true}, syscall_fd, status_fd, stat_fd}
}

fn (reader ThreadCpuReader) close() {
	C.close(reader.stat_fd)
	C.close(reader.status_fd)
	C.close(reader.syscall_fd)
}

fn verify_thread_cpu_task(target TaskTarget, syscall_fd int, status_fd int) !u64 {
	status := read_task_status(status_fd)!
	task_snapshot(target, status, syscall_fd)!
	if status.state == 'zombie' || status.accounting_id == 0 {
		return error('live thread identity is unavailable')
	}
	return status.accounting_id
}

fn read_thread_cpu_sample(target TaskTarget, syscall_fd int, status_fd int, stat_fd int) !ProcessCpuSample {
	identity := verify_thread_cpu_task(target, syscall_fd, status_fd)!
	mut stat := [1024]u8{}
	defer { clear_task_bytes(&stat[0], uint(stat.len)) }
	count := C.diagnostics_pread(stat_fd, &stat[0], stat.len, 0)
	if count < 0 { return task_read_error('thread CPU counters', C.errno) }
	at_ns := time.sys_mono_now()
	if verify_thread_cpu_task(target, syscall_fd, status_fd)! != identity {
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

fn (reader ThreadCpuReader) sample() !ProcessCpuSample {
	return read_thread_cpu_sample(reader.target, reader.syscall_fd, reader.status_fd, reader.stat_fd)
}

fn read_thread_cpu(args []string) !ProcessCpuReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${thread_cpu_syntax}') }
	reader := open_thread_cpu_reader(positive_id(args[0])!, positive_id(args[1])!)!
	defer { reader.close() }
	return reader.sample()!.report
}

fn sample_thread_cpu(args []string) !ProcessCpuReport {
	if args.len != 3 { return error('usage: vinix-diagnostics ${thread_cpu_delta_syntax}') }
	pid := positive_id(args[0])!
	tid := positive_id(args[1])!
	seconds := parse_counter_seconds(args[2], 'thread', 'CPU')!
	reader := open_thread_cpu_reader(pid, tid)!
	defer { reader.close() }
	before := reader.sample()!
	time.sleep(seconds * time.second)
	after := reader.sample()!
	return process_cpu_delta(before, after)
}
