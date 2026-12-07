// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityhistory
import desktop.activityproc
import os

$if linux {
	#include <sys/syscall.h>
	#include <unistd.h>
}

@[c: 'syscall']
fn C.thread_scheduling_syscall(i64, ...) i64

@[c: 'readlinkat']
fn C.diagnostics_readlinkat(int, &char, &char, usize) isize

const thread_scheduling_syntax = 'thread-scheduling-json PID TID'

struct ThreadSchedulingReport {
	version           int = 1
	pid               int
	tid               int
	policy            string
	nice              int
	realtime_priority int
	cpu_affinity      ?string
}

fn procfs_local_pid_status(status string, pid int) bool {
	mut found := false
	mut start := 0
	for end, byte in status {
		if byte != `\n` { continue }
		line := unsafe { tos(status.str + start, end - start) }
		start = end + 1
		if !line.starts_with('NSpid:') { continue }
		shown, next := activityhistory.number(line, 'NSpid:'.len) or { return false }
		if found || shown != u64(pid) || next != line.len { return false }
		found = true
	}
	return found && start == status.len
}

fn procfs_uses_caller_pids(proc_fd int) bool {
	pid := os.getpid()
	directory := pid.str()
	defer { unsafe { directory.free() } }
	mut link := [32]u8{}
	length := C.diagnostics_readlinkat(proc_fd, c'self', &char(&link[0]), link.len)
	if length != directory.len || unsafe { tos(&link[0], int(length)) } != directory { return false }
	fd := open_inspection_entry(proc_fd, directory, 'status') or { return false }
	defer { C.close(fd) }
	mut status := [2048]u8{}
	defer { clear_task_bytes(&status[0], uint(status.len)) }
	count := C.diagnostics_pread(fd, &status[0], status.len, 0)
	return count > 0 && count < status.len && procfs_local_pid_status(unsafe { tos(&status[0], count) }, pid)
}

fn thread_affinity_mask(proc_fd int, tid int) ?u64 {
	$if linux {
		// The syscall uses the caller's PID namespace independently of procfs.
		if !procfs_uses_caller_pids(proc_fd) { return none }
		// Vinix uses one 64-bit affinity mask, indexed by CPU number.
		mut mask := u64(0)
		length := unsafe { C.thread_scheduling_syscall(i64(C.SYS_sched_getaffinity), i32(tid), u64(sizeof(mask)), &mask) }
		if length == sizeof(mask) && mask != 0 { return mask }
	}
	return none
}

fn read_thread_scheduling(args []string) !ThreadSchedulingReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${thread_scheduling_syntax}') }
	pid := positive_id(args[0])!
	tid := positive_id(args[1])!
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	reader := open_thread_stat_reader_at(proc_fd, pid, tid)!
	defer { reader.close() }
	identity := verify_thread_stat_task(reader.target, reader.syscall_fd, reader.status_fd)!
	mut stat := [1024]u8{}
	defer { clear_task_bytes(&stat[0], uint(stat.len)) }
	count := C.diagnostics_pread(reader.stat_fd, &stat[0], stat.len, 0)
	if count < 0 { return task_read_error('thread scheduling state', C.errno) }
	if count == 0 || count >= stat.len { return error('thread scheduling state is incomplete') }
	mask := thread_affinity_mask(proc_fd, tid)
	if verify_thread_stat_task(reader.target, reader.syscall_fd, reader.status_fd)! != identity {
		return error('thread changed during scheduling inspection')
	}
	state := activityproc.parse_leader_scheduling(unsafe { tos(&stat[0], count) }, tid) or {
		return error('thread scheduling state is unavailable')
	}
	return ThreadSchedulingReport{
		pid:               pid
		tid:               tid
		policy:            state.policy.linux_name()
		nice:              state.nice
		realtime_priority: state.realtime_priority
		cpu_affinity:      if allowed := mask { ?string(activityproc.cpu_affinity_text(allowed)) } else { none }
	}
}
