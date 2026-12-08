// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module netcore

#include <stdlib.h>
#include <string.h>

fn C.abort()
fn C.memcmp(voidptr, voidptr, uint) i32
fn C.vinix_net_random() u32

// The allocator-free fixture omits the V runtime. Preserve bounds checks.
@[export: 'v_fixed_index']
fn host_fixed_index(index int, length int) int {
	if index < 0 || index >= length {
		C.abort()
	}
	return index
}

// Reuse the packet fixture's deterministic random source for echo IDs.
@[export: 'vinix_net_random_uniform']
fn host_uniform(upper u32) u32 {
	return if upper == 0 { u32(0) } else { C.vinix_net_random() % upper }
}

// These drivers have no attached device in the host packet fixtures.
@[export: 'vinix_usb_ecm_send']
fn host_usb_ecm_send(_buffer voidptr, _length u64) i32 {
	return -1
}

@[export: 'vinix_linuxkpi_network_send']
fn host_linuxkpi_send(_buffer voidptr, _length u64) i32 {
	return -1
}
