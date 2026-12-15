// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module livepatch

// Host packet fixtures exercise the kernel's default inactive patch state.
pub fn allow_echo(_length u32, _ipv6 bool) bool {
	return true
}
