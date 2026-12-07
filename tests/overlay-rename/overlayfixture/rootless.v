// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module overlayfixture

#include <native-abi.h>
#include <sched.h>

fn C.unshare(int) int
fn C.getgid() u32
fn C.strlen(&char) usize

fn write_rootless_setting(path &char, value &char, site int) {
	fd := C.open(path, C.O_WRONLY)
	length := C.strlen(value)
	check(fd >= 0 && C.write(fd, value, length) == isize(length) && C.close(fd) == 0, site)
}

fn mount_private_overlay(options &char) int {
	return C.mount(c'overlay', c'/tmp/overlay-state/private/merged', c'overlay', 0, options)
}

fn mount_private_layers() int {
	return mount_private_overlay(c'lowerdir=/tmp/overlay-state/private/lower,upperdir=/tmp/overlay-state/private/upper,workdir=/tmp/overlay-state/private/work,userxattr')
}

fn rootless_prepare() {
	owned_directory(c'/tmp/overlay-state/private', 601)
	owned_directory(c'/tmp/overlay-state/inherited', 602)
	check(unsafe { C.mount(c'tmpfs', c'/tmp/overlay-state/inherited', c'tmpfs', 0, nil) } == 0
		&& C.chown(c'/tmp/overlay-state/inherited', 1000, 1000) == 0, 603)
}

fn rootless_overlay() {
	unsafe {
		check(C.unshare(C.CLONE_NEWUSER | C.CLONE_NEWNS) == 0, 604)
		write_rootless_setting(c'/proc/self/uid_map', c'0 1000 1', 605)
		write_rootless_setting(c'/proc/self/setgroups', c'deny', 606)
		write_rootless_setting(c'/proc/self/gid_map', c'0 1000 1', 607)
		check(C.geteuid() == 0 && C.getgid() == 0, 608)
		check(C.mount(c'tmpfs', c'/tmp/overlay-state/private', c'tmpfs', 0, c'mode=0700') == 0, 609)
		for directory in [c'lower', c'upper', c'work', c'merged', c'alias']! {
			mut name := [128]char{}
			check(C.snprintf(&name[0], name.len, c'/tmp/overlay-state/private/%s', directory) > 0
				&& C.mkdir(&name[0], 0o700) == 0, 610)
			check(C.snprintf(&name[0], name.len, c'/tmp/overlay-state/inherited/%s', directory) > 0
				&& C.mkdir(&name[0], 0o700) == 0, 611)
		}
		check(C.mount(c'overlay', c'/tmp/overlay-state/inherited/merged', c'overlay', 0,
			c'lowerdir=/tmp/overlay-state/inherited/lower,upperdir=/tmp/overlay-state/inherited/upper,workdir=/tmp/overlay-state/inherited/work') == -1
			&& *C.__errno_location() == C.EPERM, 612)
		check(mount_private_overlay(c'lowerdir=/tmp/overlay-state/inherited/lower,upperdir=/tmp/overlay-state/private/upper,workdir=/tmp/overlay-state/private/work') == -1
			&& *C.__errno_location() == C.EXDEV, 613)
		check(mount_private_overlay(c'lowerdir=/tmp/overlay-state/private/lower,upperdir=/tmp/overlay-state/private/upper,workdir=/tmp/overlay-state/private/upper') == -1
			&& *C.__errno_location() == C.EINVAL, 614)
		write_file(c'/tmp/overlay-state/private/work/preexisting', c'AAAAAAAA', 615)
		check(mount_private_layers() == -1 && *C.__errno_location() == C.ENOTEMPTY
			&& contents(c'/tmp/overlay-state/private/work/preexisting', c'AAAAAAAA')
			&& C.unlink(c'/tmp/overlay-state/private/work/preexisting') == 0, 616)
		C.puts(c'ROOTLESS OVERLAY: LAYER ADMISSION PASS')

		write_file(c'/tmp/overlay-state/private/lower/current', c'AAAAAAAA', 617)
		write_file(c'/tmp/overlay-state/private/lower/hidden', c'AAAAAAAA', 618)
		check(C.mkdir(c'/tmp/overlay-state/private/lower/subdir', 0o700) == 0, 619)
		write_file(c'/tmp/overlay-state/private/lower/subdir/current', c'AAAAAAAA', 620)
		check(mount_private_layers() == 0, 621)
		check(contents(c'/tmp/overlay-state/private/merged/current', c'AAAAAAAA'), 622)
		write_file(c'/tmp/overlay-state/private/merged/current', c'BBBBBBBB', 623)
		write_file(c'/tmp/overlay-state/private/merged/subdir/current', c'BBBBBBBB', 624)
		check(C.unlink(c'/tmp/overlay-state/private/merged/hidden') == 0, 625)
		mut info := C.stat{}
		check(C.lstat(c'/tmp/overlay-state/private/upper/current', &info) == 0
			&& info.st_uid == 0 && info.st_gid == 0 && info.st_mode & 0o777 == 0o600
			&& contents(c'/tmp/overlay-state/private/upper/current', c'BBBBBBBB')
			&& contents(c'/tmp/overlay-state/private/lower/current', c'AAAAAAAA'), 626)
		check(contents(c'/tmp/overlay-state/private/upper/subdir/current', c'BBBBBBBB')
			&& contents(c'/tmp/overlay-state/private/lower/subdir/current', c'AAAAAAAA')
			&& contents(c'/tmp/overlay-state/private/lower/hidden', c'AAAAAAAA'), 627)
		C.puts(c'ROOTLESS OVERLAY: COPY-UP PASS')

		check(C.mount(c'/tmp/overlay-state/private/merged', c'/tmp/overlay-state/private/alias',
			nil, C.MS_BIND, nil) == 0, 628)
		for target in [c'/tmp/overlay-state/private/merged', c'/tmp/overlay-state/private/alias']! {
			check(C.mount(nil, target, nil, C.MS_BIND | C.MS_REMOUNT, nil) == -1
				&& *C.__errno_location() == C.EPERM, 629)
			check(C.mount(nil, target, nil, C.MS_BIND | C.MS_REMOUNT | C.MS_NOSUID | C.MS_NODEV | C.MS_NOEXEC,
				nil) == 0, 630)
		}
		C.puts(c'ROOTLESS OVERLAY: FLAG LOCKS PASS')
		check(C.umount(c'/tmp/overlay-state/private/alias') == 0
			&& C.umount(c'/tmp/overlay-state/private/merged') == 0, 631)
		check(mount_private_layers() == 0
			&& contents(c'/tmp/overlay-state/private/merged/current', c'BBBBBBBB'), 632)
		check(C.lstat(c'/tmp/overlay-state/private/merged/hidden', &info) == -1
			&& *C.__errno_location() == C.ENOENT, 633)
		check(C.umount(c'/tmp/overlay-state/private/merged') == 0
			&& C.umount(c'/tmp/overlay-state/private') == 0, 634)
		C.puts(c'ROOTLESS OVERLAY: REMOUNT PASS')
	}
}

fn rootless_parent_check() {
	unsafe {
		mut info := C.stat{}
		check(C.lstat(c'/tmp/overlay-state/private/lower', &info) == -1
			&& *C.__errno_location() == C.ENOENT, 635)
		check(C.umount(c'/tmp/overlay-state/inherited') == 0, 636)
	}
	C.puts(c'ROOTLESS OVERLAY: NAMESPACE ISOLATION PASS')
}
