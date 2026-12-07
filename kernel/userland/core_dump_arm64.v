// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import aarch64.cpu.local as cpulocal

const core_register_count = 34

@[noreturn]
pub fn exit_with_hardware_fault(signal u8, regs &cpulocal.GPRState, code i32) {
	exit_signal(signal, FaultFrame{
		pc:        regs.pc
		sp:        regs.sp
		fp:        regs.x29
		registers: voidptr(regs)
		code:      code
	})
}

fn fault_registers(address voidptr) [core_register_count]u64 {
	regs := unsafe { &cpulocal.GPRState(address) }
	// Linux arm64 user_pt_regs ends at PSTATE and excludes TPIDR_EL0.
	return [regs.x0, regs.x1, regs.x2, regs.x3, regs.x4, regs.x5, regs.x6, regs.x7, regs.x8, regs.x9,
		regs.x10, regs.x11, regs.x12, regs.x13, regs.x14, regs.x15, regs.x16, regs.x17, regs.x18,
		regs.x19, regs.x20, regs.x21, regs.x22, regs.x23, regs.x24, regs.x25, regs.x26, regs.x27,
		regs.x28, regs.x29, regs.x30, regs.sp, regs.pc, regs.pstate]!
}
