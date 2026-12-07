// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc
import time

struct CapturedProcessStat {
	identity   u64
	at_ns      u64
	accounting activityproc.ProcessAccounting
}

struct ProcessInspection {
	proc_fd   int
	directory string
	status_fd int
	auxv_fd   int
	pid       int
	identity  u64
}

// Reading auxv invokes the kernel's protected process-inspection check.
fn check_process_inspection_access(auxv int, resource string) ! {
	mut byte := u8(0)
	defer { clear_task_bytes(&byte, 1) }
	if C.diagnostics_pread(auxv, &byte, 1, 0) < 0 {
		return task_read_error('${resource} access', C.errno)
	}
}

fn open_process_inspection(pid int, resource string) !ProcessInspection {
	mut opened := false
	proc_fd := open_inspection_procfs()!
	defer { if !opened { C.close(proc_fd) } }
	directory := pid.str()
	defer { if !opened { unsafe { directory.free() } } }
	status_fd := open_inspection_entry(proc_fd, directory, 'status')!
	defer { if !opened { C.close(status_fd) } }
	identity := live_process_identity(pid, read_task_status(status_fd)!)!
	auxv_fd := open_inspection_entry(proc_fd, directory, 'auxv')!
	defer { if !opened { C.close(auxv_fd) } }
	check_process_inspection_access(auxv_fd, resource)!
	opened = true
	return ProcessInspection{proc_fd, directory, status_fd, auxv_fd, pid, identity}
}

fn (inspection ProcessInspection) close() {
	C.close(inspection.auxv_fd)
	C.close(inspection.status_fd)
	unsafe { inspection.directory.free() }
	C.close(inspection.proc_fd)
}

fn (inspection ProcessInspection) verify(resource string) ! {
	check_process_inspection_access(inspection.auxv_fd, resource)!
	after := live_process_identity(inspection.pid, read_task_status(inspection.status_fd)!)!
	if inspection.identity != after { return error('process changed during ${resource} inspection') }
}

fn capture_process_stat(pid int, resource string) !CapturedProcessStat {
	inspection := open_process_inspection(pid, resource)!
	defer { inspection.close() }
	stat_fd := open_inspection_entry(inspection.proc_fd, inspection.directory, 'stat')!
	defer { C.close(stat_fd) }
	mut stat := [1024]u8{}
	defer { clear_task_bytes(&stat[0], uint(stat.len)) }
	count := C.diagnostics_pread(stat_fd, &stat[0], stat.len, 0)
	if count < 0 { return task_read_error('${resource} counters', C.errno) }
	at_ns := time.sys_mono_now()
	inspection.verify(resource)!
	accounting := activityproc.parse_process_accounting(unsafe { tos(&stat[0], count) }, pid) or {
		return error('invalid process ${resource} counters')
	}
	return CapturedProcessStat{identity: inspection.identity, at_ns: at_ns, accounting: accounting}
}
