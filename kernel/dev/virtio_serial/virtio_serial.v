// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module virtio_serial

import devcore
import event
import katomic
import klock

const multiport_feature = u32(1) << 1
const driver_ready = u8(7)
const device_ready = u16(0)
const port_add = u16(1)
const port_remove = u16(2)
const port_ready = u16(3)
const port_console = u16(4)
const port_open = u16(6)
const port_name = u16(7)
const agent_port = u32(1)
const agent_name = 'org.qemu.guest_agent.0'
const control_size = u32(8)
const control_slots = u16(8)
const control_capacity = u32(256)
const data_capacity = u32(4096)

struct SerialDevice {
mut:
	transport Transport
	control_rx Queue
	control_tx Queue
	data_rx Queue
	data_tx Queue
	added bool
	name_seen bool
	ready_pending bool
	local_open bool
	reported_open bool
	remote_open bool
	dead bool
	rx_length u32
	rx_offset u32
}

__global (
	serial_device SerialDevice
	serial_lock klock.Lock
	serial_published bool
)

// Optional hardware. The short boot handshake publishes a node only after
// the current manager's fixed port has positively identified itself. The
// regular scheduler poll then drives the stream without a kernel worker.
pub fn initialise() {
	if !serial_device.transport.locate() { return }
	if !serial_device.start() {
		serial_device.stop_startup()
		return
	}
	limit := devcore.deadline(500 * devcore.millisecond)
	for {
		if !serial_device.drive() || limit.expired() {
			serial_device.stop_startup()
			return
		}
		if serial_device.name_seen { break }
		devcore.sleep_ms(1)
	}
	publish_stream()
	katomic.store(mut &serial_published, true)
}

fn (transport &Transport) reset() bool {
	transport.set_status(0)
	limit := devcore.deadline(10 * devcore.millisecond)
	for _ in 0 .. 4096 {
		if transport.status() == 0 { return true }
		if limit.expired() { break }
		devcore.relax()
	}
	return false
}

fn (mut device SerialDevice) start() bool {
	if !device.transport.reset() || !device.transport.enable() { return false }
	device.transport.set_status(1)
	device.transport.set_status(3)
	if device.transport.features() & multiport_feature == 0
		|| device.transport.port_count() <= agent_port { return false }
	device.transport.accept(multiport_feature)
	// Port 0 is reserved for the standard console. The manager puts its
	// named channel at port 1, which uses queues 4 and 5.
	if !device.transport.setup(mut device.control_rx, 2, control_slots, control_capacity, true)
		|| !device.transport.setup(mut device.control_tx, 3, 1, control_size, false)
		|| !device.transport.setup(mut device.data_rx, 4, 1, data_capacity, true)
		|| !device.transport.setup(mut device.data_tx, 5, 1, data_capacity, false) { return false }
	for id := u16(0); id < control_slots; id++ {
		device.control_rx.post(id, control_capacity)
	}
	device.data_rx.post(0, data_capacity)
	device.transport.set_status(driver_ready)
	if device.transport.status() != driver_ready { return false }
	device.transport.notify(device.control_rx.index)
	device.transport.notify(device.data_rx.index)
	device.send_control(device_ready, true)
	return true
}

fn (mut device SerialDevice) stop_startup() {
	stopped := device.transport.reset()
	device.transport.disable()
	if !stopped { return }
	queue_barrier()
	device.transport.release(mut device.control_rx)
	device.transport.release(mut device.control_tx)
	device.transport.release(mut device.data_rx)
	device.transport.release(mut device.data_tx)
}

fn (mut device SerialDevice) send_control(kind u16, enabled bool) {
	buffer := device.control_tx.buffer(0)
	unsafe {
		*&u32(buffer) = if kind == device_ready { u32(0) } else { agent_port }
		*&u16(buffer + 4) = kind
		*&u16(buffer + 6) = u16(enabled)
	}
	device.control_tx.post(0, control_size)
	device.transport.notify(device.control_tx.index)
}

fn (mut device SerialDevice) send_pending_control() {
	if device.control_tx.outstanding != 0 { return }
	if device.ready_pending {
		device.ready_pending = false
		device.send_control(port_ready, true)
	} else if device.name_seen && device.local_open != device.reported_open {
		device.reported_open = device.local_open
		device.send_control(port_open, device.reported_open)
	}
}

fn (mut device SerialDevice) recycle_input() {
	device.rx_length = 0
	device.rx_offset = 0
	device.data_rx.post(0, data_capacity)
	device.transport.notify(device.data_rx.index)
}

fn exact_name(buffer u64, length u32) bool {
	// The specification omits NUL; QEMU also sends a terminating NUL.
	n := u32(agent_name.len)
	if length != n && (length != n + 1 || unsafe { *&u8(buffer + n) } != 0) { return false }
	for i in 0 .. n {
		if unsafe { *&u8(buffer + u64(i)) } != agent_name[i] { return false }
	}
	return true
}

fn (mut device SerialDevice) handle_control(buffer u64, length u32) bool {
	if length < control_size { return false }
	if unsafe { *&u32(buffer) } != agent_port { return true }
	kind := unsafe { *&u16(buffer + 4) }
	value := unsafe { *&u16(buffer + 6) }
	if kind == port_add {
		if device.added { return false }
		device.added = true
		device.ready_pending = true
		return true
	}
	if !device.added { return true }
	match kind {
		port_remove, port_console { return false }
		port_name {
			if !exact_name(buffer + control_size, length - control_size) { return false }
			device.name_seen = true
		}
		port_open {
			if value > 1 { return false }
			device.remote_open = value == 1
			if !device.remote_open && device.rx_length != 0 { device.recycle_input() }
		}
		else {}
	}
	return true
}

// Called with serial_lock held once published, and only at boot before then.
fn (mut device SerialDevice) drive() bool {
	if device.transport.status() != driver_ready { return false }
	mut completed := Completion{}
	if !device.control_tx.take(mut completed) || !device.data_tx.take(mut completed) { return false }
	mut recycled := false
	for _ in 0 .. control_slots {
		if !device.control_rx.take(mut completed) { return false }
		if !completed.ready { break }
		if !device.handle_control(device.control_rx.buffer(completed.id), completed.length) { return false }
		device.control_rx.post(completed.id, control_capacity)
		recycled = true
	}
	if recycled { device.transport.notify(device.control_rx.index) }
	device.send_pending_control()
	if device.rx_length == 0 {
		if !device.data_rx.take(mut completed) { return false }
		if completed.ready {
			if device.local_open && device.remote_open && completed.length != 0 {
				device.rx_length = completed.length
			} else {
				device.recycle_input()
			}
		}
	}
	device.transport.acknowledge()
	return true
}

pub fn poll() {
	if !katomic.load(&serial_published) || !serial_lock.test_and_acquire() { return }
	before := port_status()
	if !serial_device.dead && !serial_device.drive() {
		// In a scheduler poll the DMA allocations cannot be reclaimed.
		// Leave those bounded pages pinned even if a reset never completes.
		if serial_device.transport.status() == driver_ready { serial_device.transport.set_status(0) }
		serial_device.dead = true
	}
	changed := port_status() != before
	serial_lock.release()
	if changed { event.trigger(mut serial_stream.event, true) }
}
