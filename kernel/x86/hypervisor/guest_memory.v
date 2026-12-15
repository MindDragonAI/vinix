// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
module hypervisor

import memory

// The first PDPT covers the 32-bit guest physical address range through four
// page directories. Leaf entries own the RAM frames, which need not be contiguous.
pub const max_guest_memory = u64(4) * 1024 * 1024 * 1024
const ept_entries = u64(512)
const ept_directory_pages = ept_entries * ept_entries
const ept_directory_span = ept_directory_pages * page_size
const ept_address_mask = u64(0x000ffffffffff000)

struct GuestMemory {
mut:
	pml4  u64
	pages u64
	ready bool
}

fn guest_memory_size_valid(size u64) bool {
	return size > 0 && size <= max_guest_memory
}

fn guest_memory_alloc_page() ?u64 {
	$if hv_memory_selftest ? {
		if memory_test_fail_after == 0 { return none }
		if memory_test_fail_after > 0 { memory_test_fail_after-- }
	}
	page := memory.pmm_alloc_guest_page()
	if page == unsafe { nil } { return none }
	address := u64(page)
	if address & ~ept_address_mask != 0 {
		memory.pmm_free(page, 1)
		return none
	}
	return address
}

fn guest_memory_entry(table u64, index u64) u64 {
	unsafe {
		return (&u64(table + memory.get_hhdm_offset()))[index]
	}
}

fn guest_memory_child(table u64, index u64) u64 {
	return guest_memory_entry(table, index) & ept_address_mask
}

fn guest_memory_set_entry(table u64, index u64, value u64) {
	unsafe {
		mut entries := &u64(table + memory.get_hhdm_offset())
		entries[index] = value
	}
}

fn (mut ram GuestMemory) initialise(size u64) bool {
	if ram.pml4 != 0 || !guest_memory_size_valid(size) { return false }
	ram.pages = (size + page_size - 1) / page_size
	ram.pml4 = guest_memory_alloc_page() or {
		ram.release()
		return false
	}
	pdpt := guest_memory_alloc_page() or {
		ram.release()
		return false
	}
	guest_memory_set_entry(ram.pml4, 0, pdpt | 7)
	mut directory := u64(0)
	mut table := u64(0)
	for page := u64(0); page < ram.pages; page++ {
		directory_page := page % ept_directory_pages
		if directory_page == 0 {
			directory = guest_memory_alloc_page() or {
				ram.release()
				return false
			}
			guest_memory_set_entry(pdpt, page / ept_directory_pages, directory | 7)
		}
		leaf_index := directory_page % ept_entries
		if leaf_index == 0 {
			table = guest_memory_alloc_page() or {
				ram.release()
				return false
			}
			guest_memory_set_entry(directory, directory_page / ept_entries, table | 7)
		}
		frame := guest_memory_alloc_page() or {
			ram.release()
			return false
		}
		// RWX and write-back memory, without accessed/dirty tracking.
		guest_memory_set_entry(table, leaf_index, frame | 0x37)
	}
	ram.ready = true
	return true
}

// Used for both partial allocation rollback and final destruction. Every
// successfully allocated page is published into this private ownership tree
// before another allocation can fail. Free children before their parent.
fn guest_memory_release_table(table u64, levels int) {
	for index := u64(0); index < ept_entries; index++ {
		child := guest_memory_child(table, index)
		if child == 0 { break }
		if levels == 1 {
			memory.pmm_free(voidptr(child), 1)
		} else {
			guest_memory_release_table(child, levels - 1)
		}
	}
	memory.pmm_free(voidptr(table), 1)
}

fn (mut ram GuestMemory) release() {
	ram.ready = false
	if ram.pml4 != 0 {
		guest_memory_release_table(ram.pml4, 4)
	}
	ram.pml4 = 0
	ram.pages = 0
}

fn (ram &GuestMemory) size() u64 { return ram.pages * page_size }

fn (ram &GuestMemory) page(index u64) voidptr {
	if !ram.ready || index >= ram.pages { return unsafe { nil } }
	pdpt := guest_memory_child(ram.pml4, 0)
	if pdpt == 0 { return unsafe { nil } }
	directory := guest_memory_child(pdpt, index / ept_directory_pages)
	if directory == 0 { return unsafe { nil } }
	table := guest_memory_child(directory, index / ept_entries % ept_entries)
	if table == 0 { return unsafe { nil } }
	return voidptr(guest_memory_child(table, index % ept_entries))
}

// File I/O is not necessarily page aligned, and adjacent GPAs need not have
// adjacent host frames. Never memcpy a multi-page span from one frame.
fn (ram &GuestMemory) copy(address u64, buffer voidptr, length u64, into_guest bool) bool {
	if !ram.ready || address > ram.size() || length > ram.size() - address
		|| length != 0 && buffer == unsafe { nil } {
		return false
	}
	mut done := u64(0)
	for done < length {
		guest_address := address + done
		frame := ram.page(guest_address / page_size)
		if frame == unsafe { nil } { return false }
		offset := guest_address & (page_size - 1)
		remaining := length - done
		count := if remaining < page_size - offset { remaining } else { page_size - offset }
		mapped := voidptr(u64(frame) + memory.get_hhdm_offset() + offset)
		local := voidptr(u64(buffer) + done)
		unsafe {
			if into_guest {
				C.memcpy(mapped, local, count)
			} else {
				C.memcpy(local, mapped, count)
			}
		}
		done += count
	}
	return true
}
