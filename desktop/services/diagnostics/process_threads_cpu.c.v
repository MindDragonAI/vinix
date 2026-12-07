// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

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

fn sample_process_threads_cpu(args []string) !ProcessThreadsCpuReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${process_threads_cpu_delta_syntax}') }
	pid := positive_id(args[0])!
	seconds := parse_counter_seconds(args[1], 'thread', 'CPU')!
	intervals := capture_thread_intervals[ProcessCpuSample](pid, seconds, 'CPU', thread_cpu_sample)!
	defer { unsafe { intervals.free() } }
	mut result := []ProcessThreadCpuDelta{cap: intervals.len}
	mut complete := false
	defer { if !complete { unsafe { result.free() } } }
	for interval in intervals {
		delta := process_cpu_delta(interval.before, interval.after)!
		result << ProcessThreadCpuDelta{
			tid:        interval.tid
			user_ns:    delta.user_ns
			system_ns:  delta.system_ns
			elapsed_ms: delta.elapsed_ms or { return error('thread CPU interval is unavailable') }
		}
	}
	complete = true
	return ProcessThreadsCpuReport{pid: pid, threads: result}
}
