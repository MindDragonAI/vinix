// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import ui

fn files_sidebar_find(element ui.Element, action string) ?ui.Element {
	if element.id == action {
		return element
	}
	for child in element.children {
		if found := files_sidebar_find(child, action) {
			return found
		}
	}
	return none
}

fn test_files_sidebar_locations_and_navigation_in_both_views() {
	root := os.join_path(os.temp_dir(), 'vinix-files-sidebar-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'child')) or { panic(err) }
	defer { os.rmdir_all(root) or {} }

	desktop_use_user_home(root.clone())
	assert files_locations.len == 7
	mut app := FileBrowserApp{}
	app.browser.read(root.clone())
	assert app.browser.error == ''
	list := app.build(ui.rect(0, 0, 700, 400))!
	for location in files_locations {
		assert files_sidebar_find(list, location.action) != none
	}
	row := files_sidebar_find(list, app.browser.entries[0].row_action) or { panic('missing file row') }
	assert int(row.frame.x) == files_sidebar_width()
	free_tree(list)

	app.set_view_mode(.columns)
	columns := app.build(ui.rect(0, 0, 700, 400))!
	assert app.viewport_width == 700 - files_sidebar_width()
	assert app.column_width >= files_column_min_width
	assert files_sidebar_find(columns, 'files.location.downloads') != none
	column_row := files_sidebar_find(columns, app.columns.last().browser.entries[0].row_action) or {
		panic('missing column row')
	}
	assert int(column_row.frame.x) >= files_sidebar_width()
	free_tree(columns)

	app.handle('files.location.home')!
	assert app.current_path() == root
	app.handle('files.location.computer')!
	assert app.current_path() == '/'
	assert app.columns.len == 1
	selected := app.build(ui.rect(0, 0, 700, 400))!
	computer := files_sidebar_find(selected, 'files.location.computer') or { panic('missing Computer') }
	assert !computer.box.transparent
	free_tree(selected)

	app.handle(files_action_view_list)!
	assert app.browser.path == '/'
	compact := app.build(ui.rect(0, 0, 320, 330))!
	assert files_sidebar_find(compact, 'files.location.home') == none
	free_tree(compact)
	app.browser.free_entries()
	unsafe { app.browser.path.free() }
}

fn test_files_list_draws_last_row_that_fits_above_window_bottom() {
	root := os.join_path(os.temp_dir(), 'vinix-files-last-row-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	for index in 0 .. 14 {
		os.write_file(os.join_path(root, 'file-${index}.txt'), 'x') or { panic(err) }
	}

	mut app := FileBrowserApp{}
	app.browser.read(root.clone())
	assert app.browser.entries.len == 14
	height := files_header_height() + files_list_header_height() + 14 * files_row_height()
	tree := app.build(ui.rect(0, 0, 700, f64(height)))!
	last := files_sidebar_find(tree, 'files.row.13') or { panic('last visible file row is missing') }
	assert app.visible_rows == 14
	assert int(last.frame.y + last.frame.height) <= height
	free_tree(tree)
	app.browser.free_entries()
	unsafe { app.browser.path.free() }
}

fn test_files_sidebar_opens_trash_and_mounted_locations() {
	root := os.join_path(os.real_path(os.temp_dir()), 'vinix-files-sidebar-mounts-test')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'Home'))!
	os.mkdir_all(os.join_path(root, 'Archive'))!
	os.mkdir_all(os.join_path(root, 'Share'))!
	os.mkdir_all(os.join_path(root, 'Scratch'))!
	defer {
		files_follow_theme(.default_)
		os.rmdir_all(root) or {}
	}
	home := os.join_path(root, 'Home')
	mounts := os.join_path(root, 'mounts')
	os.write_file(mounts, '/dev/root / ext2 rw 0 0\n/dev/disk ${root}/Archive ext2 rw 0 0\n'
		+ '/dev/disk ${root}/Archive ext2 rw 0 0\nserver:/share ${root}/Share nfs rw 0 0\n'
		+ 'tmpfs ${root}/Scratch tmpfs rw 0 0\n')!
	desktop_use_user_home(home.clone())
	for theme in [ThemeKind.default_, .macos] {
		files_follow_theme(theme)
		mut app := FilesContextApp{}
		app.files.browser.read(home.clone())
		app.refresh_volumes_from(mounts)
		assert app.files.volumes.len == 4
		size := ui.rect(0, 0, 450, 286)
		tree := app.build(size)!
		sidebar := files_sidebar_find(tree, 'files.sidebar') or { panic('missing sidebar') }
		assert files_sidebar_find(sidebar, files_action_trash) != none
		assert files_sidebar_find(tree, 'files.volumes.open') == none
		home_row := files_sidebar_find(sidebar, 'files.location.home') or { panic('missing Home') }
		assert home_row.children[0].image_path == 'builtin:toolbar_home'
		assert sidebar.frame.height == size.height - files_header_height()
		free_tree(tree)

		app.pointer_event(.scroll, .no_button, -20, 20, 80, 450, 286)
		scrolled := app.build(size)!
		archive := files_sidebar_find(scrolled, 'files.volume.1') or { panic('missing Archive') }
		assert archive.children[1].text == 'Archive'
		assert archive.tooltip == '${root}/Archive'
		share := files_sidebar_find(scrolled, 'files.volume.2') or { panic('missing Share') }
		assert share.children[0].image_path == 'builtin:toolbar_network_drive'
		assert files_sidebar_find(scrolled, 'files.volume.0') == none
		assert files_sidebar_find(scrolled, 'files.volume.3') == none
		free_tree(scrolled)

		app.handle(files_action_trash)!
		trash_tree := app.build(size)!
		trash := files_sidebar_find(trash_tree, files_action_trash) or { panic('missing Trash') }
		assert !trash.box.transparent
		assert files_sidebar_find(trash_tree, 'files.trash.restore') != none
		free_tree(trash_tree)
		app.handle('files.trash.empty')!
		confirm_tree := app.build(size)!
		confirm := files_sidebar_find(confirm_tree, 'files.trash.confirm') or { panic('missing confirmation') }
		assert confirm.frame.y + confirm.frame.height <= size.height
		free_tree(confirm_tree)
		app.handle('files.location.home')!
		assert !app.trash_open && !app.trash.confirming

		app.refresh_volumes_from(mounts)
		app.handle('files.volume.1')!
		assert app.files.current_path() == '${root}/Archive'
		compact := ui.rect(0, 0, 320, 330)
		app.handle(files_action_sidebar)!
		overlaid := app.build(compact)!
		assert files_sidebar_find(overlaid, 'files.volume.1') != none
		free_tree(overlaid)
		app.key_input('\x1b')
		dismissed := app.build(compact)!
		assert files_sidebar_find(dismissed, 'files.sidebar') == none
		free_tree(dismissed)
		app.close_app()
		app.files.browser.free_entries()
		unsafe { app.files.browser.path.free() }
	}
}
