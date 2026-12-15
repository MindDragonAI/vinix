// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import tests.development.referencecore

const packages = ['lua5.4', 'lua5.4-libs', 'musl', 'readline', 'libncursesw']
const usage = 'Usage: stage-lua.v ARCH ALPINE_PACKAGE_DIR NEW_STATE'

struct Receipt {
	schema       int = 1
	architecture string
	index        devcore.Pin
	key          devcore.Pin
	archives     []devcore.Pin
	sdk_sha256   string
}

fn install_elf(overlay string, source string, target string, arch string, mode int) ! {
	file := os.real_path(overlay + '/' + source)
	if !file.starts_with(overlay + '/') || os.lstat(file)!.get_filetype() != .regular {
		return error('expected an ELF file in the verified package overlay: ' + source)
	}
	referencecore.elf(file, arch)!
	os.cp(file, target)!
	os.chmod(target, mode)!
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
	for directory in [root, root + '/bin', root + '/lib'] {
		os.mkdir(directory, mode: 0o700)!
		os.chmod(directory, 0o755)!
	}
	for name in ['lua', 'luac'] {
		install_elf(overlay, 'usr/bin/' + name + '5.4', root + '/bin/' + name, arch, 0o755)!
	}
	install_elf(overlay, 'lib/ld-musl-${arch}.so.1', root + '/lib/libc.so', arch, 0o755)!
	for name in ['liblua-5.4.so.0', 'libreadline.so.8', 'libncursesw.so.6'] {
		install_elf(overlay, 'usr/lib/' + name, root + '/lib/' + name, arch, 0o644)!
	}
	referencecore.options(root, 'lua', arch)!
	for pin in [index, key, ...pins] { devcore.verify(pin)! }
	receipt := Receipt{
		architecture: arch
		index: index
		key: key
		archives: pins
		sdk_sha256: devcore.tree_hash(root)!
	}
	os.write_file(state + '/reference-sdk.json', json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared signed Lua SDK ${receipt.sdk_sha256}')
}

fn main() {
	stage() or { eprintln(err); exit(1) }
}
