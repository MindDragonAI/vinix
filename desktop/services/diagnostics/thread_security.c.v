// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc

const thread_security_syntax = 'thread-security-json PID TID'

struct ThreadSecurityReport {
	version              int = 1
	pid                  int
	tid                  int
	no_new_privileges    ?bool
	seccomp_mode         ?string
	seccomp_filter_count ?u64
}

fn thread_security_report(target TaskTarget, identity u64, text string) !ThreadSecurityReport {
	status := parse_task_status(text)!
	if status.pid != target.pid || status.tid != target.tid || status.state == 'zombie'
		|| status.accounting_id != identity || identity == 0 {
		return error('thread changed during security inspection')
	}
	security := activityproc.process_status(text).security
	if security.no_new_privileges == none && security.seccomp_mode == none && security.filter_count == none {
		return error('thread security state is unavailable')
	}
	return ThreadSecurityReport{
		pid:                  target.pid
		tid:                  target.tid
		no_new_privileges:    security.no_new_privileges
		seccomp_mode:         if mode := security.seccomp_mode { ?string(mode.str()) } else { none }
		seccomp_filter_count: security.filter_count
	}
}

fn read_thread_security(args []string) !ThreadSecurityReport {
	if args.len != 2 { return error('usage: vinix-diagnostics ${thread_security_syntax}') }
	pid := positive_id(args[0])!
	tid := positive_id(args[1])!
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	reader := open_thread_inspection(proc_fd, pid, tid)!
	defer { reader.close() }
	identity := verify_thread_stat_task(reader.target, reader.syscall_fd, reader.status_fd)!
	mut data := [2048]u8{}
	defer { clear_task_bytes(&data[0], uint(data.len)) }
	text := read_task_status_text(reader.status_fd, &data[0], data.len)!
	if verify_thread_stat_task(reader.target, reader.syscall_fd, reader.status_fd)! != identity {
		return error('thread changed during security inspection')
	}
	return thread_security_report(reader.target, identity, text)
}
