// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module serialtransport

import net.unix
import os
import time

fn send_delayed(mut peer unix.StreamConn) bool {
	time.sleep(450 * time.millisecond)
	return (peer.write_string('ready') or { 0 }) == 5
}

fn test_quiet_serial_connection_times_out_before_a_late_reply() ! {
	root := '/tmp/vinix-serial-test-${os.getpid()}'
	os.mkdir(root, mode: 0o700)!
	defer { os.rmdir_all(root) or {} }
	path := root + '/serial.sock'
	mut listener := unix.listen_stream(path, unix.ListenOptions{})!
	defer { listener.close() or {} }
	mut serial := connect(path)!
	defer { serial.close() or {} }
	mut peer := listener.accept()!
	defer { peer.close() or {} }
	// The eventual reply also bounds the negative control with a blocking socket.
	reply := spawn send_delayed(mut peer)
	mut bytes := []u8{len: 5}
	mut timed_out := false
	serial.read(mut bytes) or { timed_out = err.msg().contains('timed out') }
	wrote := reply.wait()
	assert wrote
	assert timed_out
	read := serial.read(mut bytes)!
	assert read == 5
	assert bytes.bytestr() == 'ready'
}
