// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import limineprovenance
import os
import tools.sourcecommand

struct ReplayedBootloaderSide {
	review Plan
	limine limineprovenance.Layer
}

struct ReplayedBootloaderComparison {
	format          int
	before          ReplayedBootloaderSide
	after           ReplayedBootloaderSide
	receipt_changed bool        @[required]
	changes         []json2.Any @[required]
}

fn bootloader_from_retained_iso(iso string, work string, arch string) !limineprovenance.Layer {
	os.mkdir(work, mode: 0o700)!
	mut extract := ['xorriso', '-no_rc', '-osirrox', 'on', '-indev', iso]
	for path in [limineprovenance.receipt_path, ...limineprovenance.member_paths(arch)!] {
		extract << ['-extract_single', path, os.join_path(work, os.file_name(path))]
	}
	command(extract)!
	content := os.read_file(os.join_path(work, os.file_name(limineprovenance.receipt_path)))!
	// Independently read the receipt and exact shipped bytes from the ISO.
	return limineprovenance.match_image(content, arch, work)
}

fn verify_bootloader_comparison(state string, label string, update string, signers string,
	before []string, after []string, previous limineprovenance.Layer, current limineprovenance.Layer) ! {
	result := record_image_export(state, label, [update, 'compare-bootloader', signers, ...before,
		...after])!
	if result.status != 0 || result.stderr != '' {
		return error('${label} bootloader comparison failed: ${result.stderr}')
	}
	report := json2.decode[ReplayedBootloaderComparison](result.stdout)!
	if report.format != 1 || report.before.review.fingerprint != before[2]
		|| report.after.review.fingerprint != after[2] || report.before.limine != previous
		|| report.after.limine != current || report.receipt_changed != (previous.receipt_sha256 != current.receipt_sha256)
		|| report.changes.len != 0 {
		return error('${label} bootloader comparison differs from the independently extracted inputs')
	}
}

fn qualify_bootloader_comparison(update string, retained string, state string, verb string) ! {
	executable := os.find_abs_path_of_executable(update)!
	os.mkdir(state, mode: 0o700)!
	os.write_file(os.join_path(state, 'input-sha256.txt'), verify_retained_image_inputs(retained)!)!
	inputs := os.join_path(retained, 'inputs')
	signers := os.join_path(inputs, 'allowed-signers')
	before := [os.join_path(inputs, '${before_image_tag}-approved'),
		os.join_path(inputs, '${before_image_tag}-review.json'), before_image_approval]
	after := [os.join_path(inputs, '${after_image_tag}-approved'),
		os.join_path(inputs, '${after_image_tag}-review.json'), after_image_approval]
	fixture := sourcecommand.temporary('vinix-bootloader-comparison')!
	defer { os.rmdir_all(fixture) or {} }
	left := bootloader_from_retained_iso(os.join_path(before[0], 'vinix-amd64.iso'),
		os.join_path(fixture, 'before'), 'x86_64')!
	right := bootloader_from_retained_iso(os.join_path(after[0], 'vinix-amd64.iso'),
		os.join_path(fixture, 'after'), 'x86_64')!
	if left != right {
		return error('retained previews no longer have identical Limine measurements')
	}
	os.write_file(os.join_path(state, 'measured-before.json'), json2.encode(left) + '\n')!
	os.write_file(os.join_path(state, 'measured-after.json'), json2.encode(right) + '\n')!
	verify_bootloader_comparison(state, 'forward', executable, signers, before, after, left, right)!
	verify_bootloader_comparison(state, 'reverse', executable, signers, after, before, right, left)!
	verify_bootloader_comparison(state, 'identical', executable, signers, before, before, left, left)!
	prefix := [executable, verb, signers]
	if verb == 'export-bootloader-changes' {
		expected := '{"format":1,"receipt_changed":false,"members_changed":0}\n'
		expect_image_export(state, 'export-forward', [...prefix, ...before, ...after], expected)!
		expect_image_export(state, 'export-reverse', [...prefix, ...after, ...before], expected)!
		expect_image_export(state, 'export-identical', [...prefix, ...before, ...before], expected)!
	}
	refuse_image_export(state, 'wrong-pin', [...prefix, ...before[..2], after_image_approval, ...after],
		'before image: system update review fingerprint differs')!
	changed := os.join_path(fixture, 'changed')
	os.mkdir(changed, mode: 0o700)!
	for name in ['SHA256SUMS', 'SHA256SUMS.sig', 'vinix-amd64.iso', 'vinix-image-amd64.json'] {
		os.cp(os.join_path(after[0], name), changed)!
	}
	iso := os.join_path(changed, 'vinix-amd64.iso')
	change_image_test_byte(iso)!
	refuse_image_export(state, 'changed-iso', [...prefix, ...before, changed, ...after[1..]],
		'after image: staged ISO must match the signed image inventory')!
	os.cp(os.join_path(after[0], 'vinix-amd64.iso'), iso)!
	manifest := os.join_path(changed, 'vinix-image-amd64.json')
	change_image_test_byte(manifest)!
	refuse_image_export(state, 'changed-inventory', [...prefix, ...before, changed, ...after[1..]],
		'after image: vinix-image-amd64.json differs from the signed checksums')!
	os.write_file(os.join_path(state, 'input-sha256-after.txt'), verify_retained_image_inputs(retained)!)!
	operation := if verb == 'compare-bootloader' { 'bootloader comparison' } else { 'bootloader count export' }
	println('x86-64 signed ${operation}, independently extracted measurements and refusal checks PASS')
}
