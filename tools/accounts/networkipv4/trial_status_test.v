// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module networkipv4

fn test_trial_status_json_reports_only_live_confirmation_details() ! {
	assert trial_status_json(inactive_trial_record)! == '{"version":1,"state":"inactive"}'
	assert trial_status_json(superseded_trial_record)! == '{"version":1,"state":"superseded"}'
	digest := '12345678abcdef90'.repeat(4)
	for seconds in [1, 35, max_trial_seconds] {
		record := '${active_trial_prefix}${seconds}\n${trial_fingerprint_prefix}${digest}\n'
		assert trial_status_json(record)! == '{"version":1,"state":"active","remaining_seconds":${seconds},"fingerprint":"${digest}"}'
	}
}

fn test_trial_status_export_has_only_shareable_fields() ! {
	assert export_trial_status_json(inactive_trial_record)! == '{"version":1,"state":"inactive"}'
	assert export_trial_status_json(superseded_trial_record)! == '{"version":1,"state":"superseded"}'
	digest := '12345678abcdef90'.repeat(4)
	for seconds in [1, 35, max_trial_seconds] {
		record := '${active_trial_prefix}${seconds}\n${trial_fingerprint_prefix}${digest}\n'
		assert export_trial_status_json(record)! == '{"version":1,"state":"active","remaining_seconds":${seconds}}'
	}
}

fn test_trial_status_json_requires_a_complete_canonical_watchdog_record() {
	digest := 'a'.repeat(trial_fingerprint_len)
	valid_record := '${active_trial_prefix}35\n${trial_fingerprint_prefix}${digest}\n'
	for record in ['', 'state\tunknown\n', 'state\tinactive', 'state\tsuperseded\n${digest}\n',
		active_trial_prefix, valid_record.trim_right('\n'), valid_record + '\n',
		valid_record.replace('fingerprint\t', 'secret-key\t'), valid_record.replace(digest, 'A' + digest[1..]),
		valid_record.replace(digest, 'g' + digest[1..]), valid_record.replace(digest, digest[1..]),
		valid_record.replace('35\n', '0\n'), valid_record.replace('35\n', '035\n'),
		valid_record.replace('35\n', '-1\n'), valid_record.replace('35\n', '3.5\n'),
		valid_record.replace('35\n', '121\n')] {
		if _ := trial_status_json(record) {
			assert false, 'private report accepted malformed trial status ${record}'
		} else {
			assert err.msg() == invalid_trial_status
		}
		if _ := export_trial_status_json(record) {
			assert false, 'export accepted malformed trial status ${record}'
		} else {
			assert err.msg() == invalid_trial_status
		}
	}
}
