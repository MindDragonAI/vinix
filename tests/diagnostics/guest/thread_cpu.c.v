// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <pthread.h>
#include <sys/prctl.h>

struct GuestThreadCpu {
	version    int @[required]
	pid        int @[required]
	tid        int @[required]
	user_ns    u64 @[required]
	system_ns  u64 @[required]
	elapsed_ms ?u64
}

struct GuestProcessThreadsCpu {
	version int                  @[required]
	pid     int                  @[required]
	threads []GuestThreadCpuDelta @[required]
}

struct GuestThreadCpuDelta {
	tid        int @[required]
	user_ns    u64 @[required]
	system_ns  u64 @[required]
	elapsed_ms u64 @[required]
}

fn thread_cpu_worker(context voidptr) voidptr {
	reader := unsafe { *(&Reader(context)) }
	for {
		match observed_wait(reader) {
			int(`c`) { run_process_cpu_workload() or { C._exit(2) } }
			int(`x`) { return unsafe { nil } }
			else { C._exit(2) }
		}
	}
	return unsafe { nil }
}

fn kernel_thread_cpu(pid int, tid int) ![2]u64 {
	stat := os.read_file('/proc/${pid}/task/${tid}/stat')!
	command_end := stat.last_index(') ') or { return error('missing procfs thread command delimiter') }
	fields := stat[command_end + 2..].split(' ')
	if fields.len <= 12 { return error('missing procfs thread CPU fields') }
	return [fields[11].u64() * 10_000_000, fields[12].u64() * 10_000_000]!
}

fn decode_thread_cpu(result os.Result, pid int, tid int) !GuestThreadCpu {
	if result.exit_code != 0 { return error('thread CPU command failed: ${result.output}') }
	report := json2.decode[GuestThreadCpu](result.output, strict: true)!
	if report.version != 1 || report.pid != pid || report.tid != tid {
		return error('thread CPU command reported the wrong task: ${result.output}')
	}
	return report
}

fn observed_cpu_threads(mut observer os.Process, pid int, tid int, minimum_ms u64) ![2]GuestThreadCpuDelta {
	observer.wait()
	output := observer.stdout_slurp()
	if observer.code != 0 { return error('process thread CPU command failed: ${observer.stderr_slurp()}') }
	report := json2.decode[GuestProcessThreadsCpu](output, strict: true)!
	mut expected := [pid, tid]
	expected.sort()
	if report.version != 1 || report.pid != pid || report.threads.map(it.tid) != expected
		|| report.threads.any(it.elapsed_ms < minimum_ms) {
		return error('process thread CPU command reported an invalid inventory or interval: ${output}')
	}
	if report.threads[0].tid == pid { return [report.threads[0], report.threads[1]]! }
	return [report.threads[1], report.threads[0]]!
}

fn require_thread_cpu_workload(pid int, tid int, gate int, ready int) ! {
	before := kernel_thread_cpu(pid, tid)!
	mut group := os.new_process(admin_program)
	group.set_args(['diagnostics', 'process-threads-cpu-delta-json', pid.str(), '6'])
	group.set_redirect_stdio()
	group.run()
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut sampler := start_observer(['thread-cpu-delta-json', pid.str(), tid.str(), '5'])
	defer { close_observer(mut sampler) }
	wait_for_diagnostics_sleep(mut sampler)!
	release_wait(gate, `c`)!
	if awaiting_tid(ready)! != tid { return error('thread changed during workload') }
	require_wait_report(program, pid, tid, 2, ['inspect', pid.str(), '--thread', tid.str()])!
	sampler.wait()
	view := decode_thread_cpu(os.Result{exit_code: sampler.code,
		output: sampler.stdout_slurp() + sampler.stderr_slurp()}, pid, tid)!
	after := kernel_thread_cpu(pid, tid)!
	if after[0] <= before[0] || after[1] <= before[1] || (view.elapsed_ms or { u64(0) }) < 4900
		|| view.user_ns != after[0] - before[0] || view.system_ns != after[1] - before[1] {
		return error('thread CPU interval did not match the worker workload: ${view}')
	}
	rows := observed_cpu_threads(mut group, pid, tid, 5900)!
	group_worker := rows[1]
	if group_worker.user_ns != view.user_ns || group_worker.system_ns != view.system_ns {
		return error('group CPU report did not match the busy worker: ${group_worker}')
	}
	args := ['thread-cpu-json', pid.str(), tid.str()]
	direct := run(program, args)
	alias := run(admin_program, ['diagnostics', ...args])
	total := decode_thread_cpu(direct, pid, tid)!
	if alias != direct || total.elapsed_ms != none || total.user_ns != after[0] || total.system_ns != after[1] {
		return error('cumulative thread CPU time disagreed with procfs')
	}
}

fn require_idle_thread_cpu(pid int, tid int) ! {
	before := kernel_thread_cpu(pid, pid)!
	mut group := start_observer(['process-threads-cpu-delta-json', pid.str(), '4'])
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut sampler := start_observer(['thread-cpu-delta-json', pid.str(), tid.str(), '3'])
	defer { close_observer(mut sampler) }
	wait_for_diagnostics_sleep(mut sampler)!
	run_process_cpu_workload()!
	after := kernel_thread_cpu(pid, pid)!
	sampler.wait()
	view := decode_thread_cpu(os.Result{exit_code: sampler.code,
		output: sampler.stdout_slurp() + sampler.stderr_slurp()}, pid, tid)!
	if before == after || (view.elapsed_ms or { u64(0) }) < 2900 || view.user_ns != 0 || view.system_ns != 0 {
		return error('idle thread interval included CPU used by its sibling: ${view}')
	}
	rows := observed_cpu_threads(mut group, pid, tid, 3900)!
	if rows[0].user_ns == 0 || rows[0].system_ns == 0 || rows[1].user_ns != 0 || rows[1].system_ns != 0 {
		return error('group CPU report assigned activity to the wrong thread: ${rows}')
	}
}

fn require_revoked_thread_cpu(pid int, tid int) ! {
	mut group := start_observer(['process-threads-cpu-delta-json', pid.str(), '3'])
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut sampler := start_observer(['thread-cpu-delta-json', pid.str(), tid.str(), '2'])
	defer { close_observer(mut sampler) }
	wait_for_diagnostics_sleep(mut sampler)!
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke thread inspection') }
	sampler.wait()
	group.wait()
	if C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) != 0 { return error('could not restore thread inspection') }
	if sampler.code != 1 || sampler.stdout_slurp() != '' || !sampler.stderr_slurp().contains('permission denied') {
		return error('thread CPU interval printed a report after inspection was revoked')
	}
	if group.code != 1 || group.stdout_slurp() != '' || !group.stderr_slurp().contains('permission denied') {
		return error('process thread CPU report was printed after inspection was revoked')
	}
}

fn thread_cpu_ordinary() ! {
	if !ordinary_group_credentials() { return error('cannot switch to ordinary thread CPU observer') }
	check_denied(admin_program, ['diagnostics', 'thread-cpu-json', '1', '1'])!
	check_denied(admin_program, ['diagnostics', 'thread-cpu-delta-json', '1', '1', '1'])!
	check_denied(admin_program, ['diagnostics', 'thread-scheduling-json', '1', '1'])!
	check_denied(admin_program, ['diagnostics', 'process-threads-cpu-delta-json', '1', '1'])!
	mut gate := [2]i32{}
	mut ready := [2]i32{}
	if C.pipe(&gate[0]) != 0 || C.pipe(&ready[0]) != 0 {
		return error('could not open thread CPU fixture pipes')
	}
	defer { for fd in [gate[0], gate[1], ready[0], ready[1]]! { C.close(fd) } }
	mut worker := C.pthread_t{}
	reader := Reader{gate[0], ready[1]}
	if C.pthread_create(&worker, unsafe { nil }, thread_cpu_worker, unsafe { &reader }) != 0 {
		return error('could not start CPU worker thread')
	}
	pid := int(C.getpid())
	tid := awaiting_tid(ready[0])!
	if tid == pid { return error('CPU worker has no separate thread ID') }
	require_wait_report(program, pid, tid, 2, ['inspect', pid.str(), '--thread', tid.str()])!
	check_no_process_counter_report(['thread-cpu-json', pid.str(), '1'])!
	require_thread_cpu_workload(pid, tid, gate[1], ready[0])!
	require_idle_thread_cpu(pid, tid)!
	require_revoked_thread_cpu(pid, tid)!
	check_sibling_scheduling(pid, tid)!
	mut group := start_observer(['process-threads-cpu-delta-json', pid.str(), '3'])
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut sampler := start_observer(['thread-cpu-delta-json', pid.str(), tid.str(), '2'])
	defer { close_observer(mut sampler) }
	wait_for_diagnostics_sleep(mut sampler)!
	release_wait(gate[1], `x`)!
	if C.pthread_join(worker, unsafe { nil }) != 0 { return error('could not join CPU worker thread') }
	sampler.wait()
	if sampler.code != 1 || sampler.stdout_slurp() != '' || sampler.stderr_slurp() == '' {
		return error('thread CPU interval printed a report after its worker exited')
	}
	group.wait()
	if group.code != 1 || group.stdout_slurp() != '' || group.stderr_slurp() == '' {
		return error('process thread CPU report was printed after a worker exited')
	}
	check_no_process_counter_report(['thread-scheduling-json', pid.str(), tid.str()])!
}

fn test_thread_cpu_guest() ! {
	help := run(admin_program, ['help', 'diagnostics'])
	if !help.output.contains('diagnostics thread-cpu-json PID TID')
		|| !help.output.contains('diagnostics thread-cpu-delta-json PID TID SECONDS')
		|| !help.output.contains('diagnostics process-threads-cpu-delta-json PID SECONDS') {
		return error('thread CPU reports missing from administrative help')
	}
	check_no_process_counter_report(['thread-cpu-delta-json', '1', '1', '11'])!
	check_no_process_counter_report(['process-threads-cpu-delta-json', '1', '11'])!
	if !help.output.contains('diagnostics thread-scheduling-json PID TID')
		|| !run(program, ['help']).output.contains('vinix-diagnostics thread-scheduling-json PID TID') {
		return error('thread scheduling report missing from help')
	}
	check_no_process_counter_report(['thread-scheduling-json', '1'])!
	check_realtime_scheduling()!
	check_scheduling_stat_substitution()!
	child := C.fork()
	if child == 0 {
		thread_cpu_ordinary() or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary thread CPU check failed')
	}
	report('HWTEST THREAD CPU PASS per-thread user and system times, sibling isolation and caller scope')
	report('HWTEST PROCESS THREADS CPU PASS ordered thread intervals, sibling usage and incomplete-report refusal')
	report('HWTEST THREAD SCHEDULING PASS sibling policy, priority and affinity with protected task inspection')
}
