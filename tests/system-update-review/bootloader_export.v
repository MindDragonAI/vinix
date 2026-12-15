// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import limineprovenance
import os
import tarcore
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const arm_external_iso = 'qualification/aarch64-first/vinix.iso'
const arm_source_iso = 'arm-default/vinix.iso'
const arm_external_pin = '1e596fb0be73325c18e64fe6468af565d821e7b1fd480136736b7b07ce37c44e'
const arm_source_pin = '6936504332c29eb96c3ec9181bc76fa68706ec8a4679fb86a2adb3108fe2547b'
const bootloader_base_tag = 'iso-preview-2026-12-04'
const bootloader_before_tag = 'iso-preview-2026-12-05'
const bootloader_after_tag = 'iso-preview-2026-12-06'

fn verify_arm_bootloader_inputs(retained string) !string {
	mut inventory := ''
	for asset in [[arm_external_iso, arm_external_pin]!, [arm_source_iso, arm_source_pin]!]! {
		digest := pkgcore.hash_file(os.join_path(retained, asset[0]))!
		if digest != asset[1] {
			return error('retained AArch64 bootloader ISO differs from its historical pin: ${asset[0]}')
		}
		inventory += '${digest}  ${asset[0]}\n'
	}
	return inventory
}

fn arm_bootloader_fixture_iso(tree string, iso string, extracted string, tag string) ! {
	for path in [limineprovenance.receipt_path, ...limineprovenance.member_paths('aarch64')!] {
		destination := tree + path
		os.mkdir_all(os.dir(destination))!
		os.cp(os.join_path(extracted, os.file_name(path)), destination)!
	}
	mut archive := tarcore.create_gzip(tree + '/boot/initramfs.tar.gz')!
	defer { archive.close() }
	marker := (tag + '\n').bytes()
	archive.add(tarcore.Member{name: 'etc/vinix-release', size: marker.len}, marker)!
	archive.finish()!
	archive.close_checked()!
	command(['xorriso', '-no_rc', '-as', 'mkisofs', '-quiet', '-R', '-o', iso, tree])!
}

fn stage_arm_bootloader_fixture(state string, tools SignedFixtureTools, extracted string,
	installed string, tag string) ![]string {
	work := sourcecommand.temporary('vinix-arm-bootloader-export')!
	defer { os.rmdir_all(work) or {} }
	release := work + '/release'
	os.mkdir(release, mode: 0o700)!
	iso := release + '/vinix-arm64.iso'
	arm_bootloader_fixture_iso(work + '/tree', iso, extracted, tag)!
	return stage_signed_fixture(state, iso, tools, 'aarch64', installed, tag)
}

fn qualify_arm_bootloader_export(args []string) ! {
	manifest := os.find_abs_path_of_executable(args[0])!
	update := os.find_abs_path_of_executable(args[1])!
	compiler := os.find_abs_path_of_executable(args[2])!
	retained := os.abs_path(args[3])
	state := os.abs_path(args[4])
	root := command(['git', 'rev-parse', '--show-toplevel'])!.stdout.trim_space()
	commit := command(['git', '-C', root, 'rev-parse', 'HEAD'])!.stdout.trim_space()
	os.mkdir(state, mode: 0o700)!
	os.write_file(state + '/input-sha256.txt', verify_arm_bootloader_inputs(retained)!)!
	work := sourcecommand.temporary('vinix-arm-bootloader-inputs')!
	defer { os.rmdir_all(work) or {} }
	external := work + '/external'
	source := work + '/source'
	left := bootloader_from_retained_iso(os.join_path(retained, arm_external_iso), external, 'aarch64')!
	right := bootloader_from_retained_iso(os.join_path(retained, arm_source_iso), source, 'aarch64')!
	if left.receipt.efi_origin != 'external-loader' || right.receipt.efi_origin != 'vinix-source-build'
		|| left.receipt_sha256 == right.receipt_sha256 || left.iso_members != right.iso_members {
		return error('retained AArch64 bootloader ISOs do not represent the expected provenance-only change')
	}
	os.write_file(state + '/measured-before.json', json2.encode(left) + '\n')!
	os.write_file(state + '/measured-after.json', json2.encode(right) + '\n')!

	key := work + '/key'
	signers := state + '/allowed-signers'
	command(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	tools := SignedFixtureTools{manifest, update, [root, commit, state + '/no-ui2', compiler], signers, key}
	before := stage_arm_bootloader_fixture(state, tools, external, bootloader_base_tag, bootloader_before_tag)!
	after := stage_arm_bootloader_fixture(state, tools, source, bootloader_before_tag, bootloader_after_tag)!
	verify_bootloader_comparison(state, 'forward', update, signers, before, after, left, right)!
	verify_bootloader_comparison(state, 'reverse', update, signers, after, before, right, left)!
	prefix := [update, 'export-bootloader-changes', signers]
	expected := '{"format":1,"receipt_changed":true,"members_changed":0}\n'
	expect_image_export(state, 'export-forward', [...prefix, ...before, ...after], expected)!
	expect_image_export(state, 'export-reverse', [...prefix, ...after, ...before], expected)!
	expect_image_export(state, 'export-identical', [...prefix, ...before, ...before],
		'{"format":1,"receipt_changed":false,"members_changed":0}\n')!
	refuse_image_export(state, 'export-wrong-pin', [...prefix, ...before, ...after[..2], before[2]],
		'after image: system update review fingerprint differs')!
	os.write_file(state + '/input-sha256-after.txt', verify_arm_bootloader_inputs(retained)!)!
	println('AArch64 signed bootloader count export verified retained provenance-only change and approval refusal PASS')
}
