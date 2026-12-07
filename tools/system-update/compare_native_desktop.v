// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import nativedesktopprovenance

struct NativeDesktopInventory {
	image NativeDesktopImage @[required]
}

struct NativeDesktopImage {
	members        []ImageMember
	native_desktop ?nativedesktopprovenance.Layer
}

struct NativeDesktopSide {
	review         Review
	native_desktop nativedesktopprovenance.Layer
}

struct NativeDesktopComparison {
	format          int = 1
	before          NativeDesktopSide
	after           NativeDesktopSide
	receipt_changed bool
	changes         []ImageMemberChange
}

struct NativeDesktopChangeCounts {
	format          int = 1
	receipt_changed bool
	members_changed int
}

fn (comparison NativeDesktopComparison) counts() NativeDesktopChangeCounts {
	return NativeDesktopChangeCounts{
		receipt_changed: comparison.receipt_changed
		members_changed: comparison.changes.len
	}
}

fn native_desktop_side(media ReviewedMedia) !(NativeDesktopSide, []ImageMember) {
	inventory := json2.decode[NativeDesktopInventory](media.inventory) or {
		return error('invalid signed native desktop inventory')
	}
	layer := inventory.image.native_desktop or {
		return error('no native desktop provenance in the signed image inventory')
	}
	members := index_image_members(inventory.image.members)!
	mut files := map[string]nativedesktopprovenance.File{}
	mut measured := []ImageMember{cap: nativedesktopprovenance.executable_paths.len + 1}
	for path in [...nativedesktopprovenance.executable_paths, nativedesktopprovenance.boot_link] {
		member := members[path] or { return error('missing native desktop member: ${path}') }
		measured << member
		files[path] = nativedesktopprovenance.File{
			path:   path
			kind:   member.type
			mode:   if member.type == 'symlink' { 0 } else { member.mode }
			bytes:  member.bytes
			sha256: member.sha256
			target: member.target
		}
	}
	text := json2.encode(layer.receipt) + '\n'
	verified := nativedesktopprovenance.match_image(text, media.review.candidate.architecture, files)!
	receipt_member := members[nativedesktopprovenance.receipt_path] or {
		return error('no native desktop receipt member in the signed boot archive inventory')
	}
	if layer.receipt_sha256 != verified.receipt_sha256 || receipt_member.type != 'file'
		|| receipt_member.sha256 != verified.receipt_sha256 || receipt_member.bytes != text.len {
		return error('native desktop receipt differs from the signed boot archive inventory')
	}
	return NativeDesktopSide{media.review, verified}, measured
}

fn compare_native_desktop_members(old ReviewedMedia, new ReviewedMedia) !NativeDesktopComparison {
	check_image_comparison_scope(old.review.candidate, new.review.candidate)!
	before, previous := native_desktop_side(old) or { return error('before image: ${err.msg()}') }
	after, current := native_desktop_side(new) or { return error('after image: ${err.msg()}') }
	mut changes := []ImageMemberChange{}
	for index, old_member in previous {
		new_member := current[index]
		if old_member != new_member {
			changes << ImageMemberChange{old_member.path, 'changed', old_member, new_member}
		}
	}
	return NativeDesktopComparison{
		before:          before
		after:           after
		receipt_changed: before.native_desktop.receipt_sha256 != after.native_desktop.receipt_sha256
		changes:         changes
	}
}

fn compare_native_desktop(signers string, before ApprovedImage, after ApprovedImage) !NativeDesktopComparison {
	old := open_approved_image(signers, before) or { return error('before image: ${err.msg()}') }
	defer { old.close() }
	new := open_approved_image(signers, after) or { return error('after image: ${err.msg()}') }
	defer { new.close() }
	result := compare_native_desktop_members(old, new)!
	check_comparison_media(old, before.cache, new, after.cache)!
	return result
}
