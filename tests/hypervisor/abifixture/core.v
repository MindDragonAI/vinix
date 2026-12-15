// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
// Original independent public ABI checks; native layouts remain compiler checks.
module abifixture

#include <abi-fixture-native-abi.h>

@[export: 'main']
pub fn run() i32 {
	return if usize(C.VINIX_HV_GET_API_VERSION) != 0x48560000
		|| usize(C.VINIX_HV_CREATE_VM) != 0x48560001
		|| usize(C.VINIX_HV_RUN) != 0x48560006
		|| usize(C.VINIX_HV_GET_CAPABILITIES) != 0x48560008
		|| usize(C.VINIX_HV_QUEUE_INTERRUPT) != 0x48560009
		|| usize(C.VINIX_HV_CREATE_VM_VCPUS) != 0x4856000a
		|| usize(C.VINIX_HV_VCPU) != 0x4856000b
		|| usize(C.VINIX_HV_RUN_DETAILS) != 0x4856000c
		|| u32(C.VINIX_HV_CAP_EXTERNAL_INTERRUPT) != 1
		|| u32(C.VINIX_HV_CAP_MULTI_VCPU) != 2
		|| u32(C.VINIX_HV_CAP_EXIT_DETAILS) != 4
		|| u32(C.VINIX_HV_MAX_VCPUS) != 8
		|| u32(C.VINIX_HV_EXIT_EPT_VIOLATION) != 48
		|| u32(C.VINIX_HV_EXIT_EPT_MISCONFIGURATION) != 49
		|| u32(C.VINIX_HV_EXIT_ENTRY_FAILURE) != 0x80000000
		|| u32(C.VINIX_HV_EXIT_ADDRESS_PHYSICAL) != 1
		|| u32(C.VINIX_HV_EXIT_ADDRESS_LINEAR) != 2
		|| u32(C.VINIX_HV_EXIT_INTERRUPT_WINDOW) != 7 { i32(1) } else { i32(0) }
}
