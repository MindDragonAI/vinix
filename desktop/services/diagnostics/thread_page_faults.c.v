// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import time

const thread_page_faults_syntax = 'thread-page-faults-json PID TID'
const thread_page_faults_delta_syntax = 'thread-page-faults-delta-json PID TID SECONDS'

fn (reader ThreadStatReader) sample_page_faults() !ProcessPageFaultSample {
	snapshot := capture_thread_stat(reader.target, reader.syscall_fd, reader.status_fd, reader.stat_fd, 'page-fault')!
	return thread_page_fault_sample(snapshot, reader.target.pid, reader.target.tid)
}

fn thread_page_fault_sample(snapshot CapturedTaskStat, pid int, tid int) !ProcessPageFaultSample {
	return page_fault_sample(snapshot, pid, tid)
}

fn read_thread_page_faults(args []string) !ProcessPageFaultReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${thread_page_faults_syntax}') }
	reader := open_thread_stat_reader(positive_id(args[0])!, positive_id(args[1])!)!
	defer { reader.close() }
	return reader.sample_page_faults()!.report
}

fn sample_thread_page_faults(args []string) !ProcessPageFaultReport {
	if args.len != 3 { return error('usage: vinix-diagnostics ${thread_page_faults_delta_syntax}') }
	pid := positive_id(args[0])!
	tid := positive_id(args[1])!
	seconds := parse_counter_seconds(args[2], 'thread', 'page-fault')!
	reader := open_thread_stat_reader(pid, tid)!
	defer { reader.close() }
	before := reader.sample_page_faults()!
	time.sleep(seconds * time.second)
	after := reader.sample_page_faults()!
	return process_page_fault_delta(before, after)
}
