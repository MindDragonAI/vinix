// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2

fn test_group_io_delta_preserves_new_devices_and_measured_zeroes() ! {
	previous := [GroupIoDeviceCounters{major: 8, minor: 4, read_bytes: max_u64 - 1, read_ops: 10},
		GroupIoDeviceCounters{major: 9, minor: 5, write_bytes: 80, write_ops: 3}]
	current := [GroupIoDeviceCounters{major: 8, minor: 1, read_bytes: 12, read_ops: 1},
		GroupIoDeviceCounters{...previous[0], read_bytes: max_u64},
		GroupIoDeviceCounters{major: 8, minor: 6, write_bytes: 14, write_ops: 1}, previous[1]]
	before := GroupIoSnapshot{4_100_000, previous}
	after := GroupIoSnapshot{1_009_299_999, current}
	report := group_io_delta(42, '/batch', before, after)!
	defer { report.release() }
	assert report.version == 1 && report.pid == 42 && report.cgroup == '/batch' && report.elapsed_ms == 1005
	assert report.devices? == [current[0], GroupIoDeviceCounters{major: 8, minor: 4, read_bytes: 1},
		current[2], GroupIoDeviceCounters{major: 9, minor: 5}]
}

fn test_group_io_delta_distinguishes_empty_and_unverified_endpoints() ! {
	before := GroupIoSnapshot{0, []GroupIoDeviceCounters{}}
	after := GroupIoSnapshot{1_000_000_000, []GroupIoDeviceCounters{}}
	empty := group_io_delta(42, '/batch', before, after)!
	defer { empty.release() }
	assert json2.encode(empty) == '{"version":1,"pid":42,"cgroup":"/batch","elapsed_ms":1000,"devices":[]}'
	for endpoint in [false, true]! {
		initial := if endpoint { before } else { GroupIoSnapshot{...before, devices: none} }
		final := if endpoint { GroupIoSnapshot{...after, devices: none} } else { after }
		unverified := group_io_delta(42, '/batch', initial, final)!
		defer { unverified.release() }
		assert json2.encode(unverified) == '{"version":1,"pid":42,"cgroup":"/batch","elapsed_ms":1000}'
	}
}

fn test_group_io_delta_rejects_a_disappeared_device_counter_rollback_and_bad_clock() ! {
	first := GroupIoDeviceCounters{major: 8, minor: 1, read_bytes: 48, read_ops: 2}
	second := GroupIoDeviceCounters{major: 8, minor: 2, write_bytes: 64, write_ops: 4}
	before := GroupIoSnapshot{2_000_000, [first, second]}
	after := GroupIoSnapshot{1_002_000_000, [first, second]}
	for invalid in [GroupIoSnapshot{...after, devices: [second]},
		GroupIoSnapshot{...after, devices: [first]},
		GroupIoSnapshot{...after, devices: [first, GroupIoDeviceCounters{...second, write_ops: 3}]},
		GroupIoSnapshot{...after, at_ns: before.at_ns + 1},
		GroupIoSnapshot{...after, at_ns: before.at_ns - 1}]! {
		if report := group_io_delta(42, '/batch', before, invalid) {
			report.release()
			assert false, 'accepted invalid device sampling interval'
		}
	}
}
