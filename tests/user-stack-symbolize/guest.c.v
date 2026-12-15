// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os
import time

#include <fcntl.h>
#include <grp.h>
#include <pthread.h>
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
fn C.syscall(i64, ...) i64
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) int
fn C.pthread_join(C.pthread_t, voidptr) int

struct C.pthread_t {}

const diagnostics_program = '/usr/bin/vinix-diagnostics'
const admin_program = '/usr/bin/vinix-admin'

@[noinline]
fn stack_fixture_block(fd int) u8 {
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
	return byte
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

fn wait_for_capture_interval(pid int) ! {
	nanosleep := int(C.SYS_nanosleep)
	clock_nanosleep := int(C.SYS_clock_nanosleep)
	for _ in 0 .. 100 {
		syscall := os.read_file('/proc/${pid}/syscall') or { '' }
		if syscall.starts_with('${nanosleep} ') || syscall.starts_with('${clock_nanosleep} ') {
			return
		}
		time.sleep(20 * time.millisecond)
	}
	return error('stack capture did not reach its sampling interval')
}

fn require_capture_refusal(mut collector os.Process, expected string) ! {
	output := collector.stdout_slurp()
	diagnostic := collector.stderr_slurp()
	collector.wait()
	if collector.code != 1 || output.len != 0 || !diagnostic.contains(expected) {
		return error('expected stack capture refusal for ${expected}, got ${diagnostic.trim_space()}')
	}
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
	wait_for_capture_interval(collector.pid)!
	byte := u8(1)
	if C.write(gate[1], &byte, 1) != 1 {
		return error('could not release the capture test child')
	}
	expected := if change_maps { 'task maps changed during stack capture' } else { 'permission denied for task inspection' }
	require_capture_refusal(mut collector, expected)!
	mut status := 0
	if C.write(gate[1], &byte, 1) != 1 || C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('capture test child did not complete its change')
	}
	emit('CAPTURE_REFUSED', expected)
}

struct WorkerChannels {
	gate  int
	reply int
}

@[noinline]
fn stack_fixture_worker(context voidptr) voidptr {
	channels := unsafe { *(&WorkerChannels(context)) }
	tid := i32(C.syscall(C.SYS_gettid))
	if C.write(channels.reply, &tid, sizeof(tid)) != sizeof(tid) { C._exit(2) }
	for {
		action := stack_fixture_block(channels.gate)
		if action == `e` { break }
		if action !in [`d`, `r`]!
			|| C.prctl(C.PR_SET_DUMPABLE, if action == `d` { 0 } else { 1 }, 0, 0, 0) != 0
			|| C.write(channels.reply, &action, 1) != 1 {
			C._exit(3)
		}
	}
	return unsafe { nil }
}

fn worker_command(channels WorkerChannels, action u8) ! {
	mut ack := u8(0)
	if C.write(channels.gate, &action, 1) != 1 || C.read(channels.reply, &ack, 1) != 1 || ack != action {
		return error('worker did not acknowledge ${action.ascii_str()}')
	}
}

fn sample_worker(pid int, tid int) ! {
	proc_task := '/proc/${pid}/task/${tid}'
	read_syscall := int(C.SYS_read)
	read_prefix := '${read_syscall} '
	for _ in 0 .. 100 {
		if os.read_file(proc_task + '/syscall')!.starts_with(read_prefix) { break }
		time.sleep(20 * time.millisecond)
	}
	if !os.read_file(proc_task + '/syscall')!.starts_with(read_prefix) {
		return error('worker never entered the blocked read')
	}
	status := os.read_file(proc_task + '/status')!
	if !status.contains('Tgid:\t${pid}\n') || !status.contains('Pid:\t${tid}\n') {
		return error('independent procfs status did not identify the worker')
	}
	maps_path := '/proc/${pid}/maps'
	maps := os.read_file(maps_path)!
	raw_stack := os.read_file(proc_task + '/user_stack')!
	if !maps.contains('/sbin/init') || raw_stack.split_into_lines().len < 2 {
		return error('worker is missing the expected mapping or call chain')
	}
	observation := capture(diagnostics_program, ['observe', pid.str(), '--thread', tid.str(), '1',
		'--stack'])!
	worker_capture := capture(admin_program, ['diagnostics', 'capture-stack', pid.str(), '--thread',
		tid.str(), '1'])!
	if os.read_file(maps_path)! != maps || os.read_file(proc_task + '/user_stack')! != raw_stack {
		return error('worker maps or raw stack changed between independent readings')
	}
	emit('WORKER_IDS', '${pid} ${tid}')
	emit('WORKER_ACCOUNTING_ID', fixture_accounting_id(os.read_file('/proc/${pid}/status')!)!)
	emit('WORKER_MAPS', maps)
	emit('WORKER_RAW_STACK', raw_stack)
	emit('WORKER_OBSERVATION', observation)
	emit('WORKER_CAPTURE', worker_capture)
}

struct FixtureStableWait {
	tid            int
	syscall_number int
}

struct FixtureHangReport {
	version       int
	boot_id       string
	pid           int
	accounting_id string
	samples       int
	thread_count  int
	stable_waits  []FixtureStableWait
}

fn sample_hang(pid int, tid int) ! {
	data := capture(diagnostics_program, ['hang-report', pid.str(), '1'])!
	emit('HANG_REPORT', data)
	if capture(admin_program, ['diagnostics', 'hang-report', pid.str(), '1'])! != data {
		return error('administrative hang report differs from the direct report')
	}
	report := json2.decode[FixtureHangReport](data)!
	// TIDs are assigned independently of creation order.
	leader_index := if pid < tid { 0 } else { 1 }
	worker_index := 1 - leader_index
	accounting_id := fixture_accounting_id(os.read_file('/proc/${pid}/status')!)!
	if report.version != 1 || report.pid != pid || report.accounting_id != accounting_id
		|| report.boot_id != os.read_file('/proc/sys/kernel/random/boot_id')!.trim_space()
		|| report.samples != 2 || report.thread_count != 2 || report.stable_waits.len != 2
		|| report.stable_waits[leader_index].tid != pid
		|| report.stable_waits[leader_index].syscall_number != int(C.SYS_futex)
		|| report.stable_waits[worker_index].tid != tid
		|| report.stable_waits[worker_index].syscall_number != int(C.SYS_read) {
		return error('hang report did not identify the two independently blocked threads')
	}
}

fn refuse_worker_inspection(args []string, channels WorkerChannels, action u8, reason string) ! {
	mut collector := os.new_process(admin_program)
	defer { collector.close() }
	collector.set_args(['diagnostics', ...args])
	collector.set_redirect_stdio()
	collector.run()
	if collector.pid <= 0 { return error('could not launch worker inspection') }
	if action != 0 {
		wait_for_capture_interval(collector.pid)!
		worker_command(channels, action)!
	}
	require_capture_refusal(mut collector, reason)!
}

fn exercise_worker() ! {
	mut gate := [2]i32{}
	mut reply := [2]i32{}
	if C.pipe(&gate[0]) != 0 || C.pipe(&reply[0]) != 0 { return error('could not make worker pipes') }
	pid := C.fork()
	if pid == 0 {
		C.close(gate[1])
		C.close(reply[0])
		channels := WorkerChannels{gate[0], reply[1]}
		mut worker := C.pthread_t{}
		if C.pthread_create(&worker, unsafe { nil }, stack_fixture_worker, &channels) != 0
			|| C.pthread_join(worker, unsafe { nil }) != 0 || C.write(reply[1], c'e', 1) != 1 {
			C._exit(5)
		}
		for { C.pause() }
	}
	C.close(gate[0])
	C.close(reply[1])
	defer {
		C.close(gate[1])
		C.close(reply[0])
	}
	if pid < 0 { return error('could not fork worker fixture process') }
	defer {
		C.kill(pid, C.SIGKILL)
		mut child_status := 0
		C.waitpid(pid, &child_status, 0)
	}
	channels := WorkerChannels{gate[1], reply[0]}
	mut tid := i32(0)
	if C.read(channels.reply, &tid, sizeof(tid)) != sizeof(tid) || tid <= 0 || tid == pid {
		return error('worker did not report a distinct TID')
	}
	sample_worker(pid, tid)!
	sample_hang(pid, tid)!
	stack_args := ['capture-stack', pid.str(), '--thread', tid.str(), '5']
	hang_args := ['hang-report', pid.str(), '3']
	refuse_worker_inspection(['capture-stack', os.getpid().str(), '--thread', tid.str(), '3'], channels,
		0, 'task unavailable')!
	refuse_worker_inspection(stack_args, channels, `d`, 'permission denied for task inspection')!
	worker_command(channels, `r`)!
	refuse_worker_inspection(hang_args, channels, `d`, 'permission denied for task inspection')!
	worker_command(channels, `r`)!
	// Use both collectors on the same thread-exit transition.
	mut stack_collector := os.new_process(admin_program)
	defer { stack_collector.close() }
	stack_collector.set_args(['diagnostics', ...stack_args])
	stack_collector.set_redirect_stdio()
	stack_collector.run()
	if stack_collector.pid <= 0 { return error('could not launch worker stack capture') }
	wait_for_capture_interval(stack_collector.pid)!
	refuse_worker_inspection(hang_args, channels, `e`, 'task unavailable')!
	require_capture_refusal(mut stack_collector, 'task status is unavailable')!
	// The leader acknowledges joining the worker and remains independently inspectable.
	if !os.read_file('/proc/${pid}/status')!.contains('State:\tS (sleeping)') {
		return error('worker leader did not stay alive after the join')
	}
	println('HWTEST WORKER REFUSALS wrong process, revoked access, exited thread')
	println('HWTEST HANG REPORT REFUSALS revoked access, exited thread')
}

@[noinline]
fn stack_fixture_crash() {
	$if arm64 {
		asm volatile arm64 { brk 0 }
	} $else $if amd64 {
		asm volatile amd64 { ud2 }
	}
}

fn fixture_accounting_id(status string) !string {
	prefix := 'VinixAccountingId:'
	ids := status.split_into_lines().filter(it.starts_with(prefix))
	if ids.len != 1 { return error('fixture process accounting ID is missing') }
	return ids[0][prefix.len..].trim_space()
}

fn capture_crash(pid int, gate int, maps string) ! {
	accounting_id := fixture_accounting_id(os.read_file('/proc/${pid}/status')!)!
	if os.read_file('/proc/${pid}/maps')! != maps {
		return error('could not associate the retained crash with the sampled process')
	}
	byte := u8(1)
	mut exit_status := 0
	signal := $if arm64 { C.SIGTRAP } $else { C.SIGILL }
	if C.write(gate, &byte, 1) != 1 || C.waitpid(pid, &exit_status, 0) != pid
		|| !C.WIFSIGNALED(exit_status) || C.WTERMSIG(exit_status) != signal {
		return error('fixture did not execute the expected faulting instruction')
	}
	emit('CRASH_ID', accounting_id)
	emit('CRASHES', capture(diagnostics_program, ['crashes'])!)
}

fn exercise() ! {
	help := capture(admin_program, ['help', 'diagnostics'])!
	if !help.contains('diagnostics capture-stack PID [--thread TID] SECONDS')
		|| !help.contains('diagnostics hang-report PID SECONDS') {
		return error('stack capture or hang report is missing from administrative help')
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
	exercise_worker()!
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
