// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module fixture

const group_control = u64(1)
const group_read_format = format_group | format_enabled | format_running | format_id | format_lost

struct GroupRetirement {
	fd        i32
	leader_id u64
	member_id u64
mut:
	ready C.pthread_barrier_t
}

fn group_read(fd i32, events int) [12]u64 {
	return group_read_buffer(fd, events, events)
}

fn group_read_buffer(fd i32, events int, buffer_events int) [12]u64 {
	mut result := [12]u64{}
	size := u64(3 + 3 * events) * sizeof(u64)
	buffer_size := u64(3 + 3 * buffer_events) * sizeof(u64)
	read := unsafe { C.read(fd, &result[0], buffer_size) }
	if read < i64(size) || read > i64(buffer_size) || result[0] != u64(events) || result[1] != result[2] {
		C.printf(c'PERF GROUP: fd=%d bytes=%ld/%lu events=%lu/%d enabled=%lu running=%lu\n',
			fd, read, size, result[0], events, result[1], result[2])
		fail(170)
	}
	for event in 0 .. events {
		if unsafe { result[5 + event * 3] } != 0 { fail(171) }
	}
	return result
}

fn event_id(fd i32) u64 {
	mut id := u64(0)
	if unsafe { C.ioctl(fd, ioc_id, &id) } != 0 || id == 0 { fail(172) }
	return id
}

fn dummy_counter() {
	leader_attr := Attr{read_format: group_read_format}
	member_attr := Attr{config: count_dummy, flags: 0, read_format: group_read_format}
	dummy_attr := Attr{config: count_dummy, read_format: group_read_format}
	leader := open_event(unsafe { &leader_attr }, 0, -1, -1, 0)
	if leader < 0 { fail(220) }
	member := open_event(unsafe { &member_attr }, 0, -1, leader, 0)
	if member < 0 { fail(221) }
	// A member FD is a valid perf descriptor. NO_GROUP makes the new event
	// independent even though that FD cannot serve as another group leader.
	independent := open_event(unsafe { &dummy_attr }, 0, -1, member, no_group | cloexec)
	if independent < 0 || C.fcntl(independent, C.F_GETFD) != C.FD_CLOEXEC { fail(222) }
	other := C.open(c'/dev/null', C.O_RDONLY)
	if other < 0 || open_event(unsafe { &dummy_attr }, 0, -1, other, no_group) != -1
		|| errno() != C.EBADF || C.close(other) != 0 { fail(223) }
	period := u64(10000)
	if C.ioctl(independent, ioc_refresh, u64(1)) != -1 || errno() != C.EINVAL
		|| unsafe { C.ioctl(independent, ioc_period, &period) } != -1 || errno() != C.EINVAL
		|| C.ioctl(independent, ioc_period, u64(0)) != -1 || errno() != C.EFAULT { fail(224) }
	do_ioctl(independent, ioc_enable)
	burn()
	do_ioctl(independent, ioc_disable)
	standalone := group_read(independent, 1)
	if standalone[1] < 15000000 || standalone[3] != 0 || standalone[4] != event_id(independent) {
		fail(225)
	}
	stopped_group := group_read(leader, 2)
	if stopped_group[1] != 0 || stopped_group[3] != 0 || stopped_group[6] != 0 { fail(226) }
	do_ioctl(leader, ioc_enable)
	burn()
	do_ioctl(leader, ioc_disable)
	measured := group_read(leader, 2)
	if measured[3] < 15000000 || measured[6] != 0 || measured[7] != event_id(member)
		|| group_read(independent, 1) != standalone { fail(227) }
	do_ioctl(independent, ioc_reset)
	if group_read(independent, 1) != standalone || C.close(independent) != 0
		|| C.close(member) != 0 || C.close(leader) != 0 { fail(228) }
	C.puts(c'PERF SOFTWARE EVENTS: PASS DUMMY AND INDEPENDENT OPEN')
}

fn counter_groups(linux bool) {
	lead_attr := Attr{read_format: group_read_format}
	switch_attr := Attr{config: count_context_switches, flags: 0, read_format: group_read_format}
	leader := open_event(unsafe { &lead_attr }, 0, -1, -1, 0)
	if leader < 0 { fail(173) }
	first := open_event(unsafe { &switch_attr }, 0, -1, leader, 0)
	second := open_event(unsafe { &lead_attr }, 0, -1, leader, 0)
	if first < 0 || second < 0 { fail(174) }
	lead_id := event_id(leader)
	first_id := event_id(first)
	second_id := event_id(second)
	if lead_id == first_id || first_id == second_id || lead_id == second_id { fail(175) }
	if open_event(unsafe { &lead_attr }, 0, -1, first, 0) != -1 || errno() != C.EINVAL { fail(176) }
	other := C.open(c'/dev/null', C.O_RDONLY)
	if other < 0 || open_event(unsafe { &lead_attr }, 0, -1, other, 0) != -1
		|| errno() != C.EBADF || C.close(other) != 0 { fail(200) }
	child := C.fork()
	if child < 0 { fail(177) }
	if child == 0 {
		if open_event(unsafe { &lead_attr }, 0, -1, leader, 0) != -1 || errno() != C.EINVAL { fail(178) }
		C._exit(0)
	}
	if !wait_ok(child) { fail(179) }
	mut short := [u64(17), 18, 19]!
	if unsafe { C.read(leader, &short[0], sizeof(short)) } != -1 || errno() != C.ENOSPC
		|| short[0] != 17 { fail(180) }
	off := group_read(leader, 3)
	if off[1] != 0 || off[3] != 0 || off[6] != 0 || off[9] != 0 || off[4] != lead_id
		|| off[7] != first_id || off[10] != second_id { fail(181) }
	do_ioctl(leader, ioc_enable)
	burn()
	C.usleep(10000)
	do_ioctl(leader, ioc_disable)
	measured := group_read(leader, 3)
	from_member := group_read(first, 3)
	if measured[3] < 15000000 || measured[6] == 0 || measured[9] != 0
		|| measured[1] < 15000000 || from_member != measured { fail(182) }
	if C.ioctl(second, ioc_reset, group_control) != 0 { fail(183) }
	reset := group_read(leader, 3)
	if reset[1] != measured[1] || reset[3] != 0 || reset[6] != 0 || reset[9] != 0 { fail(184) }
	if C.ioctl(second, ioc_enable, group_control) != 0 { fail(185) }
	burn()
	C.usleep(10000)
	if C.ioctl(first, ioc_disable, group_control) != 0 { fail(186) }
	all := group_read(second, 3)
	if all[1] <= reset[1] || all[3] < 15000000 || all[6] == 0 || all[9] < 15000000 { fail(187) }
	duplicate := C.dup(leader)
	if duplicate < 0 || C.close(leader) != 0 || group_read(duplicate, 3) != all
		|| C.close(first) != 0 { fail(188) }
	shrunk := group_read(duplicate, 2)
	if shrunk[4] != lead_id || shrunk[7] != second_id || C.close(duplicate) != 0 { fail(189) }
	// Linux 6.8 may retain the old buffer size after promoting a sibling.
	buffer_events := if linux { 3 } else { 1 }
	independent := group_read_buffer(second, 1, buffer_events)
	if independent[4] != second_id || independent[3] != all[9] { fail(190) }
	do_ioctl(second, ioc_enable)
	burn()
	do_ioctl(second, ioc_disable)
	if group_read_buffer(second, 1, buffer_events)[3] < independent[3] + 15000000
		|| C.close(second) != 0 { fail(191) }
	if !linux { group_capacity(lead_attr) }
	group_retirement(lead_attr, buffer_events)
	C.puts(c'PERF SOFTWARE EVENTS: PASS GROUPS')
}

fn read_groups_during_close(context voidptr) voidptr {
	mut group := unsafe { &GroupRetirement(context) }
	if group_read(group.fd, 2)[7] != group.member_id { fail(203) }
	unsafe { C.pthread_barrier_wait(&group.ready) }
	for _ in 0 .. 128 {
		mut values := [9]u64{}
		read := unsafe { C.read(group.fd, &values[0], sizeof(values)) }
		match values[0] {
			1 {
				if read < 48 || read > i64(sizeof(values)) || values[4] != group.member_id { fail(204) }
			}
			2 {
				if read != i64(sizeof(values)) || values[4] != group.leader_id
					|| values[7] != group.member_id { fail(205) }
			}
			else { fail(206) }
		}
	}
	return unsafe { nil }
}

fn group_retirement(attr Attr, buffer_events int) {
	leader := open_event(unsafe { &attr }, 0, -1, -1, 0)
	if leader < 0 { fail(207) }
	member := open_event(unsafe { &attr }, 0, -1, leader, 0)
	if member < 0 { fail(208) }
	mut group := GroupRetirement{fd: member, leader_id: event_id(leader), member_id: event_id(member)}
	mut reader := C.pthread_t{}
	unsafe {
		if C.pthread_barrier_init(&group.ready, nil, 2) != 0
			|| C.pthread_create(&reader, nil, read_groups_during_close, &group) != 0 { fail(209) }
		C.pthread_barrier_wait(&group.ready)
		if C.close(leader) != 0 || C.pthread_join(reader, nil) != 0
			|| C.pthread_barrier_destroy(&group.ready) != 0 { fail(210) }
	}
	if group_read_buffer(member, 1, buffer_events)[4] != group.member_id || C.close(member) != 0 { fail(211) }
}

fn group_capacity(attr Attr) {
	mut fds := [32]i32{}
	fds[0] = open_event(unsafe { &attr }, 0, -1, -1, 0)
	if fds[0] < 0 { fail(192) }
	for index in 1 .. fds.len {
		fd := open_event(unsafe { &attr }, 0, -1, fds[0], 0)
		if fd < 0 { fail(193) }
		unsafe { fds[index] = fd }
	}
	mut values := [99]u64{}
	if unsafe { C.read(fds[0], &values[0], sizeof(values)) } != i64(sizeof(values))
		|| values[0] != u64(fds.len) || values[97] != event_id(fds[31]) || values[98] != 0 { fail(202) }
	if open_event(unsafe { &attr }, 0, -1, fds[0], 0) != -1 || errno() != C.ENOSPC
		|| C.close(fds[1]) != 0 { fail(194) }
	replacement := open_event(unsafe { &attr }, 0, -1, fds[0], 0)
	if replacement < 0 || C.close(replacement) != 0 || C.close(fds[0]) != 0 { fail(195) }
	for index in 2 .. fds.len {
		if C.close(unsafe { fds[index] }) != 0 { fail(196) }
	}
}

fn group_churn(count int) {
	attr := Attr{read_format: group_read_format}
	dummy_attr := Attr{config: count_dummy, read_format: group_read_format}
	for index in 0 .. count {
		leader := open_event(unsafe { &attr }, 0, -1, -1, 0)
		if leader < 0 { fail(197) }
		member := open_event(unsafe { &attr }, 0, -1, leader, 0)
		if member < 0 || C.ioctl(leader, ioc_enable, group_control) != 0 { fail(198) }
		independent := open_event(unsafe { &dummy_attr }, 0, -1, member, no_group)
		if independent < 0 || group_read(member, 2)[4] == 0
			|| group_read(independent, 1)[3] != 0 || C.close(independent) != 0 { fail(201) }
		first := if index % 2 == 0 { leader } else { member }
		last := if first == leader { member } else { leader }
		if C.close(first) != 0 || C.close(last) != 0 { fail(199) }
	}
}
