// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

struct ThreadStatReader {
	target     TaskTarget
	syscall_fd int
	status_fd  int
	stat_fd    int
}

fn open_thread_stat_reader(pid int, tid int) !ThreadStatReader {
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	return open_thread_stat_reader_at(proc_fd, pid, tid)
}

fn open_thread_stat_reader_at(proc_fd int, pid int, tid int) !ThreadStatReader {
	directory := '${pid}/task/${tid}'
	defer { unsafe { directory.free() } }
	mut opened := false
	// The protected syscall descriptor pins the selected thread across reads.
	syscall_fd := open_inspection_entry(proc_fd, directory, 'syscall')!
	defer { if !opened { C.close(syscall_fd) } }
	status_fd := open_inspection_entry(proc_fd, directory, 'status')!
	defer { if !opened { C.close(status_fd) } }
	stat_fd := open_inspection_entry(proc_fd, directory, 'stat')!
	opened = true
	return ThreadStatReader{TaskTarget{pid: pid, tid: tid, threaded: true}, syscall_fd, status_fd, stat_fd}
}

fn (reader ThreadStatReader) close() {
	C.close(reader.stat_fd)
	C.close(reader.status_fd)
	C.close(reader.syscall_fd)
}

fn verify_thread_stat_task(target TaskTarget, syscall_fd int, status_fd int) !u64 {
	status := read_task_status(status_fd)!
	task_snapshot(target, status, syscall_fd)!
	if status.state == 'zombie' || status.accounting_id == 0 {
		return error('live thread identity is unavailable')
	}
	return status.accounting_id
}
