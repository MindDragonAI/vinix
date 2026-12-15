// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import sourcecommand
import time

#include <fcntl.h>
#include <grp.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() i32
fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(i32, &i32, i32) i32
fn C._exit(int)
fn C.reboot(int) int
fn C.mount(&char, &char, &char, u64, voidptr) int

const gdb = ['/usr/bin/gdb', '-nx', '-iex', 'set auto-load off', '--batch']
const environment = {'PATH': '/usr/bin:/bin', 'LC_ALL': 'C', 'HOME': '/tmp'}
const inferior_log = '/tmp/native-gdb-live/inferior.log'
const output_limit = 262144

struct DebuggerRun {
mut:
	timed_out bool
}

fn require(ok bool, reason string) ! {
	if !ok { return error(reason) }
}

fn debugger(label string, args []string) !sourcecommand.Output {
	result := sourcecommand.capture_full([...gdb, ...args], environment, 45, 262144,
		unsafe { nil })!
	println('NATIVE GDB LIVE ${label} exit=${result.status}')
	print(result.stdout)
	eprint(result.stderr)
	return result
}

fn monitor_inferior(pid int, context voidptr) ! {
	mut run := unsafe { &DebuggerRun(context) }
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for {
		if os.file_size(inferior_log) > output_limit { return error('debugger log exceeded its limit') }
		if sourcecommand.child_exit(pid)!.exited { return }
		if time.sys_mono_now() >= deadline {
			if blocked := os.read_file('/proc/${pid}/syscall') {
				println('NATIVE GDB LIVE debugger syscall at deadline ${blocked.trim_space()}')
			}
			run.timed_out = true
			return error('debugger deadline')
		}
		time.sleep(25 * time.millisecond)
	}
}

fn run_inferior() ! {
	mut run := DebuggerRun{}
	args := [...gdb, '-ex', 'set startup-with-shell off', '-ex', 'set disable-randomization off',
		'-ex', 'set debug linux-nat on', '-ex', 'set debug infrun on', '-ex', 'target native',
		'-ex', 'break vinix_dwarf_probe', '-ex', 'run', '-ex',
		r'printf "INFERIOR ARGUMENT %d\n", value', '-ex', 'continue', '/debug/dwarf-probe']
	result := sourcecommand.run_logged_owned(args, environment, unsafe { nil }, inferior_log,
		false, '', monitor_inferior, unsafe { &run }, 1) or {
		if os.file_size(inferior_log) <= output_limit {
			if output := os.read_file(inferior_log) {
				print(output)
				if run.timed_out && output.contains('waitpid(-1, ...) returned -1, Invalid argument')
					&& output.contains('wait_for_signal: about to sigsuspend') {
					println('NATIVE GDB LIVE BLOCKED waitpid(-1, __WALL | WNOHANG) returned EINVAL')
					return
				}
			}
		}
		return err
	}
	require(os.file_size(inferior_log) <= output_limit, 'debugger log exceeded its limit')!
	output := os.read_file(inferior_log)!
	println('NATIVE GDB LIVE inferior exit=${result.status}')
	print(output)
	if result.status == 0 && output.contains('Breakpoint 1,')
		&& output.contains('INFERIOR ARGUMENT 20\n') && output.contains('exited normally') {
		println('NATIVE GDB LIVE PASS own child breakpoint, argument and normal exit')
		return
	}
	return error('debugger finished without a complete child verdict')
}

fn as_developer() ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0,
		'could not drop privileges')!
	require(os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'expected UID/GID 1000')!
	version := debugger('version', ['--version'])!
	require(version.status == 0 && version.stdout.starts_with('GNU gdb (GDB) 16.3\n'),
		'expected GNU GDB 16.3')!
	config := debugger('configuration', ['--configuration'])!
	target := $if amd64 { 'x86_64-linux-musl' } $else { 'aarch64-linux-musl' }
	require(config.status == 0 && config.stdout.contains('--host=${target} --target=${target}\n')
		&& config.stdout.contains('--without-python')
		&& config.stdout.contains('--without-guile') && config.stdout.contains('--without-debuginfod'),
		'expected the matching Linux host and target triplets')!
	println('NATIVE GDB LIVE UID/GID 1000 GNU GDB 16.3')
	run_inferior()!
}

fn redirect_console(path &char) {
	fd := C.open(path, C.O_WRONLY | C.O_CLOEXEC)
	if fd >= 0 {
		C.dup2(fd, 1)
		C.dup2(fd, 2)
		if fd > 2 { C.close(fd) }
	}
}

fn qualify() ! {
	if os.uname().sysname == 'Linux' {
		require(C.mount(c'devtmpfs', c'/dev', c'devtmpfs', 0, unsafe { nil }) == 0,
			'could not mount devtmpfs in Linux control')!
		redirect_console(c'/dev/console')
	} else {
		$if amd64 { redirect_console(c'/dev/com1') }
	}
	println('HWTEST START native-gdb-live')
	if !os.is_file('/proc/self/status') {
		require(C.mount(c'proc', c'/proc', c'proc', 0, unsafe { nil }) == 0, 'could not mount procfs')!
	}
	os.mkdir('/tmp/native-gdb-live', mode: 0o700)!
	os.chown('/tmp/native-gdb-live', 1000, 1000)!
	pid := C.fork()
	require(pid >= 0, 'could not start developer')!
	if pid == 0 {
		as_developer() or {
			eprintln('NATIVE GDB LIVE FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := i32(0)
	waited := C.waitpid(pid, &status, 0)
	require(waited == pid && status == 0, 'developer exited with wait status ${status}')!
}

fn main() {
	qualify() or {
		eprintln('NATIVE GDB LIVE FAIL ${err}')
		for { time.sleep(time.second) }
	}
	println('HWTEST END native-gdb-live')
	if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('NATIVE GDB LIVE FAIL power off') }
}
