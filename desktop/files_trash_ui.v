// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import ui

const files_trash_messages = ['files.trash.unsafe', 'files.trash.unavailable', 'files.trash.busy',
	'files.trash.damaged', 'files.trash.changed', 'files.trash.failed', 'files.trash.cross_device',
	'files.trash.conflict', 'files.trash.parent_missing', 'files.trash.nonempty', 'files.trash.partial',
	'files.trash.unsynced', 'files.trash.changed_moved']!

fn files_trash_message(key string) string {
	for message in files_trash_messages { if key == message { return message } }
	return ''
}

fn (mut trash FilesTrash) clamp_page() {
	if trash.visible_rows < 1 { trash.visible_rows = 1 }
	last := if trash.entries.len > 0 { (trash.entries.len - 1) / trash.visible_rows } else { 0 }
	if trash.page < 0 { trash.page = 0 }
	if trash.page > last { trash.page = last }
}

fn (mut trash FilesTrash) action(event string) {
	if event.starts_with(files_trash_row_prefix) {
		if index := notes_number(unsafe { tos(event.str + files_trash_row_prefix.len, event.len - files_trash_row_prefix.len) }) {
			if index < u64(trash.entries.len) {
				trash.selected = int(index)
				trash.confirming = false
			}
		}
		return
	}
	match event {
		'files.trash.refresh' { trash.reload() }
		'files.trash.restore' { trash.restore() }
		'files.trash.empty' { trash.confirming = true }
		'files.trash.confirm' { trash.empty_confirmed() }
		'files.trash.cancel' { trash.confirming = false }
		'files.trash.previous' {
			trash.page--
			trash.confirming = false
			trash.clamp_page()
		}
		'files.trash.next' {
			trash.page++
			trash.confirming = false
			trash.clamp_page()
		}
		else {
			message := files_trash_message(event)
			if message.len > 0 { trash.status = message }
		}
	}
}

fn (mut trash FilesTrash) key(input string) {
	if input == '\x1b[5~' { trash.action('files.trash.previous') }
	if input == '\x1b[6~' { trash.action('files.trash.next') }
	if input == '\x1b' { trash.confirming = false }
}

fn (mut trash FilesTrash) build(size ui.Rect) ui.Element {
	width := int(size.width)
	height := int(size.height)
	inner := if width > 16 { width - 16 } else { 1 }
	button_columns := if inner >= 520 { 4 } else { 2 }
	button_width := (inner + 8) / button_columns
	hint_y := 40 + 4 / button_columns * 36
	show_help := height >= hint_y + 66 + 48 + 104
	rows_top := hint_y + if show_help { 66 } else { 2 }
	available := height - rows_top - 104
	trash.visible_rows = if available >= 48 { available / 48 } else { 1 }
	if trash.visible_rows > files_trash_limit { trash.visible_rows = files_trash_limit }
	trash.clamp_page()
	mut children := frame_elements(18 + trash.visible_rows)
	children << ui.label('', tr('files.trash.title'), ui.rect(8, 8, f64(inner), 26), ui.TextStyle{ color: body_text, size: 18 })
	for i, action in ['files.trash.back', 'files.trash.refresh', 'files.trash.restore', 'files.trash.empty']! {
		children << console_button(action, action, 8 + i % button_columns * button_width,
			40 + i / button_columns * 36, button_width - 8, false)
	}
	if show_help {
		children << ui.label('', tr('files.trash.hint'), ui.rect(8, f64(hint_y), f64(inner), 28), ui.TextStyle{ color: body_muted, size: 11, lines: 2 })
		children << ui.label('', tr('files.trash.limited'), ui.rect(8, f64(hint_y + 32), f64(inner), 28), ui.TextStyle{ color: body_muted, size: 11, lines: 2 })
	}
	if trash.entries.len == 0 {
		children << ui.label('', tr(if trash.damaged {
			'files.trash.damaged'
		} else {
			'files.trash.empty_list'
		}), ui.rect(8, f64(rows_top + 4), f64(inner), 24), ui.TextStyle{ color: body_muted, size: 12 })
	}
	for row in 0 .. trash.visible_rows {
		index := trash.page * trash.visible_rows + row
		if index >= trash.entries.len { break }
		entry := &trash.entries[index]
		mut labels := frame_elements(2)
		label_width := if inner > 16 { inner - 16 } else { 1 }
		labels << ui.label('', files_trash_name(entry.path), ui.rect(8, 3, f64(label_width), 20), ui.TextStyle{ color: body_text, size: 13 })
		labels << ui.label('', entry.path, ui.rect(8, 23, f64(label_width), 19), ui.TextStyle{ color: body_muted, size: 11 })
		children << ui.clickable_view(entry.action, ui.rect(8, f64(rows_top + row * 48), f64(inner), 44), ui.BoxStyle{
			bg:            if trash.selected == index { body_panel } else { app_surface }
			radius:        4
			border_color:  if trash.selected == index { app_accent } else { body_rule }
			border_left:   1
			border_right:  1
			border_top:    1
			border_bottom: 1
		}, labels)
	}
	minimum_footer := rows_top + if trash.entries.len > 0 { 48 } else { 28 }
	footer := if height - 104 > minimum_footer { height - 104 } else { minimum_footer }
	half := (inner + 8) / 2
	nav_width := if half < 108 { half - 8 } else { 100 }
	if trash.confirming {
		children << ui.label('', tr('files.trash.confirm_hint'), ui.rect(8, f64(footer), f64(inner), 42), ui.TextStyle{ color: body_text, size: 11, lines: 3 })
		confirm_width := if half < 188 { half - 8 } else { 180 }
		children << console_button('files.trash.confirm', 'files.trash.confirm', 8, footer + 44, confirm_width, false)
		children << console_button('files.trash.cancel', 'files.trash.cancel', 16 + confirm_width, footer + 44, nav_width, false)
	} else {
		children << console_button('files.trash.previous', 'files.trash.previous', 8, footer, nav_width, false)
		children << console_button('files.trash.next', 'files.trash.next', 16 + nav_width, footer, nav_width, false)
		children << ui.label('', tr(trash.status), ui.rect(8, f64(footer + 34), f64(inner), 54), ui.TextStyle{ color: body_text, size: 12, lines: 3 })
	}
	return ui.screen(app_surface, children)
}

fn (mut a FilesContextApp) ensure_trash() {
	if a.trash.home.len == 0 && a.trash.home_fd < 0 {
		home := if desktop_user_home.len > 0 { desktop_user_home } else { desktop_home }
		a.trash = files_trash_new(home)
	}
}

fn (mut a FilesContextApp) open_trash() {
	a.trash_for_path(a.files.current_path())
	a.clear_rename()
	a.preview.close()
	a.files.info.close()
	a.tag_picker = false
	a.files.search_focused = false
	a.files.sidebar_overlay = false
	a.trash_open = true
	a.trash.reload()
}

fn (mut a FilesContextApp) close_trash() {
	a.trash_open = false
	a.trash.confirming = false
	a.refresh_to(a.files.current_path().clone())
}

fn (mut a FilesContextApp) build_trash(size ui.Rect) ui.Element {
	left := files_content_left(int(size.width))
	pane := a.trash.build(ui.rect(0, 0, size.width - left, size.height))
	mut children := frame_elements(3)
	children << ui.view('', ui.rect(f64(left), 0, size.width - left, size.height),
		ui.BoxStyle{ bg: app_surface }, pane.children)
	a.files.add_sidebar(mut children, int(size.width), files_header_height(), int(size.height), true)
	return ui.screen(app_surface, children)
}

fn (a &FilesContextApp) trash_status_height() int {
	return if a.trash.status == 'files.trash.ready' { 0 } else { 28 }
}

fn (a &FilesContextApp) trash_status_bar(size ui.Rect) ui.Element {
	height := a.trash_status_height()
	mut children := frame_elements(1)
	children << ui.label('', tr(a.trash.status), ui.rect(8, 0, size.width - 16, f64(height)),
		ui.TextStyle{ color: body_text, size: 11, lines: 2 })
	return ui.view('', ui.rect(0, size.height - height, size.width, f64(height)),
		ui.BoxStyle{ bg: body_panel }, children)
}
