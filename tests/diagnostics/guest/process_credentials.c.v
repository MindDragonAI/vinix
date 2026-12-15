// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os

#include <linux/capability.h>
#include <sys/fsuid.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>

fn C.setfsuid(u32) int
fn C.setfsgid(u32) int
fn C.umask(u32) u32

struct C.__user_cap_header_struct {
	version u32
	pid     i32
}

struct C.__user_cap_data_struct {
	effective   u32
	permitted   u32
	inheritable u32
}

struct ObservedCredentials {
	version        int                  @[required]
	pid            int                  @[required]
	filesystem_uid u64                  @[required]
	filesystem_gid u64                  @[required]
	umask          string               @[required]
	capabilities   ObservedCapabilities @[required]
}

struct ObservedCapabilities {
	inheritable string @[required]
	permitted   string @[required]
	effective   string @[required]
	bounding    string @[required]
	ambient     string @[required]
}

fn live_capability_masks() !ObservedCapabilities {
	header := C.__user_cap_header_struct{version: u32(C._LINUX_CAPABILITY_VERSION_3)}
	mut data := [2]C.__user_cap_data_struct{}
	if unsafe { C.syscall(i64(C.SYS_capget), &header, &data[0]) } != 0 {
		return error('could not read the fixture capabilities with capget')
	}
	mut bounding := u64(0)
	mut ambient := u64(0)
	for bit in 0 .. 64 {
		present := C.prctl(C.PR_CAPBSET_READ, usize(bit), usize(0), usize(0), usize(0))
		if present < 0 {
			if bit == 0 || C.errno != C.EINVAL { return error('could not read the fixture capability bounding set') }
			break
		}
		active := C.prctl(C.PR_CAP_AMBIENT, usize(C.PR_CAP_AMBIENT_IS_SET), usize(bit), usize(0), usize(0))
		if active < 0 { return error('could not read the fixture ambient capabilities') }
		bounding |= u64(present) << bit
		ambient |= u64(active) << bit
	}
	return ObservedCapabilities{
		inheritable: (u64(data[0].inheritable) | u64(data[1].inheritable) << 32).hex_full()
		permitted:   (u64(data[0].permitted) | u64(data[1].permitted) << 32).hex_full()
		effective:   (u64(data[0].effective) | u64(data[1].effective) << 32).hex_full()
		bounding:    bounding.hex_full()
		ambient:     ambient.hex_full()
	}
}

fn check_own_credentials(pid int, fsuid int, fsgid int, mask u32) ! {
	prior_mask := C.umask(mask)
	if C.setfsuid(max_u32) != fsuid || C.setfsgid(max_u32) != fsgid || prior_mask != mask {
		return error('fixture filesystem IDs or umask differ from the staged values')
	}
	expected := ObservedCredentials{
		version:        1
		pid:            pid
		filesystem_uid: u64(fsuid)
		filesystem_gid: u64(fsgid)
		umask:          '${mask:04o}'
		capabilities:   live_capability_masks()!
	}
	args := ['process-credentials-json', pid.str()]
	direct := run(program, args)
	admin := run(admin_program, ['diagnostics', ...args])
	if direct.exit_code != 0 || admin != direct {
		return error('direct and administrative process credentials did not agree: ${direct.output} ${admin.output}')
	}
	actual := json2.decode[ObservedCredentials](direct.output, strict: true)!
	if actual != expected { return error('process credentials do not match the fixture syscalls: ${direct.output}') }
}

fn check_root_credentials(pid int) ! {
	old_mask := C.umask(0)
	defer { C.umask(old_mask) }
	check_own_credentials(pid, 0, 0, 0)!
	old_gid := C.setfsgid(2403)
	old_uid := C.setfsuid(2402)
	defer {
		C.setfsuid(u32(old_uid))
		C.setfsgid(u32(old_gid))
	}
	C.umask(0o27)
	check_own_credentials(pid, 2402, 2403, 0o27)!
}

fn check_substituted_process_credentials(pid int) ! {
	path := '/proc/${pid}/status'
	substitute := '/tmp/vinix-process-credentials-fixture'
	os.write_file(substitute, os.read_file(path)!)!
	defer { os.rm(substitute) or {} }
	if C.mount(substitute.str, path.str, unsafe { nil }, u64(C.MS_BIND), unsafe { nil }) != 0 {
		return error('could not bind the credentials fixture to procfs: errno ${C.errno}')
	}
	defer { C.umount2(path.str, 0) }
	check_no_process_counter_report(['process-credentials-json', pid.str()])!
}

fn check_ordinary_process_credentials(foreign int) ! {
	if !ordinary_group_credentials() { return error('cannot switch to the ordinary process credentials account') }
	foreign_args := ['process-credentials-json', foreign.str()]
	check_denied(program, foreign_args)!
	check_denied(admin_program, ['diagnostics', ...foreign_args])!
	pid := int(C.getpid())
	C.umask(0o77)
	check_own_credentials(pid, 1000, 1000, 0o77)!
	if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 { return error('could not revoke credentials inspection') }
	args := ['process-credentials-json', pid.str()]
	check_denied(admin_program, ['diagnostics', ...args])!
	check_no_process_counter_report(args)!
}

fn test_process_credentials_guest() ! {
	pid := int(C.getpid())
	check_root_credentials(pid)!
	check_substituted_process_credentials(pid)!
	if !run(program, ['help']).output.contains('vinix-diagnostics process-credentials-json PID')
		|| !run(admin_program, ['help', 'diagnostics']).output.contains('diagnostics process-credentials-json PID') {
		return error('process credentials missing from command help')
	}
	check_no_process_counter_report(['process-credentials-json', '0'])!
	child := C.fork()
	if child == 0 {
		check_ordinary_process_credentials(pid) or {
			report(err.msg())
			C._exit(1)
			return
		}
		C._exit(0)
		return
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary process credentials checks failed')
	}
	check_no_process_counter_report(['process-credentials-json', child.str()])!
	report('HWTEST PROCESS CREDENTIALS PASS filesystem IDs, umask, live capability masks and protected process inspection')
}
