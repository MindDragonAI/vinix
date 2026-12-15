// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc

const process_limits_syntax = 'process-limits-json PID'

struct ProcessLimitsReport {
	version             int = 1
	pid                 int
	open_files          ?ProcessLimitPair
	locked_memory_bytes ?ProcessLimitPair
	address_space_bytes ?ProcessLimitPair
}

struct ProcessLimitPair {
	soft ProcessLimit
	hard ProcessLimit
}

struct ProcessLimit {
	value     ?u64
	unlimited bool
}

fn process_limit_value(limit activityproc.ResourceLimit) ProcessLimit {
	if limit.unlimited { return ProcessLimit{unlimited: true} }
	return ProcessLimit{value: limit.value}
}

fn process_limit_pair(limits ?activityproc.ResourceLimits) ?ProcessLimitPair {
	pair := limits?
	return ProcessLimitPair{soft: process_limit_value(pair.soft), hard: process_limit_value(pair.hard)}
}

fn process_limits_report(pid int, data string) !ProcessLimitsReport {
	limits := activityproc.process_limits(data)
	if limits.open_files == none && limits.locked_memory == none && limits.address_space == none {
		return error('process resource limits are unavailable')
	}
	return ProcessLimitsReport{
		pid:                 pid
		open_files:          process_limit_pair(limits.open_files)
		locked_memory_bytes: process_limit_pair(limits.locked_memory)
		address_space_bytes: process_limit_pair(limits.address_space)
	}
}

fn read_process_limits(args []string) !ProcessLimitsReport {
	if args.len != 1 { return error('usage: vinix-diagnostics ${process_limits_syntax}') }
	pid := positive_id(args[0])!
	inspection := open_process_inspection(pid, 'resource limits')!
	defer { inspection.close() }
	fd := open_inspection_entry(inspection.proc_fd, inspection.directory, 'limits')!
	defer { C.close(fd) }
	mut data := [4096]u8{}
	defer { clear_task_bytes(&data[0], uint(data.len)) }
	count := C.diagnostics_pread(fd, &data[0], data.len, 0)
	if count < 0 { return task_read_error('resource limits', C.errno) }
	if count == 0 || count >= data.len { return error('process resource limits are incomplete') }
	inspection.verify('resource limits')!
	return process_limits_report(pid, unsafe { tos(&data[0], count) })
}
