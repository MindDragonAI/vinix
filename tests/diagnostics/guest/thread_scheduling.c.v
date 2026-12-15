// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <sched.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/syscall.h>

fn C.setpriority(int, u32, int) int

struct ObservedThreadScheduling {
	version           int    @[required]
	pid               int    @[required]
	tid               int    @[required]
	policy            string @[required]
	nice              int    @[required]
	realtime_priority int    @[required]
	cpu_affinity      string @[required]
}

fn check_thread_scheduling(result os.Result, expected ObservedThreadScheduling) ! {
	if result.exit_code != 0 { return error('scheduling command failed: ${result.output}') }
	actual := json2.decode[ObservedThreadScheduling](result.output, strict: true)!
	if actual != expected { return error('unexpected thread scheduling state: ${result.output}') }
}

fn check_sibling_scheduling(pid int, tid int) ! {
	mut available := u64(0)
	if unsafe { C.syscall(i64(C.SYS_sched_getaffinity), i32(pid), usize(sizeof(available)), &available) } != sizeof(available)
		|| available & 1 == 0 {
		return error('scheduling fixture needs CPU 0')
	}
	leader_cpu := u64(1)
	worker_cpu := if available & 2 != 0 { u64(2) } else { leader_cpu }
	priority := i32(0)
	if C.setpriority(C.PRIO_PROCESS, u32(tid), 5) != 0
		|| unsafe { C.syscall(i64(C.SYS_sched_setscheduler), i32(tid), i32(C.SCHED_BATCH), &priority) } != 0
		|| unsafe { C.syscall(i64(C.SYS_sched_setaffinity), i32(pid), usize(sizeof(leader_cpu)), &leader_cpu) } != 0
		|| unsafe { C.syscall(i64(C.SYS_sched_setaffinity), i32(tid), usize(sizeof(worker_cpu)), &worker_cpu) } != 0 {
		return error('could not configure distinct sibling scheduling state')
	}
	leader := ObservedThreadScheduling{
		version:           1
		pid:               pid
		tid:               pid
		policy:            'SCHED_OTHER'
		nice:              0
		realtime_priority: 0
		cpu_affinity:      '0'
	}
	worker := ObservedThreadScheduling{
		version:           1
		pid:               pid
		tid:               tid
		policy:            'SCHED_BATCH'
		nice:              5
		realtime_priority: 0
		cpu_affinity:      if worker_cpu == leader_cpu { '0' } else { '1' }
	}
	args := ['thread-scheduling-json', pid.str(), tid.str()]
	check_thread_scheduling(run(program, args), worker)!
	check_thread_scheduling(run(admin_program, ['diagnostics', ...args]), worker)!
	check_thread_scheduling(run(program, ['thread-scheduling-json', pid.str(), pid.str()]), leader)!
	check_no_process_counter_report(['thread-scheduling-json', pid.str(), '1'])!
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke scheduling inspection') }
	defer { C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) }
	check_denied(program, args)!
	check_denied(admin_program, ['diagnostics', ...args])!
}

fn check_realtime_scheduling() ! {
	pid := int(C.getpid())
	priority := i32(17)
	if unsafe { C.syscall(i64(C.SYS_sched_setscheduler), i32(0), i32(C.SCHED_RR), &priority) } != 0 {
		return error('could not set the root fixture to round-robin scheduling')
	}
	result := run(program, ['thread-scheduling-json', pid.str(), pid.str()])
	default_priority := i32(0)
	if unsafe { C.syscall(i64(C.SYS_sched_setscheduler), i32(0), i32(C.SCHED_OTHER), &default_priority) } != 0 {
		return error('could not restore the root fixture scheduling policy')
	}
	if result.exit_code != 0 { return error('real-time scheduling command failed: ${result.output}') }
	scheduling := json2.decode[ObservedThreadScheduling](result.output, strict: true)!
	if scheduling.version != 1 || scheduling.pid != pid || scheduling.tid != pid
		|| scheduling.policy != 'SCHED_RR' || scheduling.nice != 0 || scheduling.realtime_priority != priority {
		return error('real-time priority or policy did not match the root fixture: ${result.output}')
	}
}

fn check_scheduling_stat_substitution() ! {
	pid := int(C.getpid())
	source := '/proc/${pid}/stat'
	destination := '/proc/${pid}/task/${pid}/stat'
	if C.mount(source.str, destination.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the scheduling stat fixture: errno ${C.errno}')
	}
	defer { C.umount2(destination.str, 0) }
	check_no_process_counter_report(['thread-scheduling-json', pid.str(), pid.str()])!
}
