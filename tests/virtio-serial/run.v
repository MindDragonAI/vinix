// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import hwhost
import net.unix
import os
import time

const payload_length = 5000

fn await_marker(state string, marker string) ! {
	log := os.join_path(state, hwhost.serial_log_name(0))
	deadline := hwhost.now_ms() + 90000
	for hwhost.now_ms() < deadline {
		text := os.read_file(log) or { '' }
		if text.contains(marker) { return }
		if text.contains('HWTEST FAIL') { return error('guest failed before ${marker}') }
		time.sleep(25 * time.millisecond)
	}
	return error('did not see ${marker}')
}

fn exchange(state string, seed u8) ! {
	mut connection := unix.connect_stream(os.join_path(state, 'agent.sock'))!
	defer { connection.close() or {} }
	connection.set_read_timeout(15 * time.second)
	connection.set_write_timeout(15 * time.second)
	await_marker(state, 'HWTEST VIRTIO SERIAL ONLINE ${seed}')!
	request := []u8{len: payload_length, init: u8(index + int(seed))}
	if connection.write(request)! != request.len { return error('short host write') }
	mut reply := []u8{len: payload_length}
	mut offset := 0
	for offset < reply.len {
		count := connection.read_ptr(unsafe { &reply[offset] }, reply.len - offset)!
		if count <= 0 { return error('short host read') }
		offset += count
	}
	expected := []u8{len: payload_length, init: u8(index + int(seed ^ 0xa5))}
	if reply != expected { return error('guest replied with unexpected stream bytes') }
}

fn exchange_twice(state string) ! {
	await_marker(state, 'HWTEST VIRTIO SERIAL LISTENING')!
	exchange(state, 31)!
	await_marker(state, 'HWTEST VIRTIO SERIAL DISCONNECTED')!
	exchange(state, 53)!
}

fn run_case(host hwhost.Host, kernel string, guest string, root string, expected bool) ! {
	name := if expected { 'guest-agent-port' } else { 'unrecognized-port' }
	state := os.join_path(root, name)
	port := if expected { 'org.qemu.guest_agent.0' } else { 'org.vinix.unrelated' }
	transport := if host.arch == 'aarch64' { 'virtio-serial-device' } else { 'virtio-serial-pci' }
	mut required := ['HWTEST PASS virtio-serial']
	if expected { required << 'HWTEST VIRTIO SERIAL CHURN PASS' }
	scenario := hwhost.Scenario{
		name: name
		arches: [host.arch]
		qemu: ['-nic', 'none', '-chardev', 'socket,id=agent,path={state}/agent.sock,server=on,wait=off',
			'-device', transport, '-device', 'virtserialport,chardev=agent,name=${port}']
		required: required
		ending: .poweroff
	}
	options := hwhost.Run{kernel: kernel, guest: guest, state: state, timeout: 120}
	controller := spawn hwhost.run_scenario(host, scenario, options)
	mut peer_error := ''
	if expected { exchange_twice(state) or { peer_error = err.msg() } }
	outcome := controller.wait()
	if !outcome.passed || peer_error != '' {
		eprintln(outcome.tail.join('\n'))
		return error('${name}: ${outcome.reason} ${peer_error}')
	}
}

fn run() ! {
	if os.args.len != 3 || os.args[1] !in hwhost.architectures || !os.is_file(os.args[2]) {
		return error('usage: run.v aarch64|x86_64 PATH_TO_KERNEL')
	}
	repo := hwhost.find_root(@FILE)!
	host := hwhost.find_host(repo, os.args[1], '')!
	cache := os.join_path(os.home_dir(), '.cache')
	os.mkdir_all(cache)!
	state := os.join_path(cache, 'vinix-virtio-serial-${os.getpid()}')
	os.mkdir(state, mode: 0o700)!
	defer { os.rmdir_all(state) or { eprintln(err.msg()) } }
	guest := hwhost.build_program(host, os.join_path(repo, 'tests/virtio-serial/guest.c.v'),
		os.join_path(state, 'init'), 'init', [])!
	for present in [true, false] { run_case(host, os.real_path(os.args[2]), guest, state, present)! }
	println('PASS ${host.arch} bounded VirtIO raw stream, reconnect, open/close churn, and port-name isolation')
}

fn main() {
	hwhost.watch_interrupts()
	run() or { eprintln(err.msg()); exit(1) }
}
