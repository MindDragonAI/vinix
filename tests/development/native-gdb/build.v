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

const release = 'gdb-16.3'
const release_sha = 'bcfcd095528a987917acf9fff3f1672181694926cc18d609c99d0042c00224c5'
const musl_patch_sha = 'b6a7dcb7b8852facdb239fd0df755c96e90f9c794eb7b07830bf83186ec64d40'
const alpine_main = 'https://dl-cdn.alpinelinux.org/alpine/v3.24/main'
const runtime_packages = ['gmp', 'libgcc', 'libncursesw', 'libstdc++', 'mpfr4', 'musl',
	'ncurses-libs', 'zlib']
const development_packages = ['gmp-dev', 'mpfr-dev', 'ncurses-dev', 'zlib-dev']

fn checked(args []string, env map[string]string, directory string, log string) ! {
	result := sourcecommand.run_logged_owned(args, env, unsafe { nil }, log, false, directory,
		unsafe { nil }, unsafe { nil }, 1)!
	if result.status != 0 { return error('${args[0]} exited ${result.status}. See ${log}') }
}

fn packages(arch string, source string, state string, env map[string]string, native_target bool) ![]devcore.Pin {
	key_id, key_sha := if arch == 'aarch64' {
		'616ae350', 'd11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d'
	} else {
		'6165ee59', '207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f'
	}
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	key := repo + '/build-support/alpine-keys/alpine-devel@lists.alpinelinux.org-${key_id}.rsa.pub'
	archives := state + '/archives'
	os.mkdir(archives, mode: 0o700)!
	index := archives + '/APKINDEX.tar.gz'
	os.cp(source + '/APKINDEX.tar.gz', index)!
	contents := apkprovenance.read_signed_index(index, key, key_sha)!
	mut names := [...runtime_packages, ...development_packages]
	if native_target { names << 'linux-headers' }
	selected := alpinecore.select_exact(alpinecore.parse_text(contents, 'main')!, names)!
	mut pins := [devcore.Pin{index, devcore.file_hash(index)!}, devcore.Pin{key, key_sha}]
	mut rows := []string{cap: selected.len}
	for package in selected {
		name := '${package.name}-${package.version}.apk'
		file := archives + '/' + name
		if os.is_file(source + '/' + name) {
			os.cp(source + '/' + name, file)!
		} else {
			checked(['curl', '-fLsS', '--retry', '3', '-o', file, '--', '${alpine_main}/${arch}/${name}'],
				env, state, state + '/fetch-' + name + '.log')!
		}
		pins << devcore.Pin{file, devcore.file_hash(file)!}
		rows << apkprovenance.signed_package_row(package.repository, name, package.archive_identity)!
	}
	selection := state + '/signed-selection.tsv'
	os.write_file(selection, rows.join(''))!
	verified := state + '/verified-payloads'
	count := apkprovenance.verify_packages(arch, selection, archives, verified, key, key_sha)!
	if count != selected.len { return error('incomplete debugger library verification') }
	deps := state + '/deps'
	stage := state + '/stage'
	os.mkdir(deps)!
	os.mkdir(stage)!
	for package in selected {
		name := '${package.name}-${package.version}.apk'
		archive := verified + '/' + name + '.tar.gz'
		checked(['bsdtar', '--no-same-owner', '-xpf', archive, '-C', deps], env, state,
			state + '/extract-' + name + '.log')!
		if package.name in runtime_packages {
			checked(['bsdtar', '--no-same-owner', '-xpf', archive, '-C', stage], env, state,
				state + '/stage-' + name + '.log')!
		}
	}
	return pins
}

fn build() ! {
	if os.args.len !in [7, 8] || os.args[1] !in ['aarch64', 'x86_64']
		|| (os.args.len == 8 && os.args[7] != '--native-target') {
		return error('Usage: build.v ARCH GNU_SOURCE ALPINE_MUSL_PATCH PACKAGE_DIR NEW_STATE JOBS [--native-target]')
	}
	arch := os.args[1]
	native_target := os.args.len == 8
	if native_target && arch != 'aarch64' { return error('the native-target probe currently uses AArch64') }
	bash := os.find_abs_path_of_executable('bash')!
	gdb_source := devcore.Pin{os.real_path(os.args[2]), release_sha}
	musl_patch := devcore.Pin{os.real_path(os.args[3]), musl_patch_sha}
	for pin in [gdb_source, musl_patch] { devcore.verify(pin)! }
	package_dir := os.real_path(os.args[4])
	state := os.abs_path(os.args[5])
	jobs := os.args[6].int()
	if jobs < 1 || jobs > 32 { return error('expected 1 to 32 build jobs') }
	devcore.fresh_directory(state)!
	for name in ['tmp', 'source', 'build'] { os.mkdir(state + '/' + name)! }
	mut env := os.environ()
	for key, value in {
		'LC_ALL':           'C'
		'TMPDIR':           state + '/tmp'
		'CONFIG_SHELL':     bash
		'PYTHON':           '/usr/bin/false'
		'PYTHON_FOR_BUILD': '/usr/bin/false'
	} { env[key] = value }
	mut pins := [gdb_source, musl_patch]
	pins << packages(arch, package_dir, state, env, native_target)!
	target := '${arch}-linux-musl'
	for tool in ['gcc', 'g++', 'ar', 'ranlib', 'strip', 'readelf'] {
		file := os.find_abs_path_of_executable('${target}-${tool}')!
		pins << devcore.Pin{os.real_path(file), devcore.file_hash(file)!}
	}
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	checked(['bsdtar', '-xf', gdb_source.path, '-C', state + '/source'], env, state, state + '/source.log')!
	source := state + '/source/' + release
	checked(['patch', '-p1', '-i', musl_patch.path], env, source, state + '/musl-patch.log')!
	guess := sourcecommand.capture([source + '/config.guess'], env, 10, 4096, unsafe { nil })!
	if guess.status != 0 { return error('could not determine GDB build machine') }
	deps := state + '/deps/usr'
	for key, value in {
		'CC':       '${target}-gcc'
		'CXX':      '${target}-g++'
		'AR':       '${target}-ar'
		'RANLIB':   '${target}-ranlib'
		'CFLAGS':   '-O1 -g0'
		'CXXFLAGS': '-O1 -g0'
		'CPPFLAGS': '-I${deps}/include'
		'LDFLAGS':  '-L${deps}/lib -Wl,-rpath-link,${deps}/lib -Wl,-rpath-link,${state}/deps/lib'
	} { env[key] = value }
	output := state + '/build'
	// A matching host and target triplet includes GDB's Linux process target.
	// The default keeps a distinct target for the offline fixture.
	gdb_target := if native_target { target } else { '${arch}-vinix-linux-musl' }
	configure := [bash, source + '/configure', '--build=' + guess.stdout.trim_space(), '--host=' + target,
		'--target=' + gdb_target, '--prefix=/usr', '--without-python', '--without-guile',
		'--without-debuginfod', '--without-expat', '--without-lzma', '--without-zstd',
		'--without-babeltrace', '--disable-source-highlight', '--disable-gdbserver', '--disable-sim',
		'--disable-binutils', '--disable-ld', '--disable-gold', '--disable-gprof', '--disable-gprofng',
		'--disable-gas', '--disable-nls', '--disable-tui', '--disable-werror', '--disable-unit-tests',
		'--with-system-zlib', '--with-gmp=' + deps, '--with-mpfr=' + deps]
	os.write_file(state + '/configure.json', json2.encode(configure) + '\n')!
	checked(configure, env, output, state + '/configure.log')!
	make := os.find_abs_path_of_executable('gmake') or { 'make' }
	checked([make, '-j${jobs}', 'SHELL=${bash}', 'MAKEINFO=true', 'all-gdb'], env, output,
		state + '/make.log')!
	os.mkdir_all(state + '/stage/usr/bin')!
	gdb := state + '/stage/usr/bin/gdb'
	checked(['${target}-strip', '-o', gdb, output + '/gdb/gdb'], env, state, state + '/strip.log')!
	referencecore.elf(gdb, arch)!
	check := sourcecommand.capture(['${target}-readelf', '-l', '-d', gdb], env, 10, 32768,
		unsafe { nil })!
	if check.status != 0 || !check.stdout.contains('[Requesting program interpreter: /lib/ld-musl-${arch}.so.1]')
		|| check.stdout.contains('(RPATH)') || check.stdout.contains('(RUNPATH)') {
		return error('expected a native debugger using the staged musl loader')
	}
	os.write_file(state + '/elf.log', check.stdout)!
	println('${devcore.file_hash(gdb)!}  ${gdb}')
	println('${devcore.tree_hash(state + '/stage')!}  ${state}/stage')
}

fn main() {
	build() or {
		eprintln(err)
		exit(1)
	}
}
