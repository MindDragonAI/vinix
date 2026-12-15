// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmcore

import crypto.sha256
import json2
import os
import qmpclient
import time

const live_job = 'vinix-execution-snapshot'
const live_pending_file = '/live-snapshot.pending.json'
const live_launch_file = '/live-launch.json'
const live_devices = ['vinix-disk', 'vinix-vars']

struct LiveLaunch {
	layout string
	socket string
}

struct LiveImageSnapshot {
	id string
	name string
	date_sec i64 = -1 @[json: 'date-sec']
	date_nsec i64 = -1 @[json: 'date-nsec']
	vm_state_size i64 = -1 @[json: 'vm-state-size']
}

struct LiveImage {
	format string
	snapshots []LiveImageSnapshot
}

struct LiveNode {
	name string @[json: 'node-name']
	file string
	ro bool
	image LiveImage
}

struct LiveBlock {
	inserted LiveNode
}

struct LiveSnapshot {
	schema int = 1
	name string
	layout string
mut:
	disk string
	vars string
}

struct LivePending {
	schema int = 1
	action string
	socket string
mut:
	snapshot LiveSnapshot
	completed bool
	failure string
}

struct LiveJob {
	id string
	kind string @[json: 'type']
	status string
	failure string @[json: 'error']
}

fn vm_layout(config Config) string {
	// Omit the operation budgets to preserve existing layout digests and let an
	// operator extend a deadline while the original monitor can still recover.
	layout := Config{
		...config
		shutdown_timeout_seconds: none
		execution_snapshot_timeout_seconds: none
		execution_resume_timeout_seconds: none
	}
	return sha256.sum(json2.encode(layout).bytes()).hex()
}

fn live_socket(state string) !string {
	path := state + '/qmp.sock'
	owned_channel(path, 'monitor')!
	info := os.lstat(path)!
	return '${info.dev}/${info.inode}'
}

fn record_live_launch(state string, layout string) ! {
	launch := LiveLaunch{layout: layout, socket: live_socket(state)!}
	write_snapshot_record(state + live_launch_file, json2.encode(launch) + '\n', sync_snapshot_path)!
}

fn live_launch(state string, config Config) !LiveLaunch {
	if !config.execution_snapshots { return error('execution snapshots are disabled in this VM') }
	launch := json2.decode[LiveLaunch](os.read_file(state + live_launch_file)!, strict: true)!
	if launch.socket != live_socket(state)! || launch.layout != vm_layout(config) {
		return error('execution snapshots require a matching managed VM launch')
	}
	return launch
}

fn live_qmp_action(action string) !string {
	return match action {
		'live-snapshot-create' { 'snapshot-save' }
		'live-snapshot-restore' { 'snapshot-load' }
		'live-snapshot-delete' { 'snapshot-delete' }
		else { error('unknown execution snapshot action') }
	}
}

fn live_snapshot_path(state string, name string) string {
	return state + '/snapshots/' + name + '.live.json'
}

fn live_file_exists(path string) bool {
	return os.exists(path) || os.is_link(path)
}

fn write_live_pending(state string, pending LivePending) ! {
	write_snapshot_record(state + live_pending_file, json2.encode(pending) + '\n', sync_snapshot_path)!
}

fn live_snapshot_load_receipt(state string, name string, layout string) !LiveSnapshot {
	saved := json2.decode[LiveSnapshot](os.read_file(live_snapshot_path(state, name))!, strict: true)!
	if saved.schema != 1 || saved.name != name || saved.layout != layout
		|| !snapshot_hash(saved.disk) || !snapshot_hash(saved.vars) {
		return error('execution snapshot receipt does not match this VM layout')
	}
	return saved
}

fn live_node_snapshot(node LiveNode, name string, contains_vmstate bool) !LiveImageSnapshot {
	hits := node.image.snapshots.filter(it.name == name)
	if hits.len == 0 { return LiveImageSnapshot{} }
	if hits.len != 1 { return error('ambiguous execution snapshot name on ${node.name}') }
	hit := hits[0]
	if hit.id == '' || hit.date_sec < 0 || hit.date_nsec < 0 || hit.date_nsec >= 1000000000
		|| (if contains_vmstate { hit.vm_state_size <= 0 } else { hit.vm_state_size != 0 })
		|| node.image.snapshots.filter(it.id == hit.id).len != 1 {
		return error('invalid execution snapshot metadata on ${node.name}')
	}
	return hit
}

fn live_inventory(mut monitor qmpclient.Monitor, state string, name string, layout string) !LiveSnapshot {
	result := monitor.request('query-block', {})!
	blocks := json2.decode[[]LiveBlock](json2.encode(result))!
	mut writable := map[string]LiveNode{}
	for block in blocks {
		node := block.inserted
		if node.file == '' { continue }
		if node.ro && node.file == state + '/code.fd' { continue }
		expected_file := match node.name {
			'vinix-disk' { 'disk.qcow2' }
			'vinix-vars' { 'vars.qcow2' }
			else { return error('execution snapshots require only the managed boot drives') }
		}
		if node.ro || node.file != state + '/' + expected_file || node.image.format != 'qcow2'
			|| node.name in writable {
			return error('unexpected execution snapshot drive: ${node.name}')
		}
		writable[node.name] = node
	}
	disk := writable[live_devices[0]] or { return error('managed snapshot disk is missing') }
	vars := writable[live_devices[1]] or { return error('managed snapshot firmware drive is missing') }
	disk_snapshot := live_node_snapshot(disk, name, true)!
	vars_snapshot := live_node_snapshot(vars, name, false)!
	if disk_snapshot.name != '' {
		if vars_snapshot.name == '' { return error('execution snapshot is missing its firmware half') }
		if disk_snapshot.date_sec != vars_snapshot.date_sec || disk_snapshot.date_nsec != vars_snapshot.date_nsec {
			return error('execution snapshot halves have different creation times')
		}
		return LiveSnapshot{
			name: name
			layout: layout
			disk: sha256.sum(json2.encode(disk_snapshot).bytes()).hex()
			vars: sha256.sum(json2.encode(vars_snapshot).bytes()).hex()
		}
	}
	if vars_snapshot.name != '' { return error('execution snapshot is missing its disk half') }
	return LiveSnapshot{name: name, layout: layout}
}

fn live_jobs(mut monitor qmpclient.Monitor) ![]LiveJob {
	return json2.decode[[]LiveJob](json2.encode(monitor.request('query-jobs', {})!))!
}

fn wait_live_job(mut monitor qmpclient.Monitor, command string) !LiveJob {
	for {
		jobs := live_jobs(mut monitor)!
		if jobs.len != 1 || jobs[0].id != live_job || jobs[0].kind != command {
			return error('cannot establish the managed execution snapshot job result')
		}
		if jobs[0].status == 'concluded' { return jobs[0] }
		time.sleep(50 * time.millisecond)
	}
	return error('execution snapshot job did not conclude')
}

fn live_paused(mut monitor qmpclient.Monitor) ! {
	status := monitor.request('query-status', {})!.as_map()['status']!.str()
	if status == 'running' { monitor.request('stop', {})! }
	if monitor.request('query-status', {})!.as_map()['status']!.str() !in ['paused', 'prelaunch'] {
		return error('execution snapshots require QEMU in the paused run state')
	}
}

fn live_preflight(action string, state string, inventory LiveSnapshot) !LiveSnapshot {
	if action == 'live-snapshot-create' {
		if inventory.disk != '' || live_file_exists(live_snapshot_path(state, inventory.name)) {
			return error('execution snapshot name already exists')
		}
		return inventory
	}
	saved := live_snapshot_load_receipt(state, inventory.name, inventory.layout)!
	if inventory != saved { return error('execution snapshot identity changed') }
	return saved
}

fn publish_live_result(mut monitor qmpclient.Monitor, state string, mut pending LivePending, job LiveJob) ! {
	expected := pending.snapshot
	current := live_inventory(mut monitor, state, expected.name, expected.layout)!
	path := live_snapshot_path(state, expected.name)
	if job.failure != '' {
		// Save errors can be retired automatically only when both backend
		// snapshots and the receipt are absent. Restore may have changed a
		// running disk or memory before reporting an error.
		if pending.action != 'live-snapshot-create' || current.disk != '' || live_file_exists(path) {
			return error('execution snapshot backend requires inspection: ${job.failure}')
		}
		pending.failure = job.failure
	} else {
		sync_snapshot_path(state + '/disk.qcow2', .file)!
		sync_snapshot_path(state + '/vars.qcow2', .file)!
		match pending.action {
			'live-snapshot-create' {
				if current.disk == '' { return error('execution snapshot job did not create a complete pair') }
				if live_file_exists(path) {
					if live_snapshot_load_receipt(state, current.name, current.layout)! != current {
						return error('execution snapshot receipt changed before publication')
					}
				} else {
					write_snapshot_record(path, json2.encode(current) + '\n', sync_snapshot_path)!
				}
				pending.snapshot = current
			}
			'live-snapshot-delete' {
				if current.disk != '' { return error('execution snapshot job did not delete the pair') }
				if live_file_exists(path) {
					if live_snapshot_load_receipt(state, expected.name, expected.layout)! != expected {
						return error('execution snapshot receipt changed during deletion')
					}
					os.rm(path)!
				}
				sync_snapshot_path(state + '/snapshots', .directory)!
			}
			else {
				if current != expected || live_snapshot_load_receipt(state, expected.name, expected.layout)! != expected {
					return error('execution snapshot identity changed during restoration')
				}
			}
		}
	}
	pending.completed = true
	// QEMU retains the result until dismissal. Publish completion first so a
	// lost dismissal reply cannot cause recovery to replay a restore.
	write_live_pending(state, pending)!
}

fn finish_live_operation(mut monitor qmpclient.Monitor, state string, pending LivePending, dismiss bool) ! {
	if dismiss { monitor.request('job-dismiss', {'id': json2.Any(live_job)})! }
	os.rm(state + live_pending_file)!
	sync_snapshot_path(state, .directory)!
	if pending.failure != '' { return error('execution snapshot save failed: ${pending.failure}') }
}

pub fn live_snapshot(action string, path string, name string) ! {
	validate_snapshot_name(name)!
	command := live_qmp_action(action)!
	state, config := load(path)!
	mut guard := guest_lease(state)!
	defer { guard.release() }
	check_start_snapshot(state)!
	launch := live_launch(state, config)!
	deadline := time.sys_mono_now() + u64(config.execution_snapshot_timeout()) * u64(time.second)
	mut monitor := qmpclient.connect_checked(state + '/qmp.sock', deadline, cancelled)!
	defer { monitor.close() }
	if live_jobs(mut monitor)!.len != 0 { return error('QEMU already has an outstanding job') }
	inventory := live_inventory(mut monitor, state, name, launch.layout)!
	saved := live_preflight(action, state, inventory)!
	live_paused(mut monitor)!
	mut pending := LivePending{action: action, socket: launch.socket, snapshot: saved}
	write_live_pending(state, pending)!
	mut request := {
		'job-id': json2.Any(live_job)
		'tag': json2.Any(name)
		'devices': json2.Any(live_devices.map(json2.Any(it)))
	}
	if action != 'live-snapshot-delete' { request['vmstate'] = json2.Any(live_devices[0]) }
	monitor.request(command, request)!
	job := wait_live_job(mut monitor, command)!
	publish_live_result(mut monitor, state, mut pending, job)!
	finish_live_operation(mut monitor, state, pending, true)!
}

pub fn live_snapshot_recover(path string) ! {
	state, config := load(path)!
	mut guard := guest_lease(state)!
	defer { guard.release() }
	launch := live_launch(state, config)!
	mut pending := json2.decode[LivePending](os.read_file(state + live_pending_file)!, strict: true)!
	validate_snapshot_name(pending.snapshot.name)!
	command := live_qmp_action(pending.action)!
	if pending.schema != 1 || pending.snapshot.schema != 1 || launch.layout != pending.snapshot.layout
		|| launch.socket != pending.socket {
		return error('execution snapshot recovery requires the original managed QEMU session')
	}
	deadline := time.sys_mono_now() + u64(config.execution_snapshot_timeout()) * u64(time.second)
	mut monitor := qmpclient.connect_checked(state + '/qmp.sock', deadline, cancelled)!
	defer { monitor.close() }
	live_paused(mut monitor)!
	jobs := live_jobs(mut monitor)!
	if jobs.len > 0 {
		job := wait_live_job(mut monitor, command)!
		if !pending.completed { publish_live_result(mut monitor, state, mut pending, job)! }
	} else if !pending.completed {
		// The original QEMU retains a submitted job until dismissal, which
		// requires a durably completed record in this manager.
		inventory := live_inventory(mut monitor, state, pending.snapshot.name, pending.snapshot.layout)!
		if live_preflight(pending.action, state, inventory)! != pending.snapshot {
			return error('cannot establish an unsubmitted execution snapshot operation')
		}
	}
	finish_live_operation(mut monitor, state, pending, jobs.len > 0)!
}
