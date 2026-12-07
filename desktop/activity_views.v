// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui

enum ActivityView {
	processes
	resources
	gpu
	energy
	startup
	groups
}

const activity_view_keys = ['activity.view.processes', 'activity.view.resources', 'activity.view.gpu',
	'activity.view.energy', 'activity.view.startup', 'activity.view.groups']!

fn (a &ActivityApp) build_view_tabs(mut children []ui.Element, layout ActivityToolbarLayout) {
	x := layout.views_x
	y := layout.views_y
	button := layout.button_width
	if layout.compact {
		children << ui.Element{
			...activity_toolbar_icon('activity.view.next', tr('activity.view.next'), 'builtin:activity',
				x, y, button, false)
			accessibility_value: tr(activity_view_keys[int(a.view)])
		}
		return
	}
	processes := activity_view_keys[0]
	children << activity_toolbar_icon(processes, tr(processes), 'builtin:finder_list', x, y,
		button, a.view == .processes && !a.inspector_open)
	left := x + button + 4
	span := activity_toolbar_views_width - button - 4
	count := activity_view_keys.len - 1
	chosen := if a.inspector_open { -1 } else { int(a.view) - 1 }
	control_segment_groove(mut children, left, y - 1, span, count, chosen)
	for index, key in activity_view_keys {
		if index == 0 { continue }
		children << ui.Element{
			...control_segment(key, tr(key), left, y - 1, span, count, index - 1, index - 1 == chosen)
			tooltip: tr(key)
		}
	}
}

fn (mut a ActivityApp) build_view_body(mut children []ui.Element, width int, height int, top int) {
	a.panel_height = if height > top { height - top } else { 1 }
	minimum := if a.inspector_open { 240 + a.inspector.report_footer_extra(width - 12) } else {
		match a.view {
			.resources { if a.resources.storage.failed { 274 } else { 254 } }
			.gpu { 220 }
			.energy { activity_energy_min_height }
			.startup { 150 }
			.groups { a.groups.content_height() }
			else { 1 }
		}
	}
	a.panel_content_height = if a.panel_height > minimum { a.panel_height } else { minimum }
	a.clamp_panel_scroll()
	inner_height := a.panel_content_height
	overflow := inner_height > a.panel_height
	inner_width := if overflow { width - 12 } else { width }
	body := if a.inspector_open {
		a.inspector.build(inner_width, inner_height - 70)
	} else {
		match a.view {
			.resources { a.resources.build(inner_width, inner_height) }
			.gpu { a.gpu.build(inner_width, inner_height) }
			.energy { a.energy.build(inner_width, inner_height) }
			.startup { a.startup.build(inner_width, inner_height) }
			.groups { a.groups.build(inner_width, inner_height, a.panel_scroll, a.panel_height) }
			else { ui.Element{} }
		}
	}
	if !overflow {
		children << ui.Element{ ...body frame: ui.rect(0, f64(top), body.frame.width, body.frame.height) }
		if a.inspector_open { a.controls.build(mut children, &a.monitor, width, height - 66) }
		return
	}
	// The compositor clips view children. A short window gets a viewport over
	// complete panel content, so scrolling can reach every action and note.
	mut pane := frame_elements(10)
	pane << ui.Element{ ...body frame: ui.rect(0, -f64(a.panel_scroll), body.frame.width, body.frame.height) }
	if a.inspector_open { a.controls.build(mut pane, &a.monitor, inner_width, inner_height - 66 - a.panel_scroll) }
	children << ui.view('activity.panel.viewport', ui.rect(0, f64(top), f64(inner_width), f64(a.panel_height)),
		ui.BoxStyle{ bg: app_surface }, pane)
	position, thumb := activity_scroll_thumb(a.panel_height, a.panel_height, inner_height, a.panel_scroll)
	mut marks := frame_elements(1)
	marks << ui.view('', ui.rect(1, f64(position), 6, f64(thumb)), ui.BoxStyle{ bg: body_muted, radius: 3 }, [])
	children << ui.clickable_view('activity.panel.scrollbar', ui.rect(f64(width - 10), f64(top), 8, f64(a.panel_height)),
		ui.BoxStyle{ bg: body_rule, radius: 4 }, marks)
}

fn (mut a ActivityApp) clamp_panel_scroll() {
	maximum := a.panel_content_height - a.panel_height
	if a.panel_scroll > maximum { a.panel_scroll = maximum }
	if a.panel_scroll < 0 { a.panel_scroll = 0 }
}

fn (a &ActivityApp) panel_overflows() bool {
	return (a.inspector_open || a.view != .processes) && a.panel_content_height > a.panel_height
}

fn (mut a ActivityApp) panel_key_input(input string) bool {
	if !a.panel_overflows() { return false }
	before := a.panel_scroll
	match input {
		'\x1b[A' { a.panel_scroll -= activity_row_height }
		'\x1b[B' { a.panel_scroll += activity_row_height }
		'\x1b[5~' { a.panel_scroll -= a.panel_height }
		'\x1b[6~' { a.panel_scroll += a.panel_height }
		'\x1b[H', '\x1b[1~' { a.panel_scroll = 0 }
		'\x1b[F', '\x1b[4~' { a.panel_scroll = a.panel_content_height }
		else { return false }
	}
	a.clamp_panel_scroll()
	return a.panel_scroll != before
}

fn (mut a ActivityApp) panel_pointer_event(phase AppPointerPhase, button AppPointerButton, scroll int,
	x int, y int, width int, top int) bool {
	if phase == .up {
		a.panel_dragging = false
		return false
	}
	if !a.panel_overflows() { return false }
	if phase == .scroll && y >= top {
		before := a.panel_scroll
		a.panel_scroll -= scroll * 33
		a.clamp_panel_scroll()
		return before != a.panel_scroll
	}
	if phase == .move && a.panel_dragging {
		_, thumb := activity_scroll_thumb(a.panel_height, a.panel_height, a.panel_content_height, a.panel_drag_scroll)
		travel := a.panel_height - thumb
		if travel > 0 {
			a.panel_scroll = a.panel_drag_scroll + (y - a.panel_drag_y) * (a.panel_content_height - a.panel_height) / travel
			a.clamp_panel_scroll()
		}
		return true
	}
	if phase != .down || button != .left || x < width - 12 || y < top
		|| y >= top + a.panel_height { return false }
	position, thumb := activity_scroll_thumb(a.panel_height, a.panel_height, a.panel_content_height, a.panel_scroll)
	offset := y - top
	if offset < position || offset >= position + thumb {
		a.panel_scroll += if offset < position { -a.panel_height } else { a.panel_height }
		a.clamp_panel_scroll()
	}
	a.panel_dragging = true
	a.panel_drag_y = y
	a.panel_drag_scroll = a.panel_scroll
	return true
}

fn (mut a ActivityApp) switch_view(view ActivityView) {
	if a.view == .groups && view != .groups { a.groups.clear() }
	if a.view != .groups && view == .groups { a.groups.rate_samples.clear() }
	a.view = view
	a.inspector_open = false
	a.columns_open = false
	a.search_focused = false
	a.panel_scroll = 0
	a.panel_dragging = false
	if view == .groups && !a.monitor.paused {
		a.groups.sample(&a.monitor, '/proc', height: a.panel_height)
	}
}

fn (mut a ActivityApp) handle_view(action string) bool {
	if action == 'activity.view.next' {
		next := unsafe { ActivityView((int(a.view) + 1) % activity_view_keys.len) }
		a.switch_view(next)
		return true
	}
	for index, key in activity_view_keys {
		if action == key {
			a.switch_view(unsafe { ActivityView(index) })
			return true
		}
	}
	if action == activity_inspect_close {
		a.inspector_open = false
		a.panel_scroll = 0
		return true
	}
	if action == 'activity.panel.scrollbar' { return true }
	if a.inspector_open && a.inspector.handle(action) { return true }
	if !a.inspector_open && a.view == .resources && action == activity_action_keep_history {
		a.resources.toggle_history(a.preferences.home_fd, u64(monotonic_millis()), activity_history_time())
		return true
	}
	if a.view == .resources && a.resources.handle(action) { return true }
	if a.view == .startup && a.startup.handle(action) { return true }
	return false
}
