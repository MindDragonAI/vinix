// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import time

#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() int
fn C.pipe(&i32) int
fn C.pause() int
fn C._exit(int)
fn C.waitpid(int, &int, int) int
fn C.setgroups(u32, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.prctl(int, ...int) int

const diagnostics_program = '/usr/bin/vinix-diagnostics'
const admin_program = '/usr/bin/vinix-admin'

@[noinline]
fn stack_fixture_block(fd int) {
	mut byte := u8(0)
	address := &byte
	descriptor := u64(fd)
	// Place the blocked syscall PC inside this known function on each ISA.
	$if arm64 {
		asm volatile arm64 {
			mov x0, descriptor
			mov x1, address
			mov x2, 1
			mov x8, 63
			svc 0
			nop
			; ; r (descriptor) r (address)
			; x0 x1 x2 x8 memory
		}
	} $else $if amd64 {
		asm volatile amd64 {
			mov rdi, descriptor
			mov rsi, address
			mov rdx, 1
			mov rax, 0
			syscall
			nop
			; ; r (descriptor) r (address)
			; rdi rsi rdx rax rcx r11 memory
		}
	}
}

fn emit(label string, data string) {
	println('HWTEST ${label} ${data.bytes().hex()}')
	flush_stdout()
}

fn capture(program string, args []string) !string {
	mut child := os.new_process(program)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${program}: ${output.trim_space()}') }
	return output
}

fn sample(pid int) !string {
	maps_path := '/proc/${pid}/maps'
	for _ in 0 .. 30 {
		before := os.read_file(maps_path)!
		output := capture(diagnostics_program, ['stack', pid.str()])!
		after := os.read_file(maps_path)!
		if before == after && after.contains('/sbin/init') && output.contains('"sampled"') {
			observation := capture(diagnostics_program, ['observe', pid.str(), '1', '--stack'])!
			stack_capture := capture(diagnostics_program, ['capture-stack', pid.str(), '--thread', pid.str(), '1'])!
			admin_capture := capture(admin_program, ['diagnostics', 'capture-stack', pid.str(), '1'])!
			thread_capture := capture(admin_program, ['diagnostics', 'capture-stack', pid.str(),
				'--thread', pid.str(), '1'])!
			if os.read_file(maps_path)! != after { return error('fixture mappings changed during observation') }
			emit('STACK', output)
			emit('MAPS', after)
			emit('OBSERVATION', observation)
			emit('CAPTURE', stack_capture)
			emit('ADMIN_CAPTURE', admin_capture)
			emit('ADMIN_THREAD_CAPTURE', thread_capture)
			emit('BOOT_ID', os.read_file('/proc/sys/kernel/random/boot_id')!.trim_space())
			return after
		}
		time.sleep(40 * time.millisecond)
	}
	return error('no stable blocked stack in the PIE fixture')
}

fn refused_capture(change_maps bool) ! {
	mut gate := [2]i32{}
	if C.pipe(&gate[0]) != 0 { return error('could not make capture test pipe') }
	pid := C.fork()
	if pid == 0 {
		C.close(gate[1])
		stack_fixture_block(gate[0])
		if change_maps {
			ptr := unsafe { C.mmap(nil, 64 * 1024 * 1024, C.PROT_READ, C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0) }
			if ptr == voidptr(C.MAP_FAILED) { C._exit(4) }
		} else if C.prctl(C.PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 {
			C._exit(5)
		}
		stack_fixture_block(gate[0])
		C._exit(0)
	}
	C.close(gate[0])
	defer { C.close(gate[1]) }
	if pid < 0 { return error('could not fork capture test child') }
	mut collector := os.new_process(admin_program)
	defer { collector.close() }
	collector.set_args(['diagnostics', 'capture-stack', pid.str(), '3'])
	collector.set_redirect_stdio()
	collector.run()
	if collector.pid <= 0 { return error('could not launch stack capture') }
	nanosleep := int(C.SYS_nanosleep)
	clock_nanosleep := int(C.SYS_clock_nanosleep)
	mut sleeping := false
	for _ in 0 .. 100 {
		syscall := os.read_file('/proc/${collector.pid}/syscall') or { '' }
		if syscall.starts_with('${nanosleep} ') || syscall.starts_with('${clock_nanosleep} ') {
			sleeping = true
			break
		}
		time.sleep(20 * time.millisecond)
	}
	byte := u8(1)
	if !sleeping || C.write(gate[1], &byte, 1) != 1 {
		return error('stack capture did not reach its sampling interval')
	}
	output := collector.stdout_slurp()
	diagnostic := collector.stderr_slurp()
	collector.wait()
	mut status := 0
	if C.write(gate[1], &byte, 1) != 1 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('capture test child did not complete its change')
	}
	expected := if change_maps { 'task maps changed during stack capture' } else { 'permission denied for task inspection' }
	if collector.code != 1 || output.len != 0 || !diagnostic.contains(expected) {
		return error('expected stack capture refusal for ${expected}, got ${diagnostic.trim_space()}')
	}
	emit('CAPTURE_REFUSED', expected)
}

@[noinline]
fn stack_fixture_crash() {
	$if arm64 {
		asm volatile arm64 { brk 0 }
	} $else $if amd64 {
		asm volatile amd64 { ud2 }
	}
}

fn capture_crash(pid int, gate int, maps string) ! {
	status := os.read_file('/proc/${pid}/status')!
	prefix := 'VinixAccountingId:'
	ids := status.split_into_lines().filter(it.starts_with(prefix))
	if ids.len != 1 || os.read_file('/proc/${pid}/maps')! != maps {
		return error('could not associate the retained crash with the sampled process')
	}
	byte := u8(1)
	mut exit_status := 0
	signal := $if arm64 { C.SIGTRAP } $else { C.SIGILL }
	if C.write(gate, &byte, 1) != 1 || C.waitpid(pid, &exit_status, 0) != pid
		|| !C.WIFSIGNALED(exit_status) || C.WTERMSIG(exit_status) != signal {
		return error('fixture did not execute the expected faulting instruction')
	}
	emit('CRASH_ID', ids[0][prefix.len..].trim_space())
	emit('CRASHES', capture(diagnostics_program, ['crashes'])!)
}

fn exercise() ! {
	help := capture(admin_program, ['help', 'diagnostics'])!
	if !help.contains('diagnostics capture-stack PID [--thread TID] SECONDS') {
		return error('stack capture is missing from administrative help')
	}
	mut pipe := [2]i32{}
	if C.pipe(&pipe[0]) != 0 { return error('could not make a fixture pipe') }
	pid := C.fork()
	if pid == 0 {
		C.close(pipe[1])
		stack_fixture_block(pipe[0])
		stack_fixture_crash()
		C._exit(1)
	}
	C.close(pipe[0])
	defer { C.close(pipe[1]) }
	if pid < 0 { return error('could not fork blocked fixture child') }
	maps := sample(pid)!
	capture_crash(pid, pipe[1], maps)!
	refused_capture(true)!
	refused_capture(false)!
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			C.close(fd)
		}
	}
	println('HWTEST START user-stack-symbolize')
	flush_stdout()
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| C.getuid() != 1000 || C.getgid() != 1000 || C.prctl(C.PR_SET_DUMPABLE, 1, 0, 0, 0) != 0 {
		println('HWTEST FAIL user-stack-symbolize: could not switch to UID/GID 1000')
		flush_stdout()
		C._exit(1)
	}
	println('HWTEST UID/GID 1000')
	exercise() or {
		println('HWTEST FAIL user-stack-symbolize: ${err.msg()}')
		flush_stdout()
		C._exit(1)
	}
	println('HWTEST PASS user-stack-symbolize')
	flush_stdout()
	for { C.pause() }
}
