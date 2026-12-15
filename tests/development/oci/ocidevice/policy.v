// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module ocidevice

import os
import time

#include <fcntl.h>
#include <linux/bpf.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.mknod(&char, u32, u64) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.syscall(i64, ...) i64

const group_path = '/sys/fs/cgroup/vinix-oci-device'
const leaf_path = group_path + '/child'
const probe_node = '/oci/device-test-node'
const prog_replace = u32(1 << 2) // Linux UAPI BPF_F_REPLACE.
pub const runtime_marker = 'OCI RUNC DEVICE POLICY PASS'

// The device context carries access/type, major and minor as three u32 fields.
// This filter denies writes and mknod for character device 1:5 (/dev/zero).
const deny_zero_write = [
	Instruction{u8(C.BPF_LDX | C.BPF_MEM | C.BPF_W), 0x12, 0, 0},
	Instruction{u8(C.BPF_ALU | C.BPF_AND), 2, 0, 0xffff},
	Instruction{u8(C.BPF_JMP | C.BPF_JNE), 2, 10, C.BPF_DEVCG_DEV_CHAR},
	Instruction{u8(C.BPF_LDX | C.BPF_MEM | C.BPF_W), 0x12, 4, 0},
	Instruction{u8(C.BPF_JMP | C.BPF_JNE), 2, 8, 1},
	Instruction{u8(C.BPF_LDX | C.BPF_MEM | C.BPF_W), 0x12, 8, 0},
	Instruction{u8(C.BPF_JMP | C.BPF_JNE), 2, 6, 5},
	Instruction{u8(C.BPF_LDX | C.BPF_MEM | C.BPF_W), 0x12, 0, 0},
	Instruction{u8(C.BPF_ALU | C.BPF_RSH), 2, 0, 16},
	Instruction{u8(C.BPF_ALU | C.BPF_AND), 2, 0, C.BPF_DEVCG_ACC_WRITE | C.BPF_DEVCG_ACC_MKNOD},
	Instruction{u8(C.BPF_JMP | C.BPF_JEQ), 2, 2, 0},
	Instruction{u8(C.BPF_ALU64 | C.BPF_MOV), 0, 0, 0},
	Instruction{u8(C.BPF_JMP | C.BPF_EXIT), 0, 0, 0},
	Instruction{u8(C.BPF_ALU64 | C.BPF_MOV), 0, 0, 1},
	Instruction{u8(C.BPF_JMP | C.BPF_EXIT), 0, 0, 0},
]

const allow_devices = [
	Instruction{u8(C.BPF_ALU64 | C.BPF_MOV), 0, 0, 1},
	Instruction{u8(C.BPF_JMP | C.BPF_EXIT), 0, 0, 0},
]

struct Instruction {
	opcode u8
	regs   u8
	offset i16
	value  i32
}

struct LoadAttr {
	kind         u32
	instructions u32
	code         u64
	license      u64
}

struct AttachAttr {
	target u32
	prog   u32
	kind   u32
	flags  u32
	prior  u32
}

struct QueryAttr {
mut:
	target       u32
	kind         u32
	query_flags  u32
	attach_flags u32
	ids          u64
	count        u32
	padding      u32
}

fn bpf(cmd int, attr voidptr, size u64) i64 {
	return unsafe { C.syscall(i64(C.SYS_bpf), i64(cmd), attr, size) }
}

fn bpf_load(code []Instruction) i64 {
	attr := LoadAttr{u32(C.BPF_PROG_TYPE_CGROUP_DEVICE), u32(code.len), u64(code.data), u64(c'GPL')}
	return bpf(C.BPF_PROG_LOAD, &attr, sizeof(attr))
}

fn open_group(path string) !int {
	fd := C.open(path.str, C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open device cgroup ${path}: errno ${C.errno}') }
	return fd
}

fn load(code []Instruction) !int {
	fd := bpf_load(code)
	if fd < 0 { return error('BPF_PROG_LOAD failed: errno ${C.errno}') }
	return int(fd)
}

fn query(group int, effective bool) ![]u32 {
	mut ids := []u32{len: 4}
	mut attr := QueryAttr{
		target:      u32(group)
		kind:        u32(C.BPF_CGROUP_DEVICE)
		query_flags: if effective { u32(C.BPF_F_QUERY_EFFECTIVE) } else { 0 }
		ids:         u64(unsafe { &ids[0] })
		count:       u32(ids.len)
	}
	if bpf(C.BPF_PROG_QUERY, &attr, sizeof(attr)) != 0 || attr.count > u32(ids.len) {
		return error('BPF_PROG_QUERY failed or returned too many IDs: errno ${C.errno}, count ${attr.count}')
	}
	return ids[..int(attr.count)]
}

fn change_attachment(command int, group int, program int, flags u32, replaced int) ! {
	attr := AttachAttr{u32(group), u32(program), u32(C.BPF_CGROUP_DEVICE), flags, u32(replaced)}
	if bpf(command, &attr, sizeof(attr)) != 0 {
		return error('BPF command ${command} failed: errno ${C.errno}')
	}
}

fn program_by_id(id u32) i64 {
	attr := [id, u32(0), u32(0)]!
	return bpf(C.BPF_PROG_GET_FD_BY_ID, unsafe { &attr[0] }, sizeof(attr))
}

fn verify_open(path string, flags int, allowed bool) ! {
	fd := C.open(path.str, flags | C.O_CLOEXEC)
	if fd < 0 {
		errnum := C.errno
		if !allowed && errnum == C.EPERM { return }
		return error('open ${path} flags=${flags} returned errno ${errnum}')
	}
	defer { C.close(fd) }
	if !allowed { return error('unexpected device access for ${path} flags=${flags}') }
	if path == '/dev/zero' && flags != C.O_WRONLY {
		mut byte := u8(255)
		if C.read(fd, &byte, 1) != 1 || byte != 0 {
			return error('dev/zero failed its zero-byte read')
		}
	}
}

pub fn verify_runtime_devices() ! {
	verify_open('/dev/null', C.O_RDWR, true)!
	verify_open('/dev/zero', C.O_RDONLY, true)!
	verify_open('/dev/zero', C.O_WRONLY, false)!
	verify_open('/dev/zero', C.O_RDWR, false)!
	println('${runtime_marker} null=rw zero=r zero_write=EPERM')
}

fn verify_access(restricted bool) ! {
	verify_open('/dev/null', C.O_RDWR, true)!
	verify_open('/dev/zero', C.O_RDONLY, true)!
	verify_open('/dev/zero', C.O_WRONLY, !restricted)!
	verify_open('/dev/zero', C.O_RDWR, !restricted)!
	ret := C.mknod(probe_node.str, u32(C.S_IFCHR | 0o600), 0x105)
	errnum := C.errno
	if ret == 0 { os.rm(probe_node)! }
	if (!restricted && ret != 0) || (restricted && (ret != -1 || errnum != C.EPERM)) {
		return error('unexpected mknod result ${ret}, errno ${errnum}, restricted=${restricted}')
	}
}

fn wait_child(pid int) ! {
	if pid < 0 { return error('fork failed: errno ${C.errno}') }
	mut status := 0
	waited := C.waitpid(pid, &status, 0)
	if waited != pid || status != 0 {
		return error('device policy probe child failed: wait status ${status}')
	}
}

fn verify_members(restricted bool) ! {
	child := C.fork()
	if child == 0 {
		check_member(restricted) or {
			eprintln('device member probe: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	wait_child(child)!
}

fn check_member(restricted bool) ! {
	os.write_file(leaf_path + '/cgroup.procs', '${C.getpid()}\n')!
	verify_access(restricted)!
	child := C.fork()
	if child == 0 {
		verify_access(restricted) or {
			eprintln('device fork probe: ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	wait_child(child)!
}

fn verify_authority(group int, id u32) ! {
	child := C.fork()
	if child == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { C._exit(1) }
		if bpf_load(allow_devices) != -1 || C.errno != C.EPERM { C._exit(2) }
		if program_by_id(id) != -1 || C.errno != C.EPERM { C._exit(3) }
		attr := QueryAttr{ target: u32(group), kind: u32(C.BPF_CGROUP_DEVICE) }
		if bpf(C.BPF_PROG_QUERY, &attr, sizeof(attr)) != -1 || C.errno != C.EPERM { C._exit(4) }
		C._exit(0)
	}
	wait_child(child)!
	println('OCI DEVICES AUTHORITY PASS uid=1000 load=EPERM lookup=EPERM query=EPERM')
}

fn attach_for_removal(path string) !u32 {
	group := open_group(path)!
	defer { C.close(group) }
	program := load(allow_devices)!
	defer { C.close(program) }
	change_attachment(C.BPF_PROG_ATTACH, group, program, u32(C.BPF_F_ALLOW_MULTI), 0)!
	ids := query(group, false)!
	if ids.len != 1 || ids[0] == 0 { return error('missing attached program to retire') }
	return ids[0]
}

fn verify_group_removal() ! {
	path := group_path + '/remove'
	os.mkdir(path)!
	id := attach_for_removal(path)!
	os.rmdir(path)!
	// Linux may release the final attachment after a grace period.
	for _ in 0 .. 100 {
		fd := program_by_id(id)
		if fd < 0 {
			if C.errno == C.ENOENT { return }
			return error('looking up retired device program failed: errno ${C.errno}')
		}
		C.close(int(fd))
		time.sleep(20 * time.millisecond)
	}
	return error('removed cgroup retained its device program')
}

pub fn qualify() ! {
	os.mkdir(group_path)!
	os.mkdir(leaf_path)!
	group := open_group(group_path)!
	defer { C.close(group) }
	leaf := open_group(leaf_path)!
	defer { C.close(leaf) }
	if query(group, false)!.len != 0 || query(leaf, true)!.len != 0 {
		return error('disposable cgroup unexpectedly started with filters')
	}
	// Reject a register assignment that would fall off the end of the filter.
	if bpf_load([allow_devices[0]]) != -1 || C.errno != C.EINVAL {
		return error('device program without an exit was not rejected with EINVAL')
	}
	println('OCI DEVICES VERIFIER PASS missing_exit=EINVAL')
	verify_access(false)!
	mut program := load(deny_zero_write)!
	defer { if program >= 0 { C.close(program) } }
	child_program := load(allow_devices)!
	defer { C.close(child_program) }
	multi := u32(C.BPF_F_ALLOW_MULTI)
	change_attachment(C.BPF_PROG_ATTACH, group, program, multi, 0)!
	change_attachment(C.BPF_PROG_ATTACH, leaf, child_program, multi, 0)!
	group_ids := query(group, false)!
	leaf_ids := query(leaf, false)!
	effective := query(leaf, true)!
	if group_ids.len != 1 || leaf_ids.len != 1 || effective.len != 2 || group_ids[0] == 0
		|| leaf_ids[0] == 0 || group_ids[0] == leaf_ids[0] || group_ids[0] !in effective
		|| leaf_ids[0] !in effective {
		return error('unexpected direct and effective filter IDs: ${group_ids}, ${leaf_ids}, ${effective}')
	}
	verify_authority(group, group_ids[0])!
	verify_members(true)!
	println('OCI DEVICES ACCESS PASS null=rw zero=r zero_write=EPERM zero_mknod=EPERM')
	println('OCI DEVICES INHERITANCE PASS parent_deny=effective child_allow=attached fork=restricted')
	verify_access(false)!
	// Reopen through the attachment after dropping the load fd. A new program
	// may reuse that original fd number, so its owner is explicitly scoped.
	if C.close(program) != 0 { return error('closing original program fd failed') }
	program = -1
	reopened := int(program_by_id(group_ids[0]))
	if reopened < 0 { return error('attached program could not be reopened: errno ${C.errno}') }
	defer { C.close(reopened) }
	verify_members(true)!
	replacement := load(allow_devices)!
	defer { C.close(replacement) }
	change_attachment(C.BPF_PROG_ATTACH, group, replacement, multi | prog_replace, reopened)!
	if query(group, false)! == group_ids { return error('replacement retained the old program ID') }
	verify_members(false)!
	change_attachment(C.BPF_PROG_DETACH, leaf, child_program, 0, 0)!
	change_attachment(C.BPF_PROG_DETACH, group, replacement, 0, 0)!
	if query(leaf, true)!.len != 0 || query(group, false)!.len != 0 {
		return error('detached device programs remain visible')
	}
	verify_group_removal()!
	os.rmdir(leaf_path)!
	os.rmdir(group_path)!
	println('OCI DEVICES LIFETIME PASS close=attached lookup=reopened replace=effective detach=empty rmdir=retired')
}
