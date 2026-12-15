// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activitygroupio
import io.util
import json2
import os

fn encoded_group_io(directory int, device u64, root_path bool) string {
	report := ProcessGroupIo{
		pid:     42
		cgroup:  '/batch'.clone()
		devices: read_group_io_counters(directory, device, root_path)
	}
	defer { report.release() }
	return json2.encode(report)
}

fn test_group_io_preserves_device_counters_and_verified_empty() ! {
	root := util.temp_dir(path: os.real_path(os.temp_dir()), pattern: 'vinix-group-io-*')!
	defer { os.rmdir_all(root) or {} }
	directory := activitygroupio.open_directory(root)
	assert directory >= 0
	defer { C.close(directory) }
	device := u64(os.stat(root)!.dev)
	path := root + '/io.stat'
	unavailable := '{"version":1,"pid":42,"cgroup":"/batch"}'
	assert encoded_group_io(directory, device, false) == unavailable
	os.write_file(path, '')!
	empty := '{"version":1,"pid":42,"cgroup":"/batch","devices":[]}'
	assert encoded_group_io(directory, device, false) == empty
	assert encoded_group_io(directory, device, true) == unavailable
	os.write_file(root + '/io.max', '')!
	assert encoded_group_io(directory, device, true) == empty
	os.write_file(path, '8:17 rbytes=1 wbytes=0 rios=3 wios=0\n8:2 rbytes=18446744073709551615 wbytes=0 rios=1 wios=0\n')!
	assert encoded_group_io(directory, device, false) == '{"version":1,"pid":42,"cgroup":"/batch","devices":[{"major":8,"minor":2,"read_bytes":18446744073709551615,"write_bytes":0,"read_ops":1,"write_ops":0},{"major":8,"minor":17,"read_bytes":1,"write_bytes":0,"read_ops":3,"write_ops":0}]}'
	os.write_file(path, '8:2 rbytes=10 wbytes=20 rios=1 wios=2\n8:2 rbytes=1 wbytes=5 rios=1 wios=1\n')!
	assert encoded_group_io(directory, device, false) == unavailable
}
