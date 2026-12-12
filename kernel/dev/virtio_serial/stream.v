// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module virtio_serial

import errno
import event
import event.eventstruct
import file
import fs
import katomic
import klock
import proc
import resource
import stat

struct SerialStream {
pub mut:
	stat stat.Stat
	refcount int
	l klock.Lock
	event eventstruct.Event
	status int
	can_mmap bool
mut:
	node bool
}

__global (
	serial_node SerialStream
	serial_stream SerialStream
	serial_node_box resource.Resource
	serial_stream_box resource.Resource
)

fn publish_stream() {
	serial_node.node = true
	serial_node.refcount = 1 // the devtmpfs node's reference
	serial_node.stat.mode = stat.ifchr | 0o600
	serial_node.stat.rdev = resource.create_dev_id()
	serial_node.stat.blksize = 512
	// These two boxes borrow globals for the lifetime of the device. There
	// is no resource allocation on open, close, I/O or reconnect.
	unsafe {
		serial_node_box = resource.Resource(&serial_node)
		serial_stream_box = resource.Resource(&serial_stream)
		fs.devtmpfs_add_device(&serial_node_box, 'vinix-qga')
	}
}

fn (mut stream SerialStream) open_owned(flags int) ?&resource.Resource {
	if proc.current_thread().process.euid != 0 {
		errno.set(errno.eacces)
		return none
	}
	if flags & resource.o_accmode != resource.o_rdwr {
		errno.set(errno.einval)
		return none
	}
	serial_lock.acquire()
	defer { serial_lock.release() }
	if serial_device.dead {
		errno.set(errno.enodev)
		return none
	}
	if serial_device.local_open {
		errno.set(errno.ebusy)
		return none
	}
	serial_stream.stat = stream.stat
	serial_stream.refcount = 1
	serial_device.local_open = true
	serial_device.send_pending_control()
	return unsafe { &serial_stream_box }
}

// The last file description owns the open signal. A duplicated descriptor
// does not close the underlying channel.
fn (mut stream SerialStream) unref(_handle voidptr) ? {
	if stream.node {
		katomic.dec(mut &stream.refcount)
		return
	}
	serial_lock.acquire()
	if !katomic.dec(mut &stream.refcount) {
		serial_device.local_open = false
		if !serial_device.dead {
			if serial_device.rx_length != 0 { serial_device.recycle_input() }
			serial_device.send_pending_control()
		}
	}
	serial_lock.release()
}

// Called with serial_lock held; the generation closes the check-to-sleep
// window and the lifecycle of the open description pins `stream`.
fn (mut stream SerialStream) wait_ready(handle voidptr) ? {
	flags := unsafe { &file.Handle(handle) }.flags
	if flags & resource.o_nonblock != 0 {
		serial_lock.release()
		errno.set(errno.eagain)
		return none
	}
	generation := event.generation(mut stream.event)
	serial_lock.release()
	event.await_one_from_generation(mut stream.event, true, generation) or {
		errno.set(proc.interrupted_errno)
		return none
	}
}

fn port_status() int {
	if serial_device.dead { return file.pollerr | file.pollhup }
	if !serial_device.remote_open { return file.pollhup }
	// 0x40 is POLLRDNORM, the same byte readiness as POLLIN here.
	return (if serial_device.rx_length != 0 { file.pollin | 0x40 } else { 0 }) |
		(if serial_device.data_tx.outstanding == 0 && serial_device.reported_open { file.pollout | file.pollwrnorm } else { 0 })
}

fn (mut stream SerialStream) poll_status(_access int) int {
	serial_lock.acquire()
	status := port_status()
	serial_lock.release()
	return status
}

fn (mut stream SerialStream) read(handle voidptr, buffer voidptr, _offset u64, count u64) ?i64 {
	if count == 0 { return 0 }
	for {
		serial_lock.acquire()
		if serial_device.dead || !serial_device.remote_open {
			serial_lock.release()
			return 0
		}
		if serial_device.rx_length != 0 {
			remaining := u64(serial_device.rx_length - serial_device.rx_offset)
			length := if count < remaining { count } else { remaining }
			address := serial_device.data_rx.buffer(0) + serial_device.rx_offset
			unsafe { C.memcpy(buffer, voidptr(address), length) }
			serial_device.rx_offset += u32(length)
			if length == remaining { serial_device.recycle_input() }
			serial_lock.release()
			return i64(length)
		}
		stream.wait_ready(handle)?
	}
	return none
}

fn (mut stream SerialStream) write(handle voidptr, buffer voidptr, _offset u64, count u64) ?i64 {
	if count == 0 { return 0 }
	for {
		serial_lock.acquire()
		if serial_device.dead || !serial_device.remote_open {
			serial_lock.release()
			errno.set(errno.enotconn)
			return none
		}
		if serial_device.data_tx.outstanding == 0 && serial_device.reported_open {
			length := if count < data_capacity { u32(count) } else { data_capacity }
			unsafe { C.memcpy(voidptr(serial_device.data_tx.buffer(0)), buffer, u64(length)) }
			serial_device.data_tx.post(0, length)
			serial_device.transport.notify(serial_device.data_tx.index)
			serial_lock.release()
			return i64(length)
		}
		stream.wait_ready(handle)?
	}
	return none
}

fn (mut stream SerialStream) mmap(_handle voidptr, _page u64, _flags int) voidptr { return 0 }
fn (mut stream SerialStream) grow(_handle voidptr, _size u64) ? { return none }

fn (mut stream SerialStream) ioctl(handle voidptr, request u64, argument voidptr) ?int {
	return resource.default_ioctl(handle, request, argument)
}

fn (mut stream SerialStream) link(_handle voidptr) ? { katomic.inc(mut &stream.stat.nlink) }
fn (mut stream SerialStream) unlink(_handle voidptr) ? { katomic.dec(mut &stream.stat.nlink) }
