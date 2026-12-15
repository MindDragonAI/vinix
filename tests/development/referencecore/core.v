// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module referencecore

import crypto.sha256
import json2
import os
import tools.development.devcore

pub const catalog = ['make', 'make-pkgconfig', 'autoconf', 'cmake', 'ninja', 'sqlite', 'node', 'typescript', 'npm', 'rust', 'cargo',
	'go', 'go-module', 'java', 'lua', 'perl', 'ruby', 'php', 'fortran', 'ctags', 'http']
pub const ctags_runtime = ['libjansson.so.4', 'libyaml-0.so.2']
const perl_core_args = ['-I/opt/reference/share/perl5/arch', '-I/opt/reference/share/perl5/core']
const ruby_core_args = ['--disable=gems', '-I/opt/reference/share/ruby/core',
	'-I/opt/reference/share/ruby/arch', '-I/opt/reference/share/ruby/rake']
pub const ruby_runtime = ['libruby.so.3.4', 'libgmp.so.10', 'libucontext.so.1',
	'libgcc_s.so.1', 'libcrypto.so.3', 'libssl.so.3', 'libyaml-0.so.2', 'libffi.so.8', 'libz.so.1']
pub const php_modules = ['curl', 'iconv', 'mbstring', 'openssl', 'phar', 'zip']
pub const php_runtime = ['libargon2.so.1', 'libbrotlicommon.so.1', 'libbrotlidec.so.1', 'libbz2.so.1',
	'libcares.so.2', 'libcrypto.so.3', 'libcurl.so.4', 'libedit.so.0', 'libgcc_s.so.1', 'libidn2.so.0',
	'liblzma.so.5', 'libncursesw.so.6', 'libnghttp2.so.14', 'libonig.so.5', 'libpcre2-8.so.0',
	'libpsl.so.5', 'libssl.so.3', 'libunistring.so.5', 'libxml2.so.2', 'libz.so.1', 'libzip.so.5',
	'libzstd.so.1']
const autoconf_macros = '/opt/reference/share/autoconf'
pub const autoconf_applets = ['awk', 'basename', 'cat', 'chmod', 'cmp', 'cp', 'cut', 'dirname', 'expr',
	'grep', 'head', 'ls', 'mkdir', 'mktemp', 'mv', 'rm', 'rmdir', 'sed', 'sort', 'tr', 'uname', 'wc']

pub struct Settings {
pub:
	root string
	profiles []string
	tools map[string]devcore.Pin
}

pub fn required_tools(profiles []string) []string {
	mut names := []string{}
	for profile in profiles {
		selected := match profile {
			'make' { ['make', 'cc', 'sh'] }
			'make-pkgconfig' { ['make', 'cc', 'sh', 'pkgconf', 'readelf'] }
			'autoconf' { ['autoconf', 'autom4te', 'm4', 'perl', 'make', 'cc', 'sh', 'busybox'] }
			'cmake' { ['cmake', 'ninja', 'cc', 'sh'] }
			'ninja' { ['ninja', 'cc', 'sh'] }
			'sqlite' { ['sqlite3'] }
			'node' { ['node'] }
			'typescript' { ['node', 'tsc'] }
			'npm' { ['node', 'npm'] }
			'rust' { ['rustc', 'gcc', 'ld'] }
			'cargo' { ['cargo', 'rustc', 'gcc', 'ld'] }
			'go', 'go-module' { ['go'] }
			'java' { ['java', 'javac', 'jar'] }
			'lua' { ['lua', 'luac'] }
			'perl' { ['perl', 'prove'] }
			'ruby' { ['ruby', 'rake'] }
			'php' { ['php', 'composer', 'sh'] }
			'fortran' { ['gfortran', 'as', 'ld', 'readelf'] }
			'ctags' { ['ctags', 'readtags'] }
			'http' { ['busybox'] }
			else { []string{} }
		}
		for name in selected { if name !in names { names << name } }
	}
	return names
}

pub fn options(root string, selection string, arch string) !Settings {
	if root == '' && selection == '' { return Settings{} }
	if root == '' || selection == '' || arch !in ['aarch64', 'x86_64'] {
		return error('reference qualification requires an SDK, explicit profiles and a supported architecture')
	}
	profiles := selection.split(',')
	if profiles.len == 0 || profiles.any(it !in catalog) {
		return error('reference profiles must select ' + catalog.join(','))
	}
	mut seen := map[string]bool{}
	for name in profiles {
		if seen[name] { return error('duplicate reference profile: ' + name) }
		seen[name] = true
	}
	if os.is_link(root) || !os.is_dir(root) { return error('reference SDK must be an ordinary directory') }
	base := os.real_path(root)
	mut tools := map[string]devcore.Pin{}
	for name in required_tools(profiles) {
		path := base + '/bin/' + name
		resolved := os.real_path(path)
		if !resolved.starts_with(base + '/') || !os.is_file(path) || !os.is_executable(path)
			|| os.stat(path)!.mode & 0o6000 != 0 {
			return error('reference tool must be executable, without set-ID bits, and inside the SDK: ' + name)
		}
		if name in ['tsc', 'npm'] {
			if script_shebang(path)! !in ['#!/usr/bin/env node', '#!/usr/bin/node'] {
				return error('reference tool must be a Node.js script: ' + path)
			}
		} else if name == 'prove' {
			if script_shebang(path)! != '#!/usr/bin/perl' {
				return error('reference prove must be a packaged Perl script: ' + path)
			}
		} else if name == 'rake' {
			if script_shebang(path)! != '#!/usr/bin/env ruby' {
				return error('reference rake must be the packaged Ruby entry point: ' + path)
			}
		} else if name == 'composer' {
			if script_shebang(path)! != '#!/usr/bin/env php' {
				return error('reference composer must be the packaged PHP entry point: ' + path)
			}
		} else if name in ['autoconf', 'autom4te'] {
			if script_shebang(path)! != '#! /usr/bin/perl' {
				return error('reference Autoconf tool must be a packaged Perl script: ' + path)
			}
		} else { elf(path, arch)! }
		tools[name] = devcore.Pin{path, devcore.file_hash(path)!}
	}
	if os.lstat(base + '/lib/libc.so')!.get_filetype() != .regular {
		return error('reference musl runtime must be an ordinary file inside the SDK')
	}
	elf(base + '/lib/libc.so', arch)!
	if 'make-pkgconfig' in profiles {
		for name in ['include/zlib.h', 'include/zconf.h', 'lib/pkgconfig/zlib.pc'] {
			path := base + '/' + name
			if os.lstat(path)!.get_filetype() != .regular || !os.real_path(path).starts_with(base + '/') {
				return error('zlib SDK input must be an ordinary file inside the SDK: ' + name)
			}
		}
		runtime := os.real_path(base + '/lib/libz.so.1')
		if !runtime.starts_with(base + '/lib/') || !os.is_file(runtime)
			|| os.real_path(base + '/lib/libz.so') != runtime {
			return error('zlib linker and runtime paths must use the same library inside the SDK')
		}
		elf(runtime, arch)!
	}
	if 'lua' in profiles {
		for name in ['liblua-5.4.so.0', 'libreadline.so.8', 'libncursesw.so.6'] {
			library := base + '/lib/' + name
			if os.lstat(library)!.get_filetype() != .regular || !os.real_path(library).starts_with(base + '/') {
				return error('expected an ordinary Lua runtime library inside the SDK: ' + name)
			}
			elf(library, arch)!
		}
	}
	if 'perl' in profiles || 'autoconf' in profiles {
		for name in ['lib/libperl.so', 'lib/libbz2.so.1', 'lib/libz.so.1'] {
			elf(sdk_file(base, name)!, arch)!
		}
		sdk_file(base, 'share/perl5/arch/Config.pm')!
	}
	if 'perl' in profiles {
		elf(sdk_file(base, 'share/perl5/arch/auto/Digest/SHA/SHA.so')!, arch)!
		for name in ['share/perl5/core/App/Prove.pm', 'share/perl5/core/Test/More.pm'] {
			sdk_file(base, name)!
		}
	}
	if 'ruby' in profiles {
		for name in ruby_runtime { elf(sdk_file(base, 'lib/' + name)!, arch)! }
		elf(sdk_file(base, 'share/ruby/arch/zlib.so')!, arch)!
		for name in ['core/fileutils.rb', 'arch/rbconfig.rb', 'rake/rake.rb'] {
			sdk_file(base, 'share/ruby/' + name)!
		}
	}
	if 'php' in profiles {
		if !os.is_executable(base + '/lib/libc.so') {
			return error('the PHP reference SDK requires an executable musl loader')
		}
		for name in php_runtime { elf(sdk_file(base, 'lib/' + name)!, arch)! }
		for name in php_modules { elf(sdk_file(base, 'lib/php/' + name + '.so')!, arch)! }
	}
	if 'fortran' in profiles {
		for name in ['compiler/f951', 'compiler/collect2'] {
			path := sdk_file(base, name)!
			if !os.is_executable(path) || os.stat(path)!.mode & 0o6000 != 0 {
				return error('Fortran SDK requires an executable compiler tool without set-ID bits: ' + name)
			}
			elf(path, arch)!
		}
		for name in ['compiler/liblto_plugin.so', 'compiler/crtbeginS.o', 'compiler/crtendS.o',
			'sysroot/usr/lib/Scrt1.o', 'sysroot/usr/lib/crti.o', 'sysroot/usr/lib/crtn.o', 'lib/libgfortran.so.5'] {
			elf(sdk_file(base, name)!, arch)!
		}
		sdk_file(base, 'compiler/libgcc.a')!
		if !os.is_executable(base + '/lib/libc.so')
			|| os.real_path(base + '/lib/libgfortran.so') != base + '/lib/libgfortran.so.5' {
			return error('Fortran SDK requires a musl loader and matching GNU Fortran linker library')
		}
	}
	if 'ctags' in profiles {
		for name in ctags_runtime { elf(sdk_file(base, 'lib/' + name)!, arch)! }
	}
	if 'autoconf' in profiles {
		for name in ['autom4te.cfg', 'Autom4te/General.pm', 'autoconf/autoconf.m4f', 'autoconf/trailer.m4'] {
			sdk_file(base, 'share/autoconf/' + name)!
		}
		for name in autoconf_applets {
			path := base + '/bin/' + name
			if !os.is_link(path) || os.readlink(path)! != 'busybox' {
				return error('Autoconf SDK requires a BusyBox applet link: ' + name)
			}
		}
	}
	return Settings{base, profiles, tools}
}

pub fn version_argv(name string) []string {
	tool := '{' + name + '}'
	return match name {
		'go' { [tool, 'version'] }
		'lua', 'luac' { [tool, '-v'] }
		'prove' { ['{perl}', ...perl_core_args, tool, '--version'] }
		'rake' { ['{ruby}', ...ruby_core_args, tool, '--version'] }
		'php' { [tool, '-n', '-d', 'pcre.jit=0', '--version'] }
		'composer' { ['{php}', ...php_args(), tool, '--no-ansi', '--version'] }
		'autoconf' { ['{perl}', ...perl_core_args, '-I' + autoconf_macros, tool, '--version'] }
		'autom4te' { ['{busybox}', 'env', 'AC_MACRODIR=' + autoconf_macros, 'M4={m4}', '{perl}',
			...perl_core_args, '-I' + autoconf_macros, tool, '--version'] }
		'busybox' { [tool, '--help'] }
		'tsc', 'npm' { ['{node}', '--jitless', tool, '--version'] }
		else { [tool, '--version'] }
	}
}

fn php_args() []string {
	mut args := ['-n', '-d', 'pcre.jit=0', '-d', 'extension_dir=/opt/reference/lib/php']
	for name in php_modules { args << ['-d', 'extension=' + name] }
	return args
}

pub fn command_timeout_seconds(arch string, profiles []string) int {
	return if arch == 'x86_64' && 'go-module' in profiles { 900 } else { 600 }
}

fn script_shebang(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 64}
	count := file.read(mut header)!
	return header[..count].bytestr().all_before('\n')
}

fn sdk_file(base string, name string) !string {
	path := base + '/' + name
	if os.lstat(path)!.get_filetype() != .regular || !os.real_path(path).starts_with(base + '/') {
		return error('expected an ordinary file inside the SDK: ' + name)
	}
	return path
}

pub fn elf(path string, arch string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 20}
	count := file.read(mut header)!
	if count != 20 || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| (u16(header[18]) | (u16(header[19]) << 8)) != if arch == 'aarch64' { u16(183) } else { u16(62) } {
		return error('reference tool/runtime has the wrong ELF architecture: ' + path)
	}
}

pub fn artifacts(profiles []string) []string {
	mut paths := ['qualification/report.json']
	for name in profiles {
		base := 'qualification/' + name + '/'
		match name {
			'sqlite' { paths << base + 'project.db' }
			'make-pkgconfig' { paths << [base + 'main.o', base + 'roundtrip.o', base + 'project', base + 'project.data'] }
			'autoconf' { paths << [base + 'configure.ac', base + 'config.h.in', base + 'Makefile.in',
				base + 'project.c', base + 'configure', base + 'config.h', base + 'Makefile', base + 'project',
				base + 'project.data'] }
			'node' { paths << [base + 'project.js', base + 'project.data'] }
			'typescript' { paths << [base + 'project.ts', base + 'project.js', base + 'project.data'] }
			'npm' { paths << [base + 'vinix-local-dependency-1.0.0.tgz', base + 'package-lock.json',
				base + 'node_modules/vinix-local-dependency/index.js', base + 'project.js', base + 'project.data'] }
			'cargo' { paths << [base + 'Cargo.lock', base + 'target/debug/vinix-project', base + 'project.data'] }
			'go-module' { paths << [base + 'go.mod', base + 'answer/go.mod', base + 'project', base + 'project.data'] }
			'cmake' { paths << [base + 'build/project', base + 'project.data'] }
			'java' { paths << [base + 'Project.class', base + 'project.jar', base + 'project.data'] }
			'lua' { paths << [base + 'source/project.lua', base + 'source/answer.lua', base + 'source.data',
				base + 'bytecode/project.luac', base + 'bytecode/answer.luac', base + 'project.data'] }
			'perl' { paths << [base + 'lib/Vinix/Total.pm', base + 'project.pl', base + 't/total.t',
				base + 't/serialization.t', base + 'test-total.data', base + 'test-serialization.data', base + 'project.data'] }
			'ruby' { paths << [base + 'lib/vinix_total.rb', base + 'project.rb', base + 'Rakefile',
				base + 'input.txt', base + 'build.data', base + 'task-runs.data', base + 'project.data'] }
			'php' { paths << [base + 'composer.json', base + 'project.php', base + 'composer.lock',
				base + 'composer-update.lock', base + 'packages/answer/composer.json',
				base + 'packages/answer/src/Total.php', base + 'vendor/vinix/answer/src/Total.php',
				base + 'vendor/autoload.php', base + 'vendor/composer/autoload_psr4.php',
				base + 'update.data', base + 'project.data'] }
			'fortran' { paths << [base + 'vector_ops.f90', base + 'project.f90', base + 'vector_ops.mod',
				base + 'vector_ops.o', base + 'project', base + 'project.data'] }
			'ctags' { paths << [base + 'src/main.c', base + 'src/arithmetic.c', base + 'symbols.jsonl',
				base + 'tags', base + 'lookup.txt'] }
			'http' { paths << [base + 'www/cgi-bin/api', base + 'www/index.html', base + 'server.json', base + 'project.data'] }
			else { paths << [base + 'project', base + 'project.data'] }
		}
	}
	return paths
}

pub struct Command {
pub:
	argv []string
	executable_sha256 string
	exit_code int
	log string
	environment_overrides map[string]string
}

struct Verdict {
	profile string
	status string
	commands []Command
}

struct Report {
	schema int
	kernel string
	architecture string
	runner_sha256 string
	uid int
	context string
	requested []string
	command_timeout_seconds int
	jit_requested bool
	complete bool
	all_selected_passed bool
	results []Verdict
}

struct HttpProof {
	schema int
	uid int
	unauthenticated int
	wrong_password int
	get int
	head int
	missing int
	private_config int
	traversal int
	cgi int
	repeated_requests int
	group_retired bool
}

pub fn verify_http_proof(text string) ! {
	proof := json2.decode[HttpProof](text, strict: true)!
	if proof != HttpProof{1, 1000, 401, 401, 200, 200, 404, 404, 400, 200, 16, true} {
		return error('HTTP authentication, serving, CGI or retirement evidence changed')
	}
}

// Independent receipt contracts for the public reference workflows. A passing
// marker or a version command cannot substitute for the planned project.
fn commands(profile string, work string, arch string) [][]string {
	bin := '/opt/reference/bin/'
	match profile {
		'make' { return [[bin + 'make', 'CC=' + bin + 'cc'], [work + '/project']] }
		'make-pkgconfig' {
			sdk := '/opt/reference'
			make_args := ['CC=' + bin + 'cc', 'PKGCONF=' + bin + 'pkgconf', 'SDK=' + sdk]
			return [[bin + 'pkgconf', '--define-variable=prefix=' + sdk, '--cflags', '--libs',
				sdk + '/lib/pkgconfig/zlib.pc'], [bin + 'make', '-j2', ...make_args],
				[bin + 'make', '-q', ...make_args], [bin + 'readelf', '-d', 'project'],
				[work + '/project']]
		}
		'ninja' { return [[bin + 'ninja'], [work + '/project']] }
		'cmake' { return [[bin + 'cmake', '-S', '.', '-B', 'build', '-G', 'Ninja', '-DCMAKE_C_COMPILER=' + bin + 'cc'],
			[bin + 'cmake', '--build', 'build'], [work + '/build/project']] }
		'node' { return [[bin + 'node', '--jitless', 'project.js']] }
		'typescript' { return [[bin + 'node', '--jitless', bin + 'tsc', '--strict', '--target', 'ES2020', 'project.ts'],
			[bin + 'node', '--jitless', 'project.js']] }
		'npm' { return [[bin + 'node', '--jitless', bin + 'npm', 'pack', './dependency', '--offline', '--ignore-scripts'],
			[bin + 'node', '--jitless', bin + 'npm', 'install', './vinix-local-dependency-1.0.0.tgz', '--offline', '--ignore-scripts', '--no-audit', '--no-fund'],
			[bin + 'node', '--jitless', 'project.js']] }
		'rust' { return [[bin + 'rustc', '--edition=2021', '-g', ...rust_flags(work), '-o',
			'project', 'main.rs'], [work + '/project']] }
		'cargo' {
			config := ['--config', 'build.rustc="/opt/reference/bin/rustc"', '--config',
				'build.rustflags=' + json2.encode(rust_flags(work))]
			return [[bin + 'cargo', 'generate-lockfile', '--offline'],
				[bin + 'cargo', 'build', '--offline', '--locked', '--jobs=1', ...config],
				[bin + 'cargo', 'test', '--offline', '--locked', '--jobs=1', ...config],
				[work + '/target/debug/vinix-project']]
		}
		'go' { return [[bin + 'go', 'build', '-trimpath', '-buildvcs=false', '-o', 'project', 'main.go'],
			[work + '/project']] }
		'go-module' {
			vet_flags := if arch == 'x86_64' { ['-trimpath'] } else { []string{} }
			return [[bin + 'go', 'mod', 'graph'],
				[bin + 'go', 'vet', '-mod=readonly', '-p=2', ...vet_flags, './...', 'example.org/vinix/answer'],
				[bin + 'go', 'test', '-mod=readonly', '-p=2', '-trimpath', '-count=1', '-v',
					'./...', 'example.org/vinix/answer'],
				[bin + 'go', 'build', '-mod=readonly', '-p=2', '-trimpath', '-buildvcs=false',
					'-o', 'project', '.'],
				[work + '/project']]
		}
		'java' { return [[bin + 'java', '--version'], [bin + 'javac', '--version'], [bin + 'jar', '--version'],
			[bin + 'javac', 'Project.java'],
			[bin + 'jar', '--create', '--date=2023-11-14T22:13:20Z', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
			[bin + 'java', '-jar', 'project.jar']] }
		'lua' { return [[bin + 'lua', '-E', 'source/project.lua', 'source/?.lua', 'source.data'],
			[bin + 'luac', '-o', 'bytecode/project.luac', 'source/project.lua'],
			[bin + 'luac', '-o', 'bytecode/answer.luac', 'source/answer.lua'],
			[bin + 'lua', '-E', 'bytecode/project.luac', 'bytecode/?.luac', 'project.data']] }
		'perl' { return [[bin + 'perl', ...perl_core_args, '-Ilib', '-c', 'project.pl'],
			[bin + 'perl', ...perl_core_args, bin + 'prove', '--norc', '--nocolor', '--verbose', ...perl_core_args,
				'-Ilib', 't/total.t', 't/serialization.t'], [bin + 'perl', ...perl_core_args, '-Ilib', 'project.pl']] }
		'ruby' {
			verify := [bin + 'ruby', ...ruby_core_args, '-Ilib', bin + 'rake', '--no-system',
				'--rakefile', 'Rakefile', 'verify']
			return [[bin + 'ruby', ...ruby_core_args, '-Ilib', '-c', 'project.rb'], verify, verify,
				[bin + 'ruby', ...ruby_core_args, '-Ilib', 'project.rb']]
		}
		'php' {
			flags := ['--no-plugins', '--no-scripts', '--no-interaction', '--no-ansi', '--no-progress']
			php := [bin + 'php', ...php_args()]
			return [[...php, '-l', 'project.php'],
				[...php, bin + 'composer', 'update', ...flags, '--no-audit'],
				[...php, 'project.php', 'update.data'], [...php, bin + 'composer', 'install', ...flags],
				[...php, 'project.php', 'project.data']]
		}
		'fortran' {
			compiler := [bin + 'gfortran', '-std=f2018', '-Wall', '-Wextra', '-Werror', '-fcheck=all',
				'-O2', '-J.', '-B/opt/reference/compiler/', '-B/opt/reference/bin/',
				'--sysroot=/opt/reference/sysroot', '-L/opt/reference/lib']
			return [[...compiler, '-c', 'vector_ops.f90', '-o', 'vector_ops.o'],
				[...compiler, 'project.f90', 'vector_ops.o', '-o', 'project'],
				[bin + 'readelf', '-d', 'project'], [work + '/project']]
		}
		'ctags' {
			ctags := [bin + 'ctags', '--options=NONE', '--sort=yes', '--kinds-C=f']
			sources := ['src/main.c', 'src/arithmetic.c']
			return [[...ctags, '--output-format=json', '--fields=+nl', '--extras=-p', '-o',
				'symbols.jsonl', ...sources], [...ctags, '--format=1', '--excmd=number', '--extras=-p',
				'-f', 'tags', ...sources], [bin + 'readtags', '-t', 'tags', '-s1', '-', 'add_values']]
		}
		'autoconf' { return [[bin + 'busybox', 'env',
			'PERL5LIB=/opt/reference/share/perl5/arch:/opt/reference/share/perl5/core:' + autoconf_macros,
			'AC_MACRODIR=' + autoconf_macros, 'AUTOM4TE=' + bin + 'perl ' + bin + 'autom4te',
			'M4=' + bin + 'm4', 'trailer_m4=' + autoconf_macros + '/autoconf/trailer.m4',
			bin + 'perl', bin + 'autoconf', '-B', autoconf_macros],
			[work + '/configure', '--cache-file=/dev/null', 'CC=' + bin + 'cc', 'CFLAGS=-O2'],
			[bin + 'make'], [bin + 'make', '-q'], [work + '/project']] }
		'sqlite' { return [[bin + 'sqlite3', 'project.db',
			'CREATE TABLE answer(n INTEGER); BEGIN; INSERT INTO answer VALUES(42); COMMIT; BEGIN; INSERT INTO answer VALUES(7); ROLLBACK;'],
			[bin + 'sqlite3', 'project.db', 'PRAGMA integrity_check; SELECT n FROM answer;']] }
		else { return [][]string{} }
	}
}

fn rust_flags(work string) []string {
	return ['--remap-path-prefix', work + '=.', '-C', 'linker=/opt/reference/bin/gcc',
		'-C', 'link-arg=-B/opt/reference/bin/', '-C', 'link-arg=--sysroot=/opt/reference/share/linker',
		'-C', 'target-feature=+crt-static']
}

pub fn verify_report(text string, arch string, profiles []string, qualifier_sha string,
	tool_pins map[string]devcore.Pin, work string, outputs map[string]string) ! {
	verify_report_jit(text, arch, profiles, qualifier_sha, tool_pins, work, outputs, false)!
}

pub fn verify_report_jit(text string, arch string, profiles []string, qualifier_sha string,
	tool_pins map[string]devcore.Pin, work string, outputs map[string]string, jit bool) ! {
	report := json2.decode[Report](text, strict: true)!
	if report.schema != 1 || report.kernel != 'Vinix' || report.architecture != arch
		|| report.uid != 1000 || report.context != 'vinix-native'
		|| report.command_timeout_seconds != command_timeout_seconds(arch, profiles)
		|| report.runner_sha256 != qualifier_sha || !report.complete || !report.all_selected_passed
		|| report.jit_requested != jit || (jit && profiles != ['java'])
		|| report.requested != profiles || report.results.len != profiles.len {
		return error('reference qualification identity or verdict failed validation')
	}
	for i, result in report.results {
		profile := profiles[i]
		if profile == 'http' {
			if result.profile != profile || result.status != 'passed' || result.commands.len != 1 { return error('HTTP server workflow is incomplete') }
			actual := result.commands[0]
			if actual.argv.len != 9 { return error('HTTP server argv changed') }
			address := actual.argv[4]
			port := address.all_after('127.0.0.1:')
			if !address.starts_with('127.0.0.1:') || port.len < 1 || port.len > 5
				|| !port.bytes().all(it >= `0` && it <= `9`) || port.int() < 1024 || port.int() > 65535 {
				return error('HTTP server must use an unprivileged loopback port')
			}
			project := work + '/qualification/http'
			pin := tool_pins['busybox'] or { return error('HTTP server executable is not pinned') }
			if actual.argv != ['/opt/reference/bin/busybox', 'httpd', '-f', '-p', address, '-h', project + '/www', '-c', project + '/server.conf']
				|| actual.executable_sha256 != pin.sha256 || actual.exit_code != -15 || actual.environment_overrides.len != 0
				|| actual.log != project + '/command-0.log' || outputs['qualification/http/www/cgi-bin/api'] != qualifier_sha {
				return error('HTTP server tool, CGI, exit or child environment failed validation')
			}
			for name in ['www/index.html', 'server.json', 'project.data'] {
				hash := outputs['qualification/http/' + name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing HTTP workload artifact pin') }
			}
			continue
		}
		if profile == 'java' {
			for name in ['Project.class', 'project.jar', 'project.data'] {
				hash := outputs['qualification/java/' + name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing Java project artifact pin: ' + name) }
			}
		}
		if profile in ['make-pkgconfig', 'autoconf', 'node', 'typescript', 'npm', 'rust', 'cargo', 'go-module', 'lua', 'perl', 'ruby', 'php', 'fortran', 'ctags'] {
			for name in artifacts([profile])[1..] {
				hash := outputs[name]
				if hash.len != 64 || !hash.bytes().all(it.is_hex_digit()) { return error('missing reference workload artifact pin: ' + name) }
			}
			for name in required_tools([profile]) {
				pin := tool_pins[name] or { return error('reference workload input is not pinned: ' + name) }
				if pin.path != '/opt/reference/bin/' + name || pin.sha256.len != 64
					|| !pin.sha256.bytes().all(it.is_hex_digit()) {
					return error('invalid reference workload input pin: ' + name)
				}
			}
		}
		if profile == 'lua' && outputs['qualification/lua/source.data'] != outputs['qualification/lua/project.data'] {
			return error('Lua source and bytecode readbacks differ')
		}
		if profile == 'autoconf' && outputs['qualification/autoconf/project.data'] != sha256.hexhash('42') {
			return error('Autoconf project readback failed validation')
		}
		if profile == 'perl' && (outputs['qualification/perl/project.data'] != sha256.hexhash('42')
			|| outputs['qualification/perl/test-total.data'] != sha256.hexhash('42')
			|| outputs['qualification/perl/test-serialization.data'] != sha256.hexhash('[42]')) {
			return error('Perl project and harness readbacks failed validation')
		}
		if profile == 'ruby' && (outputs['qualification/ruby/project.data'] != sha256.hexhash('42')
			|| outputs['qualification/ruby/build.data'] != sha256.hexhash('42')
			|| outputs['qualification/ruby/task-runs.data'] != sha256.hexhash('built\n')) {
			return error('Ruby project or Rake file task readback failed validation')
		}
		if profile == 'php' {
			base := 'qualification/php/'
			if outputs[base + 'project.data'] != sha256.hexhash('42')
				|| outputs[base + 'update.data'] != sha256.hexhash('42')
				|| outputs[base + 'composer.lock'] != outputs[base + 'composer-update.lock']
				|| outputs[base + 'vendor/vinix/answer/src/Total.php'] !=
				outputs[base + 'packages/answer/src/Total.php'] {
				return error('PHP project, Composer lock or installed dependency failed validation')
			}
		}
		if profile == 'fortran' && outputs['qualification/fortran/project.data'] != sha256.hexhash('42') {
			return error('GNU Fortran numerical readback failed validation')
		}
		if profile == 'ctags' {
			base := 'qualification/ctags/'
			lookup := 'add_values\tsrc/arithmetic.c\t3\n'
			if outputs[base + 'lookup.txt'] != sha256.hexhash(lookup)
				|| outputs[base + 'tags'] != sha256.hexhash(lookup + 'main\tsrc/main.c\t3\n') {
				return error('traditional tags or readtags function lookup failed validation')
			}
		}
		project := work + '/qualification/' + profile
		expected := commands(profile, project, arch)
		if result.profile != profile || result.status != 'passed' || result.commands.len != expected.len {
			return error('reference profile workflow is incomplete')
		}
		overrides := match true {
			jit { {'VINIX_ALLOW_WX': '1'} }
			profile == 'php' { {'COMPOSER_DISABLE_NETWORK': '1'} }
			else { map[string]string{} }
		}
		for index, actual in result.commands {
			argv := expected[index]
			mut hash := ''
			if argv[0].starts_with('/opt/reference/bin/') {
				pin := tool_pins[os.base(argv[0])] or { return error('reference command tool is not pinned') }
				hash = pin.sha256
			} else {
				hash = outputs[argv[0].all_after(work + '/')] or { return error('executed reference artifact is missing') }
			}
			if actual.argv != argv || actual.exit_code != 0 || actual.executable_sha256 != hash
				|| actual.environment_overrides != overrides
				|| hash.len != 64 || actual.log != project + '/command-' + index.str() + '.log' {
				return error('reference executed argv, executable pin, status or log changed')
			}
		}
	}
}
