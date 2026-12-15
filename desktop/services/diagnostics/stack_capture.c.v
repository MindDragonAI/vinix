// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.diagnosticlog
import encoding.base64
import json2
import time

const stack_capture_syntax = 'capture-stack PID [--thread TID] SECONDS'
const stack_capture_maps_limit = 2 * 1024 * 1024

struct StackCapture {
	version       int = 1
	boot_id       string
	accounting_id string
	maps_base64   string
	observation   TaskObservation
}

fn read_capture_maps(fd int, buffer &u8) !int {
	mut used := 0
	for used <= stack_capture_maps_limit {
		count := C.diagnostics_pread(fd, unsafe { buffer + used },
			uint(stack_capture_maps_limit + 1 - used), i64(used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return task_read_error('maps', C.errno) }
		if count == 0 { break }
		used += count
	}
	if used == 0 || used > stack_capture_maps_limit || unsafe { buffer[used - 1] != `\n` } {
		return error('task maps are unavailable, incomplete or oversized')
	}
	return used
}

fn capture_stack(args []string) !string {
	target, seconds := parse_observation_operands(args, 'capture-stack',
		'usage: vinix-diagnostics ${stack_capture_syntax}')!
	proc_fd := open_inspection_procfs()!
	defer { C.close(proc_fd) }
	boot_fd := open_inspection_entry(proc_fd, 'sys/kernel/random', 'boot_id')!
	defer { C.close(boot_fd) }
	boot_id := diagnosticlog.read_boot_id(boot_fd)!
	defer { unsafe { boot_id.free() } }
	process_directory := target.pid.str()
	defer { unsafe { process_directory.free() } }
	task_directory := if target.threaded { '${target.pid}/task/${target.tid}' } else { process_directory.clone() }
	defer { unsafe { task_directory.free() } }
	status_fd := open_inspection_entry(proc_fd, task_directory, 'status')!
	defer { C.close(status_fd) }
	syscall_fd := open_inspection_entry(proc_fd, task_directory, 'syscall')!
	defer { C.close(syscall_fd) }
	stack_fd := open_inspection_entry(proc_fd, task_directory, 'user_stack')!
	defer { C.close(stack_fd) }
	maps_fd := open_inspection_entry(proc_fd, process_directory, 'maps')!
	defer { C.close(maps_fd) }

	before := unsafe { malloc(stack_capture_maps_limit + 1) }
	defer { release_task_bytes(before, stack_capture_maps_limit + 1) }
	after := unsafe { malloc(stack_capture_maps_limit + 1) }
	defer { release_task_bytes(after, stack_capture_maps_limit + 1) }
	initial := read_task_status(status_fd)!
	if initial.accounting_id == 0 || initial.state == 'zombie' {
		return error('live task identity is unavailable')
	}
	task_snapshot(target, initial, syscall_fd)!
	maps_size := read_capture_maps(maps_fd, before)!
	maps := unsafe { tos(before, maps_size) }
	started := time.sys_mono_now()
	mut observation := TaskObservation{samples: []TimedTaskSnapshot{cap: seconds + 1}}
	defer { observation.release() }
	for step in 0 .. seconds + 1 {
		if step > 0 { time.sleep(time.second) }
		status := read_task_status(status_fd)!
		if status.accounting_id != initial.accounting_id || status.state == 'zombie' {
			return error('task changed during stack capture')
		}
		task := task_snapshot(target, status, syscall_fd)!
		observation.samples << TimedTaskSnapshot{
			elapsed_ms: (time.sys_mono_now() - started) / time.millisecond
			task: task
			stack: read_task_stack(stack_fd, target)!
		}
		// Reading from offset zero refreshes the authorized maps snapshot.
		if read_capture_maps(maps_fd, after)! != maps_size || maps != unsafe { tos(after, maps_size) } {
			return error('task maps changed during stack capture')
		}
		// Check the pinned task and its permissions again after the maps read.
		task_snapshot(target, status, syscall_fd)!
	}
	maps_base64 := base64.encode_str(maps)
	defer { release_task_bytes(maps_base64.str, uint(maps_base64.len)) }
	id := initial.accounting_id.str()
	defer { unsafe { id.free() } }
	return json2.encode(StackCapture{
		boot_id: boot_id
		accounting_id: id
		maps_base64: maps_base64
		observation: observation
	})
}
