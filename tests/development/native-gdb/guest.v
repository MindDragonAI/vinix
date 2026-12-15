// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import sourcecommand
import time

#include <fcntl.h>
#include <grp.h>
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
fn C.pipe(&i32) int

const gdb = ['/usr/bin/gdb', '-nx', '-iex', 'set auto-load off']
const env = {'PATH': '/usr/bin:/bin', 'LC_ALL': 'C', 'HOME': '/tmp'}
const probe = '/debug/dwarf-probe'
const mi_input = '1-file-exec-and-symbols ${probe}\n2-symbol-list-lines /debug/source/dwarf.v\n3-gdb-exit\n'

fn require(ok bool, reason string) ! {
	if !ok { return error(reason) }
}

fn transcript(label string, result sourcecommand.Output) string {
	println('NATIVE GDB ${label} exit=${result.status}')
	print(result.stdout)
	eprint(result.stderr)
	return result.stdout
}

fn batch(label string, args []string) !string {
	result := sourcecommand.capture_full([...gdb, '--batch', ...args], env, 40, 32768,
		unsafe { nil })!
	output := transcript(label, result)
	require(result.status == 0, 'GDB ${label} command failed')!
	return output
}

fn core_replay() ! {
	registers := $if amd64 {
		{'r12': '0x5a71', 'rip': '0x4003c9', 'rsp': '0x6fff7369c50'}
	} $else {
		{'x19': '0x5a71', 'pc': '0x212014', 'sp': '0x6fffa3b7cc0'}
	}
	signal := $if amd64 { 'SIGILL' } $else { 'SIGTRAP' }
	offset := $if amd64 { '9' } $else { '8' }
	output := batch('core', ['-ex', 'info registers ${registers.keys().join(' ')}', '-ex',
		'info symbol $pc', '/debug/core-inferior', '/debug/core'])!
	require(output.contains('Program terminated with signal ${signal},')
		&& output.contains('dumpfixture.fixture_fault_site + ${offset} in section .text'),
		'core signal or fault symbol differed')!
	mut observed := map[string]string{}
	for line in output.split_into_lines() {
		fields := line.fields()
		if fields.len >= 2 && fields[0] in registers { observed[fields[0]] = fields[1] }
	}
	for register, value in registers {
		require(observed[register] == value, 'core ${register} did not have expected value ${value}')!
	}
}

fn dwarf_replay() ! {
	output := batch('DWARF', ['-ex', 'info line vinix_dwarf_probe', '-ex',
		'ptype vinix_dwarf_probe', '-ex', 'list vinix_dwarf_probe', probe])!
	require(output.contains('Line 6 of "/debug/source/dwarf.v" starts at address ')
		&& output.contains('<vinix_dwarf_probe>') && output.contains('type = ')
		&& output.contains('return value * 2 + 2'),
		'DWARF did not resolve the V source declaration or function type')!
	mut pipe := [2]i32{}
	require(C.pipe(&pipe[0]) == 0, 'could not create MI input')!
	defer { C.close(pipe[0]) }
	written := unsafe { C.write(pipe[1], mi_input.str, mi_input.len) }
	C.close(pipe[1])
	require(written == mi_input.len, 'could not feed MI commands')!
	result := sourcecommand.capture_input([...gdb, '--interpreter=mi2'], env, pipe[0], 40,
		32768)!
	mi := transcript('MI2', result)
	require(result.status == 0 && mi.contains('1^done\n') && mi.contains('2^done,lines=[')
		&& mi.contains('line="7"') && mi.contains('3^exit\n') && !mi.contains('^error'),
		'GDB/MI did not load symbols and return source lines')!
}

fn as_developer() ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0,
		'could not drop privileges')!
	require(os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'expected UID/GID 1000')!
	version := batch('version', ['--version'])!
	require(version.starts_with('GNU gdb (GDB) 16.3\n'), 'expected GNU GDB 16.3')!
	config := batch('configuration', ['--configuration'])!
	arch := $if amd64 { 'x86_64' } $else { 'aarch64' }
	require(config.contains('--target=${arch}-vinix-linux-musl')
		&& config.contains('--without-python') && config.contains('--without-guile')
		&& config.contains('--without-debuginfod'), 'expected the offline debugger build')!
	println('NATIVE GDB UID/GID 1000 GNU GDB 16.3')
	core_replay()!
	dwarf_replay()!
	println('NATIVE GDB PASS register core, V source DWARF and MI2')
}

fn qualify() ! {
	pid := C.fork()
	require(pid >= 0, 'could not start developer')!
	if pid == 0 {
		as_developer() or {
			eprintln('NATIVE GDB FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := i32(0)
	waited := C.waitpid(pid, &status, 0)
	require(waited == pid && status == 0, 'developer exited with wait status ${status}')!
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY | C.O_CLOEXEC)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	println('HWTEST START native-gdb')
	qualify() or {
		eprintln('NATIVE GDB FAIL ${err}')
		for { time.sleep(time.second) }
	}
	println('HWTEST END native-gdb')
	if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('NATIVE GDB FAIL power off') }
}
