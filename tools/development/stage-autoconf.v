// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import tests.development.referencecore

const packages = ['autoconf', 'm4']
const usage = 'Usage: stage-autoconf.v ARCH MAKE_SDK PERL_SDK ALPINE_PACKAGE_DIR NEW_STATE'

struct Receipt {
	schema       int = 1
	architecture string
	make_sdk     devcore.Pin
	perl_sdk     devcore.Pin
	index        devcore.Pin
	key          devcore.Pin
	archives     []devcore.Pin
	sdk_sha256   string
}

fn directory(path string) !string {
	if os.lstat(path)!.get_filetype() != .directory {
		return error('expected an ordinary directory: ' + path)
	}
	return os.real_path(path)
}

fn install(overlay string, root string, perl string) ! {
	os.mkdir_all(root + '/share')!
	os.chmod(root + '/share', 0o755)!
	for name in ['autoconf', 'autom4te', 'm4'] {
		source := overlay + '/usr/bin/' + name
		if os.lstat(source)!.get_filetype() != .regular || !os.real_path(source).starts_with(overlay + '/') {
			return error('expected a packaged Autoconf tool: ' + name)
		}
		devcore.copy_tree(source, root + '/bin/' + name)!
	}
	devcore.copy_tree(directory(overlay + '/usr/share/autoconf')!, root + '/share/autoconf')!
	for name in ['bin/perl', 'share/perl5'] {
		devcore.copy_tree(perl + '/' + name, root + '/' + name)!
	}
	for name in ['lib/libc.so', 'lib/libperl.so', 'lib/libbz2.so.1', 'lib/libz.so.1'] {
		path := root + '/' + name
		if os.exists(path) || os.is_link(path) {
			os.rm(path)!
		}
		devcore.copy_tree(perl + '/' + name, path)!
	}
	for name in referencecore.autoconf_applets {
		os.symlink('busybox', root + '/bin/' + name)!
	}
}

fn stage() ! {
	if os.args[1..] == ['--help'] { println(usage); return }
	if os.args.len != 6 || os.args[1] !in ['aarch64', 'x86_64'] { return error(usage) }
	arch := os.args[1]
	base := directory(os.args[2])!
	perl := directory(os.args[3])!
	archives := directory(os.args[4])!
	requested := os.abs_path(os.args[5])
	state := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	for input in [base, perl, archives] {
		if state == input || state.starts_with(input + '/') {
			return error('stage outside the input directories')
		}
	}
	make_pin := devcore.Pin{base, devcore.tree_hash(base)!}
	perl_pin := devcore.Pin{perl, devcore.tree_hash(perl)!}
	referencecore.options(base, 'make-pkgconfig', arch)!
	referencecore.options(perl, 'perl', arch)!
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
		package := os.base(pin.path)
		payload := state + '/verified-payloads/' + package + '.tar.gz'
		if devcore.run(['bsdtar', '--no-same-owner', '-xpf', payload, '-C', overlay],
			state, devcore.environment(0), 60, state + '/extract-' + package + '.log')! != 0 {
			return error('could not extract verified package: ' + package)
		}
	}
	root := state + '/sdk'
	devcore.copy_tree(base, root)!
	devcore.verify(devcore.Pin{root, make_pin.sha256})!
	install(overlay, root, perl)!
	referencecore.options(root, 'autoconf', arch)!
	for pin in [make_pin, perl_pin, index, key, ...pins] { devcore.verify(pin)! }
	receipt := Receipt{
		architecture: arch
		make_sdk: make_pin
		perl_sdk: perl_pin
		index: index
		key: key
		archives: pins
		sdk_sha256: devcore.tree_hash(root)!
	}
	os.write_file(state + '/reference-sdk.json', json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared signed Autoconf SDK ${receipt.sdk_sha256}')
}

fn main() {
	stage() or { eprintln(err); exit(1) }
}
