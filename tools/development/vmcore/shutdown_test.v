// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmcore

import devcore
import json2
import net.unix
import os
import sourcecommand
import time

fn read_shutdown_request(mut connection unix.StreamConn) !map[string]json2.Any {
	mut input := []u8{}
	mut byte := []u8{len: 1}
	for input.len < 4096 {
		if connection.read(mut byte)! == 0 { return error('QMP client closed') }
		if byte[0] == `\n` { return json2.decode[map[string]json2.Any](input.bytestr()) }
		input << byte[0]
	}
	return error('QMP request exceeded fixture limit')
}

fn serve_shutdown(mut listener unix.StreamListener, scenario string) ! {
	mut connection := listener.accept()!
	defer { connection.close() or {} }
	connection.set_read_timeout(6 * time.second)
	connection.write_string('{"QMP":{"version":{},"capabilities":[]}}\n')!
	assert read_shutdown_request(mut connection)!['execute']!.str() == 'qmp_capabilities'
	connection.write_string('{"return":{}}\n')!
	request := read_shutdown_request(mut connection)!
	assert request['execute']!.str() == 'system_powerdown'
	reply := json2.encode({'return': json2.Any(map[string]json2.Any{}), 'id': request['id']!})
	connection.write_string(reply + '\n')!
	if scenario == 'event-timeout' {
		// Keep the socket alive after acknowledgment until the client times out.
		connection.wait_for_read()!
		return
	}
	if scenario == 'delayed-guest' { time.sleep(1250 * time.millisecond) }
	guest := scenario != 'host'
	reason := if guest { 'guest-shutdown' } else { 'host-qmp-quit' }
	connection.write_string('{"event":"SHUTDOWN","data":{"guest":${guest},"reason":"${reason}"}}\n')!
}

fn test_shutdown_wait_requires_guest_powerdown_and_owner_retirement() ! {
	cache := os.join_path(os.home_dir(), '.cache')
	os.mkdir_all(cache)!
	root := os.join_path(cache, 'vinix-vm-shutdown-${os.getpid()}')
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	cli := root + '/vinix-vm'
	build := sourcecommand.capture([@VEXE, '-enable-globals', '-gc', 'none', '-cc', 'cc',
		'-o', cli, os.dir(os.dir(@FILE)) + '/vm.v'], os.environ(), 120, 65536, unsafe { nil })!
	assert build.status == 0, build.stderr
	os.write_file(root + '/run.lock', '')!
	os.write_file(root + '/disk.qcow2', 'preserve')!
	for scenario in ['guest', 'host', 'cancel', 'delayed-guest', 'event-timeout', 'owner-timeout'] {
		config := match scenario {
			'delayed-guest' { Config{architecture: 'x86_64', shutdown_timeout_seconds: 10} }
			'event-timeout', 'owner-timeout' { Config{architecture: 'x86_64', shutdown_timeout_seconds: 1} }
			else { Config{architecture: 'x86_64'} }
		}
		os.write_file(root + '/config.json', json2.encode(config))!
		mut owner := lease(root)!
		defer { owner.release() }
		mut listener := unix.listen_stream(root + '/qmp.sock')!
		listener.set_accept_timeout(10 * time.second)
		mut listening := true
		defer { if listening { listener.close() or {} } }
		server := spawn serve_shutdown(mut listener, scenario)
		mut command := os.new_process(cli)
		command.set_args(['shutdown-wait', root])
		command.set_redirect_stdio()
		command.run()
		defer {
			command.signal_kill()
			command.wait()
			command.close()
		}
		server.wait() or { return error('${scenario} QMP fixture: ${err}') }
		listening = false
		listener.close()!
		if scenario in ['guest', 'delayed-guest', 'cancel'] {
			// A host-side success immediately after the QMP event would let
			// callers attempt offline disk work while the owner is draining.
			time.sleep(100 * time.millisecond)
			assert command.is_alive()
			if mut contender := guest_lease(root) {
				contender.release()
				return error('another operation entered while shutdown waited for the VM owner')
			}
			if scenario == 'cancel' {
				command.signal_term()
			} else {
				owner.release()
			}
		}
		if scenario == 'owner-timeout' {
			deadline := time.sys_mono_now() + u64(5 * time.second)
			for command.is_alive() && time.sys_mono_now() < deadline {
				time.sleep(20 * time.millisecond)
			}
			assert !command.is_alive(), 'VM owner retained the run lease beyond the configured timeout'
		}
		command.wait()
		failure := command.stderr_read()
		match scenario {
			'guest', 'delayed-guest' { assert command.code == 0, failure }
			'host' { assert command.code != 0 && failure.contains('guest-initiated shutdown') }
			'cancel' { assert command.code != 0 && failure.contains('shutdown wait interrupted') }
			'event-timeout' { assert command.code != 0 && failure.contains('QMP deadline expired'), failure }
			'owner-timeout' { assert command.code != 0 && failure.contains('release the run lease'), failure }
			else {}
		}
		assert os.read_file(root + '/disk.qcow2')! == 'preserve'
		mut channels := guest_lease(root)!
		channels.release()
	}
	os.write_file(root + '/config.json', json2.encode(Config{
		architecture: 'x86_64'
		execution_snapshots: true
	}))!
	pending := root + '/live-snapshot.pending.json'
	os.write_file(pending, '{}')!
	refused := sourcecommand.capture([cli, 'shutdown-wait', root], os.environ(), 10, 4096,
		unsafe { nil })!
	assert refused.status != 0 && refused.stderr.contains('incomplete execution snapshot')
	assert os.read_file(pending)! == '{}'
}
