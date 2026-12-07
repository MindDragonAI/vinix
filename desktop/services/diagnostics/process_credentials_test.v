// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2

const credential_status_fixture = 'Name:\tprivate-task\nState:\tS (sleeping)\nTgid:\t14\nPid:\t14\nThreads:\t1\nVinixAccountingId:\t31\n'

fn test_process_credentials_report_filesystem_values_and_exact_hexadecimal_masks() ! {
	data := credential_status_fixture + 'Uid:\t0\t101\t102\t2402\nGid:\t0\t201\t202\t2403\nUmask:\t027\nCapInh:\tFFFFFFFFFFFFFFFF\nCapPrm:\t8000000000000000\nCapEff:\t0000000000000000\nCapBnd:\t0000000000000001\nCapAmb:\t0000000000000000\n'
	report := process_credentials_report(14, 31, data)!
	defer { report.release() }
	assert json2.encode(report) == '{"version":1,"pid":14,"filesystem_uid":2402,"filesystem_gid":2403,"umask":"0027","capabilities":{"inheritable":"ffffffffffffffff","permitted":"8000000000000000","effective":"0000000000000000","bounding":"0000000000000001","ambient":"0000000000000000"}}'
}

fn test_process_credentials_omit_unverified_values_and_keep_measured_zero() ! {
	data := credential_status_fixture + 'Uid:\t0\t0\t0\t0\nGid:\t0\t0\t0\t0\nGid:\t1\t1\t1\t1\nUmask:\t999\nCapEff:\t000000000000000\nCapAmb:\t0000000000000000\n'
	report := process_credentials_report(14, 31, data)!
	defer { report.release() }
	assert json2.encode(report) == '{"version":1,"pid":14,"filesystem_uid":0,"capabilities":{"ambient":"0000000000000000"}}'
	mask_only := process_credentials_report(14, 31, credential_status_fixture + 'Umask:\t00\n')!
	defer { mask_only.release() }
	assert json2.encode(mask_only) == '{"version":1,"pid":14,"umask":"0000"}'
}

fn test_process_credentials_reject_invalid_identity_or_empty_snapshot() ! {
	valid := credential_status_fixture + 'Umask:\t022\n'
	for invalid in [credential_status_fixture, valid.trim_right('\n'), valid.replace('Pid:\t14', 'Pid:\t15'),
		valid.replace('Id:\t31', 'Id:\t32'), valid.replace('S (sleeping)', 'Z (zombie)'),
		valid + 'VinixAccountingId:\t31\n'] {
		process_credentials_report(14, 31, invalid) or { continue }
		return error('unverified process status produced a credentials report')
	}
}
