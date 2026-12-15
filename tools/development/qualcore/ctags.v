// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import json2
import os

struct CtagsEntry {
	record   string @[json: '_type']
	name     string
	path     string
	language string
	kind     string
	line     int
}

fn (mut runner Runner) ctags_project() ! {
	os.mkdir(runner.work + '/src')!
	runner.write('src/arithmetic.c', '// Shared project arithmetic.\n\nint add_values(int a, int b) { return a + b; }\n')!
	runner.write('src/main.c', 'int add_values(int a, int b);\n\nint main(void) { return add_values(20, 22) != 42; }\n')!
	options := ['--options=NONE', '--sort=yes', '--kinds-C=f']
	sources := ['src/main.c', 'src/arithmetic.c']
	runner.command('ctags', [...options, '--output-format=json', '--fields=+nl', '--extras=-p',
		'-o', 'symbols.jsonl', ...sources])!
	lines := os.read_file(runner.work + '/symbols.jsonl')!.split_into_lines()
	expected := [
		CtagsEntry{'tag', 'add_values', 'src/arithmetic.c', 'C', 'function', 3},
		CtagsEntry{'tag', 'main', 'src/main.c', 'C', 'function', 3},
	]
	if lines.len != expected.len {
		return error('Ctags JSON index includes an unexpected number of entries')
	}
	for i, line in lines {
		if json2.decode[CtagsEntry](line)! != expected[i] {
			return error('Ctags JSON index contains an incorrect function location: ' + line)
		}
	}
	runner.command('ctags', [...options, '--format=1', '--excmd=number', '--extras=-p', '-f', 'tags',
		...sources])!
	if os.read_file(runner.work + '/tags')! != 'add_values\tsrc/arithmetic.c\t3\nmain\tsrc/main.c\t3\n' {
		return error('Ctags produced an unexpected traditional tags file')
	}
	lookup := runner.command('readtags', ['-t', 'tags', '-s1', '-', 'add_values'])!
	if lookup != 'add_values\tsrc/arithmetic.c\t3\n' {
		return error('readtags returned an incorrect function location: ' + lookup)
	}
	runner.write('lookup.txt', lookup)!
}
