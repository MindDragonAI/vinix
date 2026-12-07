// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.workflowcore

const files_volume_action_prefix = 'files.volume.'
const files_action_refresh_volumes = 'files.volumes.refresh'

struct FilesVolume {
	path            string
	label           string
	action          string
	device          u64
	inode           u64
	network         bool
	removable       bool
	show_in_sidebar bool
}

fn (mut a FilesContextApp) clear_volumes() {
	for volume in a.files.volumes {
		unsafe { volume.path.free(); volume.label.free(); volume.action.free() }
	}
	a.files.volumes.clear()
}

fn (mut a FilesContextApp) refresh_volumes() {
	a.refresh_volumes_from('/proc/mounts')
}

fn (mut a FilesContextApp) refresh_volumes_from(mounts_path string) {
	a.clear_volumes()
	mut inventory := DiskUtilityApp{}
	// The raw collector expects typed backing arrays, as refresh_sources does.
	inventory.prepare_snapshot()
	inventory.collect_mounts(mounts_path)
	defer { inventory.close_app() }
	if a.files.volumes.cap == 0 {
		a.files.volumes = []FilesVolume{cap: inventory.mounts.len}
		unsafe { a.files.volumes.flags |= .noslices }
	}
	for mount in inventory.mounts {
		if mount.filesystem in ['proc', 'sysfs', 'devtmpfs', 'devpts', 'cgroup', 'cgroup2']! { continue }
		if a.files.volumes.any(it.path == mount.target) { continue }
		info := workflowcore.identify(mount.target) or { continue }
		if !info.directory() { continue }
		network := mount.filesystem in ['nfs', 'nfs4', 'cifs', 'smb3', 'sshfs', 'fuse.sshfs', '9p']!
		removable := mount.target.starts_with('/media/') || mount.target.starts_with('/mnt/') || mount.target.starts_with('/run/media/')
		index := a.files.volumes.len.str()
		name_start := (mount.target.last_index('/') or { -1 }) + 1
		a.files.volumes << FilesVolume{
			path: mount.target.clone()
			label: if name_start < mount.target.len { mount.target[name_start..] } else { mount.target.clone() }
			action: files_volume_action_prefix + index
			device: info.device
			inode: info.inode
			network: network
			removable: removable
			// Computer already represents /. Hide virtual system mounts in the
			// sidebar while retaining their roots for path and Trash lookup.
			show_in_sidebar: mount.target != '/' && (removable || (mount.filesystem != 'tmpfs'
				&& !file_context_path_inside(mount.target, '/run')))
		}
		unsafe { index.free() }
	}
}

fn files_volume_trash(root string) FilesTrash {
	mut trash := FilesTrash{home: reminders_canonical_home(root), home_alias: root.clone()}
	uid := C.getuid().str()
	trash.store_name = '.vinix-trash-${uid}'
	unsafe { uid.free() }
	trash.home_fd = C.open(&char(trash.home.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC | C.O_NOFOLLOW, 0)
	if trash.home_fd < 0 { trash.status = 'files.trash.unavailable' }
	return trash
}

// Choose the longest live mount root, so nested/remounted devices never fall
// back to a different volume's Trash. Home remains compatible with old records.
fn (mut a FilesContextApp) trash_for_path(path string) {
	home := if desktop_user_home.len > 0 { desktop_user_home } else { desktop_home }
	mut root := home
	if !file_context_path_inside(path, home) {
		a.refresh_volumes()
		root = ''
		for volume in a.files.volumes {
			if file_context_path_inside(path, volume.path) && volume.path.len > root.len { root = volume.path }
		}
		if root == '' { a.trash.status = 'files.trash.unavailable'; return }
	} else {
		// A removable mount beneath Home still owns its own Trash.
		a.refresh_volumes()
		for volume in a.files.volumes {
			if volume.path.len > home.len && file_context_path_inside(path, volume.path) && volume.path.len > root.len { root = volume.path }
		}
	}
	if a.trash.home_alias == root && a.trash.home_fd >= 0 { return }
	owned := root.clone()
	a.trash.close()
	a.trash = if owned == home { files_trash_new(owned) } else { files_volume_trash(owned) }
	unsafe { owned.free() }
}

fn (mut a FilesContextApp) open_volume(action string) {
	for volume in a.files.volumes {
		if volume.action != action { continue }
		if current := workflowcore.identify(volume.path) {
			if current.device == volume.device && current.inode == volume.inode && current.directory() {
				a.files.note_location()
				a.files.navigate_to(volume.path)
				a.clear_context_path()
				if a.files.current_path() != a.selection_directory { a.clear_selection_paths() }
				return
			}
		}
		message := tr_fill('files.cannot_open', volume.path)
		a.operation_error(message)
		unsafe { message.free() }
		a.refresh_volumes()
		return
	}
}
