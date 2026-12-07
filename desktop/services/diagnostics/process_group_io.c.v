// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activitygroupio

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

fn (report &ProcessGroupIo) release() {
	if devices := report.devices { unsafe { devices.free() } }
	release_task_bytes(report.cgroup.str, u32(report.cgroup.len))
}

fn read_process_group_io(args []string) !ProcessGroupIo {
	if args.len != 1 { return error('usage: vinix-diagnostics ${process_group_io_syntax}') }
	pid := positive_id(args[0])!
	process := capture_process_io(pid)!
	binding := read_group_binding(pid, process.identity)!
	defer { release_task_bytes(binding.path.str, u32(binding.path.len)) }
	bound := find_bound_group_directory(binding)!
	defer { C.close(bound.fd) }
	report := ProcessGroupIo{
		pid:     pid
		cgroup:  binding.path.clone()
		devices: read_group_io_counters(bound.fd, binding.device, binding.path == '/')
	}
	verify_group_target(pid, process.identity, binding, 'during group I/O inspection') or {
		report.release()
		return err
	}
	return report
}
