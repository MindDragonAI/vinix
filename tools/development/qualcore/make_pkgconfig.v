// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const pkgconfig_makefile = r'
zlib_pc := $(SDK)/lib/pkgconfig/zlib.pc
pkgconfig := $(PKGCONF) --define-variable=prefix=$(SDK)
zlib_cflags := $(shell $(pkgconfig) --cflags $(zlib_pc))
zlib_libs := $(shell $(pkgconfig) --libs $(zlib_pc))
CFLAGS := -std=c17 -O2 -Wall -Wextra -Werror

project: main.o roundtrip.o
	$(CC) -o $@ $^ $(zlib_libs)

main.o: main.c roundtrip.h
	$(CC) $(CFLAGS) $(zlib_cflags) -c -o $@ $<

roundtrip.o: roundtrip.c roundtrip.h
	$(CC) $(CFLAGS) $(zlib_cflags) -c -o $@ $<
'

const pkgconfig_header = '
#include <stddef.h>
int roundtrip(const unsigned char *input, size_t size, unsigned char *output);
'

const pkgconfig_main = '
#include <stdio.h>
#include "roundtrip.h"

int main(void) {
    const unsigned char input[] = "42";
    unsigned char output[sizeof(input) - 1];
    if (roundtrip(input, sizeof(output), output) != 0) return 1;
    FILE *result = fopen("project.data", "wb");
    if (!result) return 2;
    if (fwrite(output, 1, sizeof(output), result) != sizeof(output)) return 3;
    if (fclose(result) != 0) return 4;
    puts("VINIX-TOOLCHAIN:PASS");
    return 0;
}
'

const pkgconfig_roundtrip = '
#include <string.h>
#include <zlib.h>
#include "roundtrip.h"

int roundtrip(const unsigned char *input, size_t size, unsigned char *output) {
    unsigned char packed[64];
    uLongf packed_size = sizeof(packed);
    uLongf restored_size = size;
    if (strcmp(zlibVersion(), ZLIB_VERSION) != 0) return 1;
    if (compress2(packed, &packed_size, input, size, Z_BEST_COMPRESSION) != Z_OK) return 2;
    if (uncompress(output, &restored_size, packed, packed_size) != Z_OK) return 3;
    return restored_size != size || memcmp(output, input, size) != 0;
}
'

fn (mut runner Runner) make_pkgconfig_project() ! {
	compiler := tool('cc')!
	pkgconf := tool('pkgconf')!
	sdk := os.dir(os.dir(pkgconf))
	metadata := sdk + '/lib/pkgconfig/zlib.pc'
	flags := runner.command(pkgconf, ['--define-variable=prefix=' + sdk, '--cflags',
		'--libs', metadata])!
	if flags.fields() != ['-I' + sdk + '/include', '-L' + sdk + '/lib', '-lz'] {
		return error('pkgconf returned unexpected SDK flags for zlib')
	}
	runner.write('Makefile', pkgconfig_makefile)!
	runner.write('main.c', pkgconfig_main)!
	runner.write('roundtrip.h', pkgconfig_header)!
	runner.write('roundtrip.c', pkgconfig_roundtrip)!
	make_args := ['CC=' + compiler, 'PKGCONF=' + pkgconf, 'SDK=' + sdk]
	runner.command('make', ['-j2', ...make_args])!
	runner.command('make', ['-q', ...make_args])!
	linkage := runner.command('readelf', ['-d', 'project'])!
	if !linkage.split_into_lines().any(it.contains('(NEEDED)') && it.trim_space().ends_with('[libz.so.1]')) {
		return error('built ELF does not dynamically link zlib')
	}
	runner.verify_binary('project')!
}
