// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

const process_threads_page_faults_delta_syntax = 'process-threads-page-faults-delta-json PID SECONDS'

struct ProcessThreadsPageFaultsReport {
	version int = 1
	pid     int
	threads []ProcessThreadPageFaultDelta
}

struct ProcessThreadPageFaultDelta {
	tid          int
	minor_faults u64
	major_faults u64
	elapsed_ms   u64
}

fn sample_process_threads_page_faults(args []string) !ProcessThreadsPageFaultsReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${process_threads_page_faults_delta_syntax}') }
	pid := positive_id(args[0])!
	seconds := parse_counter_seconds(args[1], 'thread', 'page-fault')!
	intervals := capture_thread_intervals[ProcessPageFaultSample](pid, seconds, 'page-fault', thread_page_fault_sample)!
	defer { unsafe { intervals.free() } }
	mut result := []ProcessThreadPageFaultDelta{cap: intervals.len}
	mut complete := false
	defer { if !complete { unsafe { result.free() } } }
	for interval in intervals {
		delta := process_page_fault_delta(interval.before, interval.after)!
		result << ProcessThreadPageFaultDelta{
			tid:          interval.tid
			minor_faults: delta.minor_faults
			major_faults: delta.major_faults
			elapsed_ms:   delta.elapsed_ms or { return error('thread page-fault interval is unavailable') }
		}
	}
	complete = true
	return ProcessThreadsPageFaultsReport{pid: pid, threads: result}
}
