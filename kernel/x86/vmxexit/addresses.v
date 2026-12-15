// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmxexit

pub const entry_failure = u32(1) << 31
pub const ept_violation = u32(48)
pub const ept_misconfiguration = u32(49)
pub const address_physical = u32(1) << 0
pub const address_linear = u32(1) << 1

const qualification_linear_valid = u64(1) << 7
const vmcs_guest_physical_address = u64(0x2400)
const vmcs_guest_linear_address = u64(0x640a)

pub struct Addresses {
pub:
	flags    u32
	physical u64
	linear   u64
}

// The VMCS address fields can retain values across unrelated exits. Read
// only fields that Intel defines for the current exit and expose validity
// explicitly, since a valid guest address can also have the value zero.
pub fn read_addresses(raw_reason u32, qualification u64, read fn (u64) ?u64) ?Addresses {
	if raw_reason & entry_failure != 0 { return Addresses{} }
	reason := raw_reason & 0xffff
	if reason != ept_violation && reason != ept_misconfiguration { return Addresses{} }
	physical := read(vmcs_guest_physical_address)?
	if reason == ept_violation && qualification & qualification_linear_valid != 0 {
		return Addresses{
			flags:    address_physical | address_linear
			physical: physical
			linear:   read(vmcs_guest_linear_address)?
		}
	}
	return Addresses{ flags: address_physical, physical: physical }
}
