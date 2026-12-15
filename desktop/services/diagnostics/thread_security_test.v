// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2

const thread_status_fixture = 'Name:\tprivate-task\nState:\tS (sleeping)\nTgid:\t14\nPid:\t15\nThreads:\t2\nVinixAccountingId:\t31\n'

fn test_thread_security_reports_false_and_zero_and_preserves_fields() ! {
	target := TaskTarget{pid: 14, tid: 15, threaded: true}
	disabled := thread_security_report(target, 31, thread_status_fixture + 'NoNewPrivs:\t0\nSeccomp:\t0\nSeccomp_filters:\t0\n')!
	assert json2.encode(disabled) == '{"version":1,"pid":14,"tid":15,"no_new_privileges":false,"seccomp_mode":"disabled","seccomp_filter_count":0}'
	filtered := thread_security_report(target, 31, thread_status_fixture + 'NoNewPrivs:\t1\nSeccomp:\t2\nSeccomp_filters:\t2\n')!
	assert filtered.seccomp_mode == ?string('filter')
	assert filtered.seccomp_filter_count == ?u64(2)
	partial := thread_security_report(target, 31, thread_status_fixture + 'NoNewPrivs:\t0\nNoNewPrivs:\t1\nSeccomp:\t1\nSeccomp_filters:\tbroken\n')!
	assert json2.encode(partial) == '{"version":1,"pid":14,"tid":15,"seccomp_mode":"strict"}'
}

fn test_thread_security_rejects_missing_or_changed_identity() ! {
	target := TaskTarget{pid: 14, tid: 15, threaded: true}
	valid := thread_status_fixture + 'NoNewPrivs:\t0\n'
	for invalid in [thread_status_fixture, valid.trim_right('\n'), valid.replace('Pid:\t15', 'Pid:\t14'),
		valid.replace('Id:\t31', 'Id:\t32'), valid.replace('S (sleeping)', 'Z (zombie)'),
		valid + 'VinixAccountingId:\t31\n'] {
		thread_security_report(target, 31, invalid) or { continue }
		return error('unverified status produced a thread security report')
	}
}
