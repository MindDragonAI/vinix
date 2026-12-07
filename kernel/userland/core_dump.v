// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import elf
import fs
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

const core_machine = $if arm64 { u16(elf.arch_aarch64) } $else { u16(elf.arch_x86_64) }
const core_note_offset = sizeof(elf.Header) + sizeof(elf.ProgramHdr)
const core_desc_offset = core_note_offset + sizeof(CoreNoteHeader)
const core_file_size = core_desc_offset + sizeof(CoreStatus)
const wait_core_dumped = 0x80

fn dump_fault_registers(process &proc.Process, task &proc.Thread, fault FaultFrame, signal u8) bool {
	if fault.registers == unsafe { nil } || proc.dumpability(process) != 1
		|| !proc.limit_allows(process, proc.rlimit_core, core_file_size)
		|| !proc.limit_allows(process, proc.rlimit_fsize, core_file_size) {
		return false
	}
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
		p_filesz: core_file_size - core_note_offset
		p_align:  4
	}
	mut note := unsafe { &CoreNoteHeader(C.vinix_stack_alloc(sizeof(CoreNoteHeader))) }
	unsafe {
		*note = CoreNoteHeader{
			name_size: 5
			desc_size: sizeof(CoreStatus)
			note_type: 1 // NT_PRSTATUS
			name:      [u8(`C`), `O`, `R`, `E`, 0, 0, 0, 0]!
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
	// The payload contains only this task's general-purpose register note.
	image := unsafe { C.vinix_stack_alloc(core_file_size) }
	unsafe {
		C.memcpy(image, header, sizeof(elf.Header))
		C.memcpy(voidptr(u64(image) + sizeof(elf.Header)), &segment, sizeof(elf.ProgramHdr))
		C.memcpy(voidptr(u64(image) + core_note_offset), note, sizeof(CoreNoteHeader))
		C.memcpy(voidptr(u64(image) + core_desc_offset), status, sizeof(CoreStatus))
	}
	return fs.write_userspace_core(image, core_file_size)
}
