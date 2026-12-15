// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc
import time

struct ThreadInspection {
	target     TaskTarget
	directory  string
	syscall_fd int
	status_fd  int
}

struct ThreadStatReader {
	ThreadInspection
	stat_fd int
}

fn open_thread_stat_reader(pid int, tid int) !ThreadStatReader {
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	return open_thread_stat_reader_at(proc_fd, pid, tid)
}

fn open_thread_stat_reader_at(proc_fd int, pid int, tid int) !ThreadStatReader {
	inspection := open_thread_inspection(proc_fd, pid, tid)!
	stat_fd := open_inspection_entry(proc_fd, inspection.directory, 'stat') or {
		inspection.close()
		return err
	}
	return ThreadStatReader{ThreadInspection: inspection, stat_fd: stat_fd}
}

fn open_thread_inspection(proc_fd int, pid int, tid int) !ThreadInspection {
	directory := '${pid}/task/${tid}'
	mut opened := false
	defer { if !opened { unsafe { directory.free() } } }
	// The protected syscall descriptor pins the selected thread across reads.
	syscall_fd := open_inspection_entry(proc_fd, directory, 'syscall')!
	defer { if !opened { C.close(syscall_fd) } }
	status_fd := open_inspection_entry(proc_fd, directory, 'status')!
	opened = true
	return ThreadInspection{
		target: TaskTarget{pid: pid, tid: tid, threaded: true}
		directory: directory
		syscall_fd: syscall_fd
		status_fd: status_fd
	}
}

fn (reader ThreadStatReader) close() {
	C.close(reader.stat_fd)
	reader.ThreadInspection.close()
}

fn (reader ThreadInspection) close() {
	C.close(reader.status_fd)
	C.close(reader.syscall_fd)
	unsafe { reader.directory.free() }
}

fn verify_thread_stat_task(target TaskTarget, syscall_fd int, status_fd int) !u64 {
	status := read_task_status(status_fd)!
	task_snapshot(target, status, syscall_fd)!
	if status.state == 'zombie' || status.accounting_id == 0 {
		return error('live thread identity is unavailable')
	}
	return status.accounting_id
}

fn capture_thread_stat(target TaskTarget, syscall_fd int, status_fd int, stat_fd int, resource string) !CapturedTaskStat {
	identity := verify_thread_stat_task(target, syscall_fd, status_fd)!
	mut stat := [1024]u8{}
	defer { clear_task_bytes(&stat[0], uint(stat.len)) }
	count := C.diagnostics_pread(stat_fd, &stat[0], stat.len, 0)
	if count < 0 { return task_read_error('thread ${resource} counters', C.errno) }
	at_ns := time.sys_mono_now()
	if verify_thread_stat_task(target, syscall_fd, status_fd)! != identity {
		return error('thread changed during ${resource} inspection')
	}
	if count == 0 || count >= stat.len || stat[count - 1] != `\n` {
		return error('thread ${resource} counters are incomplete')
	}
	accounting := activityproc.parse_process_accounting(unsafe { tos(&stat[0], count) }, target.tid) or {
		return error('invalid thread ${resource} counters')
	}
	return CapturedTaskStat{identity: identity, at_ns: at_ns, accounting: accounting}
}
