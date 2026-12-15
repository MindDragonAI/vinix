// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const ruby_module = 'module VinixTotal
  def self.sum(values)
    values.sum
  end
end
'

const ruby_project = 'require "vinix_total"

total = VinixTotal.sum([12, 15, 15])
raise "unexpected total" unless total == 42
File.binwrite("project.data", total.to_s)
puts "VINIX-TOOLCHAIN:PASS"
'

const ruby_rakefile = r'require "vinix_total"
require "zlib"

file "build.data" => ["input.txt", "lib/vinix_total.rb"] do
  numbers = File.readlines("input.txt", chomp: true).map { |line| Integer(line, 10) }
  total = VinixTotal.sum(numbers)
  bytes = Zlib.inflate(Zlib.deflate(total.to_s))
  File.binwrite("build.data", bytes)
  File.open("task-runs.data", "ab") { |file| file.puts("built") }
end

task verify: "build.data" do
  raise "bad build output" unless File.binread("build.data") == "42"
  raise "file task reran" unless File.binread("task-runs.data") == "built\n"
  puts "VINIX-RUBY-RAKE:PASS"
end
'

fn (mut runner Runner) ruby_project() ! {
	ruby := tool('ruby')!
	rake := tool('rake')!
	root := os.dir(os.dir(ruby)) + '/share/ruby'
	core := if os.is_dir(root + '/core') && os.is_dir(root + '/arch') && os.is_dir(root + '/rake') {
		['--disable=gems', '-I' + root + '/core', '-I' + root + '/arch', '-I' + root + '/rake']
	} else {
		[]string{}
	}
	os.mkdir(runner.work + '/lib')!
	runner.write('lib/vinix_total.rb', ruby_module)!
	runner.write('project.rb', ruby_project)!
	runner.write('input.txt', '12\n15\n15\n')!
	runner.write('Rakefile', ruby_rakefile)!
	if runner.command(ruby, [...core, '-Ilib', '-c', 'project.rb'])!.trim_space() != 'Syntax OK' {
		return error('Ruby syntax check returned unexpected output')
	}
	for _ in 0 .. 2 {
		if runner.command(ruby, [...core, '-Ilib', rake, '--no-system', '--rakefile', 'Rakefile',
			'verify'])!.trim_space() != 'VINIX-RUBY-RAKE:PASS' {
			return error('Rake verification task returned unexpected output')
		}
	}
	if runner.command(ruby, [...core, '-Ilib', 'project.rb'])!.trim_space() != marker
		|| os.read_file(runner.work + '/project.data')! != '42'
		|| os.read_file(runner.work + '/build.data')! != '42'
		|| os.read_file(runner.work + '/task-runs.data')! != 'built\n' {
		return error('Ruby project or Rake file task readback changed')
	}
}
