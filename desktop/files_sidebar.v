// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import ui

const files_action_sidebar = 'files.sidebar.toggle'
const files_action_trash = 'files.trash.open'
const files_sidebar_row_height = 24
const files_sidebar_heading_height = 20
const files_sidebar_section_gap = 8
const files_sidebar_top = 5

fn files_sidebar_icon(glyph string, fallback string) string {
	return if app_compositor_extended & app_extended_files_sidebar_icons != 0 {
		glyph
	} else {
		fallback
	}
}

fn (a &FileBrowserApp) sidebar_content_height() int {
	mut rows := files_locations.len + 1 // Trash
	mut sections := 2
	for volume in a.volumes {
		if volume.show_in_sidebar { rows++ }
	}
	mut tags := 0
	for tag in a.settings.tags {
		if tag.sidebar { tags++ }
	}
	if tags > 0 {
		rows += tags
		sections++
	}
	return files_sidebar_top * 2 + sections * files_sidebar_heading_height +
		(sections - 1) * files_sidebar_section_gap + rows * files_sidebar_row_height
}

fn files_sidebar_heading(title string, width int, y int) ui.Element {
	return ui.label('', title, ui.rect(12, f64(y), f64(width - 40), files_sidebar_heading_height), ui.TextStyle{
		color: if files_catalina { finder_sidebar_heading } else { body_muted }
		size:  11
		bold:  true
	})
}

fn files_sidebar_row(action string, title string, detail string, image string, dot u32, y int, width int, selected bool) ui.Element {
	mut contents := frame_elements(2)
	ink := if files_catalina { finder_text } else { body_text }
	if image != '' {
		contents << ui.Element{
			...ui.image('', image, ui.rect(8, 2, 18, 18))
			text_style: ui.TextStyle{
				color: if selected && !files_catalina {
					app_accent
				} else if files_catalina {
					finder_sidebar_icon
				} else {
					files_sidebar_glyph
				}
			}
		}
	} else {
		contents << ui.view('', ui.rect(12, 6, 10, 10), ui.BoxStyle{ bg: dot, radius: 5 }, [])
	}
	contents << ui.label('', title, ui.rect(33, 0, f64(width - 48), files_sidebar_row_height - 2), ui.TextStyle{
		color: ink
		size:  13
	})
	return ui.Element{
		...ui.clickable_view(action, ui.rect(5, f64(y + 1), f64(width - 10), files_sidebar_row_height - 2),
			ui.BoxStyle{
				bg:          if files_catalina {
					finder_sidebar_selected
				} else {
					files_sidebar_selected
				}
				radius:      5
				transparent: !selected
			}, contents)
		accessibility_label: title
		tooltip:             detail
	}
}

fn (mut a FileBrowserApp) sidebar(top int, height int, trash_open bool) ui.Element {
	width := if files_catalina { finder_sidebar_width } else { files_sidebar_width() }
	a.sidebar_top = top
	a.sidebar_height = height
	a.sidebar_scroll = files_clamp(a.sidebar_scroll, a.max_sidebar_scroll())
	mut rows := frame_elements(height / files_sidebar_row_height + 8)
	current := a.current_path()
	folder_active := !trash_open && a.active_tag_id < 0
	mut y := files_sidebar_top - a.sidebar_scroll
	rows << files_sidebar_heading(tr('files.sidebar.favorites'), width, y)
	y += files_sidebar_heading_height
	for location in files_locations {
		if location.path == '/' { continue }
		if y + files_sidebar_row_height > 0 && y < height {
			rows << files_sidebar_row(location.action, location.display_title(), '',
				files_sidebar_icon(location.icon, location.fallback_icon), 0, y, width,
				folder_active && location.path == current)
		}
		y += files_sidebar_row_height
	}
	y += files_sidebar_section_gap
	rows << files_sidebar_heading(tr('files.sidebar.locations'), width, y)
	refresh_label := tr('disk_utility.refresh')
	rows << ui.Element{
		...ui.button_with_image(files_action_refresh_volumes, '',
			if controls_modern() { 'builtin:toolbar_refresh' } else { 'builtin:arrow_down' },
			ui.rect(f64(width - 28), f64(y), 20, 18), ui.BoxStyle{ transparent: true },
			ui.TextStyle{ color: if files_catalina {
				finder_sidebar_icon
			} else {
				files_sidebar_glyph
			} })
		tooltip:             refresh_label
		accessibility_label: refresh_label
		native_style:        controls_modern()
	}
	y += files_sidebar_heading_height
	if files_locations.len > 0 {
		if y + files_sidebar_row_height > 0 && y < height {
			computer := files_locations.last()
			rows << files_sidebar_row(computer.action, computer.display_title(), '',
				files_sidebar_icon(computer.icon, computer.fallback_icon), 0, y, width,
				folder_active && current == '/')
		}
		y += files_sidebar_row_height
	}
	if y + files_sidebar_row_height > 0 && y < height {
		rows << files_sidebar_row(files_action_trash, tr('files.trash.open'), '',
			if controls_modern() { 'builtin:toolbar_trash' } else { 'builtin:folder' },
			0, y, width, trash_open)
	}
	y += files_sidebar_row_height
	for volume in a.volumes {
		if !volume.show_in_sidebar { continue }
		if y + files_sidebar_row_height > 0 && y < height {
			glyph := if volume.network {
				files_sidebar_icon('builtin:toolbar_network_drive', 'builtin:network_wired')
			} else {
				files_sidebar_icon('builtin:toolbar_drive', 'builtin:drive')
			}
			rows << files_sidebar_row(volume.action, volume.label, volume.path, glyph,
				0, y, width, folder_active && volume.path == current)
		}
		y += files_sidebar_row_height
	}
	mut first_tag := true
	for tag in a.settings.tags {
		if !tag.sidebar { continue }
		if first_tag {
			y += files_sidebar_section_gap
			rows << files_sidebar_heading(tr('files.settings.tags'), width, y)
			y += files_sidebar_heading_height
			first_tag = false
		}
		if y + files_sidebar_row_height > 0 && y < height {
			rows << files_sidebar_row(a.tag_action(tag.id), tag.display_name(), '', '', tag.color,
				y, width, !trash_open && a.active_tag_id == tag.id)
		}
		y += files_sidebar_row_height
	}
	return ui.clickable_view('files.sidebar', ui.rect(0, f64(top), f64(width), f64(height)),
		ui.BoxStyle{ bg: if files_catalina { finder_sidebar_bg } else { files_sidebar_bg } }, rows)
}

fn (a &FileBrowserApp) max_sidebar_scroll() int {
	extra := a.sidebar_content_height() - a.sidebar_height
	return if extra > 0 { extra } else { 0 }
}

fn (a &FileBrowserApp) pointer_over_sidebar(x int, y int) bool {
	return x >= 0 && x < files_sidebar_width() && y >= a.sidebar_top
		&& y < a.sidebar_top + a.sidebar_height
}

fn (mut a FileBrowserApp) scroll_sidebar(steps int) {
	a.sidebar_scroll = files_clamp(a.sidebar_scroll - steps * files_sidebar_row_height,
		a.max_sidebar_scroll())
}

fn (mut a FileBrowserApp) add_sidebar(mut children []ui.Element, width int, top int, height int, trash_open bool) {
	if width >= files_sidebar_min_window_width { a.sidebar_overlay = false }
	a.sidebar_height = 0
	if height <= top || (files_content_left(width) == 0 && !a.sidebar_overlay) { return }
	children << a.sidebar(top, height - top, trash_open)
	edge := if files_catalina { finder_sidebar_width } else { files_sidebar_width() }
	children << ui.view('', ui.rect(f64(edge), f64(top), 1, f64(height - top)),
		ui.BoxStyle{ bg: if files_catalina { finder_sidebar_rule } else { body_rule } }, [])
}
