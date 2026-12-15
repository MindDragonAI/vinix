// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

@[noinline]
fn vinix_dwarf_probe(value int) int {
	return value * 2 + 2
}

fn main() {
	assert vinix_dwarf_probe(20) == 42
}
