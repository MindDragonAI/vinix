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

fn serve_shutdown(mut listener unix.StreamListener, guest bool) ! {
	mut connection := listener.accept()!
	defer { connection.close() or {} }
	connection.write_string('{"QMP":{"version":{},"capabilities":[]}}\n')!
	assert read_shutdown_request(mut connection)!['execute']!.str() == 'qmp_capabilities'
	connection.write_string('{"return":{}}\n')!
	request := read_shutdown_request(mut connection)!
	assert request['execute']!.str() == 'system_powerdown'
	reason := if guest { 'guest-shutdown' } else { 'host-qmp-quit' }
	reply := json2.encode({'return': json2.Any(map[string]json2.Any{}), 'id': request['id']!})
	connection.write_string(reply + '\n' +
		'{"event":"SHUTDOWN","data":{"guest":${guest},"reason":"${reason}"}}\n')!
}

fn test_shutdown_wait_requires_guest_powerdown_and_owner_retirement() ! {
	root := '/tmp/vinix-vm-shutdown-${os.getpid()}'
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	cli := root + '/vinix-vm'
	build := sourcecommand.capture([@VEXE, '-enable-globals', '-gc', 'none', '-cc', 'cc',
		'-o', cli, os.dir(os.dir(@FILE)) + '/vm.v'], os.environ(), 120, 65536, unsafe { nil })!
	assert build.status == 0, build.stderr
	os.write_file(root + '/run.lock', '')!
	os.write_file(root + '/config.json', json2.encode(Config{architecture: 'x86_64'}))!
	os.write_file(root + '/disk.qcow2', 'preserve')!
	for scenario in ['guest', 'host', 'cancel'] {
		mut owner := lease(root)!
		defer { owner.release() }
		mut listener := unix.listen_stream(root + '/qmp.sock')!
		listener.set_accept_timeout(10 * time.second)
		mut listening := true
		defer { if listening { listener.close() or {} } }
		server := spawn serve_shutdown(mut listener, scenario != 'host')
		mut command := os.new_process(cli)
		command.set_args(['shutdown-wait', root])
		command.set_redirect_stdio()
		command.run()
		defer {
			command.signal_kill()
			command.wait()
			command.close()
		}
		server.wait()!
		listening = false
		listener.close()!
		if scenario != 'host' {
			// A host-side success immediately after the QMP event would let
			// callers attempt offline disk work while the owner is draining.
			time.sleep(100 * time.millisecond)
			assert command.is_alive()
			if scenario == 'cancel' {
				command.signal_term()
			} else {
				owner.release()
			}
		}
		command.wait()
		failure := command.stderr_read()
		match scenario {
			'guest' { assert command.code == 0, failure }
			'host' { assert command.code != 0 && failure.contains('guest-initiated shutdown') }
			'cancel' { assert command.code != 0 && failure.contains('shutdown wait interrupted') }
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
