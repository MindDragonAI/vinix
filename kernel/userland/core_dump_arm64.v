// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import aarch64.cpu.local as cpulocal

const core_register_count = 34

@[noreturn]
pub fn exit_with_hardware_fault(signal u8, regs &cpulocal.GPRState, code i32, far u64, esr u64) {
	mut address := u64(0)
	mut fault_code := i32(128) // SI_KERNEL
	ec := (esr >> 26) & 0x3f
	match ec {
		0x20, 0x24 {
			// FAR only describes these aborts when the syndrome marks it valid.
			if esr & (u64(1) << 10) == 0 { address = far }
			status := esr & 0x3f
			fault_code = if code != 0 { code } else if status >= 0x0c && status <= 0x0f { 2 } else { 1 }
		}
		0x00, 0x07, 0x18, 0x19, 0x1d, 0x3c {
			address = regs.pc
			fault_code = 1 // ILL_ILLOPC or TRAP_BRKPT
		}
		else {}
	}
	exit_signal(signal, FaultFrame{
		pc:        regs.pc
		sp:        regs.sp
		fp:        regs.x29
		registers: voidptr(regs)
		code:      fault_code
		address:   address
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
