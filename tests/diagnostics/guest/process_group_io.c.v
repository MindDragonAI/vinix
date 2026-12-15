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

struct ObservedGroupIoDelta {
	version    int    @[required]
	pid        int    @[required]
	cgroup     string @[required]
	elapsed_ms u64    @[required]
	devices    ?[]ObservedGroupIoDevice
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
	mut sampler := start_observer(['process-group-io-delta-json', target.str(), '2'])
	defer { close_observer(mut sampler) }
	wait_for_diagnostics_sleep(mut sampler)!
	if C.mount(substitute.str, control.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the same-device io.stat substitute: errno ${C.errno}')
	}
	defer { C.umount2(control.str, 0) }
	view := observe_group_io(run(program, ['process-group-io-json', target.str()]), target, '/batch')!
	if view.devices != none { return error('per-device report accepted a substituted io.stat') }
	sampler.wait()
	interval := observe_group_io_delta(os.Result{exit_code: sampler.code,
		output: sampler.stdout_slurp() + sampler.stderr_slurp()}, target, 1900)!
	if interval.devices != none { return error('per-device interval accepted a substituted endpoint') }
}

fn observe_group_io_delta(result os.Result, pid int, minimum_ms u64) !ObservedGroupIoDelta {
	if result.exit_code != 0 { return error('group I/O interval failed: ${result.output}') }
	view := json2.decode[ObservedGroupIoDelta](result.output, strict: true)!
	if view.version != 1 || view.pid != pid || view.cgroup != '/batch' || view.elapsed_ms < minimum_ms {
		return error('group I/O interval identity or duration did not match: ${result.output}')
	}
	return view
}

fn check_group_io_interval_result(result os.Result, target int) ! {
	interval := observe_group_io_delta(result, target, 4900)!
	latest := observe_group_io(run(program, ['process-group-io-json', target.str()]), target, '/batch')!
	devices := interval.devices or { return error('busy group interval had no verified I/O counters') }
	if devices.len != 1 || interval.devices != latest.devices {
		return error('per-device interval missed the new device or counted the wrong activity: ${devices}')
	}
}

fn check_ordinary_group_io_interval(target int) ! {
	interval := observe_group_io_delta(run(admin_program, ['diagnostics', 'process-group-io-delta-json',
		target.str(), '1']), target, 900)!
	devices := interval.devices or { return error('ordinary group interval had no verified I/O counters') }
	if devices.len != 1 || devices[0].read_bytes != 0 || devices[0].write_bytes != 0
		|| devices[0].read_ops != 0 || devices[0].write_ops != 0 {
		return error('ordinary idle group interval did not report zeroes: ${devices}')
	}
	check_denied(admin_program, ['diagnostics', 'process-group-io-delta-json', '1', '1'])!
}
