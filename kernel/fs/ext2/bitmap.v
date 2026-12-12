// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module ext2

fn C.__builtin_ctzll(u64) int

// EXT2 numbers bits from the low bit of each byte. On the kernel's
// little-endian targets, an aligned word preserves that same ordering.
fn first_clear_bitmap_bit(bitmap voidptr, bits u64) ?u64 {
	words := unsafe { &u64(bitmap) }
	full_words := bits / 64
	for word in 0 .. full_words {
		clear := ~unsafe { words[word] }
		if clear != 0 {
			return word * 64 + u64(C.__builtin_ctzll(clear))
		}
	}
	// The last group can end mid-word. Read only the bytes that contain
	// valid bits and exclude padding in the final byte.
	bytes := unsafe { &u8(bitmap) }
	for first := full_words * 64; first < bits; first += 8 {
		clear := ~unsafe { bytes[first / 8] }
		if clear != 0 {
			bit := first + u64(C.__builtin_ctzll(u64(clear)))
			if bit < bits { return bit }
			return none
		}
	}
	return none
}
