// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module fs

import lib
import proc
import resource
import stat

const core_name = 'core'

// Run in the teardown owner's original filesystem and credentials. Reserve
// both the directory and its mount route for creation and failure cleanup.
pub fn write_userspace_core(data voidptr, size u64) bool {
	mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	vfs_lock.acquire()
	parent := parent_and_mount_for(at_fdcwd, core_name, mount) or {
		vfs_lock.release()
		return false
	}
	writer := retain_mount_writer(mount) or {
		vfs_lock.release()
		return false
	}
	defer { release_mount_writer(writer) }
	mut node := internal_create_resolved_locked(parent, core_name, stat.ifreg | 0o600,
		proc.policy_create | proc.policy_write, false, mount, 0, false, true, 0) or {
		vfs_lock.release()
		return false
	}
	retain_handle_node(voidptr(parent))
	retain_handle_node(voidptr(node))
	vfs_lock.release()
	defer {
		release_handle_node(voidptr(node))
		release_handle_node(voidptr(parent))
	}
	mut completed := false
	defer {
		if !completed {
			vfs_lock.acquire()
			unlink_on_mount_locked(parent, core_name, false, mount, true, node) or {}
			vfs_lock.release()
		}
	}
	mut fd := fd_create_from_node(mut node, resource.o_wronly | resource.o_dsync, mount, true) or {
		return false
	}
	defer { fd.unref() }
	written, failure := write_pinned_descriptor(mut fd, data, size, false)
	completed = failure == 0 && written == size
	return completed
}
