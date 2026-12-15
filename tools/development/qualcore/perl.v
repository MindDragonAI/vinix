// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const perl_module = r'package Vinix::Total;
use strict;
use warnings;

sub total {
    my $sum = 0;
    $sum += $_ for @_;
    return $sum;
}

1;
'

const perl_project = r'use strict;
use warnings;
use Vinix::Total;

my $answer = Vinix::Total::total(7, 11, 24);
die "unexpected total" unless $answer == 42;
open my $output, ">:raw", "project.data" or die $!;
print {$output} $answer or die $!;
close $output or die $!;
print "VINIX-TOOLCHAIN:PASS\n";
'

const perl_total_test = r'use strict;
use warnings;
use Test::More tests => 3;
use Vinix::Total;

my $answer = Vinix::Total::total(7, 11, 24);
is($answer, 42, "local module sums the project values");
is(Vinix::Total::total(-5, 2), -3, "signed values");
is(Vinix::Total::total(), 0, "empty input");
open my $output, ">:raw", "test-total.data" or die $!;
print {$output} $answer or die $!;
close $output or die $!;
'

const perl_serialization_test = r'use strict;
use warnings;
use Test::More tests => 3;
use Digest::SHA qw(sha256_hex);
use JSON::PP qw(encode_json decode_json);
use Vinix::Total;

my $answer = Vinix::Total::total(7, 11, 24);
my $json = encode_json([$answer]);
is($json, "[42]", "core JSON module encodes the total");
is(decode_json($json)->[0], 42, "core JSON module decodes the total");
is(sha256_hex($json), "b86b1ea11b28136fe5224b9d1e3017b7efb68d4fae0b90c4940e0c0f89b3907a",
    "core SHA extension reads the encoded bytes");
open my $output, ">:raw", "test-serialization.data" or die $!;
print {$output} $json or die $!;
close $output or die $!;
'

fn (mut runner Runner) perl_project() ! {
	perl := tool('perl')!
	prove := tool('prove')!
	root := os.dir(os.dir(perl)) + '/share/perl5'
	core := if os.is_dir(root + '/arch') && os.is_dir(root + '/core') {
		['-I' + root + '/arch', '-I' + root + '/core']
	} else { []string{} }
	os.mkdir_all(runner.work + '/lib/Vinix')!
	os.mkdir(runner.work + '/t')!
	runner.write('lib/Vinix/Total.pm', perl_module)!
	runner.write('project.pl', perl_project)!
	runner.write('t/total.t', perl_total_test)!
	runner.write('t/serialization.t', perl_serialization_test)!
	if runner.command(perl, [...core, '-Ilib', '-c', 'project.pl'])!.trim_space() != 'project.pl syntax OK' {
		return error('Perl compile check returned unexpected output')
	}
	// The packaged harness uses its current interpreter for both test files.
	// Pass the staged core paths to the harness and to the test interpreter.
	output := runner.command(perl, [...core, prove, '--norc', '--nocolor', '--verbose',
		...core, '-Ilib', 't/total.t', 't/serialization.t'])!
	if !output.contains('Files=2, Tests=6,') || !output.contains('All tests successful.')
		|| !output.contains('Result: PASS')
		|| os.read_file(runner.work + '/test-total.data')! != '42'
		|| os.read_file(runner.work + '/test-serialization.data')! != '[42]' {
		return error('Perl TAP harness returned unexpected results')
	}
	if runner.command(perl, [...core, '-Ilib', 'project.pl'])!.trim_space() != marker
		|| os.read_file(runner.work + '/project.data')! != '42' {
		return error('Perl project returned unexpected output')
	}
}
