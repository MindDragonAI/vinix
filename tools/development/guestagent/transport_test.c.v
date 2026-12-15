// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import time

#include <signal.h>
#include <sys/socket.h>

fn C.socketpair(int, int, int, &i32) int
fn C.kill(int, int) int

fn receive_reply(fd int, size int) !string {
	mut data := []u8{len: size}
	mut received := 0
	deadline := time.ticks() + 5000
	for received < size {
		if time.ticks() >= deadline { return error('guest agent reply expired') }
		if wait_events(fd, C.POLLIN, 100)! & C.POLLIN == 0 { continue }
		count := unsafe { C.read(fd, &data[received], uint(size - received)) }
		if count <= 0 { return error('guest agent response ended early') }
		received += int(count)
	}
	return data.bytestr()
}

fn test_guest_agent_replies_over_a_nonblocking_stream() ! {
	mut sockets := [2]i32{}
	assert C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, &sockets[0]) == 0
	assert C.fcntl(sockets[0], C.F_SETFL, C.O_NONBLOCK) == 0
	assert C.fcntl(sockets[1], C.F_SETFL, C.O_NONBLOCK) == 0
	agent := C.fork()
	assert agent >= 0
	if agent == 0 {
		C.close(sockets[1])
		serve(sockets[0]) or { C._exit(1) }
		C._exit(0)
	}
	C.close(sockets[0])
	defer {
		C.close(sockets[1])
		C.kill(agent, C.SIGTERM)
		mut status := 0
		for C.waitpid(agent, &status, 0) < 0 {
			if C.errno != C.EINTR { break }
		}
	}
	write_reply(sockets[1], '{"stale":[')!
	write_reply(sockets[1], '\xff{"execute":"guest-sync-delimited","arguments":{"id":')!
	write_reply(sockets[1], '9223372036854775807}}\n{"execute":"guest-ping","id":"a"}\n')!
	expected := '\xff{"return":9223372036854775807}\n{"return":{},"id":"a"}\n'
	assert receive_reply(sockets[1], expected.len)! == expected
	for i in 0 .. 12 {
		write_reply(sockets[1], '{"execute":"guest-ping","id":${i}}\n')!
		pong := '{"return":{},"id":${i}}\n'
		assert receive_reply(sockets[1], pong.len)! == pong
	}
}
