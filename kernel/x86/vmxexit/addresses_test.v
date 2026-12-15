// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmxexit

fn unexpected_read(field u64) ?u64 {
	panic('unexpected VMREAD of field ${field:x}')
}

fn read_physical_only(field u64) ?u64 {
	assert field == 0x2400
	return 0x200012345
}

fn read_both(field u64) ?u64 {
	match field {
		0x2400 { return 0 }
		0x640a { return 0xffffc00012345678 }
		else { return unexpected_read(field) }
	}
}

fn fail_physical(field u64) ?u64 {
	assert field == 0x2400
	return none
}

fn fail_linear(field u64) ?u64 {
	if field == 0x640a { return none }
	return read_physical_only(field)
}

fn test_unrelated_and_entry_failure_exits_ignore_vmcs_addresses() {
	for reason in [u32(1), 12, 30, entry_failure | ept_violation, entry_failure | ept_misconfiguration] {
		addresses := read_addresses(reason, 0x80, unexpected_read) or { panic('unexpected failed read') }
		assert addresses == Addresses{}
	}
}

fn test_ept_violation_reads_guest_linear_address_only_when_qualified() {
	physical := read_addresses(ept_violation, 0x100, read_physical_only) or { panic('missing physical address') }
	assert physical.flags == address_physical
	assert physical.physical == 0x200012345
	assert physical.linear == 0

	both := read_addresses(ept_violation | (1 << 27), 0x80, read_both) or { panic('missing guest addresses') }
	assert both.flags == address_physical | address_linear
	assert both.physical == 0
	assert both.linear == 0xffffc00012345678
}

fn test_ept_misconfiguration_only_has_physical_address() {
	addresses := read_addresses(ept_misconfiguration, 0x80, read_physical_only) or { panic('missing physical address') }
	assert addresses.flags == address_physical
	assert addresses.physical == 0x200012345
	assert addresses.linear == 0
}

fn test_required_vmread_failures_return_no_result() {
	if _ := read_addresses(ept_violation, 0x80, fail_physical) {
		assert false
	}
	if _ := read_addresses(ept_violation, 0x80, fail_linear) {
		assert false
	}
	if _ := read_addresses(ept_misconfiguration, 0, fail_physical) {
		assert false
	}
}
