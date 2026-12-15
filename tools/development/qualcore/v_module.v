// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const v_calculator_source = 'module calculator

pub fn sum(values []int) int {
	mut total := 0
	for value in values {
		total += value
	}
	return total
}
'

const v_calculator_test = 'module calculator

fn test_sum_uses_each_input() {
	assert sum([7, -5, 11]) == 13
	assert sum([]) == 0
}
'

const v_application_source = 'module main

import os
import calculator

fn calculate() int {
	return calculator.sum([20, 22])
}

fn write_answer(path string) ! {
	os.write_file(path, calculate().str())!
	if os.read_file(path)! != "42" { return error("unexpected readback") }
}

fn main() {
	write_answer("project.data")!
	println("VINIX-TOOLCHAIN:PASS")
}
'

const v_application_test = 'module main

fn test_application_uses_calculator_module() {
	assert calculate() == 42
}
'

fn (mut runner Runner) v_module_project() ! {
	os.mkdir(runner.work + '/calculator')!
	os.mkdir(runner.work + '/app')!
	runner.write('v.mod', "Module { name: 'vinix_qualification' }\n")!
	runner.write('calculator/calculator.v', v_calculator_source)!
	runner.write('calculator/calculator_test.v', v_calculator_test)!
	runner.write('app/main.v', v_application_source)!
	runner.write('app/main_test.v', v_application_test)!
	options := [...v_compiler_options()!, '-nocache']
	tests := runner.command('v', [...options, 'test', 'calculator', 'app'])!
	if !tests.contains('calculator_test.v') || !tests.contains('main_test.v')
		|| !tests.contains('2 passed, 2 total') {
		return error('V did not pass both project test files')
	}
	runner.command('v', [...options, '-o', 'project', 'app'])!
	runner.verify_binary('project')!
}
