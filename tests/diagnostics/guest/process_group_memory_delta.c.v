// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <sys/mount.h>

const group_memory_delta_verb = 'process-group-memory-delta-json'
const group_memory_fixture_bytes = usize(8 * 1024 * 1024)

struct ObservedGroupMemoryDelta {
	version               int    @[required]
	pid                   int    @[required]
	cgroup                string @[required]
	elapsed_ms            u64    @[required]
	current_bytes_delta   ?i64
	anonymous_bytes_delta ?i64
	kernel_bytes_delta    ?i64
	swap_bytes_delta      ?i64
	memory_high_events    ?u64
	memory_max_events     ?u64
	swap_max_events       ?u64
	oom_events            ?u64
	oom_kill_targets      ?u64
}

struct GroupMemoryControlTotals {
	current   i64
	anonymous i64
	kernel    i64
	swap      i64
	high      u64
	maximum   u64
	swap_max  u64
	oom       u64
	kills     u64
}

fn group_memory_control_counter(text string, field string) !u64 {
	for line in text.split_into_lines() {
		if line.starts_with(field + ' ') { return line.all_after(' ').parse_uint(10, 64) }
	}
	return error('group memory control omitted ${field}')
}

fn group_memory_control_totals() !GroupMemoryControlTotals {
	stat := os.read_file(report_batch + '/memory.stat')!
	pressure := os.read_file(report_batch + '/resource.pressure')!
	events := os.read_file(report_batch + '/memory.events')!
	swap := os.read_file(report_batch + '/memory.swap.current')!.trim_space().parse_uint(10, 64)!
	return GroupMemoryControlTotals{
		current:   i64(group_memory_control_counter(pressure, 'memory_current')!)
		anonymous: i64(group_memory_control_counter(stat, 'anon')!)
		kernel:    i64(group_memory_control_counter(stat, 'kernel')!)
		swap:      i64(swap)
		high:      group_memory_control_counter(events, 'high')!
		maximum:   group_memory_control_counter(events, 'max')!
		swap_max:  group_memory_control_counter(pressure, 'swap_max_events')!
		oom:       group_memory_control_counter(events, 'oom')!
		kills:     group_memory_control_counter(events, 'oom_kill')!
	}
}

fn read_group_memory_delta(result os.Result, pid int, minimum_ms u64) !ObservedGroupMemoryDelta {
	if result.exit_code != 0 { return error('group memory interval failed: ${result.output}') }
	view := json2.decode[ObservedGroupMemoryDelta](result.output, strict: true)!
	if view.version != 1 || view.pid != pid || view.cgroup != '/batch' || view.elapsed_ms < minimum_ms {
		return error('group memory interval reported the wrong identity or duration: ${result.output}')
	}
	return view
}

fn verify_group_memory_delta(view ObservedGroupMemoryDelta, before GroupMemoryControlTotals, after GroupMemoryControlTotals) ! {
	if view.current_bytes_delta != ?i64(after.current - before.current)
		|| view.anonymous_bytes_delta != ?i64(after.anonymous - before.anonymous)
		|| view.kernel_bytes_delta != ?i64(after.kernel - before.kernel)
		|| view.swap_bytes_delta != ?i64(after.swap - before.swap)
		|| view.memory_high_events != ?u64(after.high - before.high)
		|| view.memory_max_events != ?u64(after.maximum - before.maximum)
		|| view.swap_max_events != ?u64(after.swap_max - before.swap_max)
		|| view.oom_events != ?u64(after.oom - before.oom)
		|| view.oom_kill_targets != ?u64(after.kills - before.kills) {
		return error('group memory interval ${view} differed from controls ${before} -> ${after}')
	}
}

fn await_group_memory_delta(mut observer os.Process, pid int, minimum_ms u64) !ObservedGroupMemoryDelta {
	observer.wait()
	return read_group_memory_delta(os.Result{exit_code: observer.code,
		output: observer.stdout_slurp() + observer.stderr_slurp()}, pid, minimum_ms)
}

fn measure_group_memory_move(target int, worker int, destination string) !i64 {
	before := group_memory_control_totals()!
	mut observer := start_observer([group_memory_delta_verb, target.str(), '3'])
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	group_control(destination + '/cgroup.procs', worker.str())!
	view := await_group_memory_delta(mut observer, target, 2900)!
	after := group_memory_control_totals()!
	verify_group_memory_delta(view, before, after)!
	return after.anonymous - before.anonymous
}

fn check_group_memory_delta_oom(target int, limit string) ! {
	before := group_memory_control_totals()!
	mut observer := start_observer([group_memory_delta_verb, target.str(), '3'])
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	group_control(report_batch + '/memory.max', limit)!
	// Leave the victim for the parent's deferred cleanup if verification fails.
	view := await_group_memory_delta(mut observer, target, 2900)!
	after := group_memory_control_totals()!
	verify_group_memory_delta(view, before, after)!
	if view.oom_events != ?u64(1) || view.oom_kill_targets != ?u64(1)
		|| after.maximum <= before.maximum || after.anonymous >= before.anonymous {
		return error('lowering the group limit did not report one selected OOM victim: ${view}')
	}
}

fn check_group_memory_delta_substitution(target int) ! {
	mut observer := start_observer([group_memory_delta_verb, target.str(), '2'])
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	source := report_batch + '/nested/memory.events'
	destination := report_batch + '/memory.events'
	if C.mount(source.str, destination.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('cannot substitute the group memory event control')
	}
	defer { C.umount2(destination.str, 0) }
	view := await_group_memory_delta(mut observer, target, 1900)!
	if view.oom_events != none || view.oom_kill_targets != none
		|| view.anonymous_bytes_delta != ?i64(0) || view.memory_max_events != ?u64(0) {
		return error('group memory interval accepted a replacement event control or lost other readings: ${view}')
	}
}

fn check_ordinary_group_memory_delta(target int) ! {
	if !ordinary_group_credentials() { return error('cannot switch to ordinary memory observer') }
	view := read_group_memory_delta(run(admin_program, ['diagnostics', group_memory_delta_verb,
		target.str(), '1']), target, 900)!
	if view.anonymous_bytes_delta != ?i64(0) || view.swap_bytes_delta != ?i64(0)
		|| view.oom_events != ?u64(0) || view.oom_kill_targets != ?u64(0) {
		return error('idle ordinary group report did not preserve measured zeroes: ${view}')
	}
	check_denied(admin_program, ['diagnostics', group_memory_delta_verb, '1', '1'])!
}

fn test_process_group_memory_interval_guest() ! {
	prepare_process_group_fixture()!
	defer { C.umount2(group_mount_path.str, 0) }
	target := spawn_group_worker(report_batch, true, 0)!
	defer { stop_group_worker(target) }
	worker := spawn_group_worker(group_mount_path, true, group_memory_fixture_bytes)!
	mut worker_reaped := false
	defer { if !worker_reaped { stop_group_worker(worker) } }
	growth := measure_group_memory_move(target, worker, report_batch + '/nested')!
	release := measure_group_memory_move(target, worker, group_mount_path)!
	if growth < i64(group_memory_fixture_bytes) || release != -growth {
		return error('moving a worker did not add and remove its anonymous charge: ${growth}, ${release}')
	}
	check_group_memory_delta_substitution(target)!
	check_group_interval_move(target, group_memory_delta_verb, 'group changed')!
	observer := C.fork()
	if observer == 0 {
		check_ordinary_group_memory_delta(target) or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if observer < 0 || C.waitpid(observer, &status, 0) != observer || status != 0 {
		return error('ordinary group memory observer failed')
	}
	verb_help := '${group_memory_delta_verb} PID SECONDS'
	if !run(program, ['help']).output.contains(verb_help)
		|| !run(admin_program, ['help', 'diagnostics']).output.contains(verb_help) {
		return error('group memory interval missing from help')
	}
	for seconds in ['0', '11'] { check_no_process_counter_report([group_memory_delta_verb, target.str(), seconds])! }
	report('HWTEST GROUP MEMORY DELTA PASS signed descendant changes, measured zeroes, substitute omission, caller and group identity')
	baseline := group_memory_control_totals()!.current
	group_control(report_batch + '/nested/cgroup.procs', worker.str())!
	check_group_memory_delta_oom(target, (baseline + 2 * 1024 * 1024).str())!
	if C.waitpid(worker, &status, C.WNOHANG) != worker { return error('OOM victim did not exit') }
	worker_reaped = true
	if status != C.SIGKILL { return error('OOM victim received a different signal: ${status}') }
	report('HWTEST GROUP MEMORY OOM DELTA PASS exact control deltas and one descendant killed by the ancestor limit')
}
