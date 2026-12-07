// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const go_module = 'module example.org/vinix/project

go 1.23.0

require example.org/vinix/answer v0.1.0

replace example.org/vinix/answer => ./answer
'

const go_answer_module = 'module example.org/vinix/answer

go 1.23.0
'

const go_module_source = 'package main

import (
    "fmt"
    "os"

    "example.org/vinix/answer"
)

func calculate() int {
    result := make(chan int)
    go func() { result <- answer.Sum([]int{20, 22}) }()
    return <-result
}

func main() {
    if err := os.WriteFile("project.data", []byte(fmt.Sprint(calculate())), 0600); err != nil {
        panic(err)
    }
    data, err := os.ReadFile("project.data")
    if err != nil || string(data) != "42" {
        panic("unexpected readback")
    }
    fmt.Println("VINIX-TOOLCHAIN:PASS")
}
'

const go_module_test = 'package main

import "testing"

func TestCalculate(t *testing.T) {
    if got := calculate(); got != 42 {
        t.Fatalf("calculate() = %d, want 42", got)
    }
}
'

const go_answer_source = 'package answer

func Sum(values []int) int {
    total := 0
    for _, value := range values {
        total += value
    }
    return total
}
'

const go_answer_test = 'package answer

import "testing"

func TestSum(t *testing.T) {
    if got := Sum([]int{7, -5, 11}); got != 13 || Sum(nil) != 0 {
        t.Fatalf("Sum returned %d, want 13 and an empty sum of 0", got)
    }
}
'

fn (mut runner Runner) go_module_project() ! {
	os.mkdir(runner.work + '/answer')!
	for name, content in {
		'go.mod':                go_module
		'main.go':               go_module_source
		'main_test.go':          go_module_test
		'answer/go.mod':         go_answer_module
		'answer/answer.go':      go_answer_source
		'answer/answer_test.go': go_answer_test
	} {
		runner.write(name, content)!
	}
	graph := runner.command('go', ['mod', 'graph'])!
	if 'example.org/vinix/project example.org/vinix/answer@v0.1.0' !in graph.split_into_lines() {
		return error('Go module graph did not resolve the declared dependency')
	}
	// Match the test's build mode on x86-64 so vet warms the same Go cache.
	vet_flags := if os.uname().machine == 'x86_64' { ['-trimpath'] } else { []string{} }
	runner.command('go', ['vet', '-mod=readonly', '-p=2', ...vet_flags, './...', 'example.org/vinix/answer'])!
	tests := runner.command('go', ['test', '-mod=readonly', '-p=2', '-trimpath', '-count=1',
		'-v', './...', 'example.org/vinix/answer'])!
	for name in ['TestCalculate', 'TestSum'] {
		if !tests.split_into_lines().any(it.starts_with('--- PASS: ${name} ')) {
			return error('Go did not execute the ${name} module test')
		}
	}
	runner.command('go', ['build', '-mod=readonly', '-p=2', '-trimpath', '-buildvcs=false',
		'-o', 'project', '.'])!
	runner.verify_binary('project')!
	if os.read_file(runner.work + '/go.mod')! != go_module
		|| os.read_file(runner.work + '/answer/go.mod')! != go_answer_module
		|| os.exists(runner.work + '/go.sum') || os.exists(runner.work + '/answer/go.sum') {
		return error('offline Go module metadata changed during qualification')
	}
}
