// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import tests.development.referencecore

const packages = ['make', 'pkgconf', 'zlib', 'zlib-dev']
const usage = 'Usage: stage-make-pkgconfig.v ARCH COMPILER_SDK ALPINE_PACKAGE_DIR NEW_STATE'

struct Receipt {
	schema        int = 1
	architecture  string
	compiler_sdk  devcore.Pin
	index         devcore.Pin
	key           devcore.Pin
	archives      []devcore.Pin
	sdk_sha256    string
}

fn directory(path string) !string {
	if os.lstat(path)!.get_filetype() != .directory {
		return error('expected an ordinary directory: ' + path)
	}
	return os.real_path(path)
}

fn install_file(source string, target string) ! {
	kind := os.lstat(source)!.get_filetype()
	if kind !in [.regular, .symbolic_link] {
		return error('expected a packaged file or link: ' + source)
	}
	if os.exists(target) || os.is_link(target) {
		if os.lstat(target)!.get_filetype() !in [.regular, .symbolic_link] {
			return error('expected a replaceable SDK file or link: ' + target)
		}
		os.rm(target)!
	}
	devcore.copy_tree(source, target)!
}

fn stage() ! {
	if os.args.len == 2 && os.args[1] == '--help' {
		println(usage)
		return
	}
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] { return error(usage) }
	arch := os.args[1]
	base := directory(os.args[2])!
	archives := directory(os.args[3])!
	requested := os.abs_path(os.args[4])
	state := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	if state == base || state.starts_with(base + '/') || state == archives || state.starts_with(archives + '/') {
		return error('stage outside the input directories')
	}
	base_pin := devcore.Pin{base, devcore.tree_hash(base)!}
	key_id, key_sha := if arch == 'aarch64' {
		'616ae350', 'd11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d'
	} else {
		'6165ee59', '207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f'
	}
	repo := os.dir(os.dir(os.dir(@FILE)))
	key := devcore.Pin{repo + '/build-support/alpine-keys/alpine-devel@lists.alpinelinux.org-${key_id}.rsa.pub',
		key_sha}
	index_path := archives + '/APKINDEX.tar.gz'
	index := devcore.Pin{index_path, devcore.file_hash(index_path)!}
	contents := apkprovenance.read_signed_index(index.path, key.path, key.sha256)!
	selected := alpinecore.select_exact(alpinecore.parse_text(contents, 'main')!, packages)!
	mut pins := []devcore.Pin{cap: selected.len}
	mut rows := []string{cap: selected.len}
	for package in selected {
		name := '${package.name}-${package.version}.apk'
		file := archives + '/' + name
		pins << devcore.Pin{file, devcore.file_hash(file)!}
		rows << apkprovenance.signed_package_row(package.repository, name, package.archive_identity)!
	}
	devcore.fresh_directory(state)!
	selection := state + '/signed-selection.tsv'
	os.write_file(selection, rows.join(''))!
	if apkprovenance.verify_packages(arch, selection, archives, state + '/verified-payloads',
		key.path, key.sha256)! != selected.len {
		return error('incomplete signed Alpine package selection')
	}
	overlay := state + '/overlay'
	os.mkdir(overlay, mode: 0o700)!
	for pin in pins {
		payload := state + '/verified-payloads/' + os.base(pin.path) + '.tar.gz'
		if devcore.run(['bsdtar', '--no-same-owner', '-xpf', payload, '-C', overlay],
			state, devcore.environment(0), 60, state + '/extract-' + os.base(pin.path) + '.log')! != 0 {
			return error('could not extract verified package: ' + pin.path)
		}
	}
	root := state + '/sdk'
	devcore.copy_tree(base, root)!
	devcore.verify(devcore.Pin{root, base_pin.sha256})!
	os.mkdir_all(root + '/lib/pkgconfig')!
	os.chmod(root + '/lib/pkgconfig', 0o755)!
	for file in ['bin/make', 'bin/pkgconf', 'include/zlib.h', 'include/zconf.h',
		'lib/pkgconfig/zlib.pc', 'lib/libz.so', 'lib/libz.so.1'] {
		install_file(overlay + '/usr/' + file, root + '/' + file)!
	}
	library := os.real_path(overlay + '/usr/lib/libz.so.1')
	if os.dir(library) != overlay + '/usr/lib' || !os.base(library).starts_with('libz.so.1.') {
		return error('unexpected packaged zlib soname target')
	}
	install_file(library, root + '/lib/' + os.base(library))!
	referencecore.elf(root + '/lib/libz.so.1', arch)!
	// The pkgconf APK contains its shared library alongside the command.
	for name in os.ls(overlay + '/usr/lib')!.filter(it.starts_with('libpkgconf.so.')) {
		install_file(overlay + '/usr/lib/' + name, root + '/lib/' + name)!
		referencecore.elf(root + '/lib/' + name, arch)!
	}
	referencecore.options(root, 'make-pkgconfig', arch)!
	for pin in [base_pin, index, key, ...pins] { devcore.verify(pin)! }
	receipt := Receipt{
		architecture: arch
		compiler_sdk: base_pin
		index: index
		key: key
		archives: pins
		sdk_sha256: devcore.tree_hash(root)!
	}
	os.write_file(state + '/reference-sdk.json', json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared signed Make and pkgconf SDK ${receipt.sdk_sha256}')
}

fn main() {
	stage() or { eprintln(err); exit(1) }
}
