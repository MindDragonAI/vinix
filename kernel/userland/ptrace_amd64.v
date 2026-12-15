// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module userland

import usercopy
import x86.cpu
import x86.cpu.local as cpulocal
import x86.gdt

const trace_amd64_flags = 18
const trace_rflags_mask = amd64_sigreturn_rflags_mask & ~(cpu.rflags_tf | cpu.rflags_rf)

fn validate_trace_registers(previous &TraceRegisters, mut next TraceRegisters) bool {
	// The writable ABI is a 64-bit user return. Keep the syscall number,
	// selectors and TLS from the captured frame.
	if previous.words[17] != u64(gdt.user_code_selector)
		|| next.words[15] != previous.words[15] || next.words[17] != previous.words[17] {
		return false
	}
	for i in 20 .. core_register_count {
		if next.words[i] != previous.words[i] { return false }
	}
	if !usercopy.user_range(next.words[16], 1) || !usercopy.user_range(next.words[19], 1) {
		return false
	}
	next.words[trace_amd64_flags] = (next.words[trace_amd64_flags] & trace_rflags_mask)
		| (previous.words[trace_amd64_flags] & ~trace_rflags_mask)
	return true
}

fn apply_trace_registers(address voidptr, registers &TraceRegisters) {
	mut frame := unsafe { &cpulocal.GPRState(address) }
	frame.r15 = registers.words[0]
	frame.r14 = registers.words[1]
	frame.r13 = registers.words[2]
	frame.r12 = registers.words[3]
	frame.rbp = registers.words[4]
	frame.rbx = registers.words[5]
	frame.r11 = registers.words[6]
	frame.r10 = registers.words[7]
	frame.r9 = registers.words[8]
	frame.r8 = registers.words[9]
	frame.rax = registers.words[10]
	frame.rcx = registers.words[11]
	frame.rdx = registers.words[12]
	frame.rsi = registers.words[13]
	frame.rdi = registers.words[14]
	frame.rip = registers.words[16]
	frame.rflags = registers.words[trace_amd64_flags]
	frame.rsp = registers.words[19]
}
