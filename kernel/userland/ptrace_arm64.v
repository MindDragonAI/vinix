// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module userland

import aarch64.cpu
import aarch64.cpu.local as cpulocal
import usercopy

const trace_arm64_state = 33

fn validate_trace_registers(previous &TraceRegisters, mut next TraceRegisters) bool {
	if (previous.words[trace_arm64_state] | next.words[trace_arm64_state]) & 0x1f != 0
		|| next.words[32] & 3 != 0 || !usercopy.user_range(next.words[32], 4)
		|| !usercopy.user_range(next.words[31], 1) {
		return false
	}
	next.words[trace_arm64_state] = (next.words[trace_arm64_state] & cpu.pstate_user_mask)
		| (previous.words[trace_arm64_state] & ~cpu.pstate_user_mask)
	return true
}

fn apply_trace_registers(address voidptr, registers &TraceRegisters) {
	mut frame := unsafe { &cpulocal.GPRState(address) }
	frame.x0 = registers.words[0]
	frame.x1 = registers.words[1]
	frame.x2 = registers.words[2]
	frame.x3 = registers.words[3]
	frame.x4 = registers.words[4]
	frame.x5 = registers.words[5]
	frame.x6 = registers.words[6]
	frame.x7 = registers.words[7]
	frame.x8 = registers.words[8]
	frame.x9 = registers.words[9]
	frame.x10 = registers.words[10]
	frame.x11 = registers.words[11]
	frame.x12 = registers.words[12]
	frame.x13 = registers.words[13]
	frame.x14 = registers.words[14]
	frame.x15 = registers.words[15]
	frame.x16 = registers.words[16]
	frame.x17 = registers.words[17]
	frame.x18 = registers.words[18]
	frame.x19 = registers.words[19]
	frame.x20 = registers.words[20]
	frame.x21 = registers.words[21]
	frame.x22 = registers.words[22]
	frame.x23 = registers.words[23]
	frame.x24 = registers.words[24]
	frame.x25 = registers.words[25]
	frame.x26 = registers.words[26]
	frame.x27 = registers.words[27]
	frame.x28 = registers.words[28]
	frame.x29 = registers.words[29]
	frame.x30 = registers.words[30]
	frame.sp = registers.words[31]
	frame.pc = registers.words[32]
	frame.pstate = registers.words[trace_arm64_state]
}
