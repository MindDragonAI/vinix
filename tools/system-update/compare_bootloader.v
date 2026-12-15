// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import limineprovenance

struct BootloaderInventory {
	image BootloaderImage @[required]
}

struct BootloaderImage {
	limine ?limineprovenance.Layer
}

struct BootloaderSide {
	review Review
	limine limineprovenance.Layer
}

struct BootloaderMemberChange {
	path            string
	receipt_changed bool
	iso_changed     bool
}

struct BootloaderComparison {
	format          int = 1
	before          BootloaderSide
	after           BootloaderSide
	receipt_changed bool
	changes         []BootloaderMemberChange
}

struct BootloaderChangeCounts {
	format          int = 1
	receipt_changed bool
	members_changed int
}

fn (comparison BootloaderComparison) counts() BootloaderChangeCounts {
	return BootloaderChangeCounts{
		receipt_changed: comparison.receipt_changed
		members_changed: comparison.changes.len
	}
}

fn bootloader_side(media ReviewedMedia) !BootloaderSide {
	inventory := json2.decode[BootloaderInventory](media.inventory) or {
		return error('invalid signed bootloader inventory')
	}
	limine := inventory.image.limine or { return error('no Limine provenance in the signed image inventory') }
	limine.validate(media.review.candidate.architecture)!
	return BootloaderSide{media.review, limine}
}

fn compare_bootloader_members(old ReviewedMedia, new ReviewedMedia) !BootloaderComparison {
	check_image_comparison_scope(old.review.candidate, new.review.candidate)!
	before := bootloader_side(old) or { return error('before image: ${err.msg()}') }
	after := bootloader_side(new) or { return error('after image: ${err.msg()}') }
	mut changes := []BootloaderMemberChange{}
	// Validation fixes the ordered member paths for a supported architecture.
	for index, member in before.limine.receipt.members {
		receipt_changed := member != after.limine.receipt.members[index]
		iso_changed := before.limine.iso_members[index] != after.limine.iso_members[index]
		if receipt_changed || iso_changed {
			changes << BootloaderMemberChange{member.path, receipt_changed, iso_changed}
		}
	}
	return BootloaderComparison{
		before:          before
		after:           after
		receipt_changed: before.limine.receipt_sha256 != after.limine.receipt_sha256
		changes:         changes
	}
}

fn compare_bootloader(signers string, before ApprovedImage, after ApprovedImage) !BootloaderComparison {
	old := open_approved_image(signers, before) or { return error('before image: ${err.msg()}') }
	defer { old.close() }
	new := open_approved_image(signers, after) or { return error('after image: ${err.msg()}') }
	defer { new.close() }
	result := compare_bootloader_members(old, new)!
	check_comparison_media(old, before.cache, new, after.cache)!
	return result
}
