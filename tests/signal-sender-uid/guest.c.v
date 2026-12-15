// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import os

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <sched.h>
#include <signal.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.__errno_location() &i32
fn C._exit(i32)
fn C.getuid() u32
fn C.kill(i32, i32) i32
fn C.mount(&char, &char, &char, u64, voidptr) i32
fn C.prctl(i32, ...voidptr) i32
fn C.reboot(i32) i32
fn C.setgid(u32) i32
fn C.setgroups(uint, voidptr) i32
fn C.setuid(u32) i32
fn C.sigtimedwait(&C.sigset_t, voidptr, &C.timespec) i32
fn C.syscall(i64, ...voidptr) i64
fn C.unshare(i32) i32
fn C.waitpid(i32, &i32, i32) i32

struct SenderInfo {
mut:
	signum i32
	err    i32
	code   i32
	align  i32
	pid    i32
	uid    u32
	value  u64
	tail   [96]u8
}

struct QueueNotification {
	value  u64
	signum i32
	kind   i32
	tail   [48]u8
}

const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const mapped_uid = u32(42)
const overflow_uid = u32(65534)
const notification_value = u64(0x716d5f756964)
const queue_value = u64(0x7369675f756964)
const queue_name = c'signal-sender-uid'

fn last_error() i32 {
	return unsafe { *C.__errno_location() }
}

fn require(ok bool, description string) ! {
	if !ok { return error('${description} (errno ${last_error()})') }
}

fn report(serial i32, message string) {
	line := message + '\n'
	C.write(serial, line.str, line.len)
}

fn wait_ok(pid i32, description string) ! {
	mut status := i32(-1)
	got := unsafe { C.waitpid(pid, &status, 0) }
	require(got == pid && status == 0, '${description} status ${status}')!
}

fn sync_pipe() ![2]i32 {
	mut fds := [2]i32{}
	require(unsafe { C.pipe(&fds[0]) } == 0, 'create synchronization pipe')!
	return fds
}

fn write_id(fd i32, id i32) ! {
	require(unsafe { C.write(fd, &id, sizeof(i32)) } == sizeof(i32), 'publish receiver readiness')!
}

fn read_id(fd i32) !i32 {
	mut id := i32(0)
	require(unsafe { C.read(fd, &id, sizeof(i32)) } == sizeof(i32) && id > 0, 'read receiver readiness')!
	return id
}

fn write_map(path &char, value string) ! {
	fd := C.open(path, C.O_WRONLY, 0)
	require(fd >= 0, 'open ${unsafe { cstring_to_vstring(path) }}')!
	defer { C.close(fd) }
	require(C.write(fd, value.str, value.len) == value.len, 'write ${unsafe { cstring_to_vstring(path) }}')!
}

fn block_signals() ! {
	mut set := C.sigset_t{}
	unsafe { C.sigemptyset(&set) }
	for sig in [C.SIGUSR1, C.SIGUSR2, C.SIGURG, C.SIGALRM, C.SIGWINCH, C.SIGIO, C.SIGPIPE, C.SIGTERM]! {
		require(unsafe { C.sigaddset(&set, sig) } == 0, 'add blocked signal ${sig}')!
	}
	require(unsafe { C.sigprocmask(C.SIG_BLOCK, &set, nil) } == 0, 'block test signals')!
}

fn expect_sender(signum i32, code i32, pid i32, uid u32, value u64, description string) ! {
	mut set := C.sigset_t{}
	mut info := SenderInfo{}
	limit := C.timespec{ tv_sec: 3 }
	unsafe { C.sigemptyset(&set) }
	require(unsafe { C.sigaddset(&set, signum) } == 0, 'prepare sigtimedwait mask')!
	require(unsafe { C.sigtimedwait(&set, voidptr(&info), &limit) } == signum, '${description} sigtimedwait')!
	require(info.signum == signum && info.err == 0 && info.code == code && info.pid == pid
		&& info.uid == uid && info.value == value,
		'${description} expected code=${code} pid=${pid} uid=${uid} value=${value}, got code=${info.code} pid=${info.pid} uid=${info.uid} value=${info.value}')!
}

fn check_broken_pipe(pid i32) ! {
	fds := sync_pipe()!
	C.close(fds[0])
	defer { C.close(fds[1]) }
	require(C.write(fds[1], c'x', 1) == -1 && last_error() == C.EPIPE, 'write to closed pipe')!
	expect_sender(C.SIGPIPE, C.SI_USER, pid, mapped_uid, 0, 'broken pipe')!
}

fn check_user_siginfo(pid i32) ! {
	info := SenderInfo{
		signum: C.SIGTERM
		code:   C.SI_QUEUE
		pid:    2345
		uid:    12345
		value:  queue_value
	}
	require(unsafe { C.syscall(C.SYS_rt_sigqueueinfo, pid, C.SIGTERM, &info) } == 0, 'supply a SIGTERM siginfo')!
	expect_sender(C.SIGTERM, C.SI_QUEUE, info.pid, info.uid, info.value, 'caller-supplied siginfo')!
}

fn receive_nested(root_ready i32, parent_ready i32, mq i32, parent i32, root i32, serial i32, mq_uid u32) ! {
	require(C.unshare(C.CLONE_NEWUSER) == 0, 'create nested user namespace')!
	write_map(c'/proc/self/uid_map', '42 0 1\n')!
	write_map(c'/proc/self/gid_map', '42 0 1\n')!
	require(C.getuid() == mapped_uid, 'enter nested mapped UID')!
	event := QueueNotification{
		value:  notification_value
		signum: C.SIGIO
		kind:   C.SIGEV_SIGNAL
	}
	require(unsafe { C.syscall(C.SYS_mq_notify, mq, &event) } == 0, 'register message queue signal')!
	pid := C.getpid()
	write_id(root_ready, pid)!
	write_id(parent_ready, pid)!
	expect_sender(C.SIGUSR1, C.SI_USER, parent, mapped_uid, 0, 'kill')!
	expect_sender(C.SIGURG, C.SI_TKILL, parent, mapped_uid, 0, 'tgkill')!
	expect_sender(C.SIGALRM, C.SI_TKILL, parent, mapped_uid, 0, 'tkill')!
	expect_sender(C.SIGWINCH, C.SI_USER, parent, mapped_uid, 0, 'pidfd_send_signal')!
	check_broken_pipe(pid)!
	report(serial, 'HWTEST CASE nested receiver maps kernel senders to UID 42')
	expect_sender(C.SIGIO, C.SI_MESGQ, parent, mq_uid, notification_value, 'mq_notify')!
	report(serial, 'HWTEST CASE nested message queue notification reports sender UID ${mq_uid}')
	expect_sender(C.SIGUSR2, C.SI_USER, root, overflow_uid, 0, 'unmapped root kill')!
	report(serial, 'HWTEST CASE nested receiver reports unmapped sender UID 65534')
	check_user_siginfo(pid)!
	report(serial, 'HWTEST CASE caller-supplied siginfo fields survive unchanged')
}

fn send_mapped(child i32, mq i32) ! {
	require(C.kill(child, C.SIGUSR1) == 0, 'send kill signal')!
	require(C.syscall(C.SYS_tgkill, child, child, C.SIGURG) == 0, 'send tgkill signal')!
	require(C.syscall(C.SYS_tkill, child, C.SIGALRM) == 0, 'send tkill signal')!
	pidfd := i32(C.syscall(C.SYS_pidfd_open, child, 0))
	require(pidfd >= 0, 'open receiver pidfd')!
	defer { C.close(pidfd) }
	require(unsafe { C.syscall(C.SYS_pidfd_send_signal, pidfd, C.SIGWINCH, nil, 0) } == 0, 'send default pidfd siginfo')!
	require(C.syscall(C.SYS_mq_timedsend, mq, c'x', uint(1), 0, voidptr(0)) == 0, 'trigger message queue signal')!
}

fn exercise(root_ready i32, root i32, serial i32, mq_uid u32) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0,
		'drop to ordinary credentials')!
	require(C.prctl(C.PR_SET_DUMPABLE, voidptr(1), voidptr(0), voidptr(0), voidptr(0)) == 0,
		'restore ordinary procfs ownership')!
	block_signals()!
	pid := C.getpid()
	require(C.kill(pid, C.SIGUSR1) == 0, 'send initial namespace signal')!
	expect_sender(C.SIGUSR1, C.SI_USER, pid, 1000, 0, 'initial namespace kill')!
	report(serial, 'HWTEST CASE initial namespace preserves ordinary UID 1000')

	require(C.unshare(C.CLONE_NEWUSER) == 0, 'create outer user namespace')!
	write_map(c'/proc/self/uid_map', '0 1000 1\n')!
	write_map(c'/proc/self/setgroups', 'deny\n')!
	write_map(c'/proc/self/gid_map', '0 1000 1\n')!
	require(C.getuid() == 0, 'enter outer mapped UID')!
	attr := [i64(0), 1, 1, 0, 0, 0, 0, 0]!
	mq := i32(unsafe { C.syscall(C.SYS_mq_open, queue_name, C.O_CREAT | C.O_EXCL | C.O_RDWR, 0o600, &attr[0]) })
	require(mq >= 0, 'create ordinary message queue')!
	defer { C.close(mq) }
	require(C.syscall(C.SYS_mq_unlink, queue_name) == 0, 'unlink message queue name')!
	fds := sync_pipe()!
	child := C.fork()
	require(child >= 0, 'fork nested receiver')!
	if child == 0 {
		C.close(fds[0])
		receive_nested(root_ready, fds[1], mq, pid, root, serial, mq_uid) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	C.close(root_ready)
	C.close(fds[1])
	receiver := read_id(fds[0])!
	C.close(fds[0])
	require(receiver == child, 'nested receiver PID')!
	send_mapped(child, mq)!
	wait_ok(child, 'nested receiver')!
}

fn run(serial i32, mq_uid u32) ! {
	require(unsafe { C.mount(c'proc', c'/proc', c'proc', 0, nil) } == 0 || last_error() == C.EBUSY,
		'mount procfs')!
	fds := sync_pipe()!
	root := C.getpid()
	child := C.fork()
	require(child >= 0, 'fork ordinary worker')!
	if child == 0 {
		C.close(fds[0])
		exercise(fds[1], root, serial, mq_uid) or {
			report(serial, 'HWTEST FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	C.close(fds[1])
	receiver := read_id(fds[0])!
	C.close(fds[0])
	require(C.kill(receiver, C.SIGUSR2) == 0, 'send signal from unmapped root')!
	wait_ok(child, 'ordinary worker')!
}

fn main() {
	reference := os.args.contains('--reference')
	serial := if reference { i32(1) } else { C.open(serial_device, C.O_WRONLY, 0) }
	if serial < 0 { exit(1) }
	report(serial, 'HWTEST START signal-sender-uid')
	// Linux 6.12.51 maps the notification UID twice between these namespaces.
	mq_uid := if reference { overflow_uid } else { mapped_uid }
	run(serial, mq_uid) or {
		report(serial, 'HWTEST FAIL ${err}')
		if reference { report(serial, 'LINUX SIGNALSENDERUID FAIL ${err}') }
		C.reboot(C.RB_POWER_OFF)
		return
	}
	report(serial, 'HWTEST PASS signal-sender-uid')
	if reference {
		report(serial, 'LINUX SIGNALSENDERUID SUMMARY: UID 1000, nested UID 42, overflow UID 65534, supplied siginfo, mq_notify UID ${mq_uid}')
		report(serial, 'LINUX SIGNALSENDERUID REFERENCE: PASS')
	}
	C.reboot(C.RB_POWER_OFF)
}
