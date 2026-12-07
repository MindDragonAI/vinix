// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import tests.development.referencecore

const packages = ['perl', 'perl-utils', 'musl', 'libbz2', 'zlib']
const usage = 'Usage: stage-perl.v ARCH ALPINE_PACKAGE_DIR NEW_STATE'

struct Receipt {
	schema       int = 1
	architecture string
	index        devcore.Pin
	key          devcore.Pin
	archives     []devcore.Pin
	sdk_sha256   string
}

fn packaged_file(overlay string, relative string) !string {
	path := os.real_path(overlay + '/' + relative)
	if !path.starts_with(overlay + '/') || os.lstat(path)!.get_filetype() != .regular {
		return error('expected a file inside the verified Perl overlay: ' + relative)
	}
	return path
}

fn install_perl(overlay string, root string, arch string) ! {
	for directory in [root, root + '/bin', root + '/lib', root + '/share', root + '/share/perl5'] {
		os.mkdir(directory, mode: 0o700)!
		os.chmod(directory, 0o755)!
	}
	for source, target in {
		'usr/bin/perl': 'bin/perl'
		'usr/bin/prove': 'bin/prove'
		'lib/ld-musl-${arch}.so.1': 'lib/libc.so'
		'usr/lib/perl5/core_perl/CORE/libperl.so': 'lib/libperl.so'
		'usr/lib/libbz2.so.1': 'lib/libbz2.so.1'
		'usr/lib/libz.so.1': 'lib/libz.so.1'
	} {
		os.cp(packaged_file(overlay, source)!, root + '/' + target)!
		os.chmod(root + '/' + target, if target.starts_with('bin/') || target == 'lib/libc.so' { 0o755 } else { 0o644 })!
	}
	for source, target in {'usr/lib/perl5/core_perl': 'arch', 'usr/share/perl5/core_perl': 'core'} {
		path := overlay + '/' + source
		if os.lstat(path)!.get_filetype() != .directory || !os.real_path(path).starts_with(overlay + '/') {
			return error('expected a core module directory inside the verified Perl overlay: ' + source)
		}
		devcore.copy_tree(path, root + '/share/perl5/' + target)!
	}
	referencecore.options(root, 'perl', arch)!
}

fn stage() ! {
	if os.args[1..] == ['--help'] { println(usage); return }
	if os.args.len != 4 || os.args[1] !in ['aarch64', 'x86_64'] { return error(usage) }
	arch := os.args[1]
	if os.lstat(os.args[2])!.get_filetype() != .directory {
		return error('expected an ordinary package directory')
	}
	archives := os.real_path(os.args[2])
	requested := os.abs_path(os.args[3])
	state := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	if state == archives || state.starts_with(archives + '/') {
		return error('stage outside the input package directory')
	}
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
	mut versions := map[string]string{}
	for package in selected {
		name := '${package.name}-${package.version}.apk'
		file := archives + '/' + name
		pins << devcore.Pin{file, devcore.file_hash(file)!}
		rows << apkprovenance.signed_package_row(package.repository, name, package.archive_identity)!
		versions[package.name] = package.version
	}
	if versions['perl'] != versions['perl-utils'] {
		return error('signed Perl and prove packages must match')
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
	install_perl(overlay, root, arch)!
	for pin in [index, key, ...pins] { devcore.verify(pin)! }
	receipt := Receipt{
		architecture: arch
		index: index
		key: key
		archives: pins
		sdk_sha256: devcore.tree_hash(root)!
	}
	os.write_file(state + '/reference-sdk.json', json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared signed Perl SDK ${receipt.sdk_sha256}')
}

fn main() {
	stage() or { eprintln(err); exit(1) }
}
