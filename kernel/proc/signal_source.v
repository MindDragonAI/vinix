// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module proc

// Who sent a pending signal, as its siginfo_t reports it: si_code, si_pid,
// si_uid, and si_value for the queued kinds. Kernel-generated senders carry a
// global UID until enqueue converts it to the receiver's user namespace.
// kill and pidfd_send_signal record SI_USER, tkill and tgkill
// SI_TKILL, and rt_sigqueueinfo, rt_tgsigqueueinfo and pidfd_send_signal
// with a siginfo the caller's own fields. Vinix keeps one pending instance of
// each signal, and with it one sender; see posixtimer.record_thread_source.
pub struct SignalSource {
pub mut:
	code    i32
	pid     i32
	uid     u32
	map_uid bool
	self_directed bool // Kernel-set on tkill/tgkill from the target thread.
	value   u64
}

// The process-table lock keeps the receiver's namespace stable at enqueue.
pub fn (source &SignalSource) for_receiver(receiver &Process) SignalSource {
	mut result := *source
	if result.map_uid {
		result.uid = own_visible_id(receiver, result.uid, false)
		result.map_uid = false
	}
	return result
}

pub const si_user = 0
pub const si_queue = -1
pub const si_mesgq = -3
pub const si_tkill = -6
