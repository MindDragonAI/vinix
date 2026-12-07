// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import json2
import os
import tests.development.installedproof
import tools.development.devcore

const usage = 'Usage: stage-installed-sdk KERNEL_ARCHIVE KERNEL_SHA256 DESKTOP_ARCHIVE DESKTOP_SHA256 NEW_STATE [--desktop-builder HELPER HELPER_SHA256]'

fn tar(argv []string) ! {
	result := os.exec(['bsdtar', ...argv])
	if result.exit_code != 0 { return error(result.output) }
}

fn extract(pin devcore.Pin, directory string) ! {
	os.mkdir(directory)!
	tar(['--no-same-owner', '-xpf', pin.path, '-C', directory])!
	devcore.verify(pin)!
}

fn check_directory(root string, path string, create bool) ! {
	mut directory := root
	for component in path.trim_left('/').split('/') {
		directory += '/' + component
		if create && !os.exists(directory) && !os.is_link(directory) { os.mkdir(directory)! }
		if (os.lstat(directory)!).get_filetype() != .directory {
			return error('SDK layout requires a directory: ${directory}')
		}
	}
}

fn copy_input(desktop string, source string, root string, path string) ! {
	check_directory(desktop, os.dir(source), false)!
	check_directory(root, os.dir(path), true)!
	devcore.copy_tree(desktop + source, root + path)!
}

fn stage(args []string) ! {
	if args.len != 5 && (args.len != 8 || args[5] != '--desktop-builder') { return error(usage) }
	kernel := devcore.Pin{os.real_path(args[0]), args[1]}
	desktop := devcore.Pin{os.real_path(args[2]), args[3]}
	for pin in [kernel, desktop] {
		if !os.is_file(pin.path) { return error('expected an SDK archive: ${pin.path}') }
		devcore.verify(pin)!
	}
	mut pins := [kernel, desktop]
	mut builder := ''
	if args.len == 8 {
		pin := devcore.Pin{os.real_path(args[6]), args[7]}
		if !os.is_file(pin.path) { return error('expected a desktop build helper: ${pin.path}') }
		builder = os.read_file(pin.path)!
		if builder == '' || sha256.hexhash(builder) != pin.sha256 {
			return error('desktop build helper does not match its pin: ${pin.path}')
		}
		pins << pin
	}
	state := os.abs_path(args[4])
	devcore.fresh_directory(state)!
	root := state + '/rootfs'
	graphics := state + '/desktop'
	extract(kernel, root)!
	extract(desktop, graphics)!
	copy_input(graphics, '/usr/lib/vlang', root, os.dir(installedproof.combined_desktop_v))!
	for path in [installedproof.desktop_source, installedproof.desktop_launcher,
		'/usr/bin/tcc', '/usr/lib/tcc', '/usr/lib/libtcc.so'] {
		copy_input(graphics, path, root, path)!
	}
	builder_path := installedproof.desktop_builder
	if builder == '' {
		copy_input(graphics, builder_path, root, builder_path)!
	} else {
		check_directory(root, os.dir(builder_path), false)!
		if os.exists(root + builder_path) || os.is_link(root + builder_path) {
			return error('kernel SDK already supplies a desktop build helper')
		}
		os.write_file(root + builder_path, builder)!
		os.chmod(root + builder_path, 0o755)!
	}
	check_directory(root, '/bin', false)!
	for path in ['/bin/awk', '/bin/cat', '/bin/chmod', '/bin/cmp', '/bin/mktemp'] {
		if !os.exists(root + path) { os.symlink('busybox', root + path)! }
	}
	check_directory(root, '/etc', true)!
	for path in ['/etc/group', '/etc/passwd', '/etc/shadow'] {
		if !os.exists(root + path) { copy_input(graphics, path, root, path)! }
		if (os.lstat(root + path)!).get_filetype() != .regular {
			return error('SDK account file must be a regular file: ${path}')
		}
	}
	os.chmod(root + '/etc/shadow', 0o600)!
	archive := state + '/installed-sdk.tar.gz'
	os.setenv('COPYFILE_DISABLE', '1', true)
	tar(['--format=ustar', '--uid=0', '--gid=0', '--uname=root', '--gname=root', '-czf',
		archive, '-C', root, '.'])!
	output := devcore.Pin{archive, devcore.file_hash(archive)!}
	pins << output
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	println('${output.sha256}  ${output.path}')
}

fn main() {
	stage(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
