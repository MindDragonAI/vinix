// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module virtio_serial

import aarch64.cpu
import aarch64.kio
import dma
import memory

struct Transport {
mut:
	base u64
}

fn queue_barrier() { cpu.dmb_sy() }
fn queue_read16(address u64) u16 { return kio.mmin[u16](unsafe { &u16(address) }) }
fn queue_read32(address u64) u32 { return kio.mmin32(unsafe { &u32(address) }) }

fn (transport &Transport) read(offset u64) u32 {
	return kio.mmin32(unsafe { &u32(transport.base + offset) })
}

fn (transport &Transport) write(offset u64, value u32) {
	kio.mmout32(unsafe { &u32(transport.base + offset) }, value)
}

fn (transport &Transport) page_bytes() u64 { return memory.page_size }

fn (transport &Transport) allocate(bytes u64) ?dma.Buffer {
	pages := (bytes + memory.page_size - 1) / memory.page_size
	physical := u64(memory.pmm_alloc_fallible(pages))
	if physical == 0 { return none }
	return dma.Buffer{virt: physical + memory.get_hhdm_offset(), bus: physical, bytes: bytes}
}

fn (transport &Transport) free_dma(buffer dma.Buffer) {
	if buffer.bus != 0 {
		memory.pmm_free(voidptr(buffer.bus), (buffer.bytes + memory.page_size - 1) / memory.page_size)
	}
}

fn (transport &Transport) status() u8 { return u8(transport.read(0x70)) }
fn (transport &Transport) set_status(value u8) { transport.write(0x70, u32(value)) }

fn (transport &Transport) features() u32 {
	transport.write(0x14, 0)
	return transport.read(0x10)
}

fn (transport &Transport) accept(value u32) {
	transport.write(0x24, 0)
	transport.write(0x20, value)
	transport.write(0x28, u32(memory.page_size))
}

fn (transport &Transport) port_count() u32 { return transport.read(0x104) }
fn (transport &Transport) notify(index u16) { transport.write(0x50, u32(index)) }
fn (transport &Transport) acknowledge() {
	interrupts := transport.read(0x60)
	if interrupts != 0 { transport.write(0x64, interrupts) }
}

fn (transport &Transport) queue_size(index u16) u16 {
	transport.write(0x30, u32(index))
	maximum := transport.read(0x34)
	if maximum > 1024 || transport.read(0x40) != 0 { return 0 }
	return u16(maximum)
}

fn (transport &Transport) install(index u16, size u16, address u64) bool {
	transport.write(0x30, u32(index))
	transport.write(0x38, u32(size))
	transport.write(0x3c, u32(queue_alignment))
	pfn := u32(address / memory.page_size)
	transport.write(0x40, pfn)
	return transport.read(0x40) == pfn
}

fn (transport &Transport) enable() bool { return true }
fn (transport &Transport) disable() {}

// QEMU's virtio-serial-device uses the same legacy virt MMIO interface as
// the other Vinix virtual machine devices. Nothing probes Apple MMIO slots.
fn (mut transport Transport) locate() bool {
	for slot in 0 .. 32 {
		base := memory.map_mmio(0x0a000000 + u64(slot) * 0x200, 0x200)
		if base == 0 { continue }
		transport.base = base
		if transport.read(0) == 0x74726976 && transport.read(4) == 1 && transport.read(8) == 3 {
			return true
		}
	}
	transport.base = 0
	return false
}
