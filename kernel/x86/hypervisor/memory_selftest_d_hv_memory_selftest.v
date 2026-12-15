// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module hypervisor

import memory
import dev.serial

__global memory_test_fail_after = int(-1)

fn memory_report(message string) {
	for byte in message { serial.out(byte) }
}

fn memory_number(value u64) {
	mut digits := [20]u8{}
	mut count := 0
	mut remaining := value
	for {
		digits[count] = u8(remaining % 10) + `0`
		count++
		remaining /= 10
		if remaining == 0 { break }
	}
	for count > 0 {
		count--
		serial.out(digits[count])
	}
}

fn memory_check(ok bool, line int) {
	if !ok {
		memory_report('HYPERVISOR MEMORY SELFTEST FAIL line=')
		memory_number(u64(line))
		memory_report('\n')
		C.kprintf(c'HYPERVISOR MEMORY SELFTEST FAIL line=%d\n', line)
		for {}
	}
}

fn memory_exercise(size u64) {
	before := memory.free_bytes()
	mut ram := GuestMemory{}
	memory_check(ram.initialise(size), 20)
	memory_check(ram.size() == (size + 4095) & ~u64(4095), 21)
	pdpt := guest_memory_child(ram.pml4, 0)
	memory_check(pdpt != 0 && guest_memory_entry(ram.pml4, 0) == pdpt | 7, 22)
	directories := (ram.pages + ept_directory_pages - 1) / ept_directory_pages
	for index := u64(0); index < directories; index++ {
		directory := guest_memory_child(pdpt, index)
		memory_check(directory != 0 && guest_memory_entry(pdpt, index) == directory | 7, 23)
	}
	memory_check(guest_memory_entry(pdpt, directories) == 0, 24)
	for page := u64(0); page < ram.pages; page++ {
		frame := ram.page(page)
		memory_check(frame != unsafe { nil }, 26)
		unsafe {
			mapped := &u64(u64(frame) + memory.get_hhdm_offset())
			memory_check(mapped[0] == 0 && mapped[511] == 0, 29)
		}
		directory := guest_memory_child(pdpt, page / ept_directory_pages)
		table := guest_memory_child(directory, page / ept_entries % ept_entries)
		memory_check(guest_memory_entry(table, page % ept_entries) == u64(frame) | 0x37, 32)
	}
	mut input := [8192]u8{}
	mut output := [8192]u8{}
	addresses := [u64(0), u64(4093), u64(2 * 1024 * 1024 - 3), ept_directory_span - 3,
		ept_directory_span * 2 - 3, ept_directory_span * 3 - 3]!
	for index, address in addresses {
		if address >= ram.size() { continue }
		length := if ram.size() - address < 8192 { ram.size() - address } else { u64(8192) }
		for i := u64(0); i < length; i++ { input[i] = u8(i * 31 + u64(index)) }
		memory_check(ram.copy(address, unsafe { &input[0] }, length, true), 41)
		memory_check(ram.copy(address, unsafe { &output[0] }, length, false), 42)
		for i := u64(0); i < length; i++ { memory_check(input[i] == output[i], 43) }
	}
	for index in 3 .. addresses.len {
		address := addresses[index]
		if address + 8192 > ram.size() { continue }
		memory_check(ram.copy(address, unsafe { &output[0] }, 8192, false), 55)
		for i in 0 .. output.len { memory_check(output[i] == u8(i * 31 + index), 56) }
	}
	memory_check(!ram.copy(ram.size(), unsafe { &input[0] }, 1, true), 45)
	memory_check(!ram.copy(~u64(0), unsafe { &input[0] }, 1, false), 46)
	memory_check(!ram.copy(0, unsafe { &input[0] }, ~u64(0), true), 47)
	memory_check(!ram.copy(0, unsafe { nil }, 1, false), 48)
	memory_check(ram.copy(ram.size(), unsafe { nil }, 0, false), 49)
	memory_check(ram.page(ram.pages) == unsafe { nil }, 50)
	ram.release()
	ram.release()
	memory_check(memory.free_bytes() == before, 53)
	memory_check(!ram.copy(0, unsafe { &input[0] }, 1, true), 54)
}

// Runs before secondary CPUs and the scheduler start, so free_bytes gives an
// exact physical-page oracle rather than a noisy before/after estimate.
pub fn memory_selftest() {
	mut empty := GuestMemory{}
	memory_check(!empty.initialise(0) && !empty.initialise(max_guest_memory + 1), 61)
	for size in [u64(1), u64(4096), u64(4097), u64(2 * 1024 * 1024 + 1), u64(16 * 1024 * 1024),
		max_guest_memory]! {
		memory_exercise(size)
		memory_report('HYPERVISOR MEMORY SIZE PASS bytes=')
		memory_number(size)
		memory_report('\n')
	}
	// Both sides of PT allocation boundaries, the last RAM page and the
	// first vCPU's VMCS and FPU pages use the production rollback path.
	memory.heap_trim()
	before := memory.free_bytes()
	for failure in [0, 1, 2, 3, 4, 5, 6, 7, 517, 518, 519, 520, 1030, 1031, 1032, 1033, 4109, 4110]! {
		memory_test_fail_after = failure
		mut vm := allocate_vm(16 * 1024 * 1024, 1) or {
			memory_check(failure < 4110, 80)
			memory_test_fail_after = -1
			memory.heap_trim()
			memory_check(memory.free_bytes() == before, 81)
			continue
		}
		memory_check(failure == 4110, 85)
		memory_test_fail_after = -1
		vm.destroy()
		unsafe { free(vm) }
		memory.heap_trim()
		memory_check(memory.free_bytes() == before, 88)
	}
	// The vCPU pages, PML4, PDPT, first PD, its leaf tables and every mapped
	// frame precede the second directory. Fail its allocation, its first leaf
	// and first frame.
	for offset in 0 .. 3 {
		memory_test_fail_after = int(ept_directory_pages + ept_entries) + 6 + offset
		_ = allocate_vm(ept_directory_span + page_size, 1) or {
			memory_test_fail_after = -1
			memory.heap_trim()
			memory_check(memory.free_bytes() == before, 99)
			continue
		}
		memory_check(false, 100)
	}
	// Fail each VMCS and FPU allocation and then each EPT table and frame
	// allocation of an eight-vCPU, one-page guest.
	for failure in 0 .. 3 * max_vcpus + 5 {
		memory_test_fail_after = failure
		_ = allocate_vm(page_size, max_vcpus) or {
			memory_test_fail_after = -1
			memory.heap_trim()
			memory_check(memory.free_bytes() == before, 111)
			continue
		}
		memory_check(false, 114)
	}
	for _ in 0 .. 100 {
		mut vm := allocate_vm(8 * 1024 * 1024, max_vcpus) or {
			memory_check(false, 91)
			return
		}
		vm.destroy()
		vm.destroy()
		unsafe { free(vm) }
		memory.heap_trim()
		memory_check(memory.free_bytes() == before, 96)
	}
	memory_report('HYPERVISOR MULTI-VCPU ALLOCATOR PASS: all VMCS and FPU failure points, 100 eight-vCPU lifetimes\n')
	memory_report('HYPERVISOR MEMORY SELFTEST PASS: 4 GiB, directory boundaries, rollback, 100 VM lifetimes\n')
}
