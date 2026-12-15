// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module releasenotice

import os
import tools.sourcecommand

const first_boot = '00112233-4455-4677-8899-aabbccddeeff'
const next_boot = 'fedcba98-7654-4321-a234-56789abcdef0'

fn test_notice_marker_is_private_and_tied_to_the_boot() ! {
	directory := sourcecommand.temporary('release-notice')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	assert !read_claim(marker, first_boot)!
	assert !os.exists(marker)
	assert claim(marker, first_boot)!
	assert read_claim(marker, first_boot)!
	assert !read_claim(marker, next_boot)!
	assert os.read_file(marker)! == first_boot
	assert os.stat(marker)!.mode & 0o777 == 0o600
	assert !claim(marker, first_boot)!
	assert claim(marker, next_boot)!
	assert os.read_file(marker)! == next_boot
	assert !claim(marker, next_boot)!
	assert read_claim(marker, next_boot)!
}

fn test_notice_marker_refuses_links_and_unprotected_files() ! {
	directory := sourcecommand.temporary('release-notice-links')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	target := os.join_path(directory, 'target')
	os.write_file(target, 'original')!
	os.symlink(target, marker)!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted symbolic link'
	}
	if _ := read_claim(marker, first_boot) {
		assert false, 'read symbolic link'
	}
	assert os.read_file(target)! == 'original'
	os.rm(marker)!
	os.write_file(marker, 'original')!
	os.chmod(marker, 0o644)!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted public marker'
	}
	if _ := read_claim(marker, first_boot) {
		assert false, 'read public marker'
	}
	os.chmod(marker, 0o600)!
	os.link(marker, os.join_path(directory, 'alias'))!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted multiply linked marker'
	}
	if _ := read_claim(marker, first_boot) {
		assert false, 'read multiply linked marker'
	}
	assert os.read_file(marker)! == 'original'
}

fn test_read_notice_rejects_incomplete_marker_without_repairing_it() ! {
	directory := sourcecommand.temporary('release-notice-incomplete')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	for invalid in ['', first_boot[..12], first_boot + 'x'] {
		os.write_file(marker, invalid)!
		os.chmod(marker, 0o600)!
		if _ := read_claim(marker, first_boot) {
			assert false, 'read incomplete or oversized marker'
		}
		assert os.read_file(marker)! == invalid
	}
}

fn test_read_notice_does_not_compete_for_the_publisher_lock() ! {
	directory := sourcecommand.temporary('release-notice-observe')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	assert claim(marker, first_boot)!
	fd := C.open(marker.str, C.O_RDWR | C.O_CLOEXEC)
	assert fd >= 0
	defer { C.close(fd) }
	assert C.flock(fd, C.LOCK_EX | C.LOCK_NB) == 0
	assert read_claim(marker, first_boot)!
}
