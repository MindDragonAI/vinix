// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module userland

import errno
import event
import katomic
import posixtimer
import proc
import usercopy

const ptrace_traceme = u32(0)
const ptrace_cont = u32(7)
const ptrace_detach = u32(17)
const ptrace_getsiginfo = u32(0x4202)
const ptrace_getregset = u32(0x4204)
const ptrace_nt_prstatus = u64(1)
const trace_interrupt = u64(1) << (sigkill - 1)

struct TraceIovec {
mut:
	base u64
	len  u64
}

struct TraceStop {
	registers [core_register_count]u64
	signal_info posixtimer.SignalInfo
}

pub fn syscall_ptrace(_ voidptr, request_word u64, pid_word u64, address u64, data u64) (u64, u64) {
	if request_word == ptrace_traceme { return trace_me() }
	if request_word !in [ptrace_getsiginfo, ptrace_getregset, ptrace_cont, ptrace_detach]! {
		return errno.err, errno.eio
	}
	pid := int(i32(pid_word))
	if pid <= 0 { return errno.err, errno.esrch }
	if request_word == ptrace_getregset { return trace_getregset(pid, address, data) }
	if request_word == ptrace_getsiginfo { return trace_getsiginfo(pid, data) }
	// Signal injection depends on the full signal-delivery-stop ABI.
	if data != 0 { return errno.err, errno.einval }
	return trace_resume(pid, request_word == ptrace_detach)
}

fn trace_me() (u64, u64) {
	task := proc.current_thread()
	mut child := task.process
	proc.lock_table()
	defer { proc.unlock_table() }
	parent := proc.process_at(child.ppid)
	if !proc.may_trace_child_locked(parent, child) { return errno.err, errno.eperm }
	child.threads_lock.acquire()
	defer { child.threads_lock.release() }
	if child.threads.len != 1 || task.tid != child.pid { return errno.err, errno.eperm }
	child.job_lock.acquire()
	defer { child.job_lock.release() }
	if child.tracer_id != 0 { return errno.err, errno.eperm }
	child.tracer_id = parent.accounting_id
	return 0, 0
}

// Called with the process table and child job locks held. A child may stop
// again after a PID is recycled only by explicitly opting in to its parent.
fn trace_owned_stop(parent &proc.Process, child &proc.Process) bool {
	return parent.accounting_id != 0 && parent.accounting_id == child.tracer_id
		&& child.ppid == parent.pid && !child.exiting && child.trace_stop != unsafe { nil }
}

fn snapshot_trace_stop(pid int, destination voidptr, signal_info bool) (u64, int) {
	parent := proc.current_thread().process
	proc.lock_table()
	defer { proc.unlock_table() }
	mut child := proc.process_at(proc.kernel_id_locked(pid))
	if child == unsafe { nil } { return errno.esrch, 0 }
	child.job_lock.acquire()
	defer { child.job_lock.release() }
	if !trace_owned_stop(parent, child) { return errno.esrch, 0 }
	if !proc.may_trace_child_locked(parent, child) { return errno.eperm, 0 }
	stop := unsafe { &TraceStop(child.trace_stop) }
	unsafe {
		if signal_info {
			*&posixtimer.SignalInfo(destination) = stop.signal_info
		} else {
			C.memcpy(destination, &stop.registers[0], sizeof(stop.registers))
		}
	}
	return 0, child.trace_signal
}

fn trace_getregset(pid int, note u64, data u64) (u64, u64) {
	if note != ptrace_nt_prstatus { return errno.err, errno.einval }
	register_size := core_register_count * sizeof(u64)
	registers := unsafe { C.vinix_stack_alloc(register_size) }
	code, _ := snapshot_trace_stop(pid, registers, false)
	if code != 0 { return errno.err, code }
	mut iov := TraceIovec{}
	if !usercopy.copy_from_user(unsafe { &iov }, data, sizeof(TraceIovec)) {
		return errno.err, errno.efault
	}
	if iov.len % sizeof(u64) != 0 { return errno.err, errno.einval }
	if iov.len > register_size { iov.len = register_size }
	if iov.len != 0 && !usercopy.copy_to_user(iov.base, registers, iov.len) {
		return errno.err, errno.efault
	}
	if !usercopy.copy_to_user(data + sizeof(u64), unsafe { &iov.len }, sizeof(u64)) {
		return errno.err, errno.efault
	}
	return 0, 0
}

fn trace_getsiginfo(pid int, data u64) (u64, u64) {
	mut info := posixtimer.SignalInfo{}
	code, signal := snapshot_trace_stop(pid, unsafe { &info }, true)
	if code != 0 { return errno.err, code }
	if !write_signal_info(data, signal, info) { return errno.err, errno.efault }
	return 0, 0
}

fn trace_resume(pid int, detach bool) (u64, u64) {
	mut parent := proc.current_thread().process
	proc.lock_table()
	mut child := proc.process_at(proc.kernel_id_locked(pid))
	if child == unsafe { nil } {
		proc.unlock_table()
		return errno.err, errno.esrch
	}
	child.job_lock.acquire()
	code := if !trace_owned_stop(parent, child) {
		u64(errno.esrch)
	} else if !detach && !proc.may_trace_child_locked(parent, child) {
		u64(errno.eperm)
	} else {
		reset_trace_stop_locked(mut child, detach)
		proc.pin_process(child)
		u64(0)
	}
	child.job_lock.release()
	proc.unlock_table()
	if code != 0 { return errno.err, code }
	wake_job_threads(mut child)
	wake_child_waiters(mut parent)
	proc.unpin_process(child)
	return 0, 0
}

fn reset_trace_stop_locked(mut child proc.Process, detach bool) {
	child.trace_stop = unsafe { nil }
	child.trace_wait_epoch = 0
	if detach {
		child.tracer_id = 0
		katomic.store(mut &child.trace_exec_pending, false)
	}
}

fn release_traced_child(mut child proc.Process, former_tracer u64) {
	child.job_lock.acquire()
	if former_tracer != 0 && former_tracer == child.tracer_id {
		resume := child.trace_stop != unsafe { nil }
		reset_trace_stop_locked(mut child, true)
		child.job_lock.release()
		if resume { wake_job_threads(mut child) }
		return
	}
	child.job_lock.release()
}

// The new image and its credentials are installed before the replacement
// thread becomes runnable. Its first user return takes the synthetic trap.
fn queue_exec_trace_stop(mut child proc.Process) {
	child.job_lock.acquire()
	katomic.store(mut &child.trace_exec_pending, child.tracer_id != 0)
	child.job_lock.release()
}

fn owes_exec_trace_stop(task &proc.Thread) bool {
	return task.process != unsafe { nil } && katomic.load(&task.process.trace_exec_pending)
}

fn trace_exec_at(address voidptr) {
	task := proc.current_thread()
	mut child := task.process
	if !owes_exec_trace_stop(task) { return }
	katomic.store(mut &child.trace_exec_pending, false)
	// The legacy exec trap identifies the tracee as the sender.
	trace_stop_at(address, sigtrap, posixtimer.SignalInfo{
		sent: true
		code: proc.si_user
		pid: i32(proc.own_pid(child))
		uid: proc.own_visible_id(child, child.uid, false)
	})
}

fn trace_stop_at(address voidptr, sig int, signal_info posixtimer.SignalInfo) bool {
	mut task := proc.current_thread()
	mut child := task.process
	// Most signal deliveries are untraced. Keep the branch under the same
	// lock as registration and detach, then capture only on the owned stack.
	child.job_lock.acquire()
	tracing := child.tracer_id != 0
	child.job_lock.release()
	if !tracing || proc.pending_signals(task) & trace_interrupt != 0 { return false }
	mut stop := unsafe { &TraceStop(C.vinix_stack_alloc(sizeof(TraceStop))) }
	unsafe { *stop = TraceStop{registers: fault_registers(address), signal_info: signal_info} }

	proc.lock_table()
	child.threads_lock.acquire()
	child.job_lock.acquire()
	parent := proc.process_at(child.ppid)
	if child.threads.len != 1 || task.tid != child.pid
		|| !proc.may_trace_child_locked(parent, child)
		|| parent.accounting_id != child.tracer_id {
		reset_trace_stop_locked(mut child, true)
		child.job_lock.release()
		child.threads_lock.release()
		proc.unlock_table()
		return false
	}
	child.trace_generation++
	child.trace_wait_epoch = child.trace_generation
	child.trace_signal = sig
	child.trace_stop = voidptr(stop)
	proc.pin_process(parent)
	child.job_lock.release()
	child.threads_lock.release()
	proc.unlock_table()
	notify_process(parent)
	proc.unpin_process(parent)

	// CONT/DETACH and tracer exit clear the borrow before waking. SIGKILL
	// interrupts this same wait, and this frame clears its own borrow before
	// it disappears. Inspection copies the snapshot under job_lock.
	for {
		child.job_lock.acquire()
		active := child.trace_stop != unsafe { nil }
		killed := proc.pending_signals(task) & trace_interrupt != 0
		exiting := katomic.load(&task.must_exit)
		if killed || exiting { reset_trace_stop_locked(mut child, true) }
		child.job_lock.release()
		if killed { exit_with_fatal_signal(u8(sigkill)) }
		exit_if_told_to()
		if !active { return true }
		event.await_one_masked(mut &task.job_event, trace_interrupt) or {}
	}
	return true
}
