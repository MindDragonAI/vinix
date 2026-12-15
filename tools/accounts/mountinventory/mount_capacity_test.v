// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module mountinventory

import json2

fn test_capacity_status_export_counts_rows_without_exposing_mount_metadata() {
	private := Mount{
		id: 29
		device_major: 253
		device_minor: 7
		mount_point: '/private/mount'
	}
	inventory := CapacityInventory{
		mounts: [MountCapacity{mount: private, status: .measured, capacity: Capacity{total_bytes: 98765}},
			MountCapacity{mount: private, status: .unavailable},
			MountCapacity{mount: private, status: .different_mount},
			MountCapacity{mount: private, status: .measured, capacity: Capacity{}}]
	}
	detailed := json2.encode(inventory)
	assert json2.encode(inventory.status_counts()) == '{"version":1,"mounts":4,"measured":2,"unavailable":1,"different_mount":1}'
	assert json2.encode(CapacityInventory{}.status_counts()) == '{"version":1,"mounts":0,"measured":0,"unavailable":0,"different_mount":0}'
	assert json2.encode(inventory) == detailed
}

fn test_mountpoint_decodes_kernel_escapes_once() ! {
	assert decode_mount_path(r'/tmp/source\040mount\134part')! == r'/tmp/source mount\part'
	assert decode_mount_path(r'/tmp/source\134040mount')! == r'/tmp/source\040mount'
	assert decode_mount_path(r'/tmp/line\012tab\011%')! == '/tmp/line\ntab\t%'
	assert decode_mount_path(r'/\377')!.bytes() == [u8(47), 255]
}

fn test_invalid_mountpoint_escapes_are_rejected() {
	for invalid in [r'tmp/relative', r'/tmp/\01', r'/tmp/\888', r'/tmp/\777', r'/tmp/\000', r'/tmp/\057',
		'/tmp/\x00raw'] {
		if decoded := decode_mount_path(invalid) {
			assert false, 'unexpected usable path ${decoded}'
		}
	}
}
