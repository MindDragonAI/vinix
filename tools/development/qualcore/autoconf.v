// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const configure_ac = 'AC_INIT([vinix-autoconf-project], [1.0])
AC_CONFIG_SRCDIR([project.c])
AC_CONFIG_HEADERS([config.h])
AC_PROG_CC
AC_CHECK_HEADERS([stdint.h])
AC_CONFIG_FILES([Makefile])
AC_OUTPUT
'

const autoconf_makefile = 'CC = @CC@
CFLAGS = @CFLAGS@

project: project.c config.h
\t$(CC) $(CFLAGS) -o $@ project.c
'

const autoconf_source = '#include "config.h"
#ifndef HAVE_STDINT_H
#error configure failed to detect stdint.h
#endif
#include <stdint.h>
#include <stdio.h>

int main(void) {
    const uint32_t result = 6 * 7;
    return printf("%u\\n", (unsigned int)result) < 0;
}
'

fn (mut runner Runner) autoconf_project() ! {
	perl := tool('perl')!
	autoconf := tool('autoconf')!
	autom4te := tool('autom4te')!
	m4 := tool('m4')!
	cc := tool('cc')!
	share := os.dir(os.dir(autoconf)) + '/share'
	macros := share + '/autoconf'
	runner.write('configure.ac', configure_ac)!
	runner.write('config.h.in', '#undef HAVE_STDINT_H\n')!
	runner.write('Makefile.in', autoconf_makefile)!
	runner.write('project.c', autoconf_source)!
	runner.command('busybox', ['env', 'PERL5LIB=' + share + '/perl5/arch:' + share + '/perl5/core:' + macros,
		'AC_MACRODIR=' + macros, 'AUTOM4TE=' + perl + ' ' + autom4te,
		'M4=' + m4, 'trailer_m4=' + macros + '/autoconf/trailer.m4', perl, autoconf,
		'-B', macros])!
	runner.command(runner.work + '/configure', ['--cache-file=/dev/null', 'CC=' + cc, 'CFLAGS=-O2'])!
	if !os.read_file(runner.work + '/config.h')!.split_into_lines().contains('#define HAVE_STDINT_H 1') {
		return error('configure failed to generate the expected C header probe')
	}
	runner.command('make', [])!
	runner.command('make', ['-q'])!
	result := runner.command(runner.work + '/project', [])!
	if result != '42\n' { return error('configured project returned unexpected output') }
	runner.write('project.data', result.trim_right('\n'))!
}
