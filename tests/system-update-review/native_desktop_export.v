// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import json2
import nativedesktopprovenance as native
import os
import tarcore
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const retained_native_receipts = {
	'aarch64': '26ee0e18e990c05fe1d11111175487515d30133f40e20675c0e9e0a98d773e8a'
	'x86_64':  '71c26c7b43e843fc6fe6c0ea6ab5ef181f4d7905299c7f98bc06b032d091a08f'
}
const fixture_native_base = 'iso-preview-2026-12-04'
const fixture_native_before = 'iso-preview-2026-12-05'
const fixture_native_after = 'iso-preview-2026-12-06'
const ownership_changes = ['/usr/bin/vinix-session', '/usr/bin/vinix-timesync']!

struct SignedFixtureTools {
	manifest string
	update   string
	source   []string
	signers  string
	key      string
}

fn native_fixture_iso(tree string, iso string, overlay string, receipt string, tag string, uid i64) ! {
	os.mkdir_all(tree + '/boot')!
	mut archive := tarcore.create_gzip(tree + '/boot/initramfs.tar.gz')!
	defer { archive.close() }
	for path in native.executable_paths {
		data := os.read_bytes(overlay + path)!
		archive.add(tarcore.Member{
			name: path[1..]
			mode: 0o755
			uid:  if path in ownership_changes { uid } else { 0 }
			size: data.len
		}, data)!
	}
	archive.add(tarcore.Member{
		name:     native.boot_link[1..]
		mode:     0o777
		kind:     `2`
		linkname: os.readlink(overlay + native.boot_link)!
	}, [])!
	archive.add(tarcore.Member{name: native.receipt_path[1..], size: receipt.len}, receipt.bytes())!
	marker := (tag + '\n').bytes()
	archive.add(tarcore.Member{name: 'etc/vinix-release', size: marker.len}, marker)!
	archive.finish()!
	archive.close_checked()!
	command(['xorriso', '-no_rc', '-as', 'mkisofs', '-quiet', '-R', '-o', iso, tree])!
}

fn stage_signed_fixture(state string, iso string, tools SignedFixtureTools, arch string,
	installed string, tag string) ![]string {
	release := os.dir(iso)
	suffix := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	iso_name := os.file_name(iso)
	inventory_name := 'vinix-image-${suffix}.json'
	inventory := release + '/' + inventory_name
	manifest := command([tools.manifest, 'record', iso, arch, tag, 'preview', repository, ...tools.source])!
	os.write_file(inventory, manifest.stdout)!
	verified := command([tools.manifest, 'verify', iso, inventory])!
	os.write_file(state + '/' + tag + '-manifest.log', verified.stdout)!
	unsigned := '${pkgcore.hash_file(iso)!}  ${iso_name}\n${pkgcore.hash_file(inventory)!}  ${inventory_name}\n'
	commit := tools.source[1]
	message := os.dir(release) + '/message'
	os.write_file(message, releasesignature.signing_message(repository, tag, commit, unsigned)!)!
	command(['ssh-keygen', '-q', '-Y', 'sign', '-n', releasesignature.signature_namespace,
		'-f', tools.key, message])!
	signature := os.read_file(message + '.sig')!
	os.write_file(release + '/' + releasesignature.signature_name, signature)!
	os.write_file(release + '/SHA256SUMS',
		unsigned + '${sha256.hexhash(signature)}  ${releasesignature.signature_name}\n')!
	args := [release, tools.signers, arch, installed, tag, commit]
	review := command([tools.update, 'review', ...args])!.stdout
	plan := json2.decode[Plan](review)!
	review_path := state + '/' + tag + '-review.json'
	cache := state + '/' + tag + '-staged'
	os.write_file(review_path, review)!
	expect_image_export(state, tag + '-stage',
		[tools.update, 'stage', plan.fingerprint, ...args, cache], review)!
	return [cache, review_path, plan.fingerprint]
}

fn stage_native_fixture(state string, tools SignedFixtureTools, arch string, overlay string, receipt string,
	installed string, tag string, uid i64) ![]string {
	work := sourcecommand.temporary('vinix-native-desktop-export')!
	defer { os.rmdir_all(work) or {} }
	release := work + '/release'
	os.mkdir(release, mode: 0o700)!
	suffix := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	iso := release + '/vinix-${suffix}.iso'
	native_fixture_iso(work + '/tree', iso, overlay, receipt, tag, uid)!
	return stage_signed_fixture(state, iso, tools, arch, installed, tag)
}

fn qualify_native_desktop_fixtures(args []string) ! {
	manifest := os.find_abs_path_of_executable(args[0])!
	update := os.find_abs_path_of_executable(args[1])!
	root := command(['git', 'rev-parse', '--show-toplevel'])!.stdout.trim_space()
	commit := command(['git', '-C', root, 'rev-parse', 'HEAD'])!.stdout.trim_space()
	state := os.abs_path(args[6])
	os.mkdir(state, mode: 0o700)!
	key_dir := sourcecommand.temporary('vinix-native-desktop-signing')!
	defer { os.rmdir_all(key_dir) or {} }
	key := key_dir + '/key'
	signers := state + '/allowed-signers'
	command(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	tools := SignedFixtureTools{manifest, update, [root, commit, os.abs_path(args[2]), os.abs_path(args[3])], signers, key}
	for architecture in ['aarch64', 'x86_64']! {
		arch_state := state + '/' + architecture
		os.mkdir(arch_state, mode: 0o700)!
		folder := if architecture == 'aarch64' { 'aarch64' } else { 'amd64' }
		overlay := os.join_path(args[4], folder, 'run-1', 'overlay')
		receipt := os.read_file(os.join_path(args[5], architecture, 'native-desktop.json'))!
		if sha256.hexhash(receipt) != retained_native_receipts[architecture] {
			return error('${architecture} qualification receipt differs from the retained pin')
		}
		before := stage_native_fixture(arch_state, tools, architecture, overlay, receipt,
			fixture_native_base, fixture_native_before, 0)!
		after := stage_native_fixture(arch_state, tools, architecture, overlay, receipt,
			fixture_native_before, fixture_native_after, 17)!
		prefix := [update, 'export-native-desktop-changes', signers]
		changed := '{"format":1,"receipt_changed":false,"members_changed":2}\n'
		expect_image_export(arch_state, 'forward', [...prefix, ...before, ...after], changed)!
		expect_image_export(arch_state, 'reverse', [...prefix, ...after, ...before], changed)!
		expect_image_export(arch_state, 'identical', [...prefix, ...before, ...before],
			'{"format":1,"receipt_changed":false,"members_changed":0}\n')!
		refuse_image_export(arch_state, 'wrong-pin', [...prefix, ...before, ...after[..2], before[2]],
			'after image: system update review fingerprint differs')!
		println('${architecture} signed native desktop export covered changed ownership, self comparison and wrong approval PASS')
	}
}
