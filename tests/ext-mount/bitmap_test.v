// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

module ext2

fn scalar_first_clear(bitmap &u8, bits u64) u64 {
	for bit in 0 .. bits {
		if unsafe { bitmap[bit / 8] } & (u8(1) << (bit % 8)) == 0 {
			return bit
		}
	}
	return bits
}

fn assert_first_clear(bitmap &u8, bits u64) {
	observed := first_clear_bitmap_bit(bitmap, bits) or { bits }
	assert observed == scalar_first_clear(bitmap, bits), 'bitmap has ${bits} valid bits'
}

fn check_bitmap_size(bits u64) {
	byte_count := (bits + 7) / 8
	bitmap := unsafe { &u8(C.malloc(byte_count)) }
	assert bitmap != unsafe { nil }
	defer { unsafe { C.free(bitmap) } }
	unsafe { C.memset(bitmap, 0xff, byte_count) }
	assert_first_clear(bitmap, bits)
	// Clear each position individually, including every padding bit.
	for bit in 0 .. byte_count * 8 {
		index := bit / 8
		unsafe { bitmap[index] &= ~(u8(1) << (bit % 8)) }
		assert_first_clear(bitmap, bits)
		unsafe { bitmap[index] = 0xff }
	}
	// Several clear bits must still select the same first one.
	for index in 0 .. byte_count {
		unsafe { bitmap[index] = if index % 3 == 1 { u8(0xfb) } else { u8(0xff) } }
	}
	assert_first_clear(bitmap, bits)
}

fn test_first_clear_matches_scalar_through_partial_words() {
	assert (first_clear_bitmap_bit(unsafe { nil }, 0) or { u64(99) }) == 99
	for bits := u64(1); bits <= 196; bits++ {
		check_bitmap_size(bits)
	}
}

fn test_first_clear_reaches_the_end_of_a_block_group() {
	bitmap := unsafe { &u8(C.malloc(4096)) }
	assert bitmap != unsafe { nil }
	defer { unsafe { C.free(bitmap) } }
	unsafe {
		C.memset(bitmap, 0xff, 4096)
		bitmap[4095] = 0x7f
	}
	assert (first_clear_bitmap_bit(bitmap, 32768) or { u64(-1) }) == 32767
	assert (first_clear_bitmap_bit(bitmap, 32767) or { u64(99) }) == 99
}
