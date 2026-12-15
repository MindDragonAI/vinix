// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import tests.development.referencecore

const usage = 'Usage: stage-fortran.v ARCH ALPINE_MAIN_PACKAGE_DIR NEW_STATE'
const requested_packages = ['gfortran', 'binutils', 'musl-dev']

struct Receipt {
	schema       int = 1
	architecture string
	index        devcore.Pin
	key          devcore.Pin
	archives     []devcore.Pin
	sdk_sha256   string
}

fn install_file(overlay string, source string, destination string, mode int) ! {
	path := os.real_path(overlay + '/' + source)
	if !path.starts_with(overlay + '/') || os.lstat(path)!.get_filetype() != .regular {
		return error('expected a regular file inside the verified Fortran overlay: ' + source)
	}
	os.cp(path, destination, fail_if_exists: true)!
	os.chmod(destination, mode)!
}

fn install(overlay string, root string, arch string, versions map[string]string) ! {
	gcc := '${arch}-alpine-linux-musl/' + versions['gcc'].all_before('-r')
	binutils := versions['binutils'].all_before('-r')
	for directory in ['', '/bin', '/lib', '/compiler', '/sysroot', '/sysroot/usr', '/sysroot/usr/lib'] {
		os.mkdir(root + directory, mode: 0o700)!
		os.chmod(root + directory, 0o755)!
	}
	for name in ['gfortran', 'as', 'ld', 'readelf'] {
		install_file(overlay, 'usr/bin/' + name, root + '/bin/' + name, 0o755)!
	}
	for name in ['f951', 'collect2', 'lto-wrapper', 'liblto_plugin.so'] {
		install_file(overlay, 'usr/libexec/gcc/${gcc}/' + name, root + '/compiler/' + name, 0o755)!
	}
	for name in ['crtbegin.o', 'crtbeginS.o', 'crtend.o', 'crtendS.o', 'libgcc.a', 'libgcc_eh.a',
		'libgfortran.spec'] {
		install_file(overlay, 'usr/lib/gcc/${gcc}/' + name, root + '/compiler/' + name, 0o644)!
	}
	for name in ['Scrt1.o', 'crt1.o', 'crti.o', 'crtn.o', 'libm.a', 'libssp_nonshared.a'] {
		install_file(overlay, 'usr/lib/' + name, root + '/sysroot/usr/lib/' + name, 0o644)!
	}
	install_file(overlay, 'lib/ld-musl-${arch}.so.1', root + '/lib/libc.so', 0o755)!
	mut libraries := ['libgfortran.so.5', 'libgcc_s.so.1', 'libisl.so.23', 'libgmp.so.10',
		'libmpc.so.3', 'libmpfr.so.6', 'libz.so.1', 'libzstd.so.1', 'libjansson.so.4', 'libctf.so.0',
		'libctf-nobfd.so.0', 'libsframe.so.2', 'libbfd-${binutils}.so', 'libopcodes-${binutils}.so']
	mut aliases := {
		'libgfortran.so': 'libgfortran.so.5'
	}
	if arch == 'x86_64' {
		libraries << 'libquadmath.so.0'
		aliases['libquadmath.so'] = 'libquadmath.so.0'
	}
	for name in libraries {
		file := root + '/lib/' + name
		install_file(overlay, 'usr/lib/' + name, file, 0o644)!
		referencecore.elf(file, arch)!
	}
	// GCC's signed libgcc_s.so is an ld script that also pulls in libgcc.a.
	install_file(overlay, 'usr/lib/libgcc_s.so', root + '/lib/libgcc_s.so', 0o644)!
	for name, soname in aliases {
		link := os.real_path(overlay + '/usr/lib/' + name)
		if !link.starts_with(overlay + '/usr/lib/') || os.lstat(link)!.get_filetype() != .regular
			|| devcore.file_hash(link)! != devcore.file_hash(root + '/lib/' + soname)! {
			return error('expected the signed GNU linker alias for ' + soname)
		}
		os.symlink(soname, root + '/lib/' + name)!
	}
	referencecore.options(root, 'fortran', arch)!
}

fn stage() ! {
	if os.args[1..] == ['--help'] {
		println(usage)
		return
	}
	if os.args.len != 4 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error(usage)
	}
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
	key := devcore.Pin{repo + '/build-support/alpine-keys/alpine-devel@lists.alpinelinux.org-${key_id}.rsa.pub', key_sha}
	index_file := archives + '/APKINDEX.tar.gz'
	index := devcore.Pin{index_file, devcore.file_hash(index_file)!}
	contents := apkprovenance.read_signed_index(index.path, key.path, key.sha256)!
	selected := alpinecore.resolve(alpinecore.parse_text(contents, 'main')!, requested_packages)!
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
	for name in ['gfortran', 'libgcc', 'libgcc-static', 'libgfortran'] {
		if versions[name] != versions['gcc'] {
			return error('GNU Fortran and GCC runtime package versions differ: ' + name)
		}
	}
	devcore.fresh_directory(state)!
	selection := state + '/signed-selection.tsv'
	os.write_file(selection, rows.join(''))!
	if apkprovenance.verify_packages(arch, selection, archives, state + '/verified-payloads',
		key.path, key.sha256)! != selected.len {
		return error('incomplete signed Alpine GCC package selection')
	}
	overlay := state + '/overlay'
	os.mkdir(overlay, mode: 0o700)!
	for pin in pins {
		name := os.base(pin.path)
		payload := state + '/verified-payloads/' + name + '.tar.gz'
		if devcore.run(['bsdtar', '--no-same-owner', '--exclude', '*.py', '--exclude', '*.pyc',
			'--exclude', '*.pyo', '-xpf', payload, '-C', overlay], state,
			devcore.environment(0), 90, state + '/extract-' + name + '.log')! != 0 {
			return error('could not extract verified package: ' + name)
		}
	}
	root := state + '/sdk'
	install(overlay, root, arch, versions)!
	for pin in [key, index, ...pins] { devcore.verify(pin)! }
	receipt := Receipt{
		architecture: arch
		index:        index
		key:          key
		archives:      pins
		sdk_sha256:   devcore.tree_hash(root)!
	}
	os.write_file(state + '/reference-sdk.json', json2.encode(receipt, prettify: true) + '\n')!
	println('Prepared signed GNU Fortran SDK ${receipt.sdk_sha256}')
}

fn main() {
	stage() or {
		eprintln(err)
		exit(1)
	}
}
