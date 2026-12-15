// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module fs

import errno
import file
import katomic
import kbudget
import memory
import proc
import resource
import stat

pub const cgroup_device_max_attached = 64
pub const cgroup_device_max_effective = (cgroup_hierarchy_max_depth + 1) * cgroup_device_max_attached
const device_mknod = u32(1)
const device_read = u32(2)
const device_write = u32(4)
const device_block = u32(1)
const device_char = u32(2)

struct CGroupDeviceAttachment {
mut:
	program &CGroupDeviceProgram = unsafe { nil }
	next &CGroupDeviceAttachment = unsafe { nil }
	charge kbudget.Charge
}

// The tree lock serializes membership changes, publication, removal and
// policy evaluation. The counter avoids that lock while no policy is active.
__global (
	cgroup_device_attached u64
)

fn cgroup_device_target(fd &file.FD) ?&CGroup {
	handle := fd.handle
	if handle.node == unsafe { nil } {
		errno.set(errno.ebadf)
		return none
	}
	node := unsafe { &VFSNode(handle.node) }
	mut object := node.resource
	if object == unsafe { nil } || !stat.isdir(object.stat.mode) {
		errno.set(errno.ebadf)
		return none
	}
	if mut object is CGroupResource {
		if object.group != unsafe { nil } { return unsafe { object.group } }
	}
	errno.set(errno.ebadf)
	return none
}

fn active_cgroup_device_target(group &CGroup) ? {
	if group.removed { errno.set(errno.enoent); return none }
}

fn release_device_attachment(link &CGroupDeviceAttachment) {
	kbudget.release(link.charge)
	memory.free(link)
}

fn release_device_program(program &CGroupDeviceProgram) {
	mut box := program.box
	resource.release_resource(mut box)
}

pub fn attach_cgroup_device_program(target int, program int, replace int) ? {
	mut target_fd := file.fd_from_fdnum(unsafe { nil }, target)?
	defer { target_fd.unref() }
	mut group := cgroup_device_target(target_fd)?
	mut program_fd := file.fd_from_fdnum(unsafe { nil }, program)?
	defer { program_fd.unref() }
	program_object := cgroup_device_program_from_fd(program_fd)?
	if replace >= 0 {
		mut old_fd := file.fd_from_fdnum(unsafe { nil }, replace)?
		defer { old_fd.unref() }
		old_program := cgroup_device_program_from_fd(old_fd)?
		replace_cgroup_device_program(group, program_object, old_program)?
		return
	}

	charge := proc.reserve_kernel(.file, 128)?
	address := memory.malloc_packed_fallible(sizeof(CGroupDeviceAttachment))
	if address == unsafe { nil } {
		kbudget.release(charge)
		errno.set(errno.enomem)
		return none
	}
	mut attachment := unsafe { &CGroupDeviceAttachment(address) }
	unsafe { *attachment = CGroupDeviceAttachment{program: program_object, charge: charge} }
	mut published := false
	defer { if !published { release_device_attachment(attachment) } }

	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	active_cgroup_device_target(group)?
	if group.device_program_count >= cgroup_device_max_attached {
		errno.set(errno.e2big)
		return none
	}
	mut slot := unsafe { &group.device_programs }
	for unsafe { *slot } != unsafe { nil } {
		mut existing := unsafe { *slot }
		if voidptr(existing.program) == voidptr(program_object) {
			errno.set(errno.eexist)
			return none
		}
		slot = unsafe { &existing.next }
	}
	mut box := program_object.box
	resource.retain_resource(mut box)
	unsafe { *slot = attachment }
	group.device_program_count++
	katomic.inc(mut &cgroup_device_attached)
	published = true
}

fn replace_cgroup_device_program(group &CGroup, program &CGroupDeviceProgram,
	old &CGroupDeviceProgram) ? {
	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	active_cgroup_device_target(group)?
	mut link := group.device_programs
	mut replacement := unsafe { &CGroupDeviceAttachment(nil) }
	for link != unsafe { nil } {
		if voidptr(link.program) == voidptr(program) {
			errno.set(errno.eexist)
			return none
		}
		if voidptr(link.program) == voidptr(old) { replacement = link }
		link = link.next
	}
	if replacement == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	mut box := program.box
	resource.retain_resource(mut box)
	replacement.program = unsafe { program }
	release_device_program(old)
}

pub fn detach_cgroup_device_program(target int, program int) ? {
	mut target_fd := file.fd_from_fdnum(unsafe { nil }, target)?
	defer { target_fd.unref() }
	mut group := cgroup_device_target(target_fd)?
	mut program_fd := file.fd_from_fdnum(unsafe { nil }, program)?
	defer { program_fd.unref() }
	program_object := cgroup_device_program_from_fd(program_fd)?

	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	active_cgroup_device_target(group)?
	mut slot := unsafe { &group.device_programs }
	for unsafe { *slot } != unsafe { nil } {
		mut existing := unsafe { *slot }
		if voidptr(existing.program) == voidptr(program_object) {
			unsafe { *slot = existing.next }
			group.device_program_count--
			katomic.dec(mut &cgroup_device_attached)
			release_device_program(existing.program)
			release_device_attachment(existing)
			return
		}
		slot = unsafe { &existing.next }
	}
	errno.set(errno.enoent)
	return none
}

// Called under the hierarchy lock once the group can no longer admit tasks.
fn clear_cgroup_device_programs(mut group CGroup) {
	mut link := group.device_programs
	for link != unsafe { nil } {
		next := link.next
		katomic.dec(mut &cgroup_device_attached)
		release_device_program(link.program)
		release_device_attachment(link)
		link = next
	}
	group.device_programs = unsafe { nil }
	group.device_program_count = 0
}

pub fn query_cgroup_device_programs(target int, effective bool, ids &u32, capacity u32) ?(u32, u32) {
	mut fd := file.fd_from_fdnum(unsafe { nil }, target)?
	defer { fd.unref() }
	mut group := cgroup_device_target(fd)?
	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	active_cgroup_device_target(group)?
	flags := if !effective && group.device_program_count != 0 { u32(2) } else { u32(0) }
	mut count := u32(0)
	for group != unsafe { nil } {
		mut link := group.device_programs
		for link != unsafe { nil } {
			if count < capacity { unsafe { ids[count] = link.program.id } }
			count++
			link = link.next
		}
		if !effective { break }
		group = group.parent
	}
	return count, flags
}

fn cgroup_device_context(mode u32, number u64, access u32) CGroupDeviceContext {
	kind := if stat.ischr(mode) { device_char } else { device_block }
	return CGroupDeviceContext{
		access_type: (access << 16) | kind
		major: u32(((number >> 8) & 0xfff) | ((number >> 32) & 0xfffff000))
		minor: u32((number & 0xff) | ((number >> 12) & 0xffffff00))
	}
}

fn cgroup_device_permits_locked(group &CGroup, context CGroupDeviceContext) bool {
	mut current := unsafe { group }
	for current != unsafe { nil } {
		mut link := current.device_programs
		for link != unsafe { nil } {
			if !link.program.permits(context) { return false }
			link = link.next
		}
		current = current.parent
	}
	return true
}

fn cgroup_device_mknod_permitted(mode u32, number u64) bool {
	if katomic.load(&cgroup_device_attached) == 0 { return true }
	process := proc.current_thread().process
	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	return cgroup_device_permits_locked(cgroup_of_process(process),
		cgroup_device_context(mode, number, device_mknod))
}

fn cgroup_device_open_permitted(mut file_resource resource.Resource, flags int) bool {
	if flags & resource.o_path != 0 || !(stat.ischr(file_resource.stat.mode) || stat.isblk(file_resource.stat.mode))
		|| katomic.load(&cgroup_device_attached) == 0 { return true }
	mut access := match flags & resource.o_accmode {
		resource.o_rdonly { device_read }
		resource.o_wronly { device_write }
		else { device_read | device_write }
	}
	if flags & resource.o_trunc != 0 { access |= device_write }
	process := proc.current_thread().process
	cgroup_hierarchy_lock.acquire()
	defer { cgroup_hierarchy_lock.release() }
	group := cgroup_of_process(process)
	presented := cgroup_device_context(file_resource.stat.mode, file_resource.stat.rdev, access)
	if !cgroup_device_permits_locked(group, presented) { return false }
	// mknod aliases can forward to a real device with a different identity.
	// Check both so admitting the alias cannot admit a blocked host device.
	if mut file_resource is MknodDeviceResource {
		backing := file_resource.backing.stat
		actual := cgroup_device_context(backing.mode, backing.rdev, access)
		if actual != presented { return cgroup_device_permits_locked(group, actual) }
	}
	return true
}
