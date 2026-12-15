// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module serialtransport

import net
import net.unix
import time

pub fn connect(path string) !&unix.StreamConn {
	mut connection := unix.connect_stream(path)!
	// A blocking Unix socket can wait in recv before V applies its timeout.
	net.set_blocking(connection.sock.handle, false) or {
		connection.close() or {}
		return err
	}
	connection.set_read_timeout(100 * time.millisecond)
	connection.set_write_timeout(5 * time.second)
	return connection
}
