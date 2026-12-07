// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import elf
import fs
import memory
import proc

struct CoreNoteHeader {
	name_size u32
	desc_size u32
	note_type u32
	name      [8]u8
}

// Linux's LP64 elf_prstatus, including explicit ABI padding. The kernel
// copies the natural layout into the note's 4-byte-aligned descriptor.
struct CoreStatus {
	signal         i32
	code           i32
	error          i32
	current_signal u16
	pad0           u16
	pending        u64
	held           u64
	tid            i32
	ppid           i32
	pgid           i32
	sid            i32
	times          [8]i64
	registers      [core_register_count]u64
	float_valid    i32
	pad1           u32
}

// The Linux siginfo_t wire layout for synchronous faults on LP64.
struct CoreSignalInfo {
	signal  i32
	error   i32
	code    i32
	pad     u32
	address u64
	unused  [104]u8
}

const core_machine = $if arm64 { u16(elf.arch_aarch64) } $else { u16(elf.arch_x86_64) }
const core_note_offset = sizeof(elf.Header) + sizeof(elf.ProgramHdr)
const core_desc_offset = core_note_offset + sizeof(CoreNoteHeader)
const core_register_file_size = core_desc_offset + sizeof(CoreStatus)
const core_signal_desc_offset = core_register_file_size + sizeof(CoreNoteHeader)
const core_full_file_size = core_signal_desc_offset + sizeof(CoreSignalInfo)
const core_note_name = [u8(`C`), `O`, `R`, `E`, 0, 0, 0, 0]!
const wait_core_dumped = 0x80

fn dump_fault_registers(process &proc.Process, task &proc.Thread, fault FaultFrame, signal u8) bool {
	if fault.registers == unsafe { nil } || proc.dumpability(process) != 1
		|| !proc.limit_allows(process, proc.rlimit_core, core_register_file_size)
		|| !proc.limit_allows(process, proc.rlimit_fsize, core_register_file_size) {
		return false
	}
	// Keep the register-only core when the caller's limits allow that size.
	include_signal := proc.limit_allows(process, proc.rlimit_core, core_full_file_size)
		&& proc.limit_allows(process, proc.rlimit_fsize, core_full_file_size)
	file_size := if include_signal { core_full_file_size } else { core_register_file_size }
	mut header := unsafe { &elf.Header(C.vinix_stack_alloc(sizeof(elf.Header))) }
	unsafe {
		*header = elf.Header{
			ident:     [u8(0x7f), `E`, `L`, `F`, 2, elf.bits_le, 1, elf.abi_sysv, 0, 0, 0, 0, 0,
				0, 0, 0]!
			@type:     elf.et_core
			machine:   core_machine
			version:   1
			phoff:     sizeof(elf.Header)
			hdr_size:  sizeof(elf.Header)
			phdr_size: sizeof(elf.ProgramHdr)
			ph_num:    1
		}
	}
	segment := elf.ProgramHdr{
		p_type:   elf.pt_note
		p_offset: core_note_offset
		p_filesz: file_size - core_note_offset
		p_align:  4
	}
	mut note := unsafe { &CoreNoteHeader(C.vinix_stack_alloc(sizeof(CoreNoteHeader))) }
	unsafe {
		*note = CoreNoteHeader{
			name_size: 5
			desc_size: sizeof(CoreStatus)
			note_type: 1 // NT_PRSTATUS
			name:      core_note_name
		}
	}
	ppid, _ := syscall_getppid(unsafe { nil })
	mut status := unsafe { &CoreStatus(C.vinix_stack_alloc(sizeof(CoreStatus))) }
	unsafe {
		*status = CoreStatus{
			signal:         i32(signal)
			code:           fault.code
			current_signal: u16(signal)
			tid:            i32(proc.own_tid(task))
			ppid:           i32(ppid)
			pgid:           i32(proc.pgid_in(process, process.numbered_in))
			sid:            i32(proc.sid_in(process, process.numbered_in))
			registers:      fault_registers(fault.registers)
		}
	}
	image := unsafe { C.vinix_stack_alloc(core_full_file_size) }
	unsafe {
		C.memcpy(image, header, sizeof(elf.Header))
		C.memcpy(voidptr(u64(image) + sizeof(elf.Header)), &segment, sizeof(elf.ProgramHdr))
		C.memcpy(voidptr(u64(image) + core_note_offset), note, sizeof(CoreNoteHeader))
		C.memcpy(voidptr(u64(image) + core_desc_offset), status, sizeof(CoreStatus))
	}
	if include_signal {
		mut info := unsafe { &CoreSignalInfo(C.vinix_stack_alloc(sizeof(CoreSignalInfo))) }
		unsafe {
			*note = CoreNoteHeader{
				name_size: 5
				desc_size: sizeof(CoreSignalInfo)
				note_type: 0x53494749 // NT_SIGINFO
				name:      core_note_name
			}
			*info = CoreSignalInfo{
				signal:  i32(signal)
				code:    fault.code
				address: if fault.address < memory.user_address_limit() { fault.address } else { u64(0) }
			}
			C.memcpy(voidptr(u64(image) + core_register_file_size), note, sizeof(CoreNoteHeader))
			C.memcpy(voidptr(u64(image) + core_signal_desc_offset), info, sizeof(CoreSignalInfo))
		}
	}
	return fs.write_userspace_core(image, file_size)
}
