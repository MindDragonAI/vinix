// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activitygroupio
import time

const process_group_io_syntax = 'process-group-io-json PID'

struct ProcessGroupIo {
	version int = 1
	pid     int
	cgroup  string
	devices ?[]GroupIoDeviceCounters
}

struct GroupIoDeviceCounters {
	major       u64
	minor       u64
	read_bytes  u64
	write_bytes u64
	read_ops    u64
	write_ops   u64
}

struct GroupIoTarget {
	pid       int
	identity  u64
	binding   ProcessGroupBinding
	directory int
}

struct GroupIoSnapshot {
	at_ns   u64
	devices ?[]GroupIoDeviceCounters
}

fn group_io_counter_device_compare(a &GroupIoDeviceCounters, b &GroupIoDeviceCounters) int {
	if a.major != b.major { return int(a.major) - int(b.major) }
	return int(a.minor) - int(b.minor)
}

fn read_group_io_counters(directory int, device u64, root_path bool) ?[]GroupIoDeviceCounters {
	mut buffer := [activitygroupio.disk_stat_read_limit]u8{}
	table := activitygroupio.disk_stat_table(directory, device, root_path, &buffer[0], buffer.len)?
	mut devices := []GroupIoDeviceCounters{cap: table.count}
	for index in 0 .. table.count {
		row := table.rows[index]
		devices << GroupIoDeviceCounters{
			major:       row.major()
			minor:       row.minor()
			read_bytes:  row.io.read_bytes
			write_bytes: row.io.write_bytes
			read_ops:    row.io.read_ops
			write_ops:   row.io.write_ops
		}
	}
	devices.sort_with_compare(group_io_counter_device_compare)
	return devices
}

fn free_group_io_devices(devices ?[]GroupIoDeviceCounters) {
	if rows := devices { unsafe { rows.free() } }
}

fn (report &ProcessGroupIo) release() {
	free_group_io_devices(report.devices)
	release_task_bytes(report.cgroup.str, u32(report.cgroup.len))
}

fn open_group_io_target(pid int) !GroupIoTarget {
	process := capture_process_io(pid)!
	binding := read_group_binding(pid, process.identity)!
	bound := find_bound_group_directory(binding) or {
		release_task_bytes(binding.path.str, u32(binding.path.len))
		return err
	}
	return GroupIoTarget{pid, process.identity, binding, bound.fd}
}

fn (target &GroupIoTarget) close() {
	C.close(target.directory)
	release_task_bytes(target.binding.path.str, u32(target.binding.path.len))
}

fn (target &GroupIoTarget) capture() !GroupIoSnapshot {
	devices := read_group_io_counters(target.directory, target.binding.device, target.binding.path == '/')
	at_ns := time.sys_mono_now()
	verify_group_target(target.pid, target.identity, target.binding, 'during group I/O inspection') or {
		free_group_io_devices(devices)
		return err
	}
	return GroupIoSnapshot{at_ns, devices}
}

fn read_process_group_io(args []string) !ProcessGroupIo {
	if args.len != 1 { return error('usage: vinix-diagnostics ${process_group_io_syntax}') }
	target := open_group_io_target(positive_id(args[0])!)!
	defer { target.close() }
	snapshot := target.capture()!
	return ProcessGroupIo{
		pid:     target.pid
		cgroup:  target.binding.path.clone()
		devices: snapshot.devices
	}
}
