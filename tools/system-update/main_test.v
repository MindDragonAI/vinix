// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import json2
import limineprovenance
import nativedesktopprovenance
import os
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const update_test_tag = 'iso-2026-12-01-10'
const update_test_commit = '0123456789abcdef0123456789abcdef01234567'
const comparison_root = ImageMember{path: '/', type: 'directory', mode: 0o755, uid: 0, gid: 0}

@[params]
struct ComparisonFixture {
	members        []ImageMember = [comparison_root]
	native_desktop ?nativedesktopprovenance.Layer
}

fn stage_comparison_fixture(request Request, key string, packages ?pkgcore.IsoPackageReceipt,
	limine ?limineprovenance.Layer, fixture ComparisonFixture) !ApprovedImage {
	os.mkdir(request.directory, mode: 0o700)!
	suffix := target_suffix(request.architecture)!
	iso := 'vinix-${suffix}.iso'
	manifest := 'vinix-image-${suffix}.json'
	os.write_file(os.join_path(request.directory, iso), 'image for ${request.expected_tag}')!
	asset := fixture_asset(request.directory, iso)!
	mut assets := [iso, manifest]
	mut receipt_asset := ?Asset(none)
	if selection := packages {
		receipt := 'vinix-packages-${suffix}.json'
		os.write_file(os.join_path(request.directory, receipt), json2.encode(pkgcore.IsoPackageReceipt{
			...selection
			architecture: request.architecture
			iso_sha256: asset.sha256
		}))!
		receipt_asset = fixture_asset(request.directory, receipt)!
		assets << receipt
	}
	mut extra := '"members":' + json2.encode(fixture.members) + ','
	if layer := limine { extra += '"limine":' + json2.encode(layer) + ',' }
	if layer := fixture.native_desktop { extra += '"native_desktop":' + json2.encode(layer) + ',' }
	os.write_file(os.join_path(request.directory, manifest), json2.encode(Inventory{
		format:       1
		tag:          request.expected_tag
		channel:      'preview'
		architecture: request.architecture
		source:       Source{repository, request.commit}
		image:        Image{
			iso:                    asset
			installed_release:      request.expected_tag
			signed_package_receipt: receipt_asset
		}
	}).replace('"image":{', '"image":{' + extra))!
	fixture_sign(request, key, assets)!
	plan := review(request)!
	cache := request.directory + '-staged'
	saved := request.directory + '-review.json'
	stage(request, plan.fingerprint, cache, update_stage_stopped)!
	os.write_file(saved, json2.encode(plan))!
	return ApprovedImage{cache, saved, plan.fingerprint}
}

fn image_comparison_refused(signers string, before ApprovedImage, after ApprovedImage, reason string) ! {
	compare_images(signers, before, after) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('accepted invalid image comparison input')
}

fn test_image_comparison_reverifies_both_staged_images_and_saved_reviews() ! {
	work := sourcecommand.temporary('vinix-compare-images')!
	defer { os.rmdir_all(work) or {} }
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	request := Request{os.join_path(work, 'before'), signers, 'aarch64', 'iso-preview-2026-11-30', 'iso-preview-2026-12-01', update_test_commit}
	before := stage_comparison_fixture(request, key, pkgcore.IsoPackageReceipt{}, none)!
	after := stage_comparison_fixture(Request{
		...request
		directory:     os.join_path(work, 'after')
		installed_tag: request.expected_tag
		expected_tag:  'iso-preview-2026-12-02'
	}, key, pkgcore.IsoPackageReceipt{}, none)!
	assert compare_images(signers, before, after)!.changes.len == 0
	image_comparison_refused(signers, before, ApprovedImage{ ...after, fingerprint: before.fingerprint }, 'after image: system update review fingerprint differs')!
	text := os.read_file(after.review_path)!
	os.write_file(after.review_path, text.replace('"channel":"preview"', '"channel":"stable"'))!
	image_comparison_refused(signers, before, after, 'after image: saved system update review differs')!
	os.write_file(after.review_path, text)!
	iso_path := os.join_path(after.cache, 'vinix-arm64.iso')
	contents := os.read_file(iso_path)!
	os.write_file(iso_path, contents.replace('image', 'other'))!
	image_comparison_refused(signers, before, after, 'after image: staged ISO must match')!
}

fn package_comparison_refused(signers string, before ApprovedImage, after ApprovedImage, reason string) ! {
	compare_packages(signers, before, after) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('accepted invalid package comparison input')
}

fn test_package_comparison_reverifies_signed_receipts_from_both_approved_caches() ! {
	work := sourcecommand.temporary('vinix-compare-package-receipts')!
	defer { os.rmdir_all(work) or {} }
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	request := Request{os.join_path(work, 'before'), signers, 'x86_64', 'iso-preview-2026-11-30', 'iso-preview-2026-12-01', update_test_commit}
	selection := pkgcore.IsoPackageReceipt{configuration_sha256: 'a'.repeat(64)}
	before := stage_comparison_fixture(request, key, selection, none)!
	next := Request{...request, directory: os.join_path(work, 'after'),
		installed_tag: request.expected_tag, expected_tag: 'iso-preview-2026-12-02'}
	after := stage_comparison_fixture(next, key, pkgcore.IsoPackageReceipt{
		...selection
		deployment_sha256: 'b'.repeat(64)
		applications: ['org.vinix.editor']
	}, none)!
	report := compare_packages(signers, before, after)!
	assert report.before.fingerprint == before.fingerprint
	assert report.after.fingerprint == after.fingerprint
	assert report.applications.added == ['org.vinix.editor']
	assert report.applications.removed.len == 0
	assert report.publishers.added.len == 0
	assert report.counts() == PackageChangeCounts{applications_added: 1, deployment_changed: true}
	run(['compare-packages', signers, before.cache, before.review_path, before.fingerprint,
		after.cache, after.review_path, after.fingerprint])!
	export_args := ['export-package-changes', signers, before.cache, before.review_path,
		before.fingerprint, after.cache, after.review_path, after.fingerprint]
	run(export_args)!
	no_receipt := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'no-receipt')}, key, none, none)!
	package_comparison_refused(signers, no_receipt, after, 'before image: no signed package receipt')!
	package_comparison_refused(signers, before, no_receipt, 'after image: no signed package receipt')!
	package_comparison_refused(signers, before, ApprovedImage{...after, fingerprint: before.fingerprint}, 'after image: system update review fingerprint differs')!
	receipt_path := os.join_path(after.cache, 'vinix-packages-amd64.json')
	text := os.read_file(receipt_path)!
	os.write_file(receipt_path, text.replace('org.vinix.editor', 'org.vinix.viewer'))!
	package_comparison_refused(signers, before, after, 'vinix-packages-amd64.json differs from the signed checksums')!
	if _ := run(export_args) { return error('export accepted an altered signed receipt') }
}

const bios_cd = '/boot/limine-bios-cd.bin'
const third_party_notices = '/boot/limine-third-party.md'

fn bootloader_fixture_layer(architecture string, changed bool) !limineprovenance.Layer {
	paths := limineprovenance.member_paths(architecture)!
	mut measured := []limineprovenance.Artifact{}
	mut shipped := []limineprovenance.Artifact{}
	for path in paths {
		digest := if changed && path == third_party_notices { 'b'.repeat(64) } else { 'a'.repeat(64) }
		measured << limineprovenance.Artifact{path: path, bytes: 128, sha256: digest}
		mut final_digest := digest
		if path == bios_cd {
			final_digest = if changed { 'c'.repeat(64) } else { 'd'.repeat(64) }
		}
		shipped << limineprovenance.Artifact{path: path, bytes: 128, sha256: final_digest}
	}
	version := '12.9.3'
	archive_origin := 'https://github.com/limine-bootloader/limine/releases/download/v${version}'
	binary_sha := 'e'.repeat(64)
	source_sha := if changed { 'f'.repeat(64) } else { '0'.repeat(64) }
	efi_origin := if architecture == 'x86_64' {
		'upstream-binary'
	} else if changed {
		'external-loader'
	} else {
		'vinix-source-build'
	}
	patch_sha := if efi_origin == 'vinix-source-build' { '1'.repeat(64) } else { '' }
	receipt := json2.decode[limineprovenance.Receipt]('{
		"format":1,"architecture":"${architecture}","version":"${version}","license":"BSD-2-Clause",
		"binary_archive":{"url":"${archive_origin}/limine-binary.tar.gz","sha256":"${binary_sha}"},
		"upstream_sources":{"url":"${archive_origin}/limine-${version}.tar.gz","sha256":"${source_sha}"},
		"efi_origin":"${efi_origin}","vinix_efi_patch_sha256":"${patch_sha}","members":${json2.encode(measured)}
	}')!
	return limineprovenance.Layer{
		receipt_sha256: sha256.hexhash(json2.encode(receipt) + '\n')
		receipt:        receipt
		iso_members:    shipped
	}
}

fn bootloader_comparison_refused(signers string, before ApprovedImage, after ApprovedImage,
	reason string) ! {
	compare_bootloader(signers, before, after) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('accepted invalid bootloader comparison input')
}

fn test_bootloader_comparison_reverifies_approved_signed_iso_layers() ! {
	work := sourcecommand.temporary('vinix-compare-bootloader')!
	defer { os.rmdir_all(work) or {} }
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	request := Request{os.join_path(work, 'before'), signers, 'x86_64', 'iso-preview-2026-11-30', 'iso-preview-2026-12-01', update_test_commit}
	previous := bootloader_fixture_layer('x86_64', false)!
	before := stage_comparison_fixture(request, key, none, previous)!
	next := Request{...request, directory: os.join_path(work, 'after'),
		installed_tag: request.expected_tag, expected_tag: 'iso-preview-2026-12-02'}
	current := bootloader_fixture_layer('x86_64', true)!
	after := stage_comparison_fixture(next, key, none, current)!
	report := compare_bootloader(signers, before, after)!
	assert report.format == 1
	assert report.before.review.fingerprint == before.fingerprint
	assert report.after.review.fingerprint == after.fingerprint
	assert report.before.limine == previous && report.after.limine == current
	assert report.receipt_changed
	assert report.changes == [BootloaderMemberChange{bios_cd, false, true},
		BootloaderMemberChange{third_party_notices, true, true}]
	reverse := compare_bootloader(signers, after, before)!
	assert reverse.changes == report.changes
	assert reverse.counts() == report.counts()
	assert json2.encode(report.counts()) == '{"format":1,"receipt_changed":true,"members_changed":2}'
	unchanged := compare_bootloader(signers, after, after)!
	assert !unchanged.receipt_changed && unchanged.changes.len == 0
	assert json2.encode(unchanged.counts()) == '{"format":1,"receipt_changed":false,"members_changed":0}'
	run(['compare-bootloader', signers, before.cache, before.review_path, before.fingerprint,
		after.cache, after.review_path, after.fingerprint])!
	export_before := ['export-bootloader-changes', signers, before.cache, before.review_path,
		before.fingerprint]
	run([...export_before, after.cache, after.review_path, after.fingerprint])!

	receipt_only := limineprovenance.Receipt{...previous.receipt, upstream_sources: current.receipt.upstream_sources}
	new_receipt := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'receipt-only')},
		key, none, limineprovenance.Layer{...previous, receipt: receipt_only,
		receipt_sha256: sha256.hexhash(json2.encode(receipt_only) + '\n')})!
	assert compare_bootloader(signers, before, new_receipt)!.counts() == BootloaderChangeCounts{receipt_changed: true}

	mut final_members := previous.iso_members.clone()
	for index, member in final_members {
		if member.path == bios_cd { final_members[index] = current.iso_members[index] }
	}
	layout_only := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'layout-only')},
		key, none, limineprovenance.Layer{...previous, iso_members: final_members})!
	assert compare_bootloader(signers, before, layout_only)!.counts() == BootloaderChangeCounts{members_changed: 1}

	legacy := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'legacy')},
		key, none, none)!
	bootloader_comparison_refused(signers, before, legacy, 'after image: no Limine provenance')!
	arm_request := Request{...request, directory: os.join_path(work, 'arm'), architecture: 'aarch64'}
	arm := stage_comparison_fixture(arm_request, key, none, bootloader_fixture_layer('aarch64', false)!)!
	bootloader_comparison_refused(signers, before, arm, 'must share the architecture')!
	arm_after := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'arm-after'),
		architecture: 'aarch64'}, key, none, bootloader_fixture_layer('aarch64', true)!)!
	arm_report := compare_bootloader(signers, arm, arm_after)!
	assert arm_report.before.limine.receipt.efi_origin == 'vinix-source-build'
	assert arm_report.before.limine.receipt.vinix_efi_patch_sha256 == '1'.repeat(64)
	assert arm_report.after.limine.receipt.efi_origin == 'external-loader'
	assert arm_report.after.limine.receipt.vinix_efi_patch_sha256 == ''
	assert arm_report.receipt_changed
	assert arm_report.changes == [BootloaderMemberChange{third_party_notices, true, true}]
	assert json2.encode(arm_report.counts()) == '{"format":1,"receipt_changed":true,"members_changed":1}'
	invalid := limineprovenance.Layer{...current, receipt_sha256: '1'.repeat(64)}
	wrong_receipt := stage_comparison_fixture(Request{...next, directory: os.join_path(work, 'wrong-receipt')},
		key, none, invalid)!
	bootloader_comparison_refused(signers, wrong_receipt, after, 'before image: Limine provenance receipt differs')!
	bootloader_comparison_refused(signers, before, ApprovedImage{...after, fingerprint: before.fingerprint},
		'after image: system update review fingerprint differs')!
	manifest := os.join_path(after.cache, 'vinix-image-amd64.json')
	contents := os.read_file(manifest)!
	os.write_file(manifest, contents.replace('upstream-binary', 'external-loader'))!
	bootloader_comparison_refused(signers, before, after, 'after image: vinix-image-amd64.json differs')!
}

const native_session_path = '/usr/bin/vinix-session'

fn native_desktop_fixture(architecture string, revision string, session_sha256 string) ComparisonFixture {
	input_sha256 := 'a'.repeat(64)
	mut files := []nativedesktopprovenance.File{}
	mut members := [comparison_root]
	for path in nativedesktopprovenance.executable_paths {
		digest := if path == native_session_path { session_sha256 } else { input_sha256 }
		files << nativedesktopprovenance.File{
			path: path
			kind: 'file'
			mode: 0o755
			bytes: 128
			sha256: digest
		}
		members << ImageMember{path: path, type: 'file', mode: 0o755, uid: 0, gid: 0, bytes: 128, sha256: digest}
	}
	files << nativedesktopprovenance.File{
		path: nativedesktopprovenance.boot_link
		kind: 'symlink'
		target: '../bin/vinix-diagnostics'
	}
	members << ImageMember{
		path: nativedesktopprovenance.boot_link
		type: 'symlink'
		mode: 0o777
		uid: 0
		gid: 0
		target: '../bin/vinix-diagnostics'
	}
	source := nativedesktopprovenance.Source{
		commit: revision
		archive_sha256: input_sha256
		license: 'GPL-2.0-or-later'
		license_sha256: input_sha256
	}
	receipt := nativedesktopprovenance.Receipt{
		format: 1
		architecture: architecture
		source_date_epoch: 1_767_225_600
		vinix: source
		ui2: nativedesktopprovenance.Source{...source, license: 'MIT'}
		sysroot_sha256: input_sha256
		v_runtime_sha256: input_sha256
		clang_sha256: input_sha256
		linker_sha256: input_sha256
		strip_sha256: input_sha256
		host_cc_sha256: input_sha256
		qualified_overlay_sha256: input_sha256
		files: files
	}
	text := json2.encode(receipt) + '\n'
	digest := sha256.hexhash(text)
	members << ImageMember{
		path: nativedesktopprovenance.receipt_path
		type: 'file'
		mode: 0o644
		uid: 0
		gid: 0
		bytes: text.len
		sha256: digest
	}
	return ComparisonFixture{
		members: members
		native_desktop: nativedesktopprovenance.Layer{receipt_sha256: digest, receipt: receipt}
	}
}

fn native_desktop_comparison_refused(signers string, before ApprovedImage, after ApprovedImage,
	reason string) ! {
	compare_native_desktop(signers, before, after) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('accepted invalid native desktop comparison input')
}

fn test_native_desktop_comparison_rechecks_signed_provenance_and_archive_members() ! {
	work := sourcecommand.temporary('vinix-compare-native-desktop')!
	defer { os.rmdir_all(work) or {} }
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	os.write_file(signers, '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	for architecture in ['aarch64', 'x86_64']! {
		prefix := os.join_path(work, architecture)
		request := Request{prefix + '-before', signers, architecture, 'iso-preview-2026-11-30',
			'iso-preview-2026-12-01', update_test_commit}
		updated := Request{...request, directory: prefix + '-after',
			installed_tag: request.expected_tag, expected_tag: 'iso-preview-2026-12-02'}
		previous := native_desktop_fixture(architecture, '1'.repeat(40), 'b'.repeat(64))
		current := native_desktop_fixture(architecture, '2'.repeat(40), 'c'.repeat(64))
		before := stage_comparison_fixture(request, key, none, none, previous)!
		after := stage_comparison_fixture(updated, key, none, none, current)!
		report := compare_native_desktop(signers, before, after)!
		assert report.format == 1
		assert report.before.review.fingerprint == before.fingerprint
		assert report.after.review.fingerprint == after.fingerprint
		assert report.before.native_desktop == previous.native_desktop?
		assert report.after.native_desktop == current.native_desktop?
		assert report.receipt_changed
		assert report.changes.len == 1
		change := report.changes[0]
		assert change.path == native_session_path && change.change == 'changed'
		assert change.before?.sha256 == 'b'.repeat(64)
		assert change.after?.sha256 == 'c'.repeat(64)
		reverse := compare_native_desktop(signers, after, before)!
		assert reverse.changes == [ImageMemberChange{change.path, 'changed', change.after, change.before}]
		assert reverse.counts() == report.counts()
		assert json2.encode(report.counts()) == '{"format":1,"receipt_changed":true,"members_changed":1}'
		same := compare_native_desktop(signers, after, after)!
		assert !same.receipt_changed && same.changes.len == 0
		assert json2.encode(same.counts()) == '{"format":1,"receipt_changed":false,"members_changed":0}'
		run(['compare-native-desktop', signers, before.cache, before.review_path, before.fingerprint,
			after.cache, after.review_path, after.fingerprint])!
		export_before := ['export-native-desktop-changes', signers, before.cache, before.review_path,
			before.fingerprint]
		run([...export_before, after.cache, after.review_path, after.fingerprint])!

		input_change := stage_comparison_fixture(Request{...updated, directory: prefix + '-source'},
			key, none, none, native_desktop_fixture(architecture, '2'.repeat(40), 'b'.repeat(64)))!
		source_only := compare_native_desktop(signers, before, input_change)!
		assert source_only.receipt_changed && source_only.changes.len == 0
		assert source_only.counts() == NativeDesktopChangeCounts{receipt_changed: true}
		mut ownership := current.members.clone()
		for index, member in ownership {
			if member.path == native_session_path { ownership[index] = ImageMember{...member, uid: 17} }
		}
		metadata := stage_comparison_fixture(Request{...updated, directory: prefix + '-ownership'},
			key, none, none, ComparisonFixture{...current, members: ownership})!
		metadata_only := compare_native_desktop(signers, after, metadata)!
		assert !metadata_only.receipt_changed && metadata_only.changes.len == 1
		assert metadata_only.changes[0].after?.uid == 17
		assert metadata_only.counts() == NativeDesktopChangeCounts{members_changed: 1}
		legacy := stage_comparison_fixture(Request{...updated, directory: prefix + '-legacy'},
			key, none, none)!
		native_desktop_comparison_refused(signers, before, legacy,
			'after image: no native desktop provenance')!
		assert compare_images(signers, before, legacy)!.removed == current.members.len - 1
		native_desktop_comparison_refused(signers, before, ApprovedImage{...after, fingerprint: before.fingerprint},
			'after image: system update review fingerprint differs')!

		layer := current.native_desktop?
		invalid_layer := nativedesktopprovenance.Layer{...layer, receipt_sha256: 'd'.repeat(64)}
		bad_layer := stage_comparison_fixture(Request{...updated, directory: prefix + '-layer'},
			key, none, none, ComparisonFixture{...current, native_desktop: invalid_layer})!
		native_desktop_comparison_refused(signers, before, bad_layer,
			'after image: native desktop receipt differs from the signed boot archive inventory')!
		if _ := run([...export_before, bad_layer.cache, bad_layer.review_path, bad_layer.fingerprint]) {
			return error('native desktop export accepted an inconsistent signed receipt')
		}
		for path in [native_session_path, nativedesktopprovenance.boot_link, nativedesktopprovenance.receipt_path] {
			mut mismatched := current.members.clone()
			for index, member in mismatched {
				if member.path != path { continue }
				mismatched[index] = if member.type == 'symlink' {
					ImageMember{...member, target: '../bin/vinix-session'}
				} else {
					ImageMember{...member, sha256: 'e'.repeat(64)}
				}
			}
			bad_members := stage_comparison_fixture(Request{...updated, directory: prefix + '-' + os.file_name(path)},
				key, none, none, ComparisonFixture{...current, members: mismatched})!
			reason := if path == nativedesktopprovenance.receipt_path {
				'after image: native desktop receipt differs from the signed boot archive inventory'
			} else {
				'after image: native desktop member differs from its qualified overlay: ${path}'
			}
			native_desktop_comparison_refused(signers, before, bad_members, reason)!
		}
	}
}

fn run_fixture_tool(argv []string) ! {
	executable := os.find_abs_path_of_executable(argv[0])!
	result := sourcecommand.capture([executable, ...argv[1..]], os.environ(), 30, 4096, unsafe { nil })!
	if result.status != 0 { return error('${argv[0]} fixture failed: ${result.stderr}') }
}

fn fixture_sign(request Request, key string, assets []string) ! {
	mut unsigned := ''
	for name in assets {
		digest := pkgcore.hash_file(os.join_path(request.directory, name))!
		unsigned += '${digest}  ${name}\n'
	}
	fixture_seal(request, key, repository, unsigned)!
}

fn fixture_seal(request Request, key string, principal string, unsigned string) ! {
	work := sourcecommand.temporary('vinix-update-sign')!
	defer { os.rmdir_all(work) or {} }
	message := os.join_path(work, 'message')
	os.write_file(message, releasesignature.signing_message(principal, request.expected_tag,
		request.commit, unsigned)!)!
	run_fixture_tool(['ssh-keygen', '-q', '-Y', 'sign', '-n', releasesignature.signature_namespace,
		'-f', key, message])!
	signature := os.read_file(message + '.sig')!
	os.write_file(os.join_path(request.directory, releasesignature.signature_name), signature)!
	os.write_file(os.join_path(request.directory, 'SHA256SUMS'),
		unsigned + '${sha256.hexhash(signature)}  ${releasesignature.signature_name}\n')!
}

fn fixture_asset(directory string, name string) !Asset {
	path := os.join_path(directory, name)
	return Asset{name, os.file_size(path), pkgcore.hash_file(path)!}
}

fn refused(request Request, reason string) ! {
	review(request) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('review accepted an invalid candidate')
}

fn stage_refused(request Request, fingerprint string, destination string, cancel fn () bool, reason string) ! {
	stage(request, fingerprint, destination, cancel) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('staging accepted an invalid candidate or destination')
}

fn staged_iso_started(parent string, image string) bool {
	names := os.ls(parent) or { panic(err) }
	for name in names {
		if name.starts_with(pending_prefix) && os.file_size(os.join_path(parent, name, image)) > 0 {
			return true
		}
	}
	return false
}

fn trial_media_refused(request Request, fingerprint string, cancel fn () bool, reason string) ! {
	select_media(request, fingerprint, cancel) or {
		assert err.msg().contains(reason), err.msg()
		return
	}
	return error('trial media accepted an invalid generation or selector')
}

fn exercise_trial_media(source Request, plan Review, inventory Inventory, key string, work string) ! {
	bank := os.join_path(work, 'trial-${source.architecture}')
	os.mkdir(bank, mode: 0o700)!
	old_generation := os.join_path(bank, media_generation_prefix + plan.fingerprint)
	assert stage(source, plan.fingerprint, old_generation, update_stage_stopped)! == plan
	request := Request{...source, directory: bank}
	boot := os.join_path(bank, media_name)
	old_image := os.join_path(old_generation, plan.candidate.image.name)

	os.write_file(boot, 'unrelated file')!
	trial_media_refused(request, plan.fingerprint, update_stage_stopped, 'is not a trial media link')!
	assert os.read_file(boot)! == 'unrelated file'
	os.rm(boot)!
	os.symlink('./' + media_generation_prefix + plan.fingerprint + '/' + plan.candidate.image.name, boot)!
	trial_media_refused(request, plan.fingerprint, update_stage_stopped, 'does not select a generation')!
	assert os.real_path(boot) == os.real_path(old_image)
	os.rm(boot)!

	first := select_media(request, plan.fingerprint, update_stage_stopped)!
	assert first.previous_target == '' && first.review == plan
	assert first.path == os.real_path(bank) + '/boot.iso'
	assert os.real_path(boot) == os.real_path(old_image)

	upgraded := os.join_path(work, 'trial-next-${source.architecture}')
	root := os.join_path(upgraded, 'root')
	os.mkdir_all(root)!
	new_tag := 'iso-2026-12-02'
	os.write_file(os.join_path(root, 'vinix-release'), new_tag + '\n')!
	iso := plan.candidate.image.name
	manifest := plan.candidate.inventory.name
	run_fixture_tool(['xorriso', '-as', 'mkisofs', '-quiet', '-o', os.join_path(upgraded, iso), root])!
	os.write_file(os.join_path(upgraded, manifest), json2.encode(Inventory{
		...inventory
		tag: new_tag
		image: Image{iso: fixture_asset(upgraded, iso)!, installed_release: new_tag}
	}) + '\n')!
	next_source := Request{...source, directory: upgraded, expected_tag: new_tag}
	fixture_sign(next_source, key, [iso, manifest])!
	next := review(next_source)!
	next_cache := os.join_path(bank, media_generation_prefix + next.fingerprint)
	assert stage(next_source, next.fingerprint, next_cache, update_stage_stopped)! == next
	next_request := Request{...next_source, directory: bank}
	next_image := os.join_path(next_cache, iso)

	cancel_after_preparation := fn [bank] () bool {
		names := os.ls(bank) or { panic(err) }
		return names.any(it.starts_with(media_temporary_prefix))
	}
	trial_media_refused(next_request, next.fingerprint, cancel_after_preparation, 'cancelled')!
	assert os.real_path(boot) == os.real_path(old_image)
	assert !os.ls(bank)!.any(it.starts_with(media_temporary_prefix))

	original := os.read_bytes(next_image)!
	mut damaged := original.clone()
	damaged[0] ^= 1
	os.write_file_array(next_image, damaged)!
	trial_media_refused(next_request, next.fingerprint, update_stage_stopped, 'match the signed image inventory')!
	assert os.real_path(boot) == os.real_path(old_image)
	os.write_file_array(next_image, original)!
	change_after_verification := fn [bank, next_image, damaged] () bool {
		names := os.ls(bank) or { panic(err) }
		if names.any(it.starts_with(media_temporary_prefix)) {
			os.write_file_array(next_image, damaged) or { panic(err) }
		}
		return false
	}
	trial_media_refused(next_request, next.fingerprint, change_after_verification, 'trial media changed')!
	assert os.real_path(boot) == os.real_path(old_image)
	assert !os.ls(bank)!.any(it.starts_with(media_temporary_prefix))
	os.write_file_array(next_image, original)!
	promoted := select_media(next_request, next.fingerprint, update_stage_stopped)!
	assert promoted.previous_target == first.target && promoted.review == next
	assert os.real_path(boot) == os.real_path(next_image)
	assert pkgcore.hash_file(os.real_path(boot))! == next.candidate.image.sha256

	rolled_back := select_media(request, plan.fingerprint, update_stage_stopped)!
	assert rolled_back.previous_target == promoted.target && rolled_back == MediaSelection{
		...first
		previous_target: promoted.target
	}
	assert os.real_path(boot) == os.real_path(old_image)
	assert pkgcore.hash_file(old_image)! == plan.candidate.image.sha256
	assert pkgcore.hash_file(next_image)! == next.candidate.image.sha256
}

fn exercise_update_cache(request Request, plan Review, work string, receipt ?Asset) ! {
	target := os.join_path(work, 'cache-${request.architecture}-${receipt != none}')
	staged := stage(request, plan.fingerprint, target, update_stage_stopped)!
	assert staged == plan
	assert os.stat(target)!.mode & 0o777 == 0o700
	mut assets := ['SHA256SUMS', releasesignature.signature_name, plan.candidate.image.name,
		plan.candidate.inventory.name]
	if package := receipt { assets << package.name }
	assert os.ls(target)!.sorted() == assets.sorted()
	for name in assets {
		destination := os.join_path(target, name)
		stat := os.lstat(destination)!
		assert stat.mode & 0o777 == 0o600
		assert stat.nlink == 1
		assert pkgcore.hash_file(destination)! == pkgcore.hash_file(os.join_path(request.directory, name))!
	}
	cache := Request{ ...request, directory: target }
	assert review(cache)! == plan
	stage_refused(request, plan.fingerprint, target, update_stage_stopped, 'already exists')!
	assert review(cache)! == plan
	os.write_file(os.join_path(target, releasesignature.signature_name), 'changed cache signature')!
	refused(cache, 'does not match the final checksum entry')!
	assert review(request)! == plan
}

fn exercise_update_cache_capacity(request Request, inventory Inventory, key string, work string) ! {
	directory := os.join_path(work, 'oversized-source')
	os.mkdir(directory, mode: 0o700)!
	// A sparse fixture tests the capacity gate without filling the filesystem.
	length := pkgcore.free_bytes(work)! + (u64(1) << 30)
	assert length < (u64(1) << 63)
	image := Asset{ ...inventory.image.iso, bytes: length }
	mut sparse := os.create(os.join_path(directory, image.name))!
	sparse.seek(i64(length) - 1, .start)!
	sparse.write([u8(0)])!
	sparse.close()
	manifest := 'vinix-image-amd64.json'
	os.write_file(os.join_path(directory, manifest), json2.encode(Inventory{
		...inventory
		image: Image{ ...inventory.image, iso: image }
	}) + '\n')!
	asset := fixture_asset(directory, manifest)!
	oversized := Request{ ...request, directory: directory }
	// The signed impossible length must be refused before copying or hashing it.
	fixture_seal(oversized, key, repository, '${image.sha256}  ${image.name}\n${asset.sha256}  ${asset.name}\n')!
	approved := review_candidate_metadata(oversized)!
	target := os.join_path(work, 'oversized-cache')
	stage_refused(oversized, approved.fingerprint, target, update_stage_stopped, 'insufficient disk space')!
	assert !os.exists(target)
	assert !os.ls(work)!.any(it.starts_with(pending_prefix))
}

fn test_real_ssh_signature_is_bound_to_the_target_and_complete_assets() ! {
	work := sourcecommand.temporary('vinix-system-update-test')!
	defer { os.rmdir_all(work) or {} }
	image_root := os.join_path(work, 'iso-root')
	os.mkdir(image_root, mode: 0o700)!
	os.write_file(os.join_path(image_root, 'vinix-release'), update_test_tag + '\n')!
	key := os.join_path(work, 'key')
	run_fixture_tool(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key])!
	signers := os.join_path(work, 'allowed-signers')
	trust := '${repository} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}'
	os.write_file(signers, trust)!
	for architecture in ['x86_64', 'aarch64'] {
		directory := os.join_path(work, architecture)
		os.mkdir(directory, mode: 0o700)!
		request := Request{directory, signers, architecture, 'iso-2026-12-01-2', update_test_tag, update_test_commit}
		suffix := target_suffix(architecture)!
		iso_name := 'vinix-${suffix}.iso'
		iso_path := os.join_path(directory, iso_name)
		run_fixture_tool(['xorriso', '-as', 'mkisofs', '-quiet', '-o', iso_path, image_root])!
		image := fixture_asset(directory, iso_name)!
		manifest_name := 'vinix-image-${suffix}.json'
		manifest_path := os.join_path(directory, manifest_name)
		receipt_name := 'vinix-packages-${suffix}.json'
		receipt_path := os.join_path(directory, receipt_name)
		receipt := pkgcore.IsoPackageReceipt{ architecture: architecture, iso_sha256: image.sha256 }
		inventory := Inventory{
			format:       1
			tag:          update_test_tag
			channel:      'stable'
			architecture: architecture
			source:       Source{repository, update_test_commit}
			image:        Image{ iso: image, installed_release: update_test_tag }
		}
		os.write_file(manifest_path, json2.encode(inventory) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name])!
		plan := review(request)!
		assert plan.candidate.image == image
		assert plan.candidate.package_receipt == none
		assert review(request)!.fingerprint == plan.fingerprint
		values := [directory, signers, architecture, request.installed_tag, update_test_tag,
			update_test_commit]
		run(['check', plan.fingerprint, ...values])!
		if _ := run(['check', '0'.repeat(64), ...values]) {
			return error('accepted the wrong approved fingerprint')
		}
		exercise_update_cache(request, plan, work, none)!
		exercise_trial_media(request, plan, inventory, key, work)!
		if architecture == 'x86_64' {
			current_assets := '${image.sha256}  ${iso_name}\n${pkgcore.hash_file(manifest_path)!}  ${manifest_name}\n'
			fixture_seal(request, key, previous_repository, current_assets)!
			refused(request, 'trusted signers')!
			os.write_file(signers, trust.replace(repository, previous_repository))!
			refused(request, 'target architecture')!
			legacy := Inventory{ ...inventory, source: Source{previous_repository, update_test_commit} }
			os.write_file(manifest_path, json2.encode(legacy) + '\n')!
			legacy_assets := '${image.sha256}  ${iso_name}\n${pkgcore.hash_file(manifest_path)!}  ${manifest_name}\n'
			fixture_seal(request, key, previous_repository, legacy_assets)!
			assert review(request)!.candidate.repository == previous_repository
			os.write_file(signers, trust)!
			os.write_file(manifest_path, json2.encode(inventory) + '\n')!
			fixture_sign(request, key, [iso_name, manifest_name])!
			exercise_update_cache_capacity(request, inventory, key, work)!
			target := os.join_path(work, 'new-cache')
			stage_refused(request, '0'.repeat(64), target, update_stage_stopped, 'fingerprint differs')!
			assert !os.exists(target)
			open_parent := os.join_path(work, 'shared')
			os.mkdir(open_parent)!
			os.chmod(open_parent, 0o777)!
			stage_refused(request, plan.fingerprint, os.join_path(open_parent, 'cache'),
				update_stage_stopped, 'protected from other writers')!
			os.symlink(os.join_path(work, 'missing'), target)!
			stage_refused(request, plan.fingerprint, target, update_stage_stopped, 'already exists')!
			assert os.is_link(target)
			os.rm(target)!
			cancel_during_copy := fn [work, iso_name] () bool {
				return staged_iso_started(work, iso_name)
			}
			stage_refused(request, plan.fingerprint, target, cancel_during_copy, 'cancelled')!
			assert !os.exists(target)
			assert !os.ls(work)!.any(it.starts_with(pending_prefix))
			competing_writer := fn [work, iso_name, target] () bool {
				if staged_iso_started(work, iso_name) && !os.exists(target) {
					os.mkdir(target) or { panic(err) }
				}
				return false
			}
			stage_refused(request, plan.fingerprint, target, competing_writer, 'cannot publish')!
			assert os.ls(target)!.len == 0
			assert !os.ls(work)!.any(it.starts_with(pending_prefix))
			os.rmdir(target)!
		}
		assert review(Request{ ...request, installed_tag: 'iso-2026-11-30' })!.fingerprint != plan.fingerprint
		os.write_file(signers, '# trust configuration changed\n' + trust)!
		assert review(request)!.fingerprint != plan.fingerprint
		trust_target := os.join_path(work, 'changed-trust-cache')
		stage_refused(request, plan.fingerprint, trust_target, update_stage_stopped, 'fingerprint differs')!
		assert !os.exists(trust_target)
		os.write_file(signers, trust)!
		refused(Request{ ...request, installed_tag: update_test_tag }, 'newer than')!
		refused(Request{ ...request, installed_tag: 'iso-2026-12-01-11' }, 'newer than')!
		refused(Request{ ...request, installed_tag: 'iso-preview-2026-11-30' }, 'different release channel')!
		refused(Request{ ...request, expected_tag: 'iso-2026-12-02' }, 'signature is invalid')!
		refused(Request{ ...request, commit: '0'.repeat(40) }, 'signature is invalid')!
		os.write_file(receipt_path, json2.encode(receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'inventory omits')!
		declared := fixture_asset(directory, receipt_name)!
		with_receipt := Inventory{ ...inventory, image: Image{ ...inventory.image, signed_package_receipt: declared } }
		os.write_file(manifest_path, json2.encode(with_receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		receipt_plan := review(request)!
		checked_receipt := receipt_plan.candidate.package_receipt or { return error('missing reviewed receipt') }
		assert checked_receipt == declared
		exercise_update_cache(request, receipt_plan, work, declared)!
		os.write_file(receipt_path, 'modified package receipt')!
		refused(request, 'differs from the signed checksums')!
		wrong_receipt := pkgcore.IsoPackageReceipt{
			...receipt
			iso_sha256: '0'.repeat(64)
		}
		os.write_file(receipt_path, json2.encode(wrong_receipt) + '\n')!
		wrong_asset := fixture_asset(directory, receipt_name)!
		wrong_inventory := Inventory{
			...inventory
			image: Image{
				...inventory.image
				signed_package_receipt: wrong_asset
			}
		}
		os.write_file(manifest_path, json2.encode(wrong_inventory) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'different image or architecture')!
		os.write_file(receipt_path, json2.encode(receipt) + '\n')!
		os.write_file(manifest_path, json2.encode(Inventory{ ...with_receipt, architecture: 'wrong' }) + '\n')!
		refused(request, 'differs from the signed checksums')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		refused(request, 'target architecture')!
		os.write_file(manifest_path, json2.encode(with_receipt) + '\n')!
		fixture_sign(request, key, [iso_name, manifest_name, receipt_name])!
		os.mv(iso_path, iso_path + '.real')!
		os.symlink(iso_path + '.real', iso_path)!
		refused(request, 'ISO bytes or length')!
		os.rm(iso_path)!
		mut same_length := os.read_bytes(iso_path + '.real')!
		same_length[same_length.len - 1] ^= 1
		os.write_file_array(iso_path, same_length)!
		refused(request, 'ISO bytes or length')!
		target := os.join_path(work, 'tampered-cache')
		stage_refused(request, receipt_plan.fingerprint, target, update_stage_stopped, 'ISO bytes or length')!
		assert !os.exists(target)
		assert !os.ls(work)!.any(it.starts_with(pending_prefix))
	}
}
