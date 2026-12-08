// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import time

fn memory_interval_sample() ProcessGroupMemorySample {
	return ProcessGroupMemorySample{
		process_identity: 73
		device: 5
		inode: 21
		at_ns: u64(time.second)
		report: ProcessGroupMemory{
			pid: 42
			cgroup: '/batch'
			current_bytes: 4096
			anonymous_bytes: 8192
			paged_anonymous_bytes: 4096
			kernel_bytes: 0
			memory_high_events: 4
			memory_max_events: 0
			oom_events: 2
			oom_kill_targets: 3
		}
	}
}

fn test_group_memory_interval_keeps_signed_and_zero_changes_and_omits_unverified_fields() ! {
	before := memory_interval_sample()
	after := ProcessGroupMemorySample{
		...before
		at_ns: before.at_ns + u64(3 * time.second)
		report: ProcessGroupMemory{
			...before.report
			current_bytes: 8192
			anonymous_bytes: 0
			paged_anonymous_bytes: 0
			kernel_bytes: 0
			swap_bytes: 1
			memory_high_events: 7
			memory_max_events: 0
			oom_events: 3
			oom_kill_targets: none
		}
	}
	result := process_group_memory_delta(before, after)!
	assert result == ProcessGroupMemoryDelta{
		pid: 42
		cgroup: '/batch'
		elapsed_ms: 3000
		current_bytes_delta: 4096
		anonymous_bytes_delta: -8192
		paged_anonymous_bytes_delta: -4096
		kernel_bytes_delta: 0
		memory_high_events: 3
		memory_max_events: 0
		oom_events: 1
	}
	encoded := json2.encode(result)
	defer { unsafe { encoded.free() } }
	assert !encoded.contains('swap_bytes_delta') && !encoded.contains('oom_kill_targets')
	assert encoded.contains('"kernel_bytes_delta":0') && encoded.contains('"memory_max_events":0')
	assert encoded.contains('"paged_anonymous_bytes_delta":-4096')
	old_kernel := ProcessGroupMemorySample{
		...after
		report: ProcessGroupMemory{ ...after.report, paged_anonymous_bytes: none }
	}
	assert process_group_memory_delta(before, old_kernel)!.paged_anonymous_bytes_delta == none
}

fn test_group_memory_interval_rejects_bad_identity_clock_or_rollback() {
	before := memory_interval_sample()
	after := ProcessGroupMemorySample{...before, at_ns: before.at_ns + u64(time.second)}
	for invalid in [before, ProcessGroupMemorySample{...after, process_identity: 74},
		ProcessGroupMemorySample{...after, device: 6}, ProcessGroupMemorySample{...after, inode: 22},
		ProcessGroupMemorySample{...after, report: ProcessGroupMemory{...after.report, cgroup: '/other'}},
		ProcessGroupMemorySample{...after, report: ProcessGroupMemory{...after.report, pid: 43}},
		ProcessGroupMemorySample{...after, report: ProcessGroupMemory{...after.report, oom_events: 1}},
		ProcessGroupMemorySample{...after, report: ProcessGroupMemory{...after.report, current_bytes: max_u64}}] {
		if _ := process_group_memory_delta(before, invalid) { assert false, '${invalid}' }
	}
	assert signed_byte_change(0, u64(max_i64)) == ?i64(max_i64)
	assert signed_byte_change(u64(max_i64) + 1, 0) == ?i64(-max_i64 - 1)
	assert signed_byte_change(0, u64(max_i64) + 1) == none
	assert signed_byte_change(u64(max_i64) + 2, 0) == none
}
