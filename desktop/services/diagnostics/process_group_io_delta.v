// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activitygroupio
import time

const process_group_io_delta_syntax = 'process-group-io-delta-json PID SECONDS'

struct ProcessGroupIoDelta {
	version    int = 1
	pid        int
	cgroup     string
	elapsed_ms u64
	devices    ?[]GroupIoDeviceCounters
}

fn (report &ProcessGroupIoDelta) release() {
	free_group_io_devices(report.devices)
	release_task_bytes(report.cgroup.str, u32(report.cgroup.len))
}

fn (device GroupIoDeviceCounters) counters() activitygroupio.DiskIo {
	return activitygroupio.DiskIo{
		read_bytes:  device.read_bytes
		write_bytes: device.write_bytes
		read_ops:    device.read_ops
		write_ops:   device.write_ops
	}
}

// Rows persist for the lifetime of a Vinix cgroup. A new row starts at zero,
// while a missing old row means the interval cannot be verified.
fn group_device_counter_changes(previous []GroupIoDeviceCounters, current []GroupIoDeviceCounters) ![]GroupIoDeviceCounters {
	mut changes := []GroupIoDeviceCounters{cap: current.len}
	mut complete := false
	defer {
		if !complete { unsafe { changes.free() } }
	}
	mut previous_index := 0
	for device in current {
		mut baseline := activitygroupio.DiskIo{}
		if previous_index < previous.len {
			old := previous[previous_index]
			order := group_io_counter_device_compare(&old, &device)
			if order < 0 { return error('process group disk device disappeared during sampling') }
			if order == 0 {
				baseline = old.counters()
				previous_index++
			}
		}
		delta := group_disk_delta(baseline, device.counters())!
		changes << GroupIoDeviceCounters{
			major:       device.major
			minor:       device.minor
			read_bytes:  delta.read_bytes
			write_bytes: delta.write_bytes
			read_ops:    delta.read_ops
			write_ops:   delta.write_ops
		}
	}
	if previous_index != previous.len {
		return error('process group disk device disappeared during sampling')
	}
	complete = true
	return changes
}

fn group_io_delta(pid int, cgroup string, before GroupIoSnapshot, after GroupIoSnapshot) !ProcessGroupIoDelta {
	if after.at_ns <= before.at_ns || after.at_ns - before.at_ns < u64(time.millisecond) {
		return error('process group sampling clock did not advance')
	}
	mut devices := ?[]GroupIoDeviceCounters(none)
	if previous := before.devices {
		if current := after.devices {
			devices = group_device_counter_changes(previous, current)!
		}
	}
	return ProcessGroupIoDelta{
		pid:        pid
		cgroup:     cgroup.clone()
		elapsed_ms: (after.at_ns - before.at_ns) / u64(time.millisecond)
		devices:    devices
	}
}

fn sample_process_group_io_interval(args []string) !ProcessGroupIoDelta {
	pid, seconds := parse_process_group_interval(args, process_group_io_delta_syntax)!
	target := open_group_io_target(pid)!
	defer { target.close() }
	before := target.capture()!
	defer { free_group_io_devices(before.devices) }
	time.sleep(seconds * time.second)
	after := target.capture()!
	defer { free_group_io_devices(after.devices) }
	return group_io_delta(pid, target.binding.path, before, after)
}
