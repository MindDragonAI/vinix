// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <sys/mount.h>

struct ObservedGroupIoDevice {
	major       u64 @[required]
	minor       u64 @[required]
	read_bytes  u64 @[required]
	write_bytes u64 @[required]
	read_ops    u64 @[required]
	write_ops   u64 @[required]
}

struct ObservedGroupIo {
	version int    @[required]
	pid     int    @[required]
	cgroup  string @[required]
	devices ?[]ObservedGroupIoDevice
}

fn observe_group_io(result os.Result, pid int, cgroup string) !ObservedGroupIo {
	if result.exit_code != 0 { return error('group I/O report failed: ${result.output}') }
	view := json2.decode[ObservedGroupIo](result.output, strict: true)!
	if view.version != 1 || view.pid != pid || view.cgroup != cgroup {
		return error('group I/O report identity did not match: ${result.output}')
	}
	return view
}

fn check_idle_group_io(target int) ! {
	view := observe_group_io(run(program, ['process-group-io-json', target.str()]), target, '/batch')!
	devices := view.devices or { return error('idle group had no verified I/O report') }
	if devices.len != 0 { return error('idle group reported preexisting disk activity') }
	global := observe_group_io(run(program, ['process-group-io-json', '1']), 1, '/')!
	if global.devices != none { return error('global group reported placeholder I/O counters') }
}

fn check_completed_group_io(executable string, args []string, target int) ! {
	view := observe_group_io(run(executable, args), target, '/batch')!
	devices := view.devices or { return error('working group had no verified I/O report') }
	if devices.len != 1 { return error('expected one disk with completed I/O: ${devices}') }
	row := devices[0]
	if row.read_bytes != system_io_disk_bytes || row.write_bytes != system_io_disk_bytes
		|| row.read_ops == 0 || row.write_ops == 0 {
		return error('per-device counters did not account for the exited child: ${row}')
	}
	observed := '${row.major}:${row.minor} rbytes=${row.read_bytes} wbytes=${row.write_bytes} rios=${row.read_ops} wios=${row.write_ops}\n'
	if os.read_file(report_batch + '/io.stat')! != observed {
		return error('per-device report differed from the kernel: ${observed}')
	}
}

fn check_group_io_substitution(target int) ! {
	control := report_batch + '/io.stat'
	substitute := report_batch + '/nested/io.stat'
	if C.mount(substitute.str, control.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the same-device io.stat substitute: errno ${C.errno}')
	}
	defer { C.umount2(control.str, 0) }
	view := observe_group_io(run(program, ['process-group-io-json', target.str()]), target, '/batch')!
	if view.devices != none { return error('per-device report accepted a substituted io.stat') }
}
