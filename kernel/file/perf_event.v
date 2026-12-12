// SPDX-License-Identifier: GPL-2.0-or-later
module file

import errno
import event.eventstruct
import katomic
import kbudget
import klock
import memory
import proc
import resource
import stat
import usercopy

const perf_type_software = u32(1)
const perf_count_sw_cpu_clock = u64(0)
const perf_count_sw_task_clock = u64(1)
const perf_count_sw_page_faults = u64(2)
const perf_count_sw_context_switches = u64(3)
const perf_count_sw_cpu_migrations = u64(4)
const perf_count_sw_minor_faults = u64(5)
const perf_count_sw_major_faults = u64(6)
const perf_count_sw_dummy = u64(9)
const perf_attr_version_zero = u32(64)
const perf_attr_supported_size = u32(128)
const perf_attr_disabled = u8(1)
const perf_format_time_enabled = u64(1 << 0)
const perf_format_time_running = u64(1 << 1)
const perf_format_id = u64(1 << 2)
const perf_format_group = u64(1 << 3)
const perf_format_lost = u64(1 << 4)
const perf_software_formats = perf_format_time_enabled | perf_format_time_running | perf_format_id | perf_format_group | perf_format_lost

const perf_flag_fd_no_group = u64(1 << 0)
const perf_flag_fd_cloexec = u64(1 << 3)
const perf_open_flags = u64(0xf)
const perf_event_ioc_enable = u64(0x2400)
const perf_event_ioc_disable = u64(0x2401)
const perf_event_ioc_refresh = u64(0x2402)
const perf_event_ioc_reset = u64(0x2403)
const perf_event_ioc_period = u64(0x40082404)
const perf_event_ioc_id = u64(0x80082407)
const perf_ioc_flag_group = u64(1)

__global next_perf_event_id u64
// Accounting changes and borrowed links use the same lock. An FD-table
// operation may acquire it, so never acquire an FD-table lock while holding it.
__global perf_software_lock klock.Lock

struct PerfSoftwareAttr {
	disabled    bool
	read_format u64
	config      u64
}

struct PerfSoftwareReading {
	count      u64
	elapsed_ns u64
}

struct PerfSoftwareEvent {
	id          u64
	read_format u64
	config      u64
mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool

	clock        &proc.TaskPerfClock = unsafe { nil }
	charge       kbudget.Charge
	box          &resource.Resource = unsafe { nil }
	group_leader &PerfSoftwareEvent = unsafe { nil }
	group_next   &PerfSoftwareEvent = unsafe { nil }
	enabled      bool
	started      PerfSoftwareReading
	total        PerfSoftwareReading
	reset_count  u64
}

fn (this &PerfSoftwareEvent) running_locked(sample proc.TaskPerfSample) PerfSoftwareReading {
	if !this.enabled || (this.group_leader != unsafe { nil } && !this.group_leader.enabled) {
		return this.total
	}
	now := this.reading(sample)
	interval_ns := if now.elapsed_ns >= this.started.elapsed_ns {
		now.elapsed_ns - this.started.elapsed_ns
	} else {
		u64(0)
	}
	interval_count := if this.config in [perf_count_sw_cpu_clock, perf_count_sw_task_clock]! {
		interval_ns
	} else {
		now.count - this.started.count
	}
	return PerfSoftwareReading{
		count: this.total.count + interval_count
		elapsed_ns: this.total.elapsed_ns + interval_ns
	}
}

fn (this &PerfSoftwareEvent) reading(sample proc.TaskPerfSample) PerfSoftwareReading {
	count := match this.config {
		perf_count_sw_page_faults { sample.page_faults }
		perf_count_sw_context_switches { sample.switches }
		perf_count_sw_cpu_migrations { sample.migrations }
		perf_count_sw_minor_faults { sample.minor_faults }
		perf_count_sw_major_faults { sample.major_faults }
		perf_count_sw_dummy { u64(0) }
		else { sample.elapsed_ns }
	}
	return PerfSoftwareReading{count: count, elapsed_ns: sample.elapsed_ns}
}

fn perf_time_fields(values &u64, start int, format u64, elapsed u64) int {
	mut next := start
	for flag in [perf_format_time_enabled, perf_format_time_running]! {
		if format & flag != 0 {
			unsafe { values[next] = elapsed }
			next++
		}
	}
	return next
}

fn perf_read_extras(values &u64, start int, format u64, id u64) int {
	mut next := start
	unsafe {
		if format & perf_format_id != 0 {
			values[next] = id
			next++
		}
		if format & perf_format_lost != 0 {
			values[next] = 0
			next++
		}
	}
	return next
}

fn (this &PerfSoftwareEvent) read_locked(values &u64) int {
	format := this.read_format
	if format & perf_format_group == 0 {
		running := if this.enabled { this.running_locked(this.clock.sample()) } else { this.total }
		unsafe { values[0] = running.count - this.reset_count }
		return perf_read_extras(values, perf_time_fields(values, 1, format, running.elapsed_ns), format, this.id)
	}
	sample := this.clock.sample()
	leader := this.group_head_locked()
	mut words := perf_time_fields(values, 1, format, leader.running_locked(sample).elapsed_ns)
	mut member := leader
	mut events := u64(0)
	for member != unsafe { nil } {
		unsafe { values[words] = member.running_locked(sample).count - member.reset_count }
		words = perf_read_extras(values, words + 1, format, member.id)
		events++
		member = member.group_next
	}
	unsafe { values[0] = events }
	return words
}

fn (mut this PerfSoftwareEvent) read(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	max_words := if this.read_format & perf_format_group != 0 { 3 + 3 * perf_software_group_max } else { 5 }
	values := unsafe { &u64(C.vinix_stack_alloc(max_words * sizeof(u64))) }
	perf_software_lock.acquire()
	words := this.read_locked(values)
	perf_software_lock.release()
	size := u64(words) * sizeof(u64)
	if count < size { errno.set(errno.enospc); return none }
	if buf == unsafe { nil } { errno.set(errno.efault); return none }
	unsafe { C.memcpy(buf, values, size) }
	return i64(size)
}

fn (mut this PerfSoftwareEvent) ioctl(handle voidptr, request u64, argument voidptr) ?int {
	if request == perf_event_ioc_id {
		if !usercopy.copy_to_user(u64(argument), unsafe { &this.id }, sizeof(u64)) {
			errno.set(errno.efault)
			return none
		}
		return 0
	}
	// Period is a pointer argument even for a counting event. Linux reads it
	// before checking whether the event supports sampling.
	if request == perf_event_ioc_period {
		period := unsafe { C.vinix_stack_alloc(sizeof(u64)) }
		if !usercopy.copy_from_user(period, u64(argument), sizeof(u64)) {
			errno.set(errno.efault)
			return none
		}
	}
	if request in [perf_event_ioc_refresh, perf_event_ioc_period]! {
		errno.set(errno.einval)
		return none
	}
	if request !in [perf_event_ioc_enable, perf_event_ioc_disable, perf_event_ioc_reset]! {
		return resource.default_ioctl(handle, request, argument)
	}
	perf_software_lock.acquire()
	defer { perf_software_lock.release() }
	sample := this.clock.sample()
	if u64(argument) & perf_ioc_flag_group == 0 {
		this.apply_control_locked(request, sample)
	} else {
		mut member := this.group_head_locked()
		for member != unsafe { nil } {
			member.apply_control_locked(request, sample)
			member = member.group_next
		}
	}
	return 0
}

fn (mut this PerfSoftwareEvent) unref(_handle voidptr) ? {
	if katomic.dec(mut &this.refcount) { return }
	perf_software_lock.acquire()
	this.remove_from_group_locked()
	perf_software_lock.release()
	this.clock.release()
	kbudget.release(this.charge)
	unsafe {
		free(voidptr(this.box))
		free(voidptr(this))
	}
}

fn (mut this PerfSoftwareEvent) write(_handle voidptr, _buf voidptr, _loc u64, _count u64) ?i64 {
	errno.set(errno.ebadf)
	return none
}

fn (mut this PerfSoftwareEvent) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

fn (mut this PerfSoftwareEvent) grow(_handle voidptr, _size u64) ? { errno.set(errno.einval); return none }
fn (mut this PerfSoftwareEvent) link(_handle voidptr) ? { errno.set(errno.eperm); return none }
fn (mut this PerfSoftwareEvent) unlink(_handle voidptr) ? { errno.set(errno.eperm); return none }

fn perf_attr_size_error(address u64) {
	size := perf_attr_supported_size
	if !usercopy.copy_to_user(address + 4, unsafe { voidptr(&size) }, sizeof(u32)) {
		errno.set(errno.efault)
		return
	}
	errno.set(errno.e2big)
}

// Copy a bounded versioned UAPI prefix. A declared extension must be zero
// unless it is supported, including bytes after the last known ABI field.
fn perf_software_attr(address u64) ?PerfSoftwareAttr {
	mut header := unsafe { &u32(C.vinix_stack_alloc(2 * sizeof(u32))) }
	if !usercopy.copy_from_user(header, address, 2 * sizeof(u32)) {
		errno.set(errno.efault)
		return none
	}
	declared := unsafe { header[1] }
	size := if declared == 0 { perf_attr_version_zero } else { declared }
	if size < perf_attr_version_zero || u64(size) > memory.page_size {
		perf_attr_size_error(address)
		return none
	}
	if !usercopy.user_range(address, u64(size)) { errno.set(errno.efault); return none }
	attr := unsafe { &u8(C.vinix_stack_alloc(u64(perf_attr_supported_size))) }
	known := if size < perf_attr_supported_size { size } else { perf_attr_supported_size }
	if !usercopy.copy_from_user(attr, address, u64(known)) { errno.set(errno.efault); return none }
	if size > known {
		// Scan the tail in bounded chunks without allocating user-sized scratch.
		tail := unsafe { &u8(C.vinix_stack_alloc(64)) }
		mut offset := known
		for offset < size {
			count := if size - offset < 64 { size - offset } else { u32(64) }
			if !usercopy.copy_from_user(tail, address + u64(offset), u64(count)) {
				errno.set(errno.efault)
				return none
			}
			for i in 0 .. count {
				if unsafe { tail[i] } != 0 {
					perf_attr_size_error(address)
					return none
				}
			}
			offset += count
		}
	}
	config := unsafe { *&u64(attr + 8) }
	if unsafe { *&u32(attr) != perf_type_software }
		|| config !in [perf_count_sw_cpu_clock, perf_count_sw_task_clock, perf_count_sw_page_faults,
			perf_count_sw_context_switches, perf_count_sw_cpu_migrations, perf_count_sw_minor_faults,
			perf_count_sw_major_faults, perf_count_sw_dummy]! {
		errno.set(errno.enoent)
		return none
	}
	read_format := unsafe { *&u64(attr + 32) }
	if read_format & ~perf_software_formats != 0 { errno.set(errno.eopnotsupp); return none }
	for i in 16 .. known {
		if i >= 32 && i < 40 { continue }
		byte := unsafe { attr[i] }
		allowed := if i == 40 { perf_attr_disabled } else { u8(0) }
		if byte & ~allowed != 0 { errno.set(errno.eopnotsupp); return none }
	}
	return PerfSoftwareAttr{
		disabled: unsafe { attr[40] & perf_attr_disabled != 0 }
		read_format: read_format
		config: config
	}
}

pub fn syscall_perf_event_open(_ voidptr, attr u64, pid i32, cpu i32, group i32, flags u64) (u64, u64) {
	if flags & ~perf_open_flags != 0 { return errno.err, errno.einval }
	settings := perf_software_attr(attr) or { return errno.err, errno.get() }
	if cpu < -1 || (pid == -1 && cpu == -1) { return errno.err, errno.einval }
	if pid < -1 { return errno.err, errno.esrch }
	if cpu != -1 || flags & ~(perf_flag_fd_cloexec | perf_flag_fd_no_group) != 0 {
		return errno.err, errno.eopnotsupp
	}
	if pid != 0 && int(pid) != proc.own_tid(proc.current_thread()) { return errno.err, errno.eacces }
	if group < -1 { return errno.err, errno.ebadf }
	mut group_ref := &FD(unsafe { nil })
	if group >= 0 { group_ref = fd_from_fdnum(unsafe { nil }, int(group)) or { return errno.err, errno.get() } }
	defer { if group_ref != unsafe { nil } { group_ref.unref() } }
	mut leader := &PerfSoftwareEvent(unsafe { nil })
	if group_ref != unsafe { nil } {
		mut member_resource := group_ref.handle.resource
		if mut member_resource is PerfSoftwareEvent {
			if flags & perf_flag_fd_no_group == 0 { leader = member_resource }
		} else {
			return errno.err, errno.ebadf
		}
	}
	charge := proc.reserve_kernel(.file, 768) or { return errno.err, errno.get() }
	mut clock := proc.retain_current_task_perf_clock() or {
		kbudget.release(charge)
		return errno.err, errno.get()
	}
	if leader != unsafe { nil } && leader.clock != clock {
		clock.release()
		kbudget.release(charge)
		return errno.err, errno.einval
	}
	mut counter := &PerfSoftwareEvent{
		id: katomic.inc(mut &next_perf_event_id) + 1
		read_format: settings.read_format
		config: settings.config
		clock: clock
		charge: charge
		enabled: !settings.disabled
	} @[freed]
	if counter.enabled && leader == unsafe { nil } { counter.started = counter.reading(clock.sample()) }
	counter.stat.mode = stat.ifchr | 0o600
	counter.stat.blksize = 8
	counter.box = &resource.Resource(unsafe { counter }) @[freed]
	open_flags := if flags & perf_flag_fd_cloexec != 0 { resource.o_cloexec } else { resource.o_rdonly }
	mut res := counter.box
	fd := if leader == unsafe { nil } {
		fdnum_create_from_resource(unsafe { nil }, mut res, open_flags, 0, false) or { return errno.err, errno.get() }
	} else {
		install_perf_group_member(mut counter, mut leader, open_flags) or { return errno.err, errno.get() }
	}
	return u64(fd), 0
}
