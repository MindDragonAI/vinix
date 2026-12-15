// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2

fn test_process_limits_keep_finite_zero_distinct_from_unlimited() ! {
	report := process_limits_report(17, 'Max open files  65  128  files\nMax locked memory  0  unlimited  bytes\nMax address space  unlimited  unlimited  bytes\n')!
	assert json2.encode(report) == '{"version":1,"pid":17,"open_files":{"soft":{"value":65,"unlimited":false},"hard":{"value":128,"unlimited":false}},"locked_memory_bytes":{"soft":{"value":0,"unlimited":false},"hard":{"unlimited":true}},"address_space_bytes":{"soft":{"unlimited":true},"hard":{"unlimited":true}}}'
}

fn test_process_limits_omit_bad_rows_and_require_a_complete_verified_value() ! {
	files := 'Max open files  65  128  files\n'
	partial := process_limits_report(12, files + files + 'Max locked memory  7  5  bytes\nMax address space  16  32  bytes\n')!
	assert partial.open_files == none
	assert partial.locked_memory_bytes == none
	assert partial.address_space_bytes != none
	for invalid in [files.trim_right('\n'), files + files, 'Max open files  1  2  bytes\n',
		'Max locked memory  unlimited  0  bytes\n', 'Max cpu time  unlimited  unlimited  seconds\n'] {
		process_limits_report(12, invalid) or { continue }
		return error('invalid snapshot produced a resource limit report')
	}
}
