// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import time

const process_group_memory_delta_syntax = 'process-group-memory-delta-json PID SECONDS'

struct ProcessGroupMemoryDelta {
	version               int = 1
	pid                   int
	cgroup                string
	elapsed_ms            u64
	current_bytes_delta   ?i64
	anonymous_bytes_delta ?i64
	paged_anonymous_bytes_delta ?i64
	kernel_bytes_delta    ?i64
	swap_bytes_delta      ?i64
	memory_high_events    ?u64
	memory_max_events     ?u64
	swap_max_events       ?u64
	oom_events            ?u64
	oom_kill_targets      ?u64
}

fn (report ProcessGroupMemory) byte_totals() [5]?u64 {
	return [report.current_bytes, report.anonymous_bytes, report.paged_anonymous_bytes,
		report.kernel_bytes, report.swap_bytes]!
}

fn (report ProcessGroupMemory) event_totals() [5]?u64 {
	return [report.memory_high_events, report.memory_max_events, report.swap_max_events,
		report.oom_events, report.oom_kill_targets]!
}

fn process_group_memory_delta(before ProcessGroupMemorySample, after ProcessGroupMemorySample) !ProcessGroupMemoryDelta {
	old := before.report
	new := after.report
	if before.process_identity == 0 || before.process_identity != after.process_identity || old.pid != new.pid {
		return error('process changed between group memory samples')
	}
	if before.device != after.device || before.inode != after.inode || old.cgroup != new.cgroup {
		return error('process group changed between memory samples')
	}
	if after.at_ns <= before.at_ns || after.at_ns - before.at_ns < u64(time.millisecond) {
		return error('process group memory sampling clock did not advance')
	}
	old_bytes := old.byte_totals()
	new_bytes := new.byte_totals()
	mut bytes := [5]?i64{}
	for index in 0 .. bytes.len {
		prior := old_bytes[index] or { continue }
		current := new_bytes[index] or { continue }
		bytes[index] = signed_byte_change(prior, current) or {
			return error('process group memory change exceeds the report range')
		}
	}
	old_events := old.event_totals()
	new_events := new.event_totals()
	mut events := [5]?u64{}
	for index in 0 .. events.len {
		prior := old_events[index] or { continue }
		current := new_events[index] or { continue }
		if current < prior { return error('process group memory event counters went backwards') }
		events[index] = current - prior
	}
	return ProcessGroupMemoryDelta{
		pid:                   new.pid
		cgroup:                new.cgroup
		elapsed_ms:            (after.at_ns - before.at_ns) / u64(time.millisecond)
		current_bytes_delta:   bytes[0]
		anonymous_bytes_delta: bytes[1]
		paged_anonymous_bytes_delta: bytes[2]
		kernel_bytes_delta:    bytes[3]
		swap_bytes_delta:      bytes[4]
		memory_high_events:    events[0]
		memory_max_events:     events[1]
		swap_max_events:       events[2]
		oom_events:            events[3]
		oom_kill_targets:      events[4]
	}
}

fn sample_process_group_memory_interval(args []string) !ProcessGroupMemoryDelta {
	pid, seconds := parse_process_group_interval(args, process_group_memory_delta_syntax)!
	before := capture_process_group_memory(pid)!
	defer { release_task_bytes(before.report.cgroup.str, u32(before.report.cgroup.len)) }
	time.sleep(seconds * time.second)
	after := capture_process_group_memory(pid)!
	defer { release_task_bytes(after.report.cgroup.str, u32(after.report.cgroup.len)) }
	report := process_group_memory_delta(before, after)!
	return ProcessGroupMemoryDelta{...report, cgroup: report.cgroup.clone()}
}
