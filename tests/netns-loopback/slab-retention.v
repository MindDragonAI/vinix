// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module main

import os
import strconv

struct Sample {
mut:
	objects  map[string]u64
	large    ?u64
	poisoned u64
}

fn sample(log string, transport string, phase string) !Sample {
	marker := 'HWTEST ${transport} SLABS ${phase}'
	mut result := Sample{}
	mut started := false
	for raw in log.split_into_lines() {
		line := raw.trim_space()
		if line == marker {
			started = true
			continue
		}
		if !started { continue }
		if line.starts_with('# written after free ') {
			if result.objects.len !in [14, 18] || result.large == none { break }
			result.poisoned = strconv.parse_uint(line.all_after('# written after free '), 10, 64)!
			return result
		}
		if line.starts_with('HWTEST ') { break }
		fields := line.fields()
		if fields.len != 4 { continue }
		if fields[0].starts_with('size-') {
			if fields[0] in result.objects { return error('duplicate slab class in ${phase}') }
			result.objects[fields[0]] = strconv.parse_uint(fields[2], 10, 64)!
		} else if fields[0] == 'large' {
			result.large = strconv.parse_uint(fields[3], 10, 64)!
		}
	}
	return error('incomplete slab snapshot ${phase}')
}

fn compare(before Sample, after Sample, phase string) ! {
	if before.large != after.large || before.poisoned != after.poisoned {
		return error('large allocation pages or writes after free changed in ${phase}')
	}
	if before.objects.len != after.objects.len { return error('slab classes changed in ${phase}') }
	for class, count in before.objects {
		remaining := after.objects[class] or { return error('missing slab class ${class} in ${phase}') }
		if count != remaining {
			return error('${class} retained objects changed from ${count} to ${remaining} in ${phase}')
		}
	}
}

fn check_transport(path string, log string, transport string) ! {
	before := sample(log, transport, 'BEFORE')!
	after := sample(log, transport, 'AFTER')!
	repeat := sample(log, transport, 'REPEAT')!
	compare(before, after, 'first 200 cycles')!
	compare(after, repeat, 'second 200 cycles')!
	println('${path} (${transport}): live objects, large allocation pages and writes after free stayed flat')
}

fn check(path string) ! {
	log := os.read_file(path)!
	check_transport(path, log, 'UDP')!
	if log.contains('HWTEST TCP ') || log.contains('HWTEST CASE private IPv4 TCP ') {
		check_transport(path, log, 'TCP')!
	}
}

fn main() {
	if os.args.len < 2 {
		eprintln('Usage: slab-retention SERIAL_LOG [SERIAL_LOG...]')
		exit(2)
	}
	for path in os.args[1..] {
		check(path) or {
			eprintln('${path}: ${err}')
			exit(1)
		}
	}
}
