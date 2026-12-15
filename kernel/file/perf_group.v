// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module file

import errno
import proc

// Bound the snapshot buffer and the time spent walking a group under the lock.
const perf_software_group_max = 32

fn (this &PerfSoftwareEvent) group_head_locked() &PerfSoftwareEvent {
	return if this.group_leader == unsafe { nil } { unsafe { this } } else { this.group_leader }
}

fn (mut this PerfSoftwareEvent) apply_control_locked(request u64, sample proc.TaskPerfSample) {
	if request == perf_event_ioc_reset {
		this.reset_count = this.running_locked(sample).count
		return
	}
	enable := request == perf_event_ioc_enable
	if enable == this.enabled { return }
	if enable {
		this.started = this.reading(sample)
	} else {
		this.total = this.running_locked(sample)
	}
	// Only leaders have a chain rooted at their next field. Toggle the
	// effective state of enabled members while preserving their own setting.
	if this.group_leader == unsafe { nil } {
		mut member := this.group_next
		for member != unsafe { nil } {
			if member.enabled {
				if enable {
					member.started = member.reading(sample)
				} else {
					member.total = member.running_locked(sample)
				}
			}
			member = member.group_next
		}
	}
	this.enabled = enable
}

fn (mut this PerfSoftwareEvent) remove_from_group_locked() {
	if this.group_leader != unsafe { nil } {
		mut previous := this.group_leader
		for previous.group_next != unsafe { nil } {
			if voidptr(previous.group_next) == voidptr(&this) {
				previous.group_next = this.group_next
				break
			}
			previous = previous.group_next
		}
		return
	}
	if this.group_next == unsafe { nil } { return }
	// The last close of a leader returns its members to independent events.
	// Start the now-ungated members at this boundary if the leader was off.
	sample := this.clock.sample()
	mut member := this.group_next
	for member != unsafe { nil } {
		next := member.group_next
		if !this.enabled && member.enabled { member.started = member.reading(sample) }
		member.group_leader = unsafe { nil }
		member.group_next = unsafe { nil }
		member = next
	}
}

fn install_perf_group_member(mut counter PerfSoftwareEvent, mut leader PerfSoftwareEvent, flags int) ?int {
	mut res := counter.box
	mut member_fd := fd_create_from_resource(mut res, flags)?
	mut installed := false
	defer { if !installed { member_fd.unref() } }
	mut reservation := FdReservation{}
	reservation_ref := unsafe { &reservation }
	reserve_fd(unsafe { nil }, reservation_ref)?
	defer { cancel_fd_reservation(reservation_ref) }

	mut process := reservation.process
	process.fds_lock.acquire()
	defer { process.fds_lock.release() }
	perf_software_lock.acquire()
	defer { perf_software_lock.release() }
	if leader.group_leader != unsafe { nil } { errno.set(errno.einval); return none }
	mut tail := unsafe { &leader }
	mut members := 1
	for tail.group_next != unsafe { nil } {
		tail = tail.group_next
		members++
	}
	if members >= perf_software_group_max { errno.set(errno.enospc); return none }
	// Neither an FD lookup nor a group read can race partial publication.
	number := fdnum_install_reserved_fd_locked(mut process, reservation_ref, member_fd)?
	counter.group_leader = unsafe { &leader }
	if leader.enabled && counter.enabled { counter.started = counter.reading(counter.clock.sample()) }
	tail.group_next = unsafe { &counter }
	installed = true
	return number
}
