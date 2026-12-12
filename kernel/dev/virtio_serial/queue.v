// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module virtio_serial

import dma

const queue_alignment = u64(4096)

// The device chooses the legacy ring size. The driver uses only the first
// `slots` descriptors and only reuses a descriptor after its used entry.
struct Queue {
mut:
	ring dma.Buffer
	buffers dma.Buffer
	index u16
	size u16
	slots u16
	capacity u32
	receive bool
	avail u64
	used u64
	posted u16
	consumed u16
	active u16
	outstanding u16
}

struct Completion {
mut:
	ready bool
	id u16
	length u32
}

fn (mut transport Transport) setup(mut queue Queue, index u16, slots u16, capacity u32, receive bool) bool {
	size := transport.queue_size(index)
	if size < slots || size > 1024 || size & (size - 1) != 0 { return false }
	available := u64(size) * 16
	used := (available + 6 + u64(size) * 2 + queue_alignment - 1) & ~(queue_alignment - 1)
	queue.ring = transport.allocate(used + 6 + u64(size) * 8) or { return false }
	page := transport.page_bytes()
	limit := page << 32
	if queue.ring.bus == 0 || queue.ring.bus % page != 0 || queue.ring.bus >= limit
		|| queue.ring.bytes > limit - queue.ring.bus { return false }
	queue.buffers = transport.allocate(u64(slots) * capacity) or { return false }
	queue.index = index
	queue.size = size
	queue.slots = slots
	queue.capacity = capacity
	queue.receive = receive
	queue.avail = queue.ring.virt + available
	queue.used = queue.ring.virt + used
	unsafe {
		C.memset(voidptr(queue.ring.virt), 0, queue.ring.bytes)
		C.memset(voidptr(queue.buffers.virt), 0, queue.buffers.bytes)
		*&u16(queue.avail) = 1 // VIRTQ_AVAIL_F_NO_INTERRUPT
	}
	queue_barrier()
	return transport.install(index, size, queue.ring.bus)
}

fn (mut transport Transport) release(mut queue Queue) {
	transport.free_dma(queue.buffers)
	transport.free_dma(queue.ring)
	queue = Queue{}
}

fn (queue &Queue) buffer(id u16) u64 {
	return queue.buffers.virt + u64(id) * queue.capacity
}

// The caller holds the transport lock and supplies a known-id free slot.
fn (mut queue Queue) post(id u16, length u32) {
	descriptor := queue.ring.virt + u64(id) * 16
	unsafe {
		*&u64(descriptor) = queue.buffers.bus + u64(id) * queue.capacity
		*&u32(descriptor + 8) = length
		*&u16(descriptor + 12) = if queue.receive { u16(2) } else { u16(0) }
		*&u16(queue.avail + 4 + u64(queue.posted % queue.size) * 2) = id
	}
	queue.active |= u16(1) << id
	queue.outstanding++
	queue.posted++
	queue_barrier()
	unsafe { *&u16(queue.avail + 2) = queue.posted }
	queue_barrier()
}

// A hostile or broken device cannot turn a used index or descriptor id into
// an access outside the driver-owned buffers. Legacy transmit lengths carry
// no usable information, so only receive lengths can bound a copy.
fn (mut queue Queue) take(mut completed Completion) bool {
	current := queue_read16(queue.used + 2)
	count := u16(current - queue.consumed)
	completed.ready = false
	if count == 0 { return true }
	if count > queue.outstanding { return false }
	queue_barrier()
	entry := queue.used + 4 + u64(queue.consumed % queue.size) * 8
	id := queue_read32(entry)
	if id >= queue.slots || queue.active & (u16(1) << id) == 0 { return false }
	length := queue_read32(entry + 4)
	if queue.receive && length > queue.capacity { return false }
	queue.active &= ~(u16(1) << id)
	queue.outstanding--
	queue.consumed++
	completed = Completion{ready: true, id: u16(id), length: length}
	return true
}
