// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module referencecore

import crypto.sha256
import json2
import os
import tools.sourcecommand
import tools.development.devcore

fn sdk_fixture(root string) ! {
	os.mkdir_all(root + '/bin')!
	os.mkdir(root + '/lib')!
	mut header := []u8{len: 64}
	for i, byte in [u8(0x7f), `E`, `L`, `F`, 2, 1] { header[i] = byte }
	header[18] = 183
	for path in ['/bin/sqlite3', '/lib/libc.so'] {
		os.write_file_array(root + path, header)!
		os.chmod(root + path, 0o755)!
	}
}

fn test_reference_options_reject_incomplete_duplicate_and_unknown_selections() {
	assert options('', '', 'aarch64')!.root == ''
	root := sourcecommand.temporary('vinix-reference-options')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	assert options(root, 'sqlite', 'aarch64')!.tools['sqlite3'].sha256.len == 64
	for profile in ['sqlite,sqlite', 'sqlite,', 'python', ' sqlite'] {
		if _ := options(root, profile, 'aarch64') { assert false, 'invalid reference profile accepted' }
	}
	if _ := options(root, '', 'aarch64') { assert false }
	if _ := options('', 'sqlite', 'aarch64') { assert false }
	if _ := options(root, 'sqlite', 'x86_64') { assert false, 'wrong target accepted' }
	if _ := options(root, 'make', 'aarch64') { assert false, 'missing tools accepted' }
}

fn test_reference_tools_cannot_escape_the_sdk_or_gain_set_id_privileges() {
	root := sourcecommand.temporary('vinix-reference-links')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	os.chmod(root + '/bin/sqlite3', 0o4755)!
	if _ := options(root, 'sqlite', 'aarch64') { assert false, 'set-ID tool accepted' }
	os.chmod(root + '/bin/sqlite3', 0o755)!
	os.rename(root + '/bin/sqlite3', root + '/outside')!
	os.symlink('../outside', root + '/bin/sqlite3')!
	assert options(root, 'sqlite', 'aarch64')!.tools.len == 1
	os.mkdir(root + '/nested')!
	os.mkdir(root + '/nested/bin')!
	os.symlink('../../outside', root + '/nested/bin/sqlite3')!
	if _ := options(root + '/nested', 'sqlite', 'aarch64') { assert false, 'escaping tool link accepted' }
}

fn test_a_version_command_or_forged_executable_pin_cannot_qualify_a_project() {
	work := '/home/developer/reference-a/work'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	tools := { 'node': devcore.Pin{'/opt/reference/bin/node', tool_hash} }
	outputs := {'qualification/node/project.js': 'c'.repeat(64), 'qualification/node/project.data': 'd'.repeat(64)}
	mut report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['node'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'node', status: 'passed', commands: [Command{
			argv: ['/opt/reference/bin/node', '--version'], executable_sha256: tool_hash,
			log: work + '/qualification/node/command-0.log'
		}]}]}
	if _ := verify_report(json2.encode(report), 'aarch64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'version output substituted for a project'
	}
	report = Report{...report, results: [Verdict{profile: 'node', status: 'passed', commands: [Command{
		argv: ['/opt/reference/bin/node', '--jitless', 'project.js'], executable_sha256: 'c'.repeat(64),
		log: work + '/qualification/node/command-0.log'
	}]}]}
	if _ := verify_report(json2.encode(report), 'aarch64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'changed tool pin accepted'
	}
	if _ := verify_report(json2.encode(report), 'x86_64', ['node'], qualifier, tools, work, outputs) {
		assert false, 'foreign architecture accepted'
	}
}

fn test_make_pkgconfig_requires_the_qualified_dependency_workflow() {
	work := '/home/developer/reference-a/work'
	profile := 'make-pkgconfig'
	project := work + '/qualification/' + profile
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	elf_hash := 'c'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['make', 'cc', 'sh', 'pkgconf', 'readelf'] {
		tools[name] = devcore.Pin{bin + name, tool_hash}
	}
	make_args := ['CC=' + bin + 'cc', 'PKGCONF=' + bin + 'pkgconf', 'SDK=/opt/reference']
	argv := [[bin + 'pkgconf', '--define-variable=prefix=/opt/reference', '--cflags', '--libs',
		'/opt/reference/lib/pkgconfig/zlib.pc'], [bin + 'make', '-j2', ...make_args],
		[bin + 'make', '-q', ...make_args], [bin + 'readelf', '-d', 'project'], [project + '/project']]
	mut receipts := []Command{}
	for i, args in argv {
		receipts << Command{
			argv: args
			executable_sha256: if i == 4 { elf_hash } else { tool_hash }
			log: project + '/command-' + i.str() + '.log'
		}
	}
	report := Report{
		schema: 1
		kernel: 'Vinix'
		architecture: 'aarch64'
		uid: 1000
		context: 'vinix-native'
		runner_sha256: qualifier
		requested: [profile]
		command_timeout_seconds: 600
		complete: true
		all_selected_passed: true
		results: [Verdict{profile: profile, status: 'passed', commands: receipts}]
	}
	mut outputs := {
		'qualification/make-pkgconfig/main.o': 'd'.repeat(64)
		'qualification/make-pkgconfig/roundtrip.o': 'e'.repeat(64)
		'qualification/make-pkgconfig/project': elf_hash
		'qualification/make-pkgconfig/project.data': 'f'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', [profile], qualifier, tools, work, outputs)!
	changed := receipts[..2].clone()
	incomplete := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(incomplete), 'aarch64', [profile], qualifier, tools, work, outputs) {
		assert false, 'a build alone qualified the project'
	}
	outputs.delete('qualification/make-pkgconfig/roundtrip.o')
	if _ := verify_report(json2.encode(report), 'aarch64', [profile], qualifier, tools, work, outputs) {
		assert false, 'missing zlib object accepted'
	}
}

fn test_autoconf_requires_the_generated_script_and_pinned_macro_processor() {
	work := '/home/developer/reference-a/work'
	profile := 'autoconf'
	project := work + '/qualification/' + profile
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	configure_hash := 'c'.repeat(64)
	project_hash := 'd'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['autoconf', 'autom4te', 'm4', 'perl', 'make', 'cc', 'sh', 'busybox'] {
		tools[name] = devcore.Pin{bin + name, tool_hash}
	}
	mut receipts := []Command{}
	for i, args in commands(profile, project, 'aarch64') {
		receipts << Command{
			argv: args
			executable_sha256: match i { 1 { configure_hash } 4 { project_hash } else { tool_hash } }
			log: project + '/command-' + i.str() + '.log'
		}
	}
	report := Report{
		schema: 1
		kernel: 'Vinix'
		architecture: 'aarch64'
		uid: 1000
		context: 'vinix-native'
		runner_sha256: qualifier
		requested: [profile]
		command_timeout_seconds: 600
		complete: true
		all_selected_passed: true
		results: [Verdict{profile: profile, status: 'passed', commands: receipts}]
	}
	mut outputs := map[string]string{}
	for path in artifacts([profile])[1..] { outputs[path] = 'e'.repeat(64) }
	outputs['qualification/autoconf/configure'] = configure_hash
	outputs['qualification/autoconf/project'] = project_hash
	outputs['qualification/autoconf/project.data'] = sha256.hexhash('42')
	verify_report(json2.encode(report), 'aarch64', [profile], qualifier, tools, work, outputs)!
	mut changed := receipts.clone()
	changed[0] = Command{...receipts[0], argv: receipts[0].argv.map(it.replace('M4=' + bin + 'm4', 'M4=/usr/bin/m4'))}
	foreign := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(foreign), 'aarch64', [profile], qualifier, tools, work, outputs) {
		assert false, 'unpinned macro processor accepted'
	}
	outputs['qualification/autoconf/configure'] = 'f'.repeat(64)
	if _ := verify_report(json2.encode(report), 'aarch64', [profile], qualifier, tools, work, outputs) {
		assert false, 'a different script was executed in place of configure'
	}
}

fn test_lua_requires_pinned_source_and_bytecode_workflows() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/lua'
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tools := {
		'lua':  devcore.Pin{bin + 'lua', 'b'.repeat(64)}
		'luac': devcore.Pin{bin + 'luac', 'c'.repeat(64)}
	}
	argv := [[bin + 'lua', '-E', 'source/project.lua', 'source/?.lua', 'source.data'],
		[bin + 'luac', '-o', 'bytecode/project.luac', 'source/project.lua'],
		[bin + 'luac', '-o', 'bytecode/answer.luac', 'source/answer.lua'],
		[bin + 'lua', '-E', 'bytecode/project.luac', 'bytecode/?.luac', 'project.data']]
	mut receipts := []Command{}
	for i, args in argv {
		receipts << Command{
			argv: args
			executable_sha256: tools[os.base(args[0])].sha256
			log: project + '/command-' + i.str() + '.log'
		}
	}
	report := Report{
		schema: 1
		kernel: 'Vinix'
		architecture: 'aarch64'
		uid: 1000
		context: 'vinix-native'
		runner_sha256: qualifier
		requested: ['lua']
		command_timeout_seconds: 600
		complete: true
		all_selected_passed: true
		results: [Verdict{profile: 'lua', status: 'passed', commands: receipts}]
	}
	mut outputs := {
		'qualification/lua/source/project.lua':    'd'.repeat(64)
		'qualification/lua/source/answer.lua':     'e'.repeat(64)
		'qualification/lua/bytecode/project.luac': 'f'.repeat(64)
		'qualification/lua/bytecode/answer.luac':  '1'.repeat(64)
		'qualification/lua/source.data':           '2'.repeat(64)
		'qualification/lua/project.data':          '2'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', ['lua'], qualifier, tools, work, outputs)!
	assert required_tools(['lua']) == ['lua', 'luac']
	assert version_argv('luac') == ['{luac}', '-v']
	mut changed := receipts.clone()
	changed[3] = Command{...changed[3], argv: argv[0]}
	wrong_execution := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(wrong_execution), 'aarch64', ['lua'], qualifier, tools, work, outputs) {
		assert false, 'source execution substituted for the bytecode run'
	}
	outputs['qualification/lua/source.data'] = '3'.repeat(64)
	if _ := verify_report(json2.encode(report), 'aarch64', ['lua'], qualifier, tools, work, outputs) {
		assert false, 'mismatched Lua readbacks accepted'
	}
	outputs['qualification/lua/source.data'] = '2'.repeat(64)
	outputs.delete('qualification/lua/bytecode/answer.luac')
	if _ := verify_report(json2.encode(report), 'aarch64', ['lua'], qualifier, tools, work, outputs) {
		assert false, 'missing compiled Lua module accepted'
	}
}

fn test_node_scripts_are_pinned_inside_the_sdk_and_use_the_pinned_interpreter() {
	root := sourcecommand.temporary('vinix-reference-node')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	os.rename(root + '/bin/sqlite3', root + '/bin/node')!
	os.mkdir(root + '/scripts')!
	for name in ['tsc', 'npm'] {
		os.write_file(root + '/scripts/' + name, '#!/usr/bin/env node\nprocess.exit(0)\n')!
		os.chmod(root + '/scripts/' + name, 0o755)!
		os.symlink('../scripts/' + name, root + '/bin/' + name)!
	}
	settings := options(root, 'node,typescript,npm', 'aarch64')!
	assert required_tools(settings.profiles) == ['node', 'tsc', 'npm']
	assert settings.tools['tsc'].sha256 == devcore.file_hash(root + '/scripts/tsc')!
	assert version_argv('tsc') == ['{node}', '--jitless', '{tsc}', '--version']
	assert version_argv('npm') == ['{node}', '--jitless', '{npm}', '--version']
	os.write_file(root + '/scripts/tsc', '#!/bin/sh\nexit 0\n')!
	if _ := options(root, 'typescript', 'aarch64') { assert false, 'non-JavaScript launcher accepted' }
	os.rm(root + '/bin/npm')!
	os.symlink('/usr/bin/npm', root + '/bin/npm')!
	if _ := options(root, 'npm', 'aarch64') { assert false, 'escaping JavaScript launcher accepted' }
}

fn test_perl_requires_both_local_tests_and_the_pinned_harness() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/perl'
	bin := '/opt/reference/bin/'
	arch_lib := '-I/opt/reference/share/perl5/arch'
	core_lib := '-I/opt/reference/share/perl5/core'
	qualifier := 'a'.repeat(64)
	profile := ['perl']
	tools := {'perl': devcore.Pin{bin + 'perl', 'b'.repeat(64)},
		'prove': devcore.Pin{bin + 'prove', 'c'.repeat(64)}}
	argv := [[bin + 'perl', arch_lib, core_lib, '-Ilib', '-c', 'project.pl'],
		[bin + 'perl', arch_lib, core_lib, bin + 'prove', '--norc', '--nocolor', '--verbose',
			arch_lib, core_lib, '-Ilib', 't/total.t', 't/serialization.t'],
		[bin + 'perl', arch_lib, core_lib, '-Ilib', 'project.pl']]
	mut receipts := []Command{}
	for i, args in argv {
		receipts << Command{argv: args, executable_sha256: tools['perl'].sha256,
			log: project + '/command-' + i.str() + '.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: profile,
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'perl', status: 'passed', commands: receipts}]}
	mut outputs := map[string]string{}
	for name in ['lib/Vinix/Total.pm', 'project.pl', 't/total.t', 't/serialization.t'] {
		outputs['qualification/perl/' + name] = 'd'.repeat(64)
	}
	for name, payload in {'project.data': '42', 'test-total.data': '42', 'test-serialization.data': '[42]'} {
		outputs['qualification/perl/' + name] = sha256.hexhash(payload)
	}
	verify_report(json2.encode(report), 'aarch64', profile, qualifier, tools, work, outputs)!
	assert version_argv('prove') == ['{perl}', arch_lib, core_lib, '{prove}', '--version']
	if _ := verify_report(json2.encode(report), 'aarch64', profile, qualifier, {'perl': tools['perl']}, work, outputs) {
		assert false, 'an unpinned Perl harness was accepted'
	}
	mut changed := receipts.clone()
	changed[1] = Command{...changed[1], argv: argv[1][..argv[1].len - 1]}
	shallow := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(shallow), 'aarch64', profile, qualifier, tools, work, outputs) {
		assert false, 'a single test was accepted as the complete Perl workflow'
	}
	outputs['qualification/perl/test-serialization.data'] = sha256.hexhash('43')
	if _ := verify_report(json2.encode(report), 'aarch64', profile, qualifier, tools, work, outputs) {
		assert false, 'altered Perl harness evidence was accepted'
	}
}

fn test_ruby_requires_the_pinned_rake_script_and_the_incremental_run() {
	work := '/home/developer/reference-a/work'
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tools := {'ruby': devcore.Pin{bin + 'ruby', 'b'.repeat(64)},
		'rake': devcore.Pin{bin + 'rake', 'c'.repeat(64)}}
	mut receipts := []Command{}
	for i, args in commands('ruby', work + '/qualification/ruby', 'aarch64') {
		receipts << Command{argv: args, executable_sha256: tools['ruby'].sha256,
			log: work + '/qualification/ruby/command-${i}.log'}
	}
	assert receipts.len == 4
	assert receipts[1].argv == receipts[2].argv
	assert receipts[1].argv.contains(bin + 'rake')
	assert version_argv('rake')[0] == '{ruby}'
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['ruby'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'ruby', status: 'passed', commands: receipts}]}
	mut outputs := map[string]string{}
	for name in artifacts(['ruby']) { outputs[name] = 'd'.repeat(64) }
	for name, payload in {'build.data': '42', 'project.data': '42', 'task-runs.data': 'built\n'} {
		outputs['qualification/ruby/' + name] = sha256.hexhash(payload)
	}
	verify_report(json2.encode(report), 'aarch64', ['ruby'], qualifier, tools, work, outputs)!
	if _ := verify_report(json2.encode(report), 'aarch64', ['ruby'], qualifier,
		{'ruby': tools['ruby']}, work, outputs) {
		assert false, 'an unpinned Rake entry point was accepted'
	}
	short := Report{...report, results: [Verdict{...report.results[0],
		commands: [receipts[0], receipts[1], receipts[3]]}]}
	if _ := verify_report(json2.encode(short), 'aarch64', ['ruby'], qualifier, tools, work, outputs) {
		assert false, 'missing incremental Rake invocation was accepted'
	}
	outputs['qualification/ruby/task-runs.data'] = sha256.hexhash('built\nbuilt\n')
	if _ := verify_report(json2.encode(report), 'aarch64', ['ruby'], qualifier, tools, work, outputs) {
		assert false, 'a repeated file task was accepted'
	}
}

fn test_php_requires_an_executable_musl_loader_and_runtime_modules() {
	root := sourcecommand.temporary('vinix-reference-php')!
	defer { os.rmdir_all(root) or {} }
	sdk_fixture(root)!
	os.cp(root + '/bin/sqlite3', root + '/bin/php')!
	os.chmod(root + '/bin/php', 0o755)!
	os.cp(root + '/bin/php', root + '/bin/sh')!
	os.chmod(root + '/bin/sh', 0o755)!
	os.write_file(root + '/bin/composer', '#!/usr/bin/env php\n')!
	os.chmod(root + '/bin/composer', 0o755)!
	os.mkdir(root + '/lib/php')!
	for name in php_runtime { os.cp(root + '/lib/libc.so', root + '/lib/' + name)! }
	for name in php_modules { os.cp(root + '/lib/libc.so', root + '/lib/php/' + name + '.so')! }
	assert options(root, 'php', 'aarch64')!.tools.len == 3
	os.chmod(root + '/lib/libc.so', 0o644)!
	if _ := options(root, 'php', 'aarch64') { assert false, 'non-executable musl loader accepted' }
	os.chmod(root + '/lib/libc.so', 0o755)!
	os.rm(root + '/lib/php/phar.so')!
	if _ := options(root, 'php', 'aarch64') { assert false, 'missing PHAR extension accepted' }
}

fn test_fortran_requires_the_module_and_a_matching_numerical_readback() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/fortran'
	tool_hash := 'b'.repeat(64)
	elf_hash := 'c'.repeat(64)
	qualifier := 'a'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['gfortran', 'as', 'ld', 'readelf'] {
		tools[name] = devcore.Pin{'/opt/reference/bin/' + name, tool_hash}
	}
	argv := commands('fortran', project, 'aarch64')
	assert argv[0].last() == 'vector_ops.o'
	assert argv[1].contains('vector_ops.o')
	assert argv[2] == ['/opt/reference/bin/readelf', '-d', 'project']
	mut receipts := []Command{}
	for i, args in argv {
		receipts << Command{
			argv: args
			executable_sha256: if i == 3 { elf_hash } else { tool_hash }
			log: project + '/command-${i}.log'
		}
	}
	report := Report{
		schema: 1
		kernel: 'Vinix'
		architecture: 'aarch64'
		uid: 1000
		context: 'vinix-native'
		runner_sha256: qualifier
		requested: ['fortran']
		command_timeout_seconds: 600
		complete: true
		all_selected_passed: true
		results: [Verdict{profile: 'fortran', status: 'passed', commands: receipts}]
	}
	mut outputs := map[string]string{}
	for name in artifacts(['fortran']) { outputs[name] = 'd'.repeat(64) }
	outputs['qualification/fortran/project'] = elf_hash
	outputs['qualification/fortran/project.data'] = sha256.hexhash('42')
	text := json2.encode(report)
	verify_report(text, 'aarch64', ['fortran'], qualifier, tools, work, outputs)!
	outputs['qualification/fortran/project.data'] = sha256.hexhash('24')
	if _ := verify_report(text, 'aarch64', ['fortran'], qualifier, tools, work, outputs) {
		assert false, 'incorrect numerical readback accepted'
	}
	outputs['qualification/fortran/project.data'] = sha256.hexhash('42')
	outputs.delete('qualification/fortran/vector_ops.mod')
	if _ := verify_report(text, 'aarch64', ['fortran'], qualifier, tools, work, outputs) {
		assert false, 'missing compiled module accepted'
	}
}

fn test_ctags_requires_a_pinned_lookup_and_the_exact_location() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/ctags'
	qualifier := 'a'.repeat(64)
	mut tools := {
		'ctags': devcore.Pin{'/opt/reference/bin/ctags', 'b'.repeat(64)}
		'readtags': devcore.Pin{'/opt/reference/bin/readtags', 'c'.repeat(64)}
	}
	argv := commands('ctags', project, 'aarch64')
	assert argv[0].contains('--output-format=json')
	assert argv[1].contains('--excmd=number')
	assert argv[2] == ['/opt/reference/bin/readtags', '-t', 'tags', '-s1', '-', 'add_values']
	mut receipts := []Command{cap: argv.len}
	for i, args in argv {
		receipts << Command{
			argv: args
			executable_sha256: tools[os.base(args[0])].sha256
			log: project + '/command-${i}.log'
		}
	}
	report := json2.encode(Report{
		schema: 1
		kernel: 'Vinix'
		architecture: 'aarch64'
		uid: 1000
		context: 'vinix-native'
		runner_sha256: qualifier
		requested: ['ctags']
		command_timeout_seconds: 600
		complete: true
		all_selected_passed: true
		results: [Verdict{profile: 'ctags', status: 'passed', commands: receipts}]
	})
	mut outputs := map[string]string{}
	for name in artifacts(['ctags']) { outputs[name] = 'd'.repeat(64) }
	lookup := 'qualification/ctags/lookup.txt'
	outputs[lookup] = sha256.hexhash('add_values\tsrc/arithmetic.c\t3\n')
	tags := 'qualification/ctags/tags'
	outputs[tags] = sha256.hexhash('add_values\tsrc/arithmetic.c\t3\nmain\tsrc/main.c\t3\n')
	verify_report(report, 'aarch64', ['ctags'], qualifier, tools, work, outputs)!
	outputs[lookup] = sha256.hexhash('add_values\tsrc/main.c\t1\n')
	if _ := verify_report(report, 'aarch64', ['ctags'], qualifier, tools, work, outputs) {
		assert false, 'accepted the prototype in place of the definition'
	}
	outputs[lookup] = sha256.hexhash('add_values\tsrc/arithmetic.c\t3\n')
	outputs[tags] = sha256.hexhash('main\tsrc/main.c\t3\nadd_values\tsrc/arithmetic.c\t3\n')
	if _ := verify_report(report, 'aarch64', ['ctags'], qualifier, tools, work, outputs) {
		assert false, 'accepted unsorted tags'
	}
	outputs[tags] = sha256.hexhash('add_values\tsrc/arithmetic.c\t3\nmain\tsrc/main.c\t3\n')
	tools.delete('readtags')
	if _ := verify_report(report, 'aarch64', ['ctags'], qualifier, tools, work, outputs) {
		assert false, 'accepted the run without a pinned readtags executable'
	}
}

fn test_php_requires_offline_composer_install_and_the_original_lock() {
	work := '/home/developer/reference-a/work'
	base := 'qualification/php/'
	project := work + '/qualification/php'
	bin := '/opt/reference/bin/'
	profiles := ['php']
	qualifier := 'a'.repeat(64)
	tools := {'php': devcore.Pin{bin + 'php', 'b'.repeat(64)},
		'composer': devcore.Pin{bin + 'composer', 'c'.repeat(64)},
		'sh': devcore.Pin{bin + 'sh', 'e'.repeat(64)}}
	mut receipts := []Command{}
	for i, args in commands('php', project, 'aarch64') {
		receipts << Command{argv: args, executable_sha256: tools['php'].sha256,
			log: '${project}/command-${i}.log', environment_overrides: {'COMPOSER_DISABLE_NETWORK': '1'}}
	}
	assert receipts.len == 5
	assert receipts[1].argv.contains(bin + 'composer')
	assert receipts[3].argv.contains('install')
	assert version_argv('composer')[0] == '{php}'
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: profiles,
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'php', status: 'passed', commands: receipts}]}
	mut outputs := map[string]string{}
	for name in artifacts(profiles) { outputs[name] = 'd'.repeat(64) }
	for name in ['update.data', 'project.data'] { outputs[base + name] = sha256.hexhash('42') }
	verify_report(json2.encode(report), 'aarch64', profiles, qualifier, tools, work, outputs)!
	if _ := verify_report(json2.encode(report), 'aarch64', profiles, qualifier,
		{'php': tools['php']}, work, outputs) {
		assert false, 'an unpinned Composer entry point was accepted'
	}
	short := Report{...report, results: [Verdict{...report.results[0],
		commands: [receipts[0], receipts[1], receipts[2], receipts[4]]}]}
	if _ := verify_report(json2.encode(short), 'aarch64', profiles, qualifier, tools, work, outputs) {
		assert false, 'missing install from lock was accepted'
	}
	mut network_receipts := receipts.clone()
	network_receipts[3] = Command{...network_receipts[3], environment_overrides: map[string]string{}}
	unrestricted := Report{...report, results: [Verdict{...report.results[0], commands: network_receipts}]}
	if _ := verify_report(json2.encode(unrestricted), 'aarch64', profiles, qualifier, tools, work, outputs) {
		assert false, 'an install without Composer network disablement was accepted'
	}
	for name in ['composer.lock', 'vendor/vinix/answer/src/Total.php', 'project.data'] {
		saved := outputs[base + name]
		outputs[base + name] = sha256.hexhash('tampered')
		if _ := verify_report(json2.encode(report), 'aarch64', profiles, qualifier, tools, work, outputs) {
			assert false, 'altered PHP evidence was accepted: ' + name
		}
		outputs[base + name] = saved
	}
}

fn test_npm_receipt_requires_offline_pack_install_and_execution_of_the_project() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/npm'
	bin := '/opt/reference/bin/'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	tools := {'node': devcore.Pin{bin + 'node', tool_hash}, 'npm': devcore.Pin{bin + 'npm', 'c'.repeat(64)}}
	argv := [[bin + 'node', '--jitless', bin + 'npm', 'pack', './dependency', '--offline', '--ignore-scripts'],
		[bin + 'node', '--jitless', bin + 'npm', 'install', './vinix-local-dependency-1.0.0.tgz', '--offline', '--ignore-scripts', '--no-audit', '--no-fund'],
		[bin + 'node', '--jitless', 'project.js']]
	mut executed := []Command{}
	for i, args in argv {
		executed << Command{argv: args, executable_sha256: tool_hash, log: project + '/command-' + i.str() + '.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['npm'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'npm', status: 'passed', commands: executed}]}
	mut outputs := {
		'qualification/npm/vinix-local-dependency-1.0.0.tgz': 'd'.repeat(64)
		'qualification/npm/package-lock.json': 'e'.repeat(64)
		'qualification/npm/node_modules/vinix-local-dependency/index.js': 'f'.repeat(64)
		'qualification/npm/project.js': '0'.repeat(64)
		'qualification/npm/project.data': '1'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, tools, work, outputs)!
	mut changed := executed.clone()
	changed[1] = Command{...changed[1], argv: argv[1].filter(it != '--offline')}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['npm'], qualifier, tools, work, outputs) {
		assert false, 'npm project accepted an online installation'
	}
	if _ := verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, {'node': tools['node']}, work, outputs) {
		assert false, 'npm project accepted an unpinned launcher'
	}
	outputs.delete('qualification/npm/package-lock.json')
	if _ := verify_report(json2.encode(report), 'aarch64', ['npm'], qualifier, tools, work, outputs) {
		assert false, 'npm project accepted missing installation evidence'
	}
}

fn test_go_receipts_require_the_trimmed_build_and_execution_of_its_exact_artifact() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/go'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	artifact := 'c'.repeat(64)
	tools := { 'go': devcore.Pin{'/opt/reference/bin/go', tool_hash} }
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['go'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'go', status: 'passed', commands: [
			Command{argv: ['/opt/reference/bin/go', 'build', '-trimpath', '-buildvcs=false', '-o', 'project', 'main.go'],
				executable_sha256: tool_hash, log: project + '/command-0.log'},
			Command{argv: [project + '/project'], executable_sha256: artifact, log: project + '/command-1.log'}
		]}]}
	outputs := { 'qualification/go/project': artifact }
	verify_report(json2.encode(report), 'aarch64', ['go'], qualifier, tools, work, outputs)!
	mut changed := report.results[0].commands.clone()
	changed[0] = Command{...changed[0], argv: ['/opt/reference/bin/go', 'version']}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['go'], qualifier, tools, work, outputs) {
		assert false, 'Go version substituted for a native project build'
	}
	if _ := verify_report(json2.encode(report), 'aarch64', ['go'], qualifier, tools, work, {}) {
		assert false, 'execution accepted without a recorded Go artifact'
	}
}

fn test_java_receipts_require_compilation_deterministic_packing_and_jar_execution() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/java'
	qualifier := 'a'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['java', 'javac', 'jar'] { tools[name] = devcore.Pin{'/opt/reference/bin/' + name, 'b'.repeat(64)} }
	argv := [[tools['java'].path, '--version'], [tools['javac'].path, '--version'], [tools['jar'].path, '--version'],
		[tools['javac'].path, 'Project.java'],
		[tools['jar'].path, '--create', '--date=2023-11-14T22:13:20Z', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
		[tools['java'].path, '-jar', 'project.jar']]
	mut executed := []Command{}
	for i, args in argv { executed << Command{argv: args, executable_sha256: 'b'.repeat(64), log: project + '/command-' + i.str() + '.log'} }
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['java'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'java', status: 'passed', commands: executed}]}
	outputs := {'qualification/java/Project.class': 'c'.repeat(64), 'qualification/java/project.jar': 'd'.repeat(64),
		'qualification/java/project.data': 'e'.repeat(64)}
	verify_report(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, outputs)!
	if _ := verify_report(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, {}) {
		assert false, 'Java run accepted without its produced class and JAR pins'
	}
	for replacement in [[tools['jar'].path, '--create', '--file', 'project.jar', '--main-class', 'Project', 'Project.class'],
		[tools['jar'].path, '--version']] {
		mut changed := executed.clone()
		changed[4] = Command{...changed[4], argv: replacement}
		forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
		if _ := verify_report(json2.encode(forged), 'aarch64', ['java'], qualifier, tools, work, outputs) {
			assert false, 'incomplete or changing JAR build accepted'
		}
	}
	mut changed := executed.clone()
	changed[5] = Command{...changed[5], executable_sha256: 'c'.repeat(64)}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['java'], qualifier, tools, work, outputs) {
		assert false, 'changed JVM pin accepted'
	}
	mut requested := executed.clone()
	for i in 0 .. requested.len { requested[i] = Command{...requested[i], environment_overrides: {'VINIX_ALLOW_WX': '1'}} }
	approved := Report{...report, jit_requested: true, results: [Verdict{...report.results[0], commands: requested}]}
	verify_report_jit(json2.encode(approved), 'aarch64', ['java'], qualifier, tools, work, outputs, true)!
	if _ := verify_report(json2.encode(approved), 'aarch64', ['java'], qualifier, tools, work, outputs) {
		assert false, 'JIT request accepted without the selected authorization workflow'
	}
	if _ := verify_report_jit(json2.encode(report), 'aarch64', ['java'], qualifier, tools, work, outputs, true) {
		assert false, 'JIT report accepted without the actual requested child environments'
	}
}

fn test_go_module_receipts_require_dependency_tests_and_module_metadata() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/go-module'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	executable := 'c'.repeat(64)
	tools := {'go': devcore.Pin{'/opt/reference/bin/go', tool_hash}}
	profiles := ['go-module']
	mut executed := []Command{}
	for i, argv in commands('go-module', project, 'aarch64') {
		executed << Command{argv: argv, executable_sha256: if i == 4 { executable } else { tool_hash },
			log: project + '/command-${i}.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: profiles,
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'go-module', status: 'passed', commands: executed}]}
	mut outputs := {
		'qualification/go-module/go.mod':        'd'.repeat(64)
		'qualification/go-module/answer/go.mod': 'e'.repeat(64)
		'qualification/go-module/project':       executable
		'qualification/go-module/project.data':  'f'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', profiles, qualifier, tools, work, outputs)!
	mut x86_commands := executed.clone()
	x86_commands[1] = Command{...executed[1], argv: commands('go-module', project, 'x86_64')[1]}
	assert '-trimpath' in x86_commands[1].argv
	x86_result := Verdict{...report.results[0], commands: x86_commands}
	x86_report := Report{...report, architecture: 'x86_64', command_timeout_seconds: 900, results: [x86_result]}
	verify_report(json2.encode(x86_report), 'x86_64', profiles, qualifier, tools, work, outputs)!
	if _ := verify_report(json2.encode(Report{...x86_report, command_timeout_seconds: 600}),
		'x86_64', profiles, qualifier, tools, work, outputs) {
		assert false, 'report accepted the wrong x86-64 Go command deadline'
	}
	mut changed := executed.clone()
	changed[2] = Command{...executed[2], argv: executed[2].argv[..executed[2].argv.len - 1].clone()}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', profiles, qualifier, tools, work, outputs) {
		assert false, 'report accepted a test command that excluded the dependency'
	}
	outputs.delete('qualification/go-module/answer/go.mod')
	if _ := verify_report(json2.encode(report), 'aarch64', profiles, qualifier, tools, work, outputs) {
		assert false, 'report accepted missing dependency module metadata'
	}
}

fn test_cargo_reference_requires_the_offline_locked_build_test_and_linker_pin() {
	work := '/home/developer/reference-a/work'
	project := work + '/qualification/cargo'
	qualifier := 'a'.repeat(64)
	tool_hash := 'b'.repeat(64)
	executable := 'c'.repeat(64)
	mut tools := map[string]devcore.Pin{}
	for name in ['cargo', 'rustc', 'gcc', 'ld'] {
		tools[name] = devcore.Pin{'/opt/reference/bin/' + name, tool_hash}
	}
	mut executed := []Command{}
	for i, argv in commands('cargo', project, 'aarch64') {
		executed << Command{argv: argv, executable_sha256: if i < 3 { tool_hash } else { executable },
			log: project + '/command-' + i.str() + '.log'}
	}
	report := Report{schema: 1, kernel: 'Vinix', architecture: 'aarch64', uid: 1000,
		context: 'vinix-native', runner_sha256: qualifier, requested: ['cargo'],
		command_timeout_seconds: 600, complete: true, all_selected_passed: true,
		results: [Verdict{profile: 'cargo', status: 'passed', commands: executed}]}
	mut outputs := {
		'qualification/cargo/Cargo.lock': 'd'.repeat(64)
		'qualification/cargo/target/debug/vinix-project': executable
		'qualification/cargo/project.data': 'e'.repeat(64)
	}
	verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, tools, work, outputs)!
	mut changed := executed.clone()
	changed[2] = Command{...executed[2], argv: [tools['cargo'].path, 'test', '--offline']}
	forged := Report{...report, results: [Verdict{...report.results[0], commands: changed}]}
	if _ := verify_report(json2.encode(forged), 'aarch64', ['cargo'], qualifier, tools, work, outputs) {
		assert false, 'an unlocked test with no linker configuration passed'
	}
	mut missing_tool := tools.clone()
	missing_tool.delete('ld')
	if _ := verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, missing_tool, work, outputs) {
		assert false, 'the linker must be pinned even though Cargo starts it indirectly'
	}
	outputs.delete('qualification/cargo/Cargo.lock')
	if _ := verify_report(json2.encode(report), 'aarch64', ['cargo'], qualifier, tools, work, outputs) {
		assert false, 'no lock file was retained'
	}
}
