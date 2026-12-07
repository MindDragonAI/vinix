// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <pthread.h>
#include <sys/mount.h>
#include <sys/prctl.h>

struct ObservedThreadPageFaults {
	version      int @[required]
	pid          int @[required]
	tid          int @[required]
	minor_faults u64 @[required]
	major_faults u64 @[required]
	elapsed_ms   ?u64
}

struct ObservedProcessThreadsPageFaults {
	version int                           @[required]
	pid     int                           @[required]
	threads []ObservedThreadPageFaultDelta @[required]
}

struct ObservedThreadPageFaultDelta {
	tid          int @[required]
	minor_faults u64 @[required]
	major_faults u64 @[required]
	elapsed_ms   u64 @[required]
}

fn page_fault_fixture_worker(context voidptr) voidptr {
	reader := unsafe { *(&Reader(context)) }
	if observed_wait(reader) == `f` {
		touch_process_fault_pages() or { C._exit(2) }
		if observed_wait(reader) == `x` { return unsafe { nil } }
	}
	C._exit(2)
	return unsafe { nil }
}

fn kernel_thread_fault_counts(pid int, tid int) ![2]u64 {
	stat := os.read_file('/proc/${pid}/task/${tid}/stat')!
	command_end := stat.last_index(') ') or { return error('missing procfs thread command delimiter') }
	fields := stat[command_end + 2..].split(' ')
	if fields.len <= 9 { return error('missing procfs thread fault fields') }
	return [fields[7].u64(), fields[9].u64()]!
}

fn decode_thread_page_faults(result os.Result, pid int, tid int) !ObservedThreadPageFaults {
	if result.exit_code != 0 { return error('thread page-fault report failed: ${result.output}') }
	report := json2.decode[ObservedThreadPageFaults](result.output, strict: true)!
	if report.version != 1 || report.pid != pid || report.tid != tid {
		return error('thread page-fault report returned the wrong task: ${result.output}')
	}
	return report
}

fn start_thread_fault_observer(pid int, tid int, seconds int) os.Process {
	mut child := os.new_process(admin_program)
	child.set_args(['diagnostics', 'thread-page-faults-delta-json', pid.str(), tid.str(), seconds.str()])
	child.set_redirect_stdio()
	child.run()
	return child
}

fn start_group_fault_observer(pid int, seconds int) os.Process {
	mut child := os.new_process(admin_program)
	child.set_args(['diagnostics', 'process-threads-page-faults-delta-json', pid.str(), seconds.str()])
	child.set_redirect_stdio()
	child.run()
	return child
}

fn collect_group_fault_interval(mut observer os.Process, pid int, tid int, minimum_ms u64) ![2]ObservedThreadPageFaultDelta {
	observer.wait()
	if observer.code != 0 { return error('group thread fault interval failed: ${observer.stderr_slurp()}') }
	output := observer.stdout_slurp()
	report := json2.decode[ObservedProcessThreadsPageFaults](output, strict: true)!
	mut expected := [pid, tid]
	expected.sort()
	if report.version != 1 || report.pid != pid || report.threads.map(it.tid) != expected
		|| report.threads.any(it.elapsed_ms < minimum_ms) {
		return error('invalid group thread fault interval: ${output}')
	}
	if report.threads[0].tid == pid { return [report.threads[0], report.threads[1]]! }
	return [report.threads[1], report.threads[0]]!
}

fn collect_thread_fault_interval(mut observer os.Process, pid int, tid int, minimum_ms u64) !ObservedThreadPageFaults {
	observer.wait()
	result := os.Result{exit_code: observer.code, output: observer.stdout_slurp() + observer.stderr_slurp()}
	report := decode_thread_page_faults(result, pid, tid)!
	if (report.elapsed_ms or { 0 }) < minimum_ms { return error('thread fault interval was too short') }
	return report
}

fn check_worker_faults(pid int, tid int, gate int, ready int) ! {
	before := kernel_thread_fault_counts(pid, tid)!
	mut group := start_group_fault_observer(pid, 5)
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut worker := start_thread_fault_observer(pid, tid, 4)
	defer { close_observer(mut worker) }
	wait_for_diagnostics_sleep(mut worker)!
	release_wait(gate, `f`)!
	if awaiting_tid(ready)! != tid { return error('worker thread changed while faulting pages') }
	require_wait_report(program, pid, tid, 2, ['inspect', pid.str(), '--thread', tid.str()])!
	delta := collect_thread_fault_interval(mut worker, pid, tid, 3900)!
	after := kernel_thread_fault_counts(pid, tid)!
	if after[0] <= before[0] || after[1] < before[1] || delta.minor_faults != after[0] - before[0]
		|| delta.major_faults != after[1] - before[1] || delta.minor_faults < u64(fault_pages) || delta.major_faults != 0 {
		return error('thread page-fault interval did not match the worker and procfs: ${delta}')
	}
	rows := collect_group_fault_interval(mut group, pid, tid, 4900)!
	if rows[1].minor_faults != delta.minor_faults || rows[1].major_faults != delta.major_faults {
		return error('group thread fault report disagreed with the measured worker: ${rows}')
	}
	args := ['thread-page-faults-json', pid.str(), tid.str()]
	direct := run(program, args)
	alias := run(admin_program, ['diagnostics', ...args])
	total := decode_thread_page_faults(direct, pid, tid)!
	if direct != alias || total.elapsed_ms != none || total.minor_faults != after[0] || total.major_faults != after[1] {
		return error('direct and administrative thread page-fault totals did not match procfs')
	}
}

fn check_idle_thread_faults(pid int, tid int) ! {
	before := kernel_thread_fault_counts(pid, pid)!
	mut group := start_group_fault_observer(pid, 4)
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut observer := start_thread_fault_observer(pid, tid, 3)
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	touch_process_fault_pages()!
	idle := collect_thread_fault_interval(mut observer, pid, tid, 2900)!
	after := kernel_thread_fault_counts(pid, pid)!
	if after[0] < before[0] + u64(fault_pages) || idle.minor_faults != 0 || idle.major_faults != 0 {
		return error('thread fault interval did not isolate the idle worker from the active leader: ${idle}')
	}
	rows := collect_group_fault_interval(mut group, pid, tid, 3900)!
	if rows[0].minor_faults < u64(fault_pages) || rows[1].minor_faults != 0 || rows[1].major_faults != 0 {
		return error('group fault report assigned the leader workload to the wrong thread: ${rows}')
	}
}

fn check_revoked_thread_faults(pid int, tid int) ! {
	mut group := start_group_fault_observer(pid, 4)
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut observer := start_thread_fault_observer(pid, tid, 3)
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke thread fault inspection') }
	observer.wait()
	group.wait()
	if C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) != 0 { return error('could not restore thread fault inspection') }
	if observer.code != 1 || observer.stdout_slurp() != '' || !observer.stderr_slurp().contains('permission denied') {
		return error('thread page-fault interval returned output after inspection was revoked')
	}
	if group.code != 1 || group.stdout_slurp() != '' || !group.stderr_slurp().contains('permission denied') {
		return error('group thread fault interval returned output after inspection was revoked')
	}
}

fn check_ordinary_thread_page_faults() ! {
	if !ordinary_group_credentials() { return error('cannot switch to the ordinary thread fault account') }
	check_denied(admin_program, ['diagnostics', 'thread-page-faults-json', '1', '1'])!
	check_denied(admin_program, ['diagnostics', 'thread-page-faults-delta-json', '1', '1', '1'])!
	check_denied(admin_program, ['diagnostics', 'process-threads-page-faults-delta-json', '1', '1'])!
	mut gate := [2]i32{}
	mut ready := [2]i32{}
	if C.pipe(&gate[0]) != 0 { return error('could not create the thread fault gate') }
	defer { for fd in gate { C.close(fd) } }
	if C.pipe(&ready[0]) != 0 { return error('could not create the thread fault readiness pipe') }
	defer { for fd in ready { C.close(fd) } }
	mut worker := C.pthread_t{}
	reader := Reader{gate[0], ready[1]}
	if C.pthread_create(&worker, unsafe { nil }, page_fault_fixture_worker, unsafe { &reader }) != 0 {
		return error('could not start the thread fault worker')
	}
	pid := int(C.getpid())
	tid := awaiting_tid(ready[0])!
	if pid == tid { return error('the fault worker has no separate thread ID') }
	check_no_process_counter_report(['thread-page-faults-json', pid.str(), '1'])!
	check_worker_faults(pid, tid, gate[1], ready[0])!
	check_idle_thread_faults(pid, tid)!
	check_revoked_thread_faults(pid, tid)!
	mut group := start_group_fault_observer(pid, 4)
	defer { close_observer(mut group) }
	wait_for_diagnostics_sleep(mut group)!
	mut observer := start_thread_fault_observer(pid, tid, 3)
	defer { close_observer(mut observer) }
	wait_for_diagnostics_sleep(mut observer)!
	release_wait(gate[1], `x`)!
	if C.pthread_join(worker, unsafe { nil }) != 0 { return error('could not join the fault worker') }
	observer.wait()
	if observer.code != 1 || observer.stdout_slurp() != '' || observer.stderr_slurp() == '' {
		return error('thread page-fault interval returned output after worker exit')
	}
	group.wait()
	if group.code != 1 || group.stdout_slurp() != '' || group.stderr_slurp() == '' {
		return error('group thread fault interval returned output after worker exit')
	}
	check_no_process_counter_report(['thread-page-faults-json', pid.str(), tid.str()])!
}

fn check_substituted_thread_fault_stat() ! {
	pid := int(C.getpid())
	args := ['thread-page-faults-json', pid.str(), pid.str()]
	decode_thread_page_faults(run(program, args), pid, pid)!
	source := '/proc/${pid}/stat'
	destination := '/proc/${pid}/task/${pid}/stat'
	if C.mount(source.str, destination.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the thread fault fixture: errno ${C.errno}')
	}
	defer { C.umount2(destination.str, 0) }
	check_no_process_counter_report(args)!
	check_no_process_counter_report(['process-threads-page-faults-delta-json', pid.str(), '1'])!
}

fn test_thread_page_faults_guest() ! {
	for executable in [program, admin_program] {
		args := if executable == program { ['help'] } else { ['help', 'diagnostics'] }
		help := run(executable, args)
		if !help.output.contains('thread-page-faults-json PID TID')
			|| !help.output.contains('thread-page-faults-delta-json PID TID SECONDS')
			|| !help.output.contains('process-threads-page-faults-delta-json PID SECONDS') {
			return error('thread page-fault reports missing from command help')
		}
	}
	check_no_process_counter_report(['thread-page-faults-delta-json', '1', '1', '11'])!
	check_no_process_counter_report(['process-threads-page-faults-delta-json', '1', '11'])!
	check_substituted_thread_fault_stat()!
	child := C.fork()
	if child == 0 {
		check_ordinary_thread_page_faults() or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary thread page-fault checks failed')
	}
	report('HWTEST THREAD PAGE FAULTS PASS worker faults, sibling isolation and protected task inspection')
	report('HWTEST PROCESS THREADS PAGE FAULTS PASS sorted fault intervals and complete protected thread membership')
}
