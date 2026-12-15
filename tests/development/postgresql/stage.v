// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import devcore
import json2
import os
import sourcecommand
import tests.development.referencecore

const repository = 'https://dl-cdn.alpinelinux.org/alpine/v3.24/main'

fn checked(args []string) ! {
	result := sourcecommand.capture(args, os.environ(), 180, 64 * 1024, unsafe { nil })!
	if result.status != 0 { return error('${args[0]} failed: ${result.stderr}') }
}

fn snapshot(cache string, name string, destination string, url string) ! {
	if cache != '' {
		path := os.join_path(cache, name)
		if (os.lstat(path)!).get_filetype() != .regular {
			return error('expected a regular file in the retained Alpine repository: ${path}')
		}
		os.cp(path, destination)!
		return
	}
	checked(['curl', '-fsSL', '--retry', '3', '-o', destination, '--', url])!
}

fn stage(arch string, state string, cache string) ! {
	key_id, key_hash := match arch {
		'aarch64' { '616ae350', 'd11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d' }
		'x86_64' { '6165ee59', '207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f' }
		else { return error('expected aarch64 or x86_64') }
	}
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	key := repo + '/build-support/alpine-keys/alpine-devel@lists.alpinelinux.org-${key_id}.rsa.pub'
	devcore.fresh_directory(state)!
	archives := state + '/archives'
	overlay := state + '/overlay'
	os.mkdir(archives, mode: 0o700)!
	os.mkdir(overlay, mode: 0o755)!
	index := archives + '/APKINDEX.tar.gz'
	snapshot(cache, 'APKINDEX.tar.gz', index, '${repository}/${arch}/APKINDEX.tar.gz')!
	contents := apkprovenance.read_signed_index(index, key, key_hash)!
	packages := alpinecore.resolve(alpinecore.parse_text(contents, 'main')!, ['busybox', 'postgresql18',
		'postgresql18-client'])!
	mut rows := []string{cap: packages.len}
	mut pins := [devcore.Pin{index, devcore.file_hash(index)!}, devcore.Pin{key, key_hash}]
	for pkg in packages {
		name := '${pkg.name}-${pkg.version}.apk'
		rows << apkprovenance.signed_package_row(pkg.repository, name, pkg.archive_identity)!
		archive := archives + '/' + name
		snapshot(cache, name, archive, '${repository}/${arch}/${name}')!
		pins << devcore.Pin{archive, devcore.file_hash(archive)!}
	}
	identities := state + '/signed-selection.tsv'
	os.write_file(identities, rows.join(''))!
	payloads := state + '/payloads'
	count := apkprovenance.verify_packages(arch, identities, archives, payloads, key, key_hash)!
	for pkg in packages {
		payload := payloads + '/${pkg.name}-${pkg.version}.apk.tar.gz'
		checked(['bsdtar', '--no-same-owner', '-xpf', payload, '-C', overlay])!
	}
	for program in ['initdb', 'postgres', 'psql'] {
		file := overlay + '/usr/libexec/postgresql18/' + program
		if !os.is_executable(file) { return error('missing PostgreSQL executable: ${file}') }
		referencecore.elf(file, arch)!
	}
	// The package alias uses a guest-absolute path. Keep it inside the staged tree.
	alias_path := overlay + '/usr/bin/postgres18'
	if os.is_link(alias_path) && os.readlink(alias_path)! == '/usr/libexec/postgresql18/postgres' {
		os.rm(alias_path)!
		os.symlink('../libexec/postgresql18/postgres', alias_path)!
	}
	if !os.is_executable(overlay + '/bin/sh') {
		// initdb invokes the colocated postgres via popen(3), which uses /bin/sh.
		if !os.is_executable(overlay + '/bin/busybox') { return error('expected Alpine BusyBox') }
		os.symlink('busybox', overlay + '/bin/sh')!
	}
	pins << devcore.Pin{overlay, devcore.tree_hash(overlay)!}
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	println('Prepared ${count} verified Alpine PostgreSQL packages for ${arch}')
	println('${pins.last().sha256}  ${overlay}')
}

fn main() {
	if os.args.len !in [3, 4] {
		eprintln('Usage: stage.v aarch64|x86_64 NEW_STATE [RETAINED_ALPINE_REPOSITORY]')
		exit(2)
	}
	stage(os.args[1], os.abs_path(os.args[2]), os.args[3] or { '' }) or {
		eprintln(err)
		exit(1)
	}
}
