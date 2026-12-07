// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import memory
import x86.cpu
import x86.cpu.local as cpulocal

const core_register_count = 27

@[noreturn]
pub fn exit_with_hardware_fault(signal u8, regs &cpulocal.GPRState, code i32) {
	exit_signal(signal, FaultFrame{
		pc:        regs.rip
		sp:        regs.rsp
		fp:        regs.rbp
		registers: voidptr(regs)
		code:      code
	})
}

fn fault_registers(address voidptr) [core_register_count]u64 {
	regs := unsafe { &cpulocal.GPRState(address) }
	limit := memory.user_address_limit()
	interrupts := cpu.interrupt_toggle(false)
	user_fs := cpu.get_fs_base()
	// In kernel mode SWAPGS parks the userspace base in KERNEL_GS_BASE.
	user_gs := cpu.get_kernel_gs_base()
	fs_selector := cpu.fs_selector()
	gs_selector := cpu.gs_selector()
	cpu.interrupt_toggle(interrupts)
	fs_base := if user_fs < limit { user_fs } else { u64(0) }
	gs_base := if user_gs < limit { user_gs } else { u64(0) }
	// Linux x86_64 user_regs_struct order. orig_rax is -1 for an exception.
	return [regs.r15, regs.r14, regs.r13, regs.r12, regs.rbp, regs.rbx, regs.r11, regs.r10, regs.r9,
		regs.r8, regs.rax, regs.rcx, regs.rdx, regs.rsi, regs.rdi, u64(-1), regs.rip, regs.cs,
		regs.rflags, regs.rsp, regs.ss, fs_base, gs_base, regs.ds, regs.es, u64(fs_selector),
		u64(gs_selector)]!
}
