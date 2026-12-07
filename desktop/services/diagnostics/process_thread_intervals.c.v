// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import time

struct ThreadInterval[T] {
	tid    int
	before T
mut:
	after T
}

struct ThreadIntervalMember {
	tid        int
	directory  string
	syscall_fd int
}

fn (member &ThreadIntervalMember) capture(scope &ProcessThreadScope, resource string) !CapturedTaskStat {
	status_fd := open_inspection_entry(scope.proc_fd, member.directory, 'status')!
	defer { C.close(status_fd) }
	stat_fd := open_inspection_entry(scope.proc_fd, member.directory, 'stat')!
	defer { C.close(stat_fd) }
	sample := capture_thread_stat(TaskTarget{pid: scope.pid, tid: member.tid, threaded: true},
		member.syscall_fd, status_fd, stat_fd, resource)!
	if sample.identity != scope.identity { return error('process changed during thread ${resource} inspection') }
	return sample
}

fn capture_thread_intervals[T](pid int, seconds int, resource string, project fn (CapturedTaskStat, int, int) !T) ![]ThreadInterval[T] {
	scope := open_thread_scope(pid)!
	defer { scope.close() }
	tids := scope.thread_ids()!
	defer { unsafe { tids.free() } }
	mut members := []ThreadIntervalMember{cap: tids.len}
	defer {
		for member in members {
			C.close(member.syscall_fd)
			unsafe { member.directory.free() }
		}
		unsafe { members.free() }
	}
	for tid in tids {
		directory := scope.member_directory(tid)
		// Keep the protected identity descriptor for every member throughout the interval.
		fd := open_inspection_entry(scope.proc_fd, directory, 'syscall') or {
			unsafe { directory.free() }
			return err
		}
		members << ThreadIntervalMember{tid: tid, directory: directory, syscall_fd: fd}
	}
	mut intervals := []ThreadInterval[T]{cap: members.len}
	mut complete := false
	defer { if !complete { unsafe { intervals.free() } } }
	for member in members {
		before := project(member.capture(&scope, resource)!, pid, member.tid)!
		intervals << ThreadInterval[T]{tid: member.tid, before: before}
	}
	scope.verify_threads(tids)!
	time.sleep(seconds * time.second)
	for index, member in members {
		intervals[index].after = project(member.capture(&scope, resource)!, pid, member.tid)!
	}
	scope.verify_threads(tids)!
	complete = true
	return intervals
}
